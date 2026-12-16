from abc import ABC, abstractmethod
import asyncio
from typing import Awaitable, Callable, Optional
import httpx

from .config import Settings
from .storage import StorageService

StageCallback = Callable[[str, str, float], Awaitable[None]]


class VisionProvider(ABC):
    @abstractmethod
    async def remove_target(
        self,
        *,
        job_id: str,
        input_object_key: str,
        input_url: str,
        target: str,
        tap_x: Optional[float],
        tap_y: Optional[float],
        base_url: str,
        storage: StorageService,
        on_stage: StageCallback,
    ) -> str:
        """执行分割追踪与视频无痕重绘，返回可下载的结果 MP4 URL。"""


class MockVisionProvider(VisionProvider):
    def __init__(self, step_delay_seconds: float = 0.25):
        self.step_delay_seconds = step_delay_seconds

    async def remove_target(
        self,
        *,
        job_id: str,
        input_object_key: str,
        input_url: str,
        target: str,
        tap_x: Optional[float],
        tap_y: Optional[float],
        base_url: str,
        storage: StorageService,
        on_stage: StageCallback,
    ) -> str:
        await on_stage('segmenting', f'Mock Grounded-SAM 2 正在追踪「{target}」…', 0.35)
        await asyncio.sleep(self.step_delay_seconds)
        raw = storage.download_input_bytes(input_object_key)
        if not raw:
            raise RuntimeError('未找到已上传的视频切片文件')
        await on_stage('inpainting', 'Mock ProPainter 正在进行时空一致背景重绘…', 0.72)
        await asyncio.sleep(self.step_delay_seconds)
        out_key = f'results/{job_id}.mp4'
        return storage.upload_result_bytes(out_key, raw, base_url)


class FalVisionProvider(VisionProvider):
    """对接 fal.ai Serverless Queue API（Grounded-SAM 2 + ProPainter/视频重绘）。"""

    def __init__(self, settings: Settings):
        self.settings = settings
        self.headers = {'Authorization': f'Key {settings.fal_key}'}

    async def _run_queue(self, client: httpx.AsyncClient, model_id: str, payload: dict) -> dict:
        submit = await client.post(
            f'https://queue.fal.run/{model_id}',
            headers=self.headers,
            json=payload,
        )
        submit.raise_for_status()
        meta = submit.json()
        status_url = meta['status_url']
        response_url = meta['response_url']

        for _ in range(180):
            st = await client.get(status_url, headers=self.headers)
            st.raise_for_status()
            state = st.json().get('status')
            if state == 'COMPLETED':
                res = await client.get(response_url, headers=self.headers)
                res.raise_for_status()
                return res.json()
            if state in ('FAILED', 'CANCELLED'):
                raise RuntimeError(f'fal.ai 模型 {model_id} 执行失败：{st.text}')
            await asyncio.sleep(2.0)
        raise TimeoutError(f'fal.ai 模型 {model_id} 执行超时')

    async def remove_target(
        self,
        *,
        job_id: str,
        input_object_key: str,
        input_url: str,
        target: str,
        tap_x: Optional[float],
        tap_y: Optional[float],
        base_url: str,
        storage: StorageService,
        on_stage: StageCallback,
    ) -> str:
        if not self.settings.fal_key:
            raise RuntimeError('未配置 FAL_KEY，无法调用云端 GPU API')

        async with httpx.AsyncClient(timeout=120.0) as client:
            model_id = self.settings.fal_inpaint_model or 'fal-ai/void-video-inpainting'
            if 'void-video-inpainting' in model_id:
                await on_stage('segmenting', f'VOID + SAM3 正在自动追踪「{target}」并生成时空遮罩…', 0.35)
                payload: dict = {
                    'video_url': input_url,
                    'mask_prompt': target,
                    'prompt': 'clean natural background seamlessly restored without the removed object',
                    'enable_pass2_refinement': False,
                }
                await on_stage('inpainting', 'VOID 正在进行时空一致视频无痕重绘…', 0.65)
                inpaint_result = await self._run_queue(client, model_id, payload)
                out_video_url = inpaint_result.get('video', {}).get('url') or inpaint_result.get('url')
            elif 'bria_video_eraser' in model_id:
                await on_stage('inpainting', f'Bria Video Eraser 正在消除「{target}」…', 0.55)
                inpaint_result = await self._run_queue(
                    client,
                    model_id,
                    {'video_url': input_url, 'prompt': target},
                )
                out_video_url = inpaint_result.get('video', {}).get('url') or inpaint_result.get('url')
            else:
                await on_stage('segmenting', f'Grounded-SAM 2 正在自动追踪「{target}」…', 0.32)
                sam_payload: dict = {'video_url': input_url, 'prompt': target}
                if tap_x is not None and tap_y is not None:
                    sam_payload['point_prompts'] = [{'x': tap_x, 'y': tap_y, 'label': 1}]
                sam_result = await self._run_queue(client, self.settings.fal_sam2_model, sam_payload)
                mask_url = (
                    sam_result.get('mask_video', {}).get('url')
                    or sam_result.get('video', {}).get('url')
                    or sam_result.get('mask_url')
                )
                if not mask_url:
                    raise RuntimeError('Grounded-SAM 2 未返回有效遮罩视频')

                await on_stage('inpainting', '云端视频重绘模型正在无痕补全背景…', 0.68)
                inpaint_result = await self._run_queue(
                    client,
                    model_id,
                    {'video_url': input_url, 'mask_url': mask_url},
                )
                out_video_url = inpaint_result.get('video', {}).get('url') or inpaint_result.get('url')

            if not out_video_url:
                raise RuntimeError('云端视觉模型未返回修复视频地址')

            dl = await client.get(out_video_url)
            dl.raise_for_status()
            out_key = f'results/{job_id}.mp4'
            return storage.upload_result_bytes(out_key, dl.content, base_url)
