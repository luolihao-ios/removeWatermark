import asyncio
from contextlib import asynccontextmanager
from datetime import datetime, timedelta, timezone
from typing import Optional
import uuid

from fastapi import Depends, FastAPI, Header, HTTPException, Request, Response
import jwt

from .apple_iap import handle_apple_notification, verify_and_apply_transaction
from .billing import PRODUCT_CATALOG, calculate_quote
from .config import Settings
from .database import Database
from .fal_provider import FalVisionProvider, MockVisionProvider, VisionProvider
from .llm_parser import parse_removal_intent
from .mediakit_provider import MediaKitVisionProvider
from .models import (
    AnonymousAuthRequest,
    AppleWebhookRequest,
    AuthResponse,
    CloudJob,
    CreateJobRequest,
    IAPVerifyRequest,
    IntentParseRequest,
    JobQuote,
    JobQuoteRequest,
    ParsedIntent,
    PresignUploadRequest,
    PresignUploadResponse,
    UserWallet,
)
from .storage import StorageService


def _resolve_vision_provider(cfg: Settings) -> VisionProvider:
    if cfg.mock_mode:
        return MockVisionProvider()
    if cfg.mediakit_api_key:
        return MediaKitVisionProvider(cfg)
    return FalVisionProvider(cfg)


