import { resolveTool, ToolId } from './tools.js';

export const MAX_CLIP_SECONDS = 30.0;
export const CREDITS_PER_SECOND = 2;
// Global free trial pool = 30 seconds of watermark removal (30s × 2 credits/s = 60 credits)
export const TRIAL_CREDITS = 60;

export interface IAPProductCatalogItem {
  product_id: string;
  title: string;
  kind: 'subscription' | 'consumable';
  price_usd: number;
  credits: number;
  period_label: string;
}

export const PRODUCT_CATALOG: Record<string, IAPProductCatalogItem> = {
  'com.luolihao.watermarklab.credits.100': {
    product_id: 'com.luolihao.watermarklab.credits.100',
    title: 'Starter Pack',
    kind: 'consumable',
    price_usd: 2.99,
    credits: 100,
    period_label: 'Up to 50s video erase · Never expires',
  },
  'com.luolihao.watermarklab.credits.300': {
    product_id: 'com.luolihao.watermarklab.credits.300',
    title: 'Standard Pack',
    kind: 'consumable',
    price_usd: 6.99,
    credits: 300,
    period_label: 'Up to 150s video erase · Save 22%',
  },
  'com.luolihao.watermarklab.credits.800': {
    product_id: 'com.luolihao.watermarklab.credits.800',
    title: 'Pro Pack',
    kind: 'consumable',
    price_usd: 14.99,
    credits: 800,
    period_label: 'Up to 400s video erase · Save 37%',
  },
};

export interface JobQuote {
  billable_seconds: number;
  base_credits: number;
  resolution_multiplier: number;
  fps_multiplier: number;
  total_credits: number;
  estimated_usd_cost: number;
  sufficient_credits: boolean;
  max_clip_seconds: number;
}

export function calculateQuote(params: {
  tool_id?: ToolId | string | null;
  start: number;
  end: number;
  width: number;
  height: number;
  fps: number;
  resolution_tier: string;
  current_balance: number;
  unlimited_beta?: boolean;
}): JobQuote {
  const tool = resolveTool(params.tool_id);
  const unlimited = Boolean(params.unlimited_beta);

  if (tool.media_type === 'image') {
    const fixed = unlimited ? 0 : Math.max(1, tool.fixed_credits || 2);
    return {
      billable_seconds: 1,
      base_credits: fixed,
      resolution_multiplier: 1.0,
      fps_multiplier: 1.0,
      total_credits: fixed,
      estimated_usd_cost: 0.005,
      sufficient_credits: unlimited ? true : params.current_balance >= fixed,
      max_clip_seconds: unlimited ? 0 : MAX_CLIP_SECONDS,
    };
  }

  const duration = params.end - params.start;
  if (!Number.isFinite(duration) || duration <= 0) {
    throw new Error('结束时间必须大于开始时间');
  }
  if (!unlimited && duration > MAX_CLIP_SECONDS + 1e-6) {
    throw new Error(`单次处理片段最长不超过 ${Math.trunc(MAX_CLIP_SECONDS)} 秒，请分段处理`);
  }

  const billableSeconds = Math.max(1, Math.ceil(duration - 1e-6));
  const ratePerSec = tool.credits_per_second || CREDITS_PER_SECOND;
  const baseCredits = unlimited ? 0 : Math.max(ratePerSec, billableSeconds * ratePerSec);
  const longSide = Math.max(params.width || 1080, params.height || 1920);
  const tier = (params.resolution_tier || '1080p').toLowerCase();
  const resMult = tier === '4k' || tier === '2k' || (longSide > 1920 && tier !== '1080p') ? 2.0 : 1.0;
  const fpsMult = (params.fps || 30) > 35.0 ? 1.5 : 1.0;
  const totalCredits = unlimited ? 0 : Math.ceil(baseCredits * resMult * fpsMult);
  // Real Volcengine billed cost: ~¥0.0165/s (~$0.0023/s) for watermark/matte/enhance; ~$0.0001/s for auto_subtitle
  const unitUsd = tool.id === 'auto_subtitle' ? 0.0001 : 0.0023;
  const estimatedUsdCost = Math.round(billableSeconds * unitUsd * resMult * 10000) / 10000;

  return {
    billable_seconds: billableSeconds,
    base_credits: baseCredits,
    resolution_multiplier: resMult,
    fps_multiplier: fpsMult,
    total_credits: totalCredits,
    estimated_usd_cost: estimatedUsdCost,
    sufficient_credits: unlimited ? true : params.current_balance >= totalCredits,
    max_clip_seconds: unlimited ? 0 : MAX_CLIP_SECONDS,
  };
}
