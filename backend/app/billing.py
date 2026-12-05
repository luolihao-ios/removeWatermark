import math
from .models import IAPProductInfo, JobQuote

MAX_CLIP_SECONDS = 15.0
BASE_CREDITS_PER_SECOND = 2
TRIAL_CREDITS = 10

PRODUCT_CATALOG: dict[str, IAPProductInfo] = {
    'com.luolihao.watermarklab.pro.weekly': IAPProductInfo(
        product_id='com.luolihao.watermarklab.pro.weekly',
        title='Pro 连续包周',
        kind='subscription',
        price_usd=4.99,
        credits=100,
        period_label='每周赠送 100 点（当周有效）',
    ),
    'com.luolihao.watermarklab.pro.monthly': IAPProductInfo(
        product_id='com.luolihao.watermarklab.pro.monthly',
        title='Pro 连续包月',
        kind='subscription',
        price_usd=12.99,
        credits=300,
        period_label='每月赠送 300 点（当月有效）',
    ),
    'com.luolihao.watermarklab.pro.yearly': IAPProductInfo(
        product_id='com.luolihao.watermarklab.pro.yearly',
        title='Pro 连续包年',
        kind='subscription',
        price_usd=59.99,
        credits=350,
        period_label='每月发放 350 点（按月发防刷）',
    ),
    'com.luolihao.watermarklab.credits.100': IAPProductInfo(
        product_id='com.luolihao.watermarklab.credits.100',
        title='100 点加油包',
        kind='consumable',
        price_usd=3.99,
        credits=100,
        period_label='永久有效',
    ),
    'com.luolihao.watermarklab.credits.500': IAPProductInfo(
        product_id='com.luolihao.watermarklab.credits.500',
        title='500 点加油包',
        kind='consumable',
        price_usd=14.99,
        credits=500,
        period_label='永久有效',
    ),
}


def calculate_quote(
    start: float,
    end: float,
    width: int,
    height: int,
    fps: float = 30.0,
    resolution_tier: str = '1080p',
    current_balance: int = 0,
) -> JobQuote:
    duration = end - start
    if duration <= 0:
        raise ValueError('结束时间必须大于起始时间')
    if duration > MAX_CLIP_SECONDS + 0.001:
        raise ValueError(f'单次消除片段不能超过 {int(MAX_CLIP_SECONDS)} 秒，请分段处理')

    billable_seconds = max(1, int(math.ceil(duration)))
    base_credits = billable_seconds * BASE_CREDITS_PER_SECOND
    res_mult = 2.0 if (resolution_tier == '4k' or max(width, height) > 1920) else 1.0
    fps_mult = 1.5 if fps > 35.0 else 1.0
    total_credits = int(math.ceil(base_credits * res_mult * fps_mult))
    # 参考成本测算：$0.02/s * 分辨率/帧率系数
    est_usd = round(billable_seconds * 0.02 * res_mult * fps_mult, 4)

    return JobQuote(
        billable_seconds=billable_seconds,
        base_credits=base_credits,
        resolution_multiplier=res_mult,
        fps_multiplier=fps_mult,
        total_credits=total_credits,
        estimated_usd_cost=est_usd,
        sufficient_credits=current_balance >= total_credits,
        max_clip_seconds=MAX_CLIP_SECONDS,
    )
