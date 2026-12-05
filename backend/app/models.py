from typing import Literal, Optional
from pydantic import BaseModel, Field


class AnonymousAuthRequest(BaseModel):
    device_id: str = Field(min_length=4, max_length=128)
    app_account_token: Optional[str] = None


class UserWallet(BaseModel):
    user_id: str
    credits_balance: int
    is_pro: bool
    subscription_tier: Optional[str] = None
    subscription_expires_at: Optional[str] = None
    trial_granted: bool


class IAPProductInfo(BaseModel):
    product_id: str
    title: str
    kind: Literal['subscription', 'consumable']
    price_usd: float
    credits: int
    period_label: str


class AuthResponse(BaseModel):
    access_token: str
    wallet: UserWallet
    products: list[IAPProductInfo]


class IntentParseRequest(BaseModel):
    prompt: str = Field(min_length=1, max_length=500)
    video_duration: float = Field(gt=0)
    current_position: float = Field(default=0.0, ge=0.0)
    tap_x: Optional[float] = Field(default=None, ge=0.0, le=1.0)
    tap_y: Optional[float] = Field(default=None, ge=0.0, le=1.0)


class ParsedIntent(BaseModel):
    start: float
    end: float
    target: str
    confidence: float = 0.85
    exceeds_limit: bool = False
    explanation: str = ''


class JobQuoteRequest(BaseModel):
    start: float = Field(ge=0.0)
    end: float = Field(gt=0.0)
    width: int = Field(gt=0, le=4096)
    height: int = Field(gt=0, le=4096)
    fps: float = Field(default=30.0, gt=0.0, le=240.0)
    resolution_tier: Literal['1080p', '4k'] = '1080p'


class JobQuote(BaseModel):
    billable_seconds: int
    base_credits: int
    resolution_multiplier: float
    fps_multiplier: float
    total_credits: int
    estimated_usd_cost: float
    sufficient_credits: bool
    max_clip_seconds: float = 15.0


class PresignUploadRequest(BaseModel):
    filename: str = Field(default='clip.mp4', max_length=128)
    content_type: str = Field(default='video/mp4', max_length=64)


class PresignUploadResponse(BaseModel):
    object_key: str
    upload_url: str
    clip_url: str


class CreateJobRequest(BaseModel):
    object_key: str = Field(min_length=1, max_length=256)
    start: float = Field(ge=0.0)
    end: float = Field(gt=0.0)
    target: str = Field(min_length=1, max_length=300)
    width: int = Field(gt=0, le=4096)
    height: int = Field(gt=0, le=4096)
    fps: float = Field(default=30.0, gt=0.0, le=240.0)
    resolution_tier: Literal['1080p', '4k'] = '1080p'
    tap_x: Optional[float] = Field(default=None, ge=0.0, le=1.0)
    tap_y: Optional[float] = Field(default=None, ge=0.0, le=1.0)


class CloudJob(BaseModel):
    id: str
    status: Literal['queued', 'segmenting', 'inpainting', 'completed', 'failed']
    stage_message: str
    progress: float = Field(ge=0.0, le=1.0)
    start: float
    end: float
    target: str
    credits_charged: int
    credits_refunded: int = 0
    result_url: Optional[str] = None
    error_message: Optional[str] = None
    created_at: str
    updated_at: str


class IAPVerifyRequest(BaseModel):
    signed_transaction_info: str = Field(min_length=10)


class AppleWebhookRequest(BaseModel):
    signedPayload: str = Field(min_length=10)