def create_app(
    settings: Optional[Settings] = None,
    vision_provider: Optional[VisionProvider] = None,
) -> FastAPI:
    cfg = settings or Settings.from_env()
    db = Database(cfg.database_path)
    storage = StorageService(cfg)
    provider = vision_provider or _resolve_vision_provider(cfg)
    active_tasks: set[asyncio.Task] = set()

    @asynccontextmanager
    async def lifespan(_app: FastAPI):
        try:
            yield
        finally:
            for t in list(active_tasks):
                t.cancel()
            db.close()

    app = FastAPI(title='净帧 Edge-Cloud API', version='0.2.0', lifespan=lifespan)
    app.state.settings = cfg
    app.state.db = db
    app.state.storage = storage

    def issue_token(user_id: str) -> str:
        now = datetime.now(timezone.utc)
        return jwt.encode(
            {'sub': user_id, 'iat': now, 'exp': now + timedelta(days=30)},
            cfg.jwt_secret,
            algorithm='HS256',
        )

    def current_user_id(authorization: Optional[str] = Header(default=None)) -> str:
        if not authorization or not authorization.startswith('Bearer '):
            raise HTTPException(status_code=401, detail='缺少有效的访问令牌')
        token = authorization.split(' ', 1)[1].strip()
        try:
            payload = jwt.decode(token, cfg.jwt_secret, algorithms=['HS256'])
            return str(payload['sub'])
        except Exception as exc:
            raise HTTPException(status_code=401, detail='登录凭证无效或已过期') from exc

    @app.get('/health')
    def health():
        return {
            'status': 'ok',
            'mock_mode': cfg.mock_mode,
            'vision_provider': type(provider).__name__,
            'r2_enabled': storage.use_r2,
        }

    @app.post('/v1/auth/anonymous', response_model=AuthResponse)
    def anonymous_auth(body: AnonymousAuthRequest):
        wallet = db.get_or_create_anonymous_user(body.device_id, body.app_account_token)
        return AuthResponse(
            access_token=issue_token(wallet.user_id),
            wallet=wallet,
            products=list(PRODUCT_CATALOG.values()),
        )

    @app.get('/v1/me', response_model=UserWallet)
    def get_me(user_id: str = Depends(current_user_id)):
        wallet = db.get_wallet(user_id)
        if wallet is None:
            raise HTTPException(status_code=404, detail='用户不存在')
        return wallet

    @app.post('/v1/intent/parse', response_model=ParsedIntent)
    async def parse_intent(body: IntentParseRequest, user_id: str = Depends(current_user_id)):
        return await parse_removal_intent(
            prompt=body.prompt,
            video_duration=body.video_duration,
            current_position=body.current_position,
            settings=cfg,
            tap_x=body.tap_x,
            tap_y=body.tap_y,
        )

    @app.post('/v1/jobs/quote', response_model=JobQuote)
    def quote_job(body: JobQuoteRequest, user_id: str = Depends(current_user_id)):
        wallet = db.get_wallet(user_id)
        if wallet is None:
            raise HTTPException(status_code=404, detail='用户不存在')
        try:
            return calculate_quote(
                start=body.start,
                end=body.end,
                width=body.width,
                height=body.height,
                fps=body.fps,
                resolution_tier=body.resolution_tier,
                current_balance=wallet.credits_balance,
            )
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc

    @app.post('/v1/storage/presign-upload', response_model=PresignUploadResponse)
    def presign_upload(body: PresignUploadRequest, request: Request, user_id: str = Depends(current_user_id)):
        ext = body.filename.rsplit('.', 1)[-1] if '.' in body.filename else 'mp4'
        object_key = f'uploads/{user_id}/{uuid.uuid4().hex}.{ext}'
        base_url = str(request.base_url).rstrip('/')
        upload_url, clip_url = storage.presign_upload(object_key, body.content_type, base_url)
        return PresignUploadResponse(object_key=object_key, upload_url=upload_url, clip_url=clip_url)

    @app.put('/v1/storage/local/{object_key:path}')
    async def put_local_storage(object_key: str, request: Request):
        data = await request.body()
        try:
            storage.write_local_bytes(object_key, data)
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc
        return {'ok': True, 'bytes': len(data)}

    @app.get('/v1/storage/local/{object_key:path}')
    def get_local_storage(object_key: str):
        try:
            data = storage.read_local_bytes(object_key)
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc
        if data is None:
            raise HTTPException(status_code=404, detail='文件不存在')
        return Response(content=data, media_type='video/mp4')

    @app.post('/v1/jobs', response_model=CloudJob)
    async def create_job(body: CreateJobRequest, request: Request, user_id: str = Depends(current_user_id)):
        wallet = db.get_wallet(user_id)
        if wallet is None:
            raise HTTPException(status_code=404, detail='用户不存在')
        try:
            quote = calculate_quote(
                start=body.start,
                end=body.end,
                width=body.width,
                height=body.height,
                fps=body.fps,
                resolution_tier=body.resolution_tier,
                current_balance=wallet.credits_balance,
            )
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc

        job_id = f'job_{uuid.uuid4().hex[:16]}'
        if not db.freeze_credits(user_id, job_id, quote.total_credits):
            raise HTTPException(
                status_code=402,
                detail=f'点数不足（需要 {quote.total_credits} 点，当前仅剩 {wallet.credits_balance} 点）',
            )

        job = db.create_job(
            job_id=job_id,
            user_id=user_id,
            object_key=body.object_key,
            start=body.start,
            end=body.end,
            target=body.target,
            credits_charged=quote.total_credits,
        )
        base_url = str(request.base_url).rstrip('/')
        input_url = storage.presign_download(body.object_key, base_url)

        async def _worker():
            async def on_stage(status: str, msg: str, prog: float):
                db.update_job(job_id, status=status, stage_message=msg, progress=prog)

            try:
                result_url = await provider.remove_target(
                    job_id=job_id,
                    input_object_key=body.object_key,
                    input_url=input_url,
                    target=body.target,
                    tap_x=body.tap_x,
                    tap_y=body.tap_y,
                    base_url=base_url,
                    storage=storage,
                    on_stage=on_stage,
                )
                db.settle_credits(user_id, job_id, quote.total_credits)
                db.update_job(
                    job_id,
                    status='completed',
                    stage_message='云端无痕重绘完成，正在本地拼接…',
                    progress=1.0,
                    result_url=result_url,
                )
            except Exception as exc:
                db.refund_credits(user_id, job_id, quote.total_credits)
                db.update_job(
                    job_id,
                    status='failed',
                    stage_message='云端处理失败，已全额退还点数',
                    progress=1.0,
                    error_message=str(exc),
                )

        task = asyncio.create_task(_worker())
        active_tasks.add(task)
        task.add_done_callback(active_tasks.discard)
        return job

    @app.get('/v1/jobs/{job_id}', response_model=CloudJob)
    def get_job(job_id: str, user_id: str = Depends(current_user_id)):
        job = db.get_job(job_id)
        if job is None:
            raise HTTPException(status_code=404, detail='任务不存在')
        return job

    @app.post('/v1/iap/verify', response_model=UserWallet)
    def verify_iap(body: IAPVerifyRequest, user_id: str = Depends(current_user_id)):
        try:
            wallet, _dup = verify_and_apply_transaction(
                db=db,
                user_id=user_id,
                signed_transaction_info=body.signed_transaction_info,
                settings=cfg,
            )
            return wallet
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc

    @app.post('/v1/webhooks/apple')
    def apple_webhook(body: AppleWebhookRequest):
        try:
            return handle_apple_notification(db, body.signedPayload, cfg)
        except ValueError as exc:
            raise HTTPException(status_code=400, detail=str(exc)) from exc

    return app


app = create_app()
