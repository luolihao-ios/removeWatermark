import { resolveTool, ToolId } from './tools.js';

export const MAX_CLIP_SECONDS = 15.0;
export const CREDITS_PER_SECOND = 2;
export const TRIAL_CREDITS = 10;

export interface IAPProductCatalogItem {
  product_id: string;
  title: string;
  kind: 'subscription' | 'consumable';
  price_usd: number;
  credits: number;
  period_label: string;
}

export const PRODUCT_CATALOG: Record<string, IAPProductCatalogItem> = {
  'com.luolihao.watermarklab.pro.weekly': {
    product_id: 'com.luolihao.watermarklab.pro.weekly',
    title: 'Pro 连续包周',
    kind: 'subscription',
    price_usd: 4.99,
    credits: 100,
    period_label: '每周发放 100 点（约 50 秒视频处理）',
  },
  'com.luolihao.watermarklab.pro.monthly': {
    product_id: 'com.luolihao.watermarklab.pro.monthly',
    title: 'Pro 连续包月',
    kind: 'subscription',
    price_usd: 12.99,
    credits: 300,
    period_label: '每月发放 300 点（约 150 秒视频处理）',
  },
  'com.luolihao.watermarklab.pro.yearly': {
    product_id: 'com.luolihao.watermarklab.pro.yearly',
    title: 'Pro 连续包年',
    kind: 'subscription',
    price_usd: 59.99,
    credits: 350,
    period_label: '每月发放 350 点（按月发防刷）',
  },
  'com.luolihao.watermarklab.credits.100': {
    product_id: 'com.luolihao.watermarklab.credits.100',
    title: '100 点算力加油包',
    kind: 'consumable',
    price_usd: 3.99,
    credits: 100,
    period_label: '永久有效 · 跨端同步',
  },
  'com.luolihao.watermarklab.credits.500': {
    product_id: 'com.luolihao.watermarklab.credits.500',
    title: '500 点算力加油包',
    kind: 'consumable',
    price_usd: 14.99,
    credits: 500,
    period_label: '永久有效 · 折合 7.5 折',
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
  const baseCredits = unlimited ? 0 : Math.max(2, billableSeconds * ratePerSec);
  const longSide = Math.max(params.width || 1080, params.height || 1920);
  const tier = (params.resolution_tier || '1080p').toLowerCase();
  const resMult = tier === '4k' || tier === '2k' || (longSide > 1920 && tier !== '1080p') ? 2.0 : 1.0;
  const fpsMult = (params.fps || 30) > 35.0 ? 1.5 : 1.0;
  const totalCredits = unlimited ? 0 : Math.ceil(baseCredits * resMult * fpsMult);
  const estimatedUsdCost = Math.round(billableSeconds * 0.003 * resMult * 10000) / 10000;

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
