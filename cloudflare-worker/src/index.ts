import { hashPassword, signJwt, verifyJwt, verifyPassword } from './auth.js';
import { verifyAppleIdentityToken, verifyAppleStoreKitJws } from './apple_verify.js';
import { calculateQuote, PRODUCT_CATALOG, TRIAL_CREDITS } from './billing.js';
import { ADMIN_HTML, PRIVACY_HTML, TERMS_HTML } from './pages.js';
import { resolveTool, TOOL_CATALOG, ToolId } from './tools.js';
import {
  ArkConfig,
  MediaKitConfig,
  parseIntentWithDoubao,
  queryMediaKitTask,
  requestMediaKitUploadUrl,
  submitBurnSubtitles,
  submitMediaKitTool,
} from './volcengine.js';

export interface Env {
  DB: D1Database;
  VOLCENGINE_API_KEY: string;
  JWT_SECRET: string;
  ADMIN_TOKEN?: string;
  ARK_BASE_URL?: string;
  ARK_LLM_MODEL?: string;
  MEDIAKIT_BASE_URL?: string;
  MEDIAKIT_ERASE_MODEL_VERSION?: string;
  MEDIAKIT_OUTPUT_ENCODE_MODE?: string;
  APPLE_BUNDLE_ID?: string;
  APPLE_WEB_SERVICE_ID?: string;
  APPLE_SHARED_ENV?: string;
  DAILY_GLOBAL_JOB_LIMIT?: string;
  UNLIMITED_BETA_MODE?: string;
  ALLOW_UNVERIFIED_JWS_FOR_TESTS?: string;
}

interface UserRow {
  user_id: string;
  device_id: string;
  apple_sub: string | null;
  email: string | null;
  password_hash?: string | null;
  display_name: string | null;
  app_account_token: string | null;
  credits_balance: number;
  is_pro: number;
  subscription_tier: string | null;
  subscription_expires_at: string | null;
  trial_granted: number;
  created_at: string;
}

interface JobRow {
  id: string;
  user_id: string;
  tool_id: string;
  pipeline_step: number;
  options_json: string | null;
  object_key: string;
  mediakit_task_id: string | null;
  status: string;
  stage_message: string;
  progress: number;
  start_sec: number;
  end_sec: number;
  target: string;
  credits_charged: number;
  credits_refunded: number;
  credits_settled: number;
  result_url: string | null;
  error_message: string | null;
  created_at: string;
  updated_at: string;
}

const CORS_HEADERS: Record<string, string> = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Methods': 'GET, POST, PUT, DELETE, OPTIONS',
  'Access-Control-Allow-Headers': 'Authorization, Content-Type, Accept',
};

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json; charset=utf-8', ...CORS_HEADERS },
  });
}

function htmlResponse(html: string, status = 200): Response {
  return new Response(html, {
    status,
    headers: { 'Content-Type': 'text/html; charset=utf-8' },
  });
}

function errorResponse(detail: string, status = 400): Response {
  return jsonResponse({ detail }, status);
}

function nowIso(): string {
  return new Date().toISOString();
}

function todayUtc(): string {
  return new Date().toISOString().slice(0, 10);
}

function isUnlimitedBeta(env: Env): boolean {
  return String(env.UNLIMITED_BETA_MODE || '').toLowerCase() === 'true';
}

function toWalletDto(row: UserRow, unlimitedBeta = false) {
  const hasApple = Boolean(row.apple_sub);
  const hasEmail = Boolean(row.password_hash);
  return {
    user_id: row.user_id,
    credits_balance: unlimitedBeta ? Math.max(row.credits_balance, 9999) : row.credits_balance,
    is_pro: unlimitedBeta ? true : Boolean(row.is_pro),
    subscription_tier: unlimitedBeta ? 'beta_unlimited' : (row.subscription_tier ?? null),
    subscription_expires_at: row.subscription_expires_at ?? null,
    trial_granted: Boolean(row.trial_granted),
    apple_linked: hasApple,
    email_linked: hasEmail,
    is_guest: !hasApple && !hasEmail,
    email: row.email ?? null,
    display_name: row.display_name ?? null,
  };
}

function toJobDto(row: JobRow) {
  return {
    id: row.id,
    tool_id: row.tool_id || 'erase_watermark',
    status: row.status,
    stage_message: row.stage_message,
    progress: row.progress,
    start: row.start_sec,
    end: row.end_sec,
    target: row.target,
    credits_charged: row.credits_charged,
    credits_refunded: row.credits_refunded,
    result_url: row.result_url ?? null,
    error_message: row.error_message ?? null,
  };
}

function getArkConfig(env: Env): ArkConfig {
  return {
    baseUrl: env.ARK_BASE_URL || 'https://ark.cn-beijing.volces.com/api/v3',
    apiKey: (env.VOLCENGINE_API_KEY || '').trim(),
    llmModel: env.ARK_LLM_MODEL || 'doubao-seed-2-1-turbo-260628',
  };
}

function getMediaKitConfig(env: Env): MediaKitConfig {
  return {
    baseUrl: env.MEDIAKIT_BASE_URL || 'https://mediakit.cn-beijing.volces.com',
    apiKey: (env.VOLCENGINE_API_KEY || '').trim(),
    modelVersion: env.MEDIAKIT_ERASE_MODEL_VERSION || 'v5',
    outputEncodeMode: env.MEDIAKIT_OUTPUT_ENCODE_MODE || 'Quality',
  };
}

