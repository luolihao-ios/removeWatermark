import asyncio
import base64
import json
from pathlib import Path
import sys
import tempfile
import time
import unittest

import httpx
from fastapi.testclient import TestClient

BACKEND_ROOT = Path(__file__).resolve().parents[1]
if str(BACKEND_ROOT) not in sys.path:
    sys.path.insert(0, str(BACKEND_ROOT))

from app.config import Settings
from app.fal_provider import MockVisionProvider, VisionProvider
from app.main import create_app
from app.mediakit_provider import MediaKitVisionProvider
from app.storage import StorageService


def _make_jws(payload: dict) -> str:
    header = base64.urlsafe_b64encode(json.dumps({'alg': 'ES256'}).encode()).decode().rstrip('=')
    body = base64.urlsafe_b64encode(json.dumps(payload).encode()).decode().rstrip('=')
    return f'{header}.{body}.sig'


class FailingVisionProvider(VisionProvider):
    async def remove_target(self, **kwargs) -> str:
        raise RuntimeError('Simulated GPU timeout')


class BackendTests(unittest.TestCase):
    def _make_client(self, tmpdir: str, provider=None) -> tuple[TestClient, Settings]:
        settings = Settings(
            mock_mode=True,
            database_path=Path(tmpdir) / 'test.db',
            local_storage_dir=Path(tmpdir) / 'storage',
            jwt_secret='unit-test-secret',
        )
        app = create_app(settings=settings, vision_provider=provider or MockVisionProvider(step_delay_seconds=0.01))
        return TestClient(app), settings

    def test_anonymous_trial_grant_is_once_per_device(self):
        with tempfile.TemporaryDirectory() as tmp:
            client, _ = self._make_client(tmp)
            with client:
                r1 = client.post('/v1/auth/anonymous', json={'device_id': 'iphone-dev-001'})
                self.assertEqual(r1.status_code, 200)
                self.assertEqual(r1.json()['wallet']['credits_balance'], 10)
                self.assertTrue(r1.json()['wallet']['trial_granted'])

                r2 = client.post('/v1/auth/anonymous', json={'device_id': 'iphone-dev-001'})
                self.assertEqual(r2.status_code, 200)
                self.assertEqual(r2.json()['wallet']['credits_balance'], 10)

    def test_intent_parser_and_quote_billing_rules(self):
        with tempfile.TemporaryDirectory() as tmp:
            client, _ = self._make_client(tmp)
            with client:
                token = client.post('/v1/auth/anonymous', json={'device_id': 'iphone-dev-002'}).json()['access_token']
                headers = {'Authorization': f'Bearer {token}'}

                parsed = client.post(
                    '/v1/intent/parse',
                    headers=headers,
                    json={'prompt': '把第3秒到第9秒后面的路人去掉', 'video_duration': 20.0, 'current_position': 1.0},
                )
                self.assertEqual(parsed.status_code, 200)
                body = parsed.json()
                self.assertEqual(body['start'], 3.0)
                self.assertEqual(body['end'], 9.0)
                self.assertFalse(body['exceeds_limit'])
                self.assertIn('person', body['target'])

                # 6秒 * 2点/秒 * 1x(1080p) * 1x(30fps) = 12点
                q_1080 = client.post(
                    '/v1/jobs/quote',
                    headers=headers,
                    json={'start': 3.0, 'end': 9.0, 'width': 1920, 'height': 1080, 'fps': 30, 'resolution_tier': '1080p'},
                )
                self.assertEqual(q_1080.status_code, 200)
                self.assertEqual(q_1080.json()['total_credits'], 12)
                self.assertFalse(q_1080.json()['sufficient_credits'])

                # 4K + 60fps: 5秒 * 2 * 2x * 1.5x = 30点
                q_4k60 = client.post(
                    '/v1/jobs/quote',
                    headers=headers,
                    json={'start': 0.0, 'end': 4.2, 'width': 3840, 'height': 2160, 'fps': 60, 'resolution_tier': '4k'},
                )
                self.assertEqual(q_4k60.status_code, 200)
                self.assertEqual(q_4k60.json()['billable_seconds'], 5)
                self.assertEqual(q_4k60.json()['total_credits'], 30)

                # 超过 15 秒拒绝
                q_over = client.post(
                    '/v1/jobs/quote',
                    headers=headers,
                    json={'start': 0.0, 'end': 16.0, 'width': 1920, 'height': 1080, 'fps': 30, 'resolution_tier': '1080p'},
                )
                self.assertEqual(q_over.status_code, 400)

    def test_job_lifecycle_freezes_settles_and_refunds_on_failure(self):
        with tempfile.TemporaryDirectory() as tmp:
            client, _ = self._make_client(tmp)
            with client:
                token = client.post('/v1/auth/anonymous', json={'device_id': 'iphone-dev-003'}).json()['access_token']
                headers = {'Authorization': f'Bearer {token}'}

                presign = client.post('/v1/storage/presign-upload', headers=headers, json={'filename': 'slice.mp4'}).json()
                put_resp = client.put(presign['upload_url'], content=b'FAKE-MP4-BYTES')
                self.assertEqual(put_resp.status_code, 200)

                # 4 秒切片 = 8 点（初始 10 点够用，完成后应剩 2 点）
                job_resp = client.post(
                    '/v1/jobs',
                    headers=headers,
                    json={
                        'object_key': presign['object_key'],
                        'start': 1.0,
                        'end': 5.0,
                        'target': 'passerby',
                        'width': 1080,
                        'height': 1920,
                        'fps': 30,
                        'resolution_tier': '1080p',
                    },
                )
                self.assertEqual(job_resp.status_code, 200)
                job_id = job_resp.json()['id']

                final_job = None
                for _ in range(30):
                    poll = client.get(f'/v1/jobs/{job_id}', headers=headers).json()
                    if poll['status'] in ('completed', 'failed'):
                        final_job = poll
                        break
                    time.sleep(0.03)
                self.assertIsNotNone(final_job)
                self.assertEqual(final_job['status'], 'completed')
                self.assertEqual(final_job['credits_charged'], 8)
                self.assertEqual(client.get('/v1/me', headers=headers).json()['credits_balance'], 2)

                # 下载云端结果片段
                dl = client.get(final_job['result_url'])
                self.assertEqual(dl.status_code, 200)
                self.assertEqual(dl.content, b'FAKE-MP4-BYTES')

                # 余额不足 2 点，再提 4 秒任务应返回 402
                insufficient = client.post(
                    '/v1/jobs',
                    headers=headers,
                    json={
                        'object_key': presign['object_key'],
                        'start': 1.0,
                        'end': 5.0,
                        'target': 'logo',
                        'width': 1080,
                        'height': 1920,
                        'fps': 30,
                        'resolution_tier': '1080p',
                    },
                )
                self.assertEqual(insufficient.status_code, 402)

        # 失败自动全额退还点数
        with tempfile.TemporaryDirectory() as tmp2:
            fail_client, _ = self._make_client(tmp2, provider=FailingVisionProvider())
            with fail_client:
                token = fail_client.post('/v1/auth/anonymous', json={'device_id': 'iphone-dev-fail'}).json()['access_token']
                headers = {'Authorization': f'Bearer {token}'}
                presign = fail_client.post('/v1/storage/presign-upload', headers=headers, json={'filename': 'slice.mp4'}).json()
                fail_client.put(presign['upload_url'], content=b'FAKE-MP4')

                job_id = fail_client.post(
                    '/v1/jobs',
                    headers=headers,
                    json={
                        'object_key': presign['object_key'],
                        'start': 0.0,
                        'end': 4.0,
                        'target': 'watermark',
                        'width': 1080,
                        'height': 1920,
                        'fps': 30,
                        'resolution_tier': '1080p',
                    },
                ).json()['id']

                final_job = None
                for _ in range(30):
                    poll = fail_client.get(f'/v1/jobs/{job_id}', headers=headers).json()
                    if poll['status'] in ('completed', 'failed'):
                        final_job = poll
                        break
                    time.sleep(0.03)
                self.assertEqual(final_job['status'], 'failed')
                self.assertEqual(final_job['credits_refunded'], 8)
                self.assertEqual(fail_client.get('/v1/me', headers=headers).json()['credits_balance'], 10)

    def test_iap_verify_and_apple_webhook_are_idempotent(self):
        with tempfile.TemporaryDirectory() as tmp:
            client, _ = self._make_client(tmp)
            with client:
                app_token = '11111111-2222-3333-4444-555555555555'
                auth = client.post(
                    '/v1/auth/anonymous',
                    json={'device_id': 'iphone-dev-iap', 'app_account_token': app_token},
                ).json()
                headers = {'Authorization': f'Bearer {auth["access_token"]}'}

                tx_jws = _make_jws({
                    'bundleId': 'com.luolihao.watermarklab',
                    'productId': 'com.luolihao.watermarklab.credits.100',
                    'transactionId': 'tx-100-001',
                })
                v1 = client.post('/v1/iap/verify', headers=headers, json={'signed_transaction_info': tx_jws})
                self.assertEqual(v1.status_code, 200)
                self.assertEqual(v1.json()['credits_balance'], 110)

                # 重复提交同 transactionId 不得重复加点
                v2 = client.post('/v1/iap/verify', headers=headers, json={'signed_transaction_info': tx_jws})
                self.assertEqual(v2.status_code, 200)
                self.assertEqual(v2.json()['credits_balance'], 110)

                # Apple Server Notification V2 订阅续费 + 退款撤回
                renew_tx = _make_jws({
                    'bundleId': 'com.luolihao.watermarklab',
                    'productId': 'com.luolihao.watermarklab.pro.weekly',
                    'transactionId': 'tx-sub-001',
                    'appAccountToken': app_token,
                })
                renew_hook = _make_jws({
                    'notificationType': 'DID_RENEW',
                    'data': {'bundleId': 'com.luolihao.watermarklab', 'signedTransactionInfo': renew_tx},
                })
                wh1 = client.post('/v1/webhooks/apple', json={'signedPayload': renew_hook})
                self.assertEqual(wh1.status_code, 200)
                me = client.get('/v1/me', headers=headers).json()
                self.assertEqual(me['credits_balance'], 210)
                self.assertTrue(me['is_pro'])

                refund_hook = _make_jws({
                    'notificationType': 'REFUND',
                    'data': {'bundleId': 'com.luolihao.watermarklab', 'signedTransactionInfo': renew_tx},
                })
                wh2 = client.post('/v1/webhooks/apple', json={'signedPayload': refund_hook})
                self.assertEqual(wh2.status_code, 200)
                me_after = client.get('/v1/me', headers=headers).json()
                self.assertEqual(me_after['credits_balance'], 110)
                self.assertFalse(me_after['is_pro'])

    def test_mediakit_provider_upload_submit_poll_and_download(self):
        seen_requests = []
        poll_count = {'n': 0}

        def handler(request: httpx.Request) -> httpx.Response:
            seen_requests.append((request.method, str(request.url), dict(request.headers)))
            path = request.url.path
            if path == '/api/v1/tools-sync/request-media-upload-url':
                self.assertEqual(request.headers.get('x-amk-task-source'), 'cli')
                return httpx.Response(200, json={
                    'success': True,
                    'result': {
                        'file_id': 'mediakit://fake-file-id-123',
                        'method': 'PUT',
                        'upload_url': 'https://upload.example/object',
                        'upload_headers': [],
                    },
                })
            if str(request.url) == 'https://upload.example/object':
                self.assertEqual(request.content, b'RAW-CLIP-MP4')
                return httpx.Response(200, text='OK')
            if path == '/api/v1/tools/erase-video-subtitle-pro':
                body = json.loads(request.content.decode('utf-8'))
                self.assertEqual(body['video_url'], 'mediakit://fake-file-id-123')
                self.assertEqual(body['mode'], 'Text')
                self.assertEqual(body['model_version'], 'v5')
                self.assertEqual(len(body['erase_ratio_location']), 1)
                return httpx.Response(200, json={'success': True, 'task_id': 'amk-task-999'})
            if path == '/api/v1/tasks/amk-task-999':
                poll_count['n'] += 1
                if poll_count['n'] == 1:
                    return httpx.Response(200, json={'status': 'running', 'task_id': 'amk-task-999'})
                return httpx.Response(200, json={
                    'status': 'completed',
                    'task_id': 'amk-task-999',
                    'result': {'video_url': 'https://cdn.example/cleaned.mp4', 'duration': 5.0},
                })
            if str(request.url) == 'https://cdn.example/cleaned.mp4':
                return httpx.Response(200, content=b'CLEANED-MP4-BYTES')
            return httpx.Response(404)

        transport = httpx.MockTransport(handler)
        with tempfile.TemporaryDirectory() as tmp:
            settings = Settings(
                mock_mode=False,
                database_path=Path(tmp) / 'test.db',
                local_storage_dir=Path(tmp) / 'storage',
                mediakit_api_key='test-mk-key',
            )
            storage = StorageService(settings)
            storage.write_local_bytes('uploads/u1/clip.mp4', b'RAW-CLIP-MP4')

            provider = MediaKitVisionProvider(
                settings,
                poll_interval_seconds=0.01,
                max_poll_attempts=5,
                client_factory=lambda: httpx.AsyncClient(transport=transport),
            )
            stages = []

            async def _on_stage(s, m, p):
                stages.append((s, m, p))

            out_url = asyncio.run(provider.remove_target(
                job_id='job_mk_1',
                input_object_key='uploads/u1/clip.mp4',
                input_url='http://127.0.0.1:8000/v1/storage/local/uploads/u1/clip.mp4',
                target='watermark logo',
                tap_x=0.85,
                tap_y=0.90,
                base_url='http://127.0.0.1:8000',
                storage=storage,
                on_stage=_on_stage,
            ))
            self.assertEqual(out_url, 'http://127.0.0.1:8000/v1/storage/local/results/job_mk_1.mp4')
            self.assertEqual(storage.read_local_bytes('results/job_mk_1.mp4'), b'CLEANED-MP4-BYTES')
            self.assertGreaterEqual(len(stages), 3)


if __name__ == '__main__':
    unittest.main()
