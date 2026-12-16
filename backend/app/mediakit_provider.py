import asyncio
from typing import Any, Optional
import httpx

from .config import Settings
from .fal_provider import StageCallback, VisionProvider
from .storage import StorageService


def _parse_upload_headers(raw_headers: Any) -> dict[str, str]:
    parsed: dict[str, str] = {}
    if isinstance(raw_headers, dict):
        for k, v in raw_headers.items():
            if str(k).strip():
                parsed[str(k).strip()] = str(v)
        return parsed
    if not isinstance(raw_headers, list):
        return parsed
    for item in raw_headers:
        if isinstance(item, dict):
            key = str(item.get('key') or item.get('name') or item.get('header') or '').strip()
            val = str(item.get('value') or item.get('val') or '')
            if key:
                parsed[key] = val
        elif isinstance(item, str) and ':' in item:
            k, v = item.split(':', 1)
            if k.strip():
                parsed[k.strip()] = v.strip()
    return parsed


def _extract_error(payload: dict[str, Any]) -> Optional[str]:
    err = payload.get('error')
    if err:
        if isinstance(err, dict):
            return str(err.get('message') or err.get('code') or err)
        return str(err)
    if payload.get('success') is False:
        return str(payload.get('message') or payload)
    return None


def _extract_nested(payload: dict[str, Any], *keys: str) -> Any:
    for container in (payload, payload.get('result'), payload.get('data')):
        if not isinstance(container, dict):
            continue
        for key in keys:
            val = container.get(key)
            if val is not None and val != '':
                return val
    return None


def _select_erase_mode(target: str) -> str:
    lowered = target.lower()
    # 仅在用户明确要求只去底部字幕且未提水印/角标/文字时使用 Subtitle，否则默认全画面 Text 模式以覆盖滚动/角落水印
    if (
        ('subtitle' in lowered or '字幕' in lowered)
        and not any(w in lowered for w in ('watermark', 'logo', 'corner', '水印', '台标', '角标', '滚动', '全屏', '文字', 'text'))
    ):
        return 'Subtitle'
    return 'Text'


def _build_tap_box(tap_x: float, tap_y: float) -> list[dict[str, float]]:
    # 围绕用户点击位置生成一个宽容度较高的归一化矩形框，便于精准消除单个固定水印/角标
    half_w = 0.22
    half_h = 0.14
    x1 = round(max(0.0, min(0.95, tap_x - half_w)), 4)
    y1 = round(max(0.0, min(0.95, tap_y - half_h)), 4)
    x2 = round(min(1.0, max(x1 + 0.05, tap_x + half_w)), 4)
    y2 = round(min(1.0, max(y1 + 0.05, tap_y + half_h)), 4)
    return [{
        'top_left_x': x1,
        'top_left_y': y1,
        'bottom_right_x': x2,
        'bottom_right_y': y2,
    }]