function timingSafeEqual(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

function requireAdmin(request: Request, env: Env): void {
  const expected = (env.ADMIN_TOKEN || '').trim();
  if (!expected) {
    throw Object.assign(new Error('未配置 ADMIN_TOKEN'), { status: 503 });
  }
  const auth = request.headers.get('Authorization') || '';
  const provided = auth.startsWith('Bearer ') ? auth.slice(7).trim() : '';
  if (!provided || !timingSafeEqual(provided, expected)) {
    throw Object.assign(new Error('管理员凭证无效'), { status: 401 });
  }
}

async function requireUserId(request: Request, env: Env): Promise<string> {
  const auth = request.headers.get('Authorization') || '';
  if (!auth.startsWith('Bearer ')) {
    throw Object.assign(new Error('缺少有效的访问令牌'), { status: 401 });
  }
  const token = auth.slice('Bearer '.length).trim();
  try {
    return await verifyJwt(token, env.JWT_SECRET);
  } catch {
    throw Object.assign(new Error('登录凭证无效或已过期'), { status: 401 });
  }
}

async function getWallet(db: D1Database, userId: string): Promise<UserRow | null> {
  return db.prepare('SELECT * FROM users WHERE user_id = ?').bind(userId).first<UserRow>();
}

async function getDailyJobLimit(db: D1Database, env: Env): Promise<number> {
  const row = await db
    .prepare("SELECT value FROM app_settings WHERE key = 'daily_job_limit'")
    .first<{ value: string }>()
    .catch(() => null);
  const parsed = Number(row?.value || env.DAILY_GLOBAL_JOB_LIMIT || '60');
  return Number.isFinite(parsed) && parsed > 0 ? parsed : 60;
}

async function getOrCreateAnonymousUser(
  db: D1Database,
  deviceId: string,
  appAccountToken?: string | null,
): Promise<UserRow> {
  const existing = await db.prepare('SELECT * FROM users WHERE device_id = ?').bind(deviceId).first<UserRow>();
  if (existing) {
    if (appAccountToken && !existing.app_account_token) {
      await db
        .prepare('UPDATE users SET app_account_token = ? WHERE user_id = ?')
        .bind(appAccountToken, existing.user_id)
        .run();
      existing.app_account_token = appAccountToken;
    }
    return existing;
  }

  const userId = `u_${crypto.randomUUID().replace(/-/g, '').slice(0, 16)}`;
  const now = nowIso();
  await db.batch([
    db
      .prepare(
        `INSERT INTO users (user_id, device_id, app_account_token, credits_balance, is_pro, trial_granted, created_at)
         VALUES (?, ?, ?, ?, 0, 1, ?)`,
      )
      .bind(userId, deviceId, appAccountToken ?? null, TRIAL_CREDITS, now),
    db
      .prepare('INSERT INTO credit_ledger (user_id, delta, reason, ref_id, created_at) VALUES (?, ?, ?, ?, ?)')
      .bind(userId, TRIAL_CREDITS, 'trial_grant', deviceId, now),
  ]);

  const created = await getWallet(db, userId);
  if (!created) throw new Error('创建用户账户失败');
  return created;
}

async function loginOrLinkAppleUser(
  db: D1Database,
  params: {
    appleSub: string;
    email: string | null;
    displayName: string | null;
    deviceId: string | null;
    appAccountToken: string | null;
  },
): Promise<UserRow> {
  const byApple = await db
    .prepare('SELECT * FROM users WHERE apple_sub = ?')
    .bind(params.appleSub)
    .first<UserRow>();

  const byDevice = params.deviceId
    ? await db.prepare('SELECT * FROM users WHERE device_id = ?').bind(params.deviceId).first<UserRow>()
    : null;

  // Case 1: Existing Apple user — update email/display_name; if device has an unlinked anonymous wallet with extra balance, merge once
  if (byApple) {
    if ((params.email && !byApple.email) || (params.displayName && !byApple.display_name)) {
      await db
        .prepare('UPDATE users SET email = COALESCE(email, ?), display_name = COALESCE(display_name, ?) WHERE user_id = ?')
        .bind(params.email, params.displayName, byApple.user_id)
        .run();
    }
    if (byDevice && byDevice.user_id !== byApple.user_id && !byDevice.apple_sub) {
      // Only transfer non-trial balance (or if Apple account has 0 balance) to prevent free trial farming via re-linking
      const transferable = Math.max(0, byDevice.credits_balance - (byApple.trial_granted ? TRIAL_CREDITS : 0));
      const now = nowIso();
      if (transferable > 0) {
        await db.batch([
          db.prepare('UPDATE users SET credits_balance = credits_balance + ? WHERE user_id = ?').bind(transferable, byApple.user_id),
          db.prepare('UPDATE users SET credits_balance = 0 WHERE user_id = ?').bind(byDevice.user_id),
          db
            .prepare('INSERT INTO credit_ledger (user_id, delta, reason, ref_id, created_at) VALUES (?, ?, ?, ?, ?)')
            .bind(byApple.user_id, transferable, 'device_merge', byDevice.user_id, now),
        ]);
      }
      await db.prepare('UPDATE jobs SET user_id = ? WHERE user_id = ?').bind(byApple.user_id, byDevice.user_id).run();
    }
    return (await getWallet(db, byApple.user_id))!;
  }

  // Case 2: Device already has an unlinked anonymous user — upgrade it in-place to this Apple ID!
  if (byDevice && !byDevice.apple_sub) {
    await db
      .prepare(
        `UPDATE users
         SET apple_sub = ?, email = COALESCE(email, ?), display_name = COALESCE(display_name, ?),
             app_account_token = COALESCE(app_account_token, ?)
         WHERE user_id = ?`,
      )
      .bind(params.appleSub, params.email, params.displayName, params.appAccountToken, byDevice.user_id)
      .run();
    return (await getWallet(db, byDevice.user_id))!;
  }

  // Case 3: Brand new user (e.g. Web Sign in with Apple directly)
  const userId = `u_${crypto.randomUUID().replace(/-/g, '').slice(0, 16)}`;
  const deviceKey = params.deviceId && !byDevice ? params.deviceId : `apple-${params.appleSub.slice(0, 24)}`;
  const now = nowIso();
  await db.batch([
    db
      .prepare(
        `INSERT INTO users (user_id, device_id, apple_sub, email, display_name, app_account_token, credits_balance, is_pro, trial_granted, created_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, 0, 1, ?)`,
      )
      .bind(userId, deviceKey, params.appleSub, params.email, params.displayName, params.appAccountToken, TRIAL_CREDITS, now),
    db
      .prepare('INSERT INTO credit_ledger (user_id, delta, reason, ref_id, created_at) VALUES (?, ?, ?, ?, ?)')
      .bind(userId, TRIAL_CREDITS, 'trial_grant', params.appleSub, now),
  ]);
  return (await getWallet(db, userId))!;
}

async function applyIapCredit(
  db: D1Database,
  params: {
    userId: string;
    transactionId: string;
    productId: string;
    credits: number;
    amountUsd: number;
    channel: string;
    isSubscription: boolean;
    expiresAt: string | null;
  },
): Promise<{ wallet: UserRow; duplicate: boolean }> {
  const existing = await db
    .prepare('SELECT transaction_id FROM iap_transactions WHERE transaction_id = ?')
    .bind(params.transactionId)
    .first<{ transaction_id: string }>();
  if (existing) {
    const w = await getWallet(db, params.userId);
    if (!w) throw new Error('用户不存在');
    return { wallet: w, duplicate: true };
  }

  const now = nowIso();
  const stmts: D1PreparedStatement[] = [
    db
      .prepare(
        `INSERT INTO iap_transactions (transaction_id, user_id, product_id, credits_granted, status, channel, amount_usd, created_at)
         VALUES (?, ?, ?, ?, 'granted', ?, ?, ?)`,
      )
      .bind(params.transactionId, params.userId, params.productId, params.credits, params.channel, params.amountUsd, now),
    db
      .prepare('INSERT INTO credit_ledger (user_id, delta, reason, ref_id, created_at) VALUES (?, ?, ?, ?, ?)')
      .bind(params.userId, params.credits, `${params.channel}:${params.productId}`, params.transactionId, now),
  ];

  if (params.isSubscription) {
    stmts.push(
      db
        .prepare(
          `UPDATE users
           SET credits_balance = credits_balance + ?, is_pro = 1, subscription_tier = ?, subscription_expires_at = ?
           WHERE user_id = ?`,
        )
        .bind(params.credits, params.productId, params.expiresAt, params.userId),
    );
  } else {
    stmts.push(
      db
        .prepare('UPDATE users SET credits_balance = credits_balance + ? WHERE user_id = ?')
        .bind(params.credits, params.userId),
    );
  }

  await db.batch(stmts);
  const updated = await getWallet(db, params.userId);
  if (!updated) throw new Error('用户不存在');
  return { wallet: updated, duplicate: false };
}

async function revokeIapTransaction(db: D1Database, transactionId: string): Promise<boolean> {
  const tx = await db
    .prepare('SELECT user_id, credits_granted, status FROM iap_transactions WHERE transaction_id = ?')
    .bind(transactionId)
    .first<{ user_id: string; credits_granted: number; status: string }>();
  if (!tx || tx.status === 'revoked') return false;
  const now = nowIso();
  await db.batch([
    db.prepare("UPDATE iap_transactions SET status = 'revoked' WHERE transaction_id = ?").bind(transactionId),
    db
      .prepare(
        `UPDATE users
         SET credits_balance = MAX(0, credits_balance - ?), is_pro = 0, subscription_tier = NULL
         WHERE user_id = ?`,
      )
      .bind(tx.credits_granted, tx.user_id),
    db
      .prepare('INSERT INTO credit_ledger (user_id, delta, reason, ref_id, created_at) VALUES (?, ?, ?, ?, ?)')
      .bind(tx.user_id, -tx.credits_granted, 'iap_refund', transactionId, now),
  ]);
  return true;
}

async function refundJobAtomic(db: D1Database, job: JobRow, errMsg: string): Promise<void> {
  const now = nowIso();
  const stageMsg = job.credits_charged > 0 ? '云端处理失败，已全额退还点数' : '云端处理失败';
  const upd = await db
    .prepare(
      `UPDATE jobs
       SET status = 'failed', stage_message = ?, progress = 1.0,
           error_message = ?, credits_refunded = credits_charged, updated_at = ?
       WHERE id = ? AND credits_settled = 0 AND credits_refunded = 0`,
    )
    .bind(stageMsg, errMsg, now, job.id)
    .run();
  if (upd.meta.changes > 0 && job.credits_charged > 0) {
    await db.batch([
      db.prepare('UPDATE users SET credits_balance = credits_balance + ? WHERE user_id = ?').bind(
        job.credits_charged,
        job.user_id,
      ),
      db
        .prepare('INSERT INTO credit_ledger (user_id, delta, reason, ref_id, created_at) VALUES (?, ?, ?, ?, ?)')
        .bind(job.user_id, job.credits_charged, 'job_refund', job.id, now),
    ]);
  }
}

async function syncJobWithMediaKit(
  db: D1Database,
  env: Env,
  job: JobRow,
  fetchFn: typeof fetch,
): Promise<JobRow> {
  if (job.status === 'completed' || job.status === 'failed' || !job.mediakit_task_id) {
    return job;
  }
  const mkCfg = getMediaKitConfig(env);
  const mk = await queryMediaKitTask(mkCfg, job.mediakit_task_id, fetchFn);
  const now = nowIso();

  if (mk.status === 'failed') {
    await refundJobAtomic(db, job, mk.errorMessage || '云端处理失败');
    return (await db.prepare('SELECT * FROM jobs WHERE id = ?').bind(job.id).first<JobRow>())!;
  }

  if (mk.status === 'completed') {
    // 2-stage pipeline for auto_subtitle: Stage 1 (ASR) -> Stage 2 (Burn Subtitles)
    if (job.tool_id === 'auto_subtitle' && job.pipeline_step === 1) {
      try {
        const opts = job.options_json ? (JSON.parse(job.options_json) as Record<string, unknown>) : {};
        const burnTaskId = await submitBurnSubtitles(mkCfg, job.object_key, mk.subtitles || [], opts, fetchFn);
        await db
          .prepare(
            `UPDATE jobs
             SET pipeline_step = 2, mediakit_task_id = ?, status = 'inpainting',
                 stage_message = '第 2/2 步：已识别字幕，正在无损压制进视频…', progress = 0.58, updated_at = ?
             WHERE id = ?`,
          )
          .bind(burnTaskId, now, job.id)
          .run();
        return (await db.prepare('SELECT * FROM jobs WHERE id = ?').bind(job.id).first<JobRow>())!;
      } catch (err) {
        await refundJobAtomic(db, job, err instanceof Error ? err.message : String(err));
        return (await db.prepare('SELECT * FROM jobs WHERE id = ?').bind(job.id).first<JobRow>())!;
      }
    }

    if (!mk.videoUrl) {
      await refundJobAtomic(db, job, '云端任务完成但未返回结果下载地址');
      return (await db.prepare('SELECT * FROM jobs WHERE id = ?').bind(job.id).first<JobRow>())!;
    }

    await db
      .prepare(
        `UPDATE jobs
         SET status = 'completed', stage_message = '火山引擎 AI 处理完成，正在下载结果…',
             progress = 1.0, result_url = ?, credits_settled = 1, updated_at = ?
         WHERE id = ? AND credits_settled = 0 AND credits_refunded = 0`,
      )
      .bind(mk.videoUrl, now, job.id)
      .run();
    return (await db.prepare('SELECT * FROM jobs WHERE id = ?').bind(job.id).first<JobRow>())!;
  }

  // Still running
  const maxProg = job.tool_id === 'auto_subtitle' && job.pipeline_step === 1 ? 0.50 : 0.92;
  const nextProgress = Math.min(maxProg, Math.max(job.progress + 0.03, 0.35));
  await db
    .prepare('UPDATE jobs SET status = ?, progress = ?, updated_at = ? WHERE id = ?')
    .bind('inpainting', nextProgress, now, job.id)
    .run();
  return (await db.prepare('SELECT * FROM jobs WHERE id = ?').bind(job.id).first<JobRow>())!;
}

export async function runScheduledReconcile(env: Env, fetchFn: typeof fetch = fetch): Promise<{ checked: number; refunded: number }> {
  const cutoffIso = new Date(Date.now() - 15 * 60_000).toISOString();
  const hardTimeoutMs = 30 * 60_000;
  const res = await env.DB.prepare(
    `SELECT * FROM jobs WHERE status NOT IN ('completed', 'failed') AND updated_at < ? LIMIT 25`,
  )
    .bind(cutoffIso)
    .all<JobRow>();
  const rows = res.results || [];
  let refunded = 0;

  for (const job of rows) {
    try {
      const updated = await syncJobWithMediaKit(env.DB, env, job, fetchFn);
      if (updated.status === 'failed') {
        refunded += 1;
      } else if (updated.status !== 'completed' && Date.now() - Date.parse(updated.created_at) > hardTimeoutMs) {
        await refundJobAtomic(env.DB, updated, '云端处理超时（超过 30 分钟），已自动全额退还点数');
        refunded += 1;
      }
    } catch {
      if (Date.now() - Date.parse(job.created_at) > hardTimeoutMs) {
        await refundJobAtomic(env.DB, job, '云端任务异常超时，已自动全额退还点数');
        refunded += 1;
      }
    }
  }
  return { checked: rows.length, refunded };
}

export async function handleRequest(
  request: Request,
  env: Env,
  fetchFn: typeof fetch = fetch,
): Promise<Response> {
  if (request.method === 'OPTIONS') {
    return new Response(null, { status: 204, headers: CORS_HEADERS });
  }

  const url = new URL(request.url);
  const path = url.pathname.replace(/\/+$/, '') || '/';
  const allowUnverifiedJws = env.ALLOW_UNVERIFIED_JWS_FOR_TESTS === 'true';
  const unlimitedBeta = isUnlimitedBeta(env);

  try {
    // Public compliance pages & Admin HTML shell
    if (request.method === 'GET' && path === '/privacy') return htmlResponse(PRIVACY_HTML);
    if (request.method === 'GET' && path === '/terms') return htmlResponse(TERMS_HTML);
    if (request.method === 'GET' && path === '/admin') return htmlResponse(ADMIN_HTML);

    // Health check
    if (request.method === 'GET' && path === '/health') {
      const day = todayUtc();
      const usage = await env.DB.prepare('SELECT jobs_count, total_billable_seconds FROM daily_usage WHERE day = ?')
        .bind(day)
        .first<{ jobs_count: number; total_billable_seconds: number }>();
      const dailyLimit = await getDailyJobLimit(env.DB, env);
      return jsonResponse({
        status: 'ok',
        version: '0.4.2',
        mock_mode: false,
        unlimited_beta_mode: unlimitedBeta,
        trial_credits: TRIAL_CREDITS,
        vision_provider: 'VolcengineMediaKitV5',
        llm_provider: env.ARK_LLM_MODEL || 'doubao-seed-2-1-turbo-260628',
        tools_count: TOOL_CATALOG.length,
        volcengine_configured: Boolean((env.VOLCENGINE_API_KEY || '').trim()),
        daily_jobs_used: usage?.jobs_count ?? 0,
        daily_job_limit: dailyLimit,
      });
    }

    // Public tool catalog (drives iOS Home Grid & future Web homepage dynamically)
    if (request.method === 'GET' && path === '/v1/tools') {
      return jsonResponse({ tools: TOOL_CATALOG });
    }

    // Admin APIs (password-protected via ADMIN_TOKEN)
    if (path.startsWith('/admin/api/')) {
      requireAdmin(request, env);
      if (request.method === 'GET' && path === '/admin/api/stats') {
        const day = todayUtc();
        const [uTotal, uApple, uEmail, jCompleted, jFailed, jToday, iapSum, recentJobs, recentUsers, limit] = await Promise.all([
          env.DB.prepare('SELECT COUNT(*) AS c FROM users').first<{ c: number }>(),
          env.DB.prepare('SELECT COUNT(*) AS c FROM users WHERE apple_sub IS NOT NULL').first<{ c: number }>(),
          env.DB.prepare('SELECT COUNT(*) AS c FROM users WHERE password_hash IS NOT NULL').first<{ c: number }>(),
          env.DB.prepare("SELECT COUNT(*) AS c, COALESCE(SUM(end_sec - start_sec), 0) AS sec FROM jobs WHERE status = 'completed'").first<{ c: number; sec: number }>(),
          env.DB.prepare("SELECT COUNT(*) AS c FROM jobs WHERE status = 'failed'").first<{ c: number }>(),
          env.DB.prepare('SELECT COALESCE(jobs_count, 0) AS c FROM daily_usage WHERE day = ?').bind(day).first<{ c: number }>(),
          env.DB.prepare("SELECT COALESCE(SUM(amount_usd), 0) AS s FROM iap_transactions WHERE status = 'granted'").first<{ s: number }>(),
          env.DB.prepare(
            `SELECT j.id, j.user_id, j.tool_id, j.status, j.start_sec, j.end_sec, j.credits_charged, j.error_message, j.created_at,
                    u.email, u.apple_sub, u.device_id
             FROM jobs j LEFT JOIN users u ON j.user_id = u.user_id
             ORDER BY j.created_at DESC LIMIT 20`,
          ).all(),
          env.DB.prepare(
            `SELECT user_id, device_id, apple_sub, email, (password_hash IS NOT NULL) AS email_linked, credits_balance, created_at
             FROM users ORDER BY created_at DESC LIMIT 20`,
          ).all(),
          getDailyJobLimit(env.DB, env),
        ]);
        const estVolcRmb = ((jCompleted?.sec || 0) / 60.0) * 1.0;
        const registeredUsers = (uApple?.c ?? 0) + (uEmail?.c ?? 0);
        return jsonResponse({
          total_users: uTotal?.c ?? 0,
          apple_users: uApple?.c ?? 0,
          email_users: uEmail?.c ?? 0,
          guest_users: Math.max(0, (uTotal?.c ?? 0) - registeredUsers),
          today_jobs: jToday?.c ?? 0,
          daily_job_limit: limit,
          completed_jobs: jCompleted?.c ?? 0,
          failed_jobs: jFailed?.c ?? 0,
          estimated_volc_rmb: Math.round(estVolcRmb * 100) / 100,
          total_iap_usd: Math.round((iapSum?.s ?? 0) * 100) / 100,
          recent_jobs: recentJobs.results || [],
          recent_users: recentUsers.results || [],
        });
      }
      if (request.method === 'POST' && path === '/admin/api/credits') {
        const body = (await request.json()) as { user_id?: string; delta?: number };
        const uid = String(body.user_id || '').trim();
        const delta = Math.trunc(Number(body.delta || 0));
        if (!uid || !delta) return errorResponse('参数无效', 400);
        await env.DB.batch([
          env.DB.prepare('UPDATE users SET credits_balance = MAX(0, credits_balance + ?) WHERE user_id = ?').bind(delta, uid),
          env.DB.prepare('INSERT INTO credit_ledger (user_id, delta, reason, ref_id, created_at) VALUES (?, ?, ?, ?, ?)').bind(
            uid,
            delta,
            'admin_adjust',
            'admin',
            nowIso(),
          ),
        ]);
        return jsonResponse({ ok: true });
      }
      if (request.method === 'POST' && path === '/admin/api/settings') {
        const body = (await request.json()) as { daily_job_limit?: number };
        const limit = Math.max(1, Math.trunc(Number(body.daily_job_limit || 60)));
        await env.DB.prepare(
          `INSERT INTO app_settings (key, value, updated_at) VALUES ('daily_job_limit', ?, ?)
           ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at`,
        )
          .bind(String(limit), nowIso())
          .run();
        return jsonResponse({ ok: true, daily_job_limit: limit });
      }
      return errorResponse('未找到管理接口', 404);
    }

    // Anonymous auth (one-time 10 trial credits per Keychain device_id)
    if (request.method === 'POST' && path === '/v1/auth/anonymous') {
      const body = (await request.json()) as { device_id?: string; app_account_token?: string | null };
      const deviceId = String(body.device_id || '').trim();
      if (deviceId.length < 4) return errorResponse('device_id 无效', 400);
      const user = await getOrCreateAnonymousUser(env.DB, deviceId, body.app_account_token ?? null);
      const token = await signJwt(user.user_id, env.JWT_SECRET);
      return jsonResponse({
        access_token: token,
        wallet: toWalletDto(user, unlimitedBeta),
        products: Object.values(PRODUCT_CATALOG),
      });
    }

    // Sign in with Apple (shared unique Apple sub across iOS App + Web SaaS!)
    if (request.method === 'POST' && path === '/v1/auth/apple') {
      const body = (await request.json()) as {
        identity_token?: string;
        device_id?: string | null;
        display_name?: string | null;
        app_account_token?: string | null;
      };
      const idToken = String(body.identity_token || '').trim();
      if (!idToken) return errorResponse('缺少 Apple identity_token', 400);

      const allowedAud = [
        env.APPLE_BUNDLE_ID || 'com.luolihao.watermarklab',
        env.APPLE_WEB_SERVICE_ID || 'com.luolihao.watermarklab.web',
      ];
      const verified = await verifyAppleIdentityToken(idToken, allowedAud, fetchFn);
      const user = await loginOrLinkAppleUser(env.DB, {
        appleSub: verified.sub,
        email: verified.email,
        displayName: body.display_name ? String(body.display_name).trim().slice(0, 64) : null,
        deviceId: body.device_id ? String(body.device_id).trim() : null,
        appAccountToken: body.app_account_token ? String(body.app_account_token).trim() : null,
      });
      const token = await signJwt(user.user_id, env.JWT_SECRET);
      return jsonResponse({
        access_token: token,
        wallet: toWalletDto(user, unlimitedBeta),
        products: Object.values(PRODUCT_CATALOG),
      });
    }

    // Email + Password Registration (upgrades guest wallet in-place to preserve credits & prevent trial farming)
    if (request.method === 'POST' && path === '/v1/auth/email/register') {
      const body = (await request.json()) as {
        email?: string;
        password?: string;
        device_id?: string | null;
        display_name?: string | null;
        app_account_token?: string | null;
      };
      const email = String(body.email || '').trim().toLowerCase();
      const password = String(body.password || '');
      if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email)) {
        return errorResponse('Please enter a valid email address / 请输入有效的邮箱地址', 400);
      }
      if (password.length < 6 || password.length > 128) {
        return errorResponse('Password must be at least 6 characters / 密码至少需要 6 位字符', 400);
      }

      const existingEmail = await env.DB.prepare('SELECT user_id FROM users WHERE LOWER(email) = ?')
        .bind(email)
        .first<{ user_id: string }>();
      if (existingEmail) {
        return errorResponse('Email already registered — please sign in / 该邮箱已注册，请直接登录', 409);
      }

      const pwdHash = await hashPassword(password);
      const deviceId = body.device_id ? String(body.device_id).trim() : null;
      const displayName = body.display_name ? String(body.display_name).trim().slice(0, 64) : email.split('@')[0];
      const byDevice = deviceId
        ? await env.DB.prepare('SELECT * FROM users WHERE device_id = ?').bind(deviceId).first<UserRow>()
        : null;

      let user: UserRow;
      if (byDevice && !byDevice.apple_sub && !byDevice.password_hash) {
        await env.DB.prepare(
          `UPDATE users
           SET email = ?, password_hash = ?, display_name = COALESCE(display_name, ?),
               app_account_token = COALESCE(app_account_token, ?)
           WHERE user_id = ?`,
        )
          .bind(email, pwdHash, displayName, body.app_account_token ?? null, byDevice.user_id)
          .run();
        user = (await getWallet(env.DB, byDevice.user_id))!;
      } else {
        const userId = `u_${crypto.randomUUID().replace(/-/g, '').slice(0, 16)}`;
        const deviceKey = deviceId && !byDevice ? deviceId : `email-${crypto.randomUUID().replace(/-/g, '').slice(0, 16)}`;
        const grantCredits = byDevice ? 0 : TRIAL_CREDITS;
        const now = nowIso();
        const stmts: D1PreparedStatement[] = [
          env.DB.prepare(
            `INSERT INTO users (user_id, device_id, email, password_hash, display_name, app_account_token, credits_balance, is_pro, trial_granted, created_at)
             VALUES (?, ?, ?, ?, ?, ?, ?, 0, ?, ?)`,
          ).bind(userId, deviceKey, email, pwdHash, displayName, body.app_account_token ?? null, grantCredits, grantCredits > 0 ? 1 : 0, now),
        ];
        if (grantCredits > 0) {
          stmts.push(
            env.DB.prepare('INSERT INTO credit_ledger (user_id, delta, reason, ref_id, created_at) VALUES (?, ?, ?, ?, ?)').bind(
              userId,
              grantCredits,
              'trial_grant',
              email,
              now,
            ),
          );
        }
        await env.DB.batch(stmts);
        user = (await getWallet(env.DB, userId))!;
      }

      const token = await signJwt(user.user_id, env.JWT_SECRET);
      return jsonResponse({
        access_token: token,
        wallet: toWalletDto(user, unlimitedBeta),
        products: Object.values(PRODUCT_CATALOG),
      });
    }

    // Email + Password Sign In
    if (request.method === 'POST' && path === '/v1/auth/email/login') {
      const body = (await request.json()) as {
        email?: string;
        password?: string;
      };
      const email = String(body.email || '').trim().toLowerCase();
      const password = String(body.password || '');
      if (!email || !password) {
        return errorResponse('Please enter email and password / 请输入邮箱和密码', 400);
      }

      const user = await env.DB.prepare('SELECT * FROM users WHERE LOWER(email) = ?').bind(email).first<UserRow>();
      if (!user || !user.password_hash) {
        return errorResponse('Invalid email or password / 邮箱或密码不正确', 401);
      }
      const ok = await verifyPassword(password, user.password_hash);
      if (!ok) {
        return errorResponse('Invalid email or password / 邮箱或密码不正确', 401);
      }
      const token = await signJwt(user.user_id, env.JWT_SECRET);
      return jsonResponse({
        access_token: token,
        wallet: toWalletDto(user, unlimitedBeta),
        products: Object.values(PRODUCT_CATALOG),
      });
    }

    // Apple Server Notification V2 webhook (verified ES256 x5c certificate chain)
    if (request.method === 'POST' && path === '/v1/webhooks/apple') {
      const body = (await request.json()) as { signedPayload?: string };
      if (!body.signedPayload) return errorResponse('缺少 signedPayload', 400);
      const outer = await verifyAppleStoreKitJws(body.signedPayload, { allowUnverified: allowUnverifiedJws });
      const notificationType = String(outer.notificationType || '');
      const data = (outer.data || {}) as Record<string, unknown>;
      const signedTx = String(data.signedTransactionInfo || '');
      if (!signedTx) return jsonResponse({ handled: false, notification_type: notificationType });
      const tx = await verifyAppleStoreKitJws(signedTx, { allowUnverified: allowUnverifiedJws });
      const bundleId = String(tx.bundleId || data.bundleId || '');
      const expectedBundle = env.APPLE_BUNDLE_ID || 'com.luolihao.watermarklab';
      if (bundleId && bundleId !== expectedBundle) {
        return errorResponse(`Bundle ID 不匹配：${bundleId}`, 400);
      }
      const txId = String(tx.transactionId || '');
      const productId = String(tx.productId || '');
      const appAccountToken = String(tx.appAccountToken || '');

      if (notificationType === 'REFUND' || notificationType === 'REVOKE') {
        const revoked = await revokeIapTransaction(env.DB, txId);
        return jsonResponse({ handled: true, action: 'revoked', revoked });
      }
      if (
        (notificationType === 'SUBSCRIBED' ||
          notificationType === 'DID_RENEW' ||
          notificationType === 'ONE_TIME_CHARGE') &&
        appAccountToken
      ) {
        const user = await env.DB.prepare('SELECT * FROM users WHERE app_account_token = ?')
          .bind(appAccountToken)
          .first<UserRow>();
        const product = PRODUCT_CATALOG[productId];
        if (!user || !product) return jsonResponse({ handled: false, reason: 'user_or_product_not_found' });
        const expiresAt = tx.expiresDate ? new Date(Number(tx.expiresDate)).toISOString() : null;
        const { duplicate } = await applyIapCredit(env.DB, {
          userId: user.user_id,
          transactionId: txId,
          productId,
          credits: product.credits,
          amountUsd: product.price_usd,
          channel: 'apple_iap',
          isSubscription: product.kind === 'subscription',
          expiresAt,
        });
        return jsonResponse({ handled: true, action: 'credited', duplicate });
      }
      return jsonResponse({ handled: true, action: 'ignored', notification_type: notificationType });
    }

    // Authenticated /v1/* routes
    const userId = await requireUserId(request, env);

    if (request.method === 'GET' && path === '/v1/me') {
      const wallet = await getWallet(env.DB, userId);
      if (!wallet) return errorResponse('用户不存在', 404);
      return jsonResponse(toWalletDto(wallet, unlimitedBeta));
    }

    // App Store 5.1.1(v) compliant account deletion
    if ((request.method === 'DELETE' && path === '/v1/me') || (request.method === 'POST' && path === '/v1/me/delete')) {
      await env.DB.batch([
        env.DB.prepare('DELETE FROM jobs WHERE user_id = ?').bind(userId),
        env.DB.prepare('DELETE FROM credit_ledger WHERE user_id = ?').bind(userId),
        env.DB.prepare('DELETE FROM iap_transactions WHERE user_id = ?').bind(userId),
        env.DB.prepare('DELETE FROM users WHERE user_id = ?').bind(userId),
      ]);
      return jsonResponse({ deleted: true });
    }

    if (request.method === 'POST' && path === '/v1/intent/parse') {
      const body = (await request.json()) as {
        prompt?: string;
        video_duration?: number;
        current_position?: number;
        tap_x?: number | null;
        tap_y?: number | null;
      };
      const prompt = String(body.prompt || '').trim();
      if (!prompt) return errorResponse('请输入处理指令', 400);
      const parsed = await parseIntentWithDoubao(
        prompt,
        Number(body.video_duration || 5),
        Number(body.current_position || 0),
        getArkConfig(env),
        body.tap_x ?? null,
        body.tap_y ?? null,
        fetchFn,
        unlimitedBeta,
      );
      return jsonResponse(parsed);
    }

    if (request.method === 'POST' && path === '/v1/jobs/quote') {
      const wallet = await getWallet(env.DB, userId);
      if (!wallet) return errorResponse('用户不存在', 404);
      const body = (await request.json()) as {
        tool_id?: string;
        start?: number;
        end?: number;
        width?: number;
        height?: number;
        fps?: number;
        resolution_tier?: string;
      };
      const quote = calculateQuote({
        tool_id: body.tool_id,
        start: Number(body.start ?? 0),
        end: Number(body.end ?? 1),
        width: Number(body.width || 1080),
        height: Number(body.height || 1920),
        fps: Number(body.fps || 30),
        resolution_tier: String(body.resolution_tier || '1080p'),
        current_balance: wallet.credits_balance,
        unlimited_beta: unlimitedBeta,
      });
      return jsonResponse(quote);
    }

    if (request.method === 'POST' && path === '/v1/storage/presign-upload') {
      const body = (await request.json().catch(() => ({}))) as { tool_id?: string };
      const tool = resolveTool(body.tool_id);
      const { fileId, uploadUrl } = await requestMediaKitUploadUrl(
        getMediaKitConfig(env),
        tool.mediakit_upload_tool,
        fetchFn,
      );
      return jsonResponse({
        object_key: fileId,
        upload_url: uploadUrl,
        clip_url: fileId,
      });
    }

    if (request.method === 'POST' && path === '/v1/jobs') {
      const wallet = await getWallet(env.DB, userId);
      if (!wallet) return errorResponse('用户不存在', 404);

      const body = (await request.json()) as {
        tool_id?: string;
        object_key?: string;
        start?: number;
        end?: number;
        target?: string;
        width?: number;
        height?: number;
        fps?: number;
        resolution_tier?: string;
        tap_x?: number | null;
        tap_y?: number | null;
        options?: Record<string, unknown>;
      };

      const tool = resolveTool(body.tool_id);
      const objectKey = String(body.object_key || '').trim();
      if (!objectKey) return errorResponse('缺少已上传文件的 object_key', 400);

      const startSec = Number(body.start ?? 0);
      const endSec = tool.media_type === 'image' ? 1 : Number(body.end ?? 5);

      const quote = calculateQuote({
        tool_id: tool.id,
        start: startSec,
        end: endSec,
        width: Number(body.width || 1080),
        height: Number(body.height || 1920),
        fps: Number(body.fps || 30),
        resolution_tier: String(body.resolution_tier || '1080p'),
        current_balance: wallet.credits_balance,
        unlimited_beta: unlimitedBeta,
      });

      const day = todayUtc();
      if (!unlimitedBeta) {
        const dailyLimit = await getDailyJobLimit(env.DB, env);
        const usageRow = await env.DB.prepare('SELECT jobs_count FROM daily_usage WHERE day = ?')
          .bind(day)
          .first<{ jobs_count: number }>();
        if ((usageRow?.jobs_count ?? 0) >= dailyLimit) {
          return errorResponse('今日云端算力体验额度已达安全上限，请明日再试', 429);
        }
      }

      const jobId = `job_${crypto.randomUUID().replace(/-/g, '').slice(0, 16)}`;
      const now = nowIso();

      if (!unlimitedBeta && quote.total_credits > 0) {
        const freezeRes = await env.DB.prepare(
          'UPDATE users SET credits_balance = credits_balance - ? WHERE user_id = ? AND credits_balance >= ?',
        )
          .bind(quote.total_credits, userId, quote.total_credits)
          .run();
        if (!freezeRes.meta.changes) {
          return errorResponse(`点数不足（需要 ${quote.total_credits} 点，当前仅剩 ${wallet.credits_balance} 点）`, 402);
        }

        await env.DB.prepare(
          'INSERT INTO credit_ledger (user_id, delta, reason, ref_id, created_at) VALUES (?, ?, ?, ?, ?)',
        )
          .bind(userId, -quote.total_credits, `job_freeze:${tool.id}`, jobId, now)
          .run();
      }

      const target = String(body.target || tool.title).trim();

      let submitted;
      try {
        submitted = await submitMediaKitTool(
          getMediaKitConfig(env),
          tool.id as ToolId,
          {
            mediaUrl: objectKey,
            target,
            resolutionTier: body.resolution_tier,
            tapX: body.tap_x ?? null,
            tapY: body.tap_y ?? null,
            options: body.options || {},
          },
          fetchFn,
        );
      } catch (err) {
        const msg = err instanceof Error ? err.message : String(err);
        if (!unlimitedBeta && quote.total_credits > 0) {
          await env.DB.batch([
            env.DB.prepare('UPDATE users SET credits_balance = credits_balance + ? WHERE user_id = ?').bind(
              quote.total_credits,
              userId,
            ),
            env.DB.prepare(
              'INSERT INTO credit_ledger (user_id, delta, reason, ref_id, created_at) VALUES (?, ?, ?, ?, ?)',
            ).bind(userId, quote.total_credits, 'job_refund', jobId, nowIso()),
          ]);
        }
        return errorResponse(`云端任务提交失败${!unlimitedBeta && quote.total_credits > 0 ? '（已自动退还点数）' : ''}：${msg}`, 502);
      }

      const initialStatus = submitted.isSyncCompleted ? 'completed' : 'inpainting';
      const initialProgress = submitted.isSyncCompleted ? 1.0 : 0.28;
      const settledFlag = submitted.isSyncCompleted ? 1 : 0;

      await env.DB.batch([
        env.DB.prepare(
          `INSERT INTO jobs (
             id, user_id, tool_id, pipeline_step, options_json, object_key, mediakit_task_id,
             status, stage_message, progress, start_sec, end_sec, target,
             credits_charged, credits_refunded, credits_settled, result_url, created_at, updated_at
           ) VALUES (?, ?, ?, 1, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, ?, ?, ?, ?)`,
        ).bind(
          jobId,
          userId,
          tool.id,
          body.options ? JSON.stringify(body.options) : null,
          objectKey,
          submitted.taskId,
          initialStatus,
          submitted.stageMessage,
          initialProgress,
          startSec,
          endSec,
          target,
          quote.total_credits,
          settledFlag,
          submitted.resultUrl,
          now,
          now,
        ),
        env.DB.prepare(
          `INSERT INTO daily_usage (day, jobs_count, total_billable_seconds) VALUES (?, 1, ?)
           ON CONFLICT(day) DO UPDATE SET
             jobs_count = jobs_count + 1,
             total_billable_seconds = total_billable_seconds + excluded.total_billable_seconds`,
        ).bind(day, quote.billable_seconds),
      ]);

      const job = await env.DB.prepare('SELECT * FROM jobs WHERE id = ?').bind(jobId).first<JobRow>();
      return jsonResponse(toJobDto(job!));
    }

    const jobMatch = path.match(/^\/v1\/jobs\/([^/]+)$/);
    if (request.method === 'GET' && jobMatch) {
      const jobId = decodeURIComponent(jobMatch[1]);
      const job = await env.DB.prepare('SELECT * FROM jobs WHERE id = ? AND user_id = ?')
        .bind(jobId, userId)
        .first<JobRow>();
      if (!job) return errorResponse('任务不存在', 404);
      const updated = await syncJobWithMediaKit(env.DB, env, job, fetchFn);
      return jsonResponse(toJobDto(updated));
    }

    // StoreKit 2 IAP verification (ES256 + Apple x5c certificate chain)
    if (request.method === 'POST' && path === '/v1/iap/verify') {
      const body = (await request.json()) as { signed_transaction_info?: string };
      if (!body.signed_transaction_info) return errorResponse('缺少 signed_transaction_info', 400);
      const tx = await verifyAppleStoreKitJws(body.signed_transaction_info, { allowUnverified: allowUnverifiedJws });
      const bundleId = String(tx.bundleId || '');
      const expectedBundle = env.APPLE_BUNDLE_ID || 'com.luolihao.watermarklab';
      if (bundleId && bundleId !== expectedBundle) {
        return errorResponse(`内购凭证 Bundle ID 不匹配：${bundleId}`, 400);
      }
      const productId = String(tx.productId || '');
      const product = PRODUCT_CATALOG[productId];
      if (!product) return errorResponse(`未识别的商品 ID：${productId}`, 400);
      const txId = String(tx.transactionId || tx.originalTransactionId || '');
      if (!txId) return errorResponse('内购凭证缺少 transactionId', 400);

      const expiresAt = tx.expiresDate ? new Date(Number(tx.expiresDate)).toISOString() : null;
      const { wallet } = await applyIapCredit(env.DB, {
        userId,
        transactionId: txId,
        productId,
        credits: product.credits,
        amountUsd: product.price_usd,
        channel: 'apple_iap',
        isSubscription: product.kind === 'subscription',
        expiresAt,
      });
      return jsonResponse(toWalletDto(wallet, unlimitedBeta));
    }

    return errorResponse('未找到请求的接口路径', 404);
  } catch (err) {
    const status = typeof err === 'object' && err !== null && 'status' in err ? Number((err as { status: number }).status) : 400;
    const message = err instanceof Error ? err.message : String(err);
    return errorResponse(message, status >= 400 && status < 600 ? status : 500);
  }
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    return handleRequest(request, env, fetch);
  },
  async scheduled(_controller: ScheduledController, env: Env, ctx: ExecutionContext): Promise<void> {
    ctx.waitUntil(runScheduledReconcile(env, fetch));
  },
};