class MediaKitVisionProvider(VisionProvider):
    """对接火山引擎 AI MediaKit（erase-video-subtitle-pro v5 无痕视频擦除 + 原生媒体直传）。"""

    TOOL_NAME = 'erase-video-subtitle-pro'

    def __init__(
        self,
        settings: Settings,
        poll_interval_seconds: float = 3.0,
        max_poll_attempts: int = 120,
        client_factory=None,
    ):
        self.settings = settings
        self.base_url = settings.mediakit_base_url.rstrip('/')
        self.headers = {
            'Authorization': f'Bearer {settings.mediakit_api_key}',
            'Content-Type': 'application/json',
            'Accept': 'application/json',
            'X-Amk-Cli-Runtime': 'watermarklab-backend',
            'X-Amk-Task-Source': 'cli',
        }
        self.poll_interval_seconds = poll_interval_seconds
        self.max_poll_attempts = max_poll_attempts
        self._client_factory = client_factory

    def _new_client(self) -> httpx.AsyncClient:
        if self._client_factory is not None:
            return self._client_factory()
        return httpx.AsyncClient(timeout=120.0)

    async def _upload_bytes(self, client: httpx.AsyncClient, data: bytes) -> str:
        req_resp = await client.post(
            f'{self.base_url}/api/v1/tools-sync/request-media-upload-url',
            headers=self.headers,
            json={'tool_name': self.TOOL_NAME},
        )
        req_resp.raise_for_status()
        payload = req_resp.json()
        err = _extract_error(payload)
        if err:
            raise RuntimeError(f'AI MediaKit 申请上传地址失败：{err}')

        result = payload.get('result') or payload.get('data') or payload
        file_id = str(result.get('file_id') or '').strip()
        upload_url = str(result.get('upload_url') or '').strip()
        method = str(result.get('method') or 'PUT').strip().upper()
        upload_headers = _parse_upload_headers(result.get('upload_headers'))
        if not any(k.lower() == 'content-type' for k in upload_headers):
            upload_headers['Content-Type'] = 'video/mp4'

        if not file_id or not upload_url:
            raise RuntimeError(f'AI MediaKit 上传响应缺少 file_id 或 upload_url：{payload}')

        up_resp = await client.request(method, upload_url, content=data, headers=upload_headers)
        up_resp.raise_for_status()
        return file_id

    async def submit_and_poll(
        self,
        *,
        video_bytes: Optional[bytes],
        video_url: Optional[str],
        mode: str = 'Text',
        erase_ratio_location: Optional[list[dict[str, float]]] = None,
        on_stage: Optional[StageCallback] = None,
    ) -> dict[str, Any]:
        if not self.settings.mediakit_api_key:
            raise RuntimeError('未配置 MEDIAKIT_API_KEY，无法调用火山引擎 AI MediaKit')

        async with self._new_client() as client:
            resolved_video_input = video_url or ''
            if video_bytes is not None:
                if on_stage:
                    await on_stage('segmenting', '正在上传视频切片至火山引擎 AI MediaKit…', 0.22)
                resolved_video_input = await self._upload_bytes(client, video_bytes)

            if not resolved_video_input:
                raise RuntimeError('未找到待处理的视频切片内容或有效 URL')

            body: dict[str, Any] = {
                'video_url': resolved_video_input,
                'mode': mode,
                'model_version': self.settings.mediakit_erase_model_version or 'v5',
                'output_encode_mode': self.settings.mediakit_output_encode_mode or 'Quality',
            }
            if erase_ratio_location:
                body['erase_ratio_location'] = erase_ratio_location

            if on_stage:
                await on_stage('segmenting', '火山引擎 AI MediaKit（v5）正在识别文字/水印并无痕重建背景…', 0.40)

            submit_resp = await client.post(
                f'{self.base_url}/api/v1/tools/{self.TOOL_NAME}',
                headers=self.headers,
                json=body,
            )
            submit_resp.raise_for_status()
            submit_data = submit_resp.json()
            err = _extract_error(submit_data)
            if err:
                raise RuntimeError(f'AI MediaKit 提交擦除任务失败：{err}')

            task_id = str(_extract_nested(submit_data, 'task_id', 'id') or '').strip()
            if not task_id:
                raise RuntimeError(f'AI MediaKit 未返回 task_id：{submit_data}')

            for attempt in range(self.max_poll_attempts):
                poll_resp = await client.get(
                    f'{self.base_url}/api/v1/tasks/{task_id}',
                    headers=self.headers,
                )
                poll_resp.raise_for_status()
                poll_data = poll_resp.json()
                status = str(_extract_nested(poll_data, 'status', 'state') or '').strip().lower()

                if status in ('completed', 'succeeded', 'success', 'finished'):
                    out_url = str(_extract_nested(poll_data, 'video_url', 'output_url', 'url') or '').strip()
                    if not out_url:
                        raise RuntimeError(f'AI MediaKit 任务完成但未返回 video_url：{poll_data}')
                    return {
                        'task_id': task_id,
                        'status': status,
                        'video_url': out_url,
                        'duration': _extract_nested(poll_data, 'duration'),
                        'usage': poll_data.get('usage'),
                        'raw': poll_data,
                    }

                if status in ('failed', 'canceled', 'cancelled', 'error'):
                    fail_err = _extract_error(poll_data) or str(poll_data)
                    raise RuntimeError(f'AI MediaKit 擦除任务失败（{status}）：{fail_err}')

                if on_stage:
                    progress = min(0.88, 0.45 + attempt * 0.03)
                    await on_stage('inpainting', f'火山引擎 AI MediaKit 正在逐帧无痕重绘（状态：{status or "processing"}）…', progress)
                await asyncio.sleep(self.poll_interval_seconds)

            raise TimeoutError(f'AI MediaKit 擦除任务超时（task_id={task_id}）')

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
        raw_bytes = storage.download_input_bytes(input_object_key)
        mode = _select_erase_mode(target)
        erase_boxes = _build_tap_box(tap_x, tap_y) if (tap_x is not None and tap_y is not None) else None

        result = await self.submit_and_poll(
            video_bytes=raw_bytes,
            video_url=None if raw_bytes is not None else input_url,
            mode=mode,
            erase_ratio_location=erase_boxes,
            on_stage=on_stage,
        )

        out_video_url = result['video_url']
        await on_stage('inpainting', '正在下载 AI MediaKit 无痕修复结果…', 0.92)
        async with self._new_client() as client:
            dl = await client.get(out_video_url)
            dl.raise_for_status()
            out_key = f'results/{job_id}.mp4'
            return storage.upload_result_bytes(out_key, dl.content, base_url)
