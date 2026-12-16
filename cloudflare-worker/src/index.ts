import { decodeUnverifiedJwsPayload, signJwt, verifyJwt } from './auth.js';
import { calculateQuote, PRODUCT_CATALOG, TRIAL_CREDITS } from './billing.js';
import {
  ArkConfig,
  MediaKitConfig,
  parseIntentWithDoubao,
  queryMediaKitTask,
  requestMediaKitUploadUrl,
  submitMediaKitErase,
} from './volcengine.js';

export interface Env {
  DB: D1Database;
  VOLCENGINE_API_KEY: string;
  JWT_SECRET: string;
  ARK_BASE_URL?: string;
  ARK_LLM_MODEL?: string;
  MEDIAKIT_BASE_URL?: string;
  MEDIAKIT_ERASE_MODEL_VERSION?: string;
  MEDIAKIT_OUTPUT_ENCODE_MODE?: string;
  APPLE_BUNDLE_ID?: string;
  APPLE_SHARED_ENV?: string;
  DAILY_GLOBAL_JOB_LIMIT?: string;
}

interface UserRow {
  user_id: string;
  device_id: string;
  app_account_token: string | null;
  credits_balance: number;
  is_pro: number;
  subscription_tier: string | null;
  subscription_expires_at: string | null;
  trial_granted: number;
}

interface JobRow {
  id: string;
  user_id: string;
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
  'Access-Control-Allow-Methods': 'GET, POST, PUT, OPTIONS',
  'Access-Control-Allow-Headers': 'Authorization, Content-Type, Accept',
};

function jsonResponse(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json; charset=utf-8', ...CORS_HEADERS },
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

function toWalletDto(row: UserRow) {
  return {
    user_id: row.user_id,
    credits_balance: row.credits_balance,
    is_pro: Boolean(row.is_pro),
    subscription_tier: row.subscription_tier ?? null,
    subscription_expires_at: row.subscription_expires_at ?? null,
    trial_granted: Boolean(row.trial_granted),
  };
}

function toJobDto(row: JobRow) {
  return {
    id: row.id,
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
  if (!created) {
    throw new Error('创建用户账户失败');
  }
  return created;
}

async function applyIapCredit(
  db: D1Database,
  params: {
    userId: string;
    transactionId: string;
    productId: string;
    credits: number;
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
        `INSERT INTO iap_transactions (transaction_id, user_id, product_id, credits_granted, status, created_at)
         VALUES (?, ?, ?, ?, 'granted', ?)`,
      )
      .bind(params.transactionId, params.userId, params.productId, params.credits, now),
    db
      .prepare('INSERT INTO credit_ledger (user_id, delta, reason, ref_id, created_at) VALUES (?, ?, ?, ?, ?)')
      .bind(params.userId, params.credits, `iap:${params.productId}`, params.transactionId, now),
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
  if (!tx || tx.status === 'revoked') {
    return false;
  }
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

  try {
    // 1. Health check
    if (request.method === 'GET' && path === '/health') {
      const day = todayUtc();
      const usage = await env.DB.prepare('SELECT jobs_count, total_billable_seconds FROM daily_usage WHERE day = ?')
        .bind(day)
        .first<{ jobs_count: number; total_billable_seconds: number }>();
      return jsonResponse({
        status: 'ok',
        mock_mode: false,
        vision_provider: 'VolcengineMediaKitV5',
        llm_provider: env.ARK_LLM_MODEL || 'doubao-seed-2-1-turbo-260628',
        volcengine_configured: Boolean((env.VOLCENGINE_API_KEY || '').trim()),
        daily_jobs_used: usage?.jobs_count ?? 0,
        daily_job_limit: Number(env.DAILY_GLOBAL_JOB_LIMIT || '60'),
      });
    }

    // 2. Anonymous auth (one-time 10 trial credits per device)
    if (request.method === 'POST' && path === '/v1/auth/anonymous') {
      const body = (await request.json()) as { device_id?: string; app_account_token?: string | null };
      const deviceId = String(body.device_id || '').trim();
      if (deviceId.length < 4) {
        return errorResponse('device_id 无效', 400);
      }
      const user = await getOrCreateAnonymousUser(env.DB, deviceId, body.app_account_token ?? null);
      const token = await signJwt(user.user_id, env.JWT_SECRET);
      return jsonResponse({
        access_token: token,
        wallet: toWalletDto(user),
        products: Object.values(PRODUCT_CATALOG),
      });
    }

    // 3. Apple Server Notification V2 webhook (no bearer JWT required)
    if (request.method === 'POST' && path === '/v1/webhooks/apple') {
      const body = (await request.json()) as { signedPayload?: string };
      if (!body.signedPayload) return errorResponse('缺少 signedPayload', 400);
      const outer = decodeUnverifiedJwsPayload(body.signedPayload);
      const notificationType = String(outer.notificationType || '');
      const data = (outer.data || {}) as Record<string, unknown>;
      const signedTx = String(data.signedTransactionInfo || '');
      if (!signedTx) {
        return jsonResponse({ handled: false, notification_type: notificationType });
      }
      const tx = decodeUnverifiedJwsPayload(signedTx);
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
        if (!user || !product) {
          return jsonResponse({ handled: false, reason: 'user_or_product_not_found' });
        }
        const expiresAt = tx.expiresDate ? new Date(Number(tx.expiresDate)).toISOString() : null;
        const { duplicate } = await applyIapCredit(env.DB, {
          userId: user.user_id,
          transactionId: txId,
          productId,
          credits: product.credits,
          isSubscription: product.kind === 'subscription',
          expiresAt,
        });
        return jsonResponse({ handled: true, action: 'credited', duplicate });
      }
      return jsonResponse({ handled: true, action: 'ignored', notification_type: notificationType });
    }

    // All remaining /v1/* routes require Bearer JWT
    const userId = await requireUserId(request, env);

    // 4. Current user wallet
    if (request.method === 'GET' && path === '/v1/me') {
      const wallet = await getWallet(env.DB, userId);
      if (!wallet) return errorResponse('用户不存在', 404);
      return jsonResponse(toWalletDto(wallet));
    }

    // 5. Conversational intent parsing (Volcengine Ark Doubao LLM -> fallback regex)
    if (request.method === 'POST' && path === '/v1/intent/parse') {
      const body = (await request.json()) as {
        prompt?: string;
        video_duration?: number;
        current_position?: number;
        tap_x?: number | null;
        tap_y?: number | null;
      };
      const prompt = String(body.prompt || '').trim();
      if (!prompt) return errorResponse('请输入消除指令', 400);
      const parsed = await parseIntentWithDoubao(
        prompt,
        Number(body.video_duration || 5),
        Number(body.current_position || 0),
        getArkConfig(env),
        body.tap_x ?? null,
        body.tap_y ?? null,
        fetchFn,
      );
      return jsonResponse(parsed);
    }

    // 6. Quote job credits
    if (request.method === 'POST' && path === '/v1/jobs/quote') {
      const wallet = await getWallet(env.DB, userId);
      if (!wallet) return errorResponse('用户不存在', 404);
      const body = (await request.json()) as {
        start: number;
        end: number;
        width?: number;
        height?: number;
        fps?: number;
        resolution_tier?: string;
      };
      const quote = calculateQuote({
        start: Number(body.start),
        end: Number(body.end),
        width: Number(body.width || 1080),
        height: Number(body.height || 1920),
        fps: Number(body.fps || 30),
        resolution_tier: String(body.resolution_tier || '1080p'),
        current_balance: wallet.credits_balance,
      });
      return jsonResponse(quote);
    }

    // 7. Presign direct upload URL via AI MediaKit (iPhone PUTs sliced MP4 straight to Volcengine CDN!)
    if (request.method === 'POST' && path === '/v1/storage/presign-upload') {
      const { fileId, uploadUrl } = await requestMediaKitUploadUrl(getMediaKitConfig(env), fetchFn);
      return jsonResponse({
        object_key: fileId,
        upload_url: uploadUrl,
        clip_url: fileId,
      });
    }

    // 8. Create erasure job (atomic credit freeze + daily cap + submit to AI MediaKit v5)
    if (request.method === 'POST' && path === '/v1/jobs') {
      const wallet = await getWallet(env.DB, userId);
      if (!wallet) return errorResponse('用户不存在', 404);

      const body = (await request.json()) as {
        object_key?: string;
        start: number;
        end: number;
        target?: string;
        width?: number;
        height?: number;
        fps?: number;
        resolution_tier?: string;
        tap_x?: number | null;
        tap_y?: number | null;
      };

      const objectKey = String(body.object_key || '').trim();
      if (!objectKey) return errorResponse('缺少已上传的片段 object_key', 400);

      const quote = calculateQuote({
        start: Number(body.start),
        end: Number(body.end),
        width: Number(body.width || 1080),
        height: Number(body.height || 1920),
        fps: Number(body.fps || 30),
        resolution_tier: String(body.resolution_tier || '1080p'),
        current_balance: wallet.credits_balance,
      });

      // Global daily safety cap to protect developer Volcengine balance
      const dailyLimit = Math.max(1, Number(env.DAILY_GLOBAL_JOB_LIMIT || '60'));
      const day = todayUtc();
      const usageRow = await env.DB.prepare('SELECT jobs_count FROM daily_usage WHERE day = ?')
        .bind(day)
        .first<{ jobs_count: number }>();
      if ((usageRow?.jobs_count ?? 0) >= dailyLimit) {
        return errorResponse('今日云端算力体验额度已达安全上限，请明日再试或联系开发者扩容', 429);
      }

      const jobId = `job_${crypto.randomUUID().replace(/-/g, '').slice(0, 16)}`;
      const now = nowIso();

      // Atomic credit freeze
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
        .bind(userId, -quote.total_credits, 'job_freeze', jobId, now)
        .run();

      const target = String(body.target || '文字水印或字幕').trim();

      // Submit to Volcengine AI MediaKit v5; auto-refund immediately on submission failure
      let mkTaskId: string;
      let mkMode: 'Subtitle' | 'Text';
      try {
        const submitted = await submitMediaKitErase(
          getMediaKitConfig(env),
          {
            videoUrl: objectKey,
            target,
            tapX: body.tap_x ?? null,
            tapY: body.tap_y ?? null,
          },
          fetchFn,
        );
        mkTaskId = submitted.taskId;
        mkMode = submitted.mode;
      } catch (err) {
        const msg = err instanceof Error ? err.message : String(err);
        await env.DB.batch([
          env.DB.prepare('UPDATE users SET credits_balance = credits_balance + ? WHERE user_id = ?').bind(
            quote.total_credits,
            userId,
          ),
          env.DB.prepare(
            'INSERT INTO credit_ledger (user_id, delta, reason, ref_id, created_at) VALUES (?, ?, ?, ?, ?)',
          ).bind(userId, quote.total_credits, 'job_refund', jobId, nowIso()),
        ]);
        return errorResponse(`云端任务提交失败（已自动退还点数）：${msg}`, 502);
      }

      const stageMsg = `火山引擎 AI MediaKit v5（${mkMode}）正在识别并无痕重绘…`;
      await env.DB.batch([
        env.DB.prepare(
          `INSERT INTO jobs (
             id, user_id, object_key, mediakit_task_id, status, stage_message, progress,
             start_sec, end_sec, target, credits_charged, credits_refunded, credits_settled,
             created_at, updated_at
           ) VALUES (?, ?, ?, ?, 'inpainting', ?, 0.28, ?, ?, ?, ?, 0, 0, ?, ?)`,
        ).bind(jobId, userId, objectKey, mkTaskId, stageMsg, body.start, body.end, target, quote.total_credits, now, now),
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

    // 9. Poll job status (queries AI MediaKit v5 live, atomically settles or refunds in D1)
    const jobMatch = path.match(/^\/v1\/jobs\/([^/]+)$/);
    if (request.method === 'GET' && jobMatch) {
      const jobId = decodeURIComponent(jobMatch[1]);
      const job = await env.DB.prepare('SELECT * FROM jobs WHERE id = ? AND user_id = ?')
        .bind(jobId, userId)
        .first<JobRow>();
      if (!job) return errorResponse('任务不存在', 404);

      if (job.status === 'completed' || job.status === 'failed' || !job.mediakit_task_id) {
        return jsonResponse(toJobDto(job));
      }

      const mk = await queryMediaKitTask(getMediaKitConfig(env), job.mediakit_task_id, fetchFn);
      const now = nowIso();

      if (mk.status === 'completed' && mk.videoUrl) {
        await env.DB.prepare(
          `UPDATE jobs
           SET status = 'completed', stage_message = ?, progress = 1.0, result_url = ?, credits_settled = 1, updated_at = ?
           WHERE id = ? AND credits_settled = 0 AND credits_refunded = 0`,
        )
          .bind('火山引擎 AI MediaKit v5 无痕重绘完成，正在本地拼接…', mk.videoUrl, now, job.id)
          .run();
      } else if (mk.status === 'failed') {
        const errMsg = mk.errorMessage || '云端处理失败';
        const upd = await env.DB.prepare(
          `UPDATE jobs
           SET status = 'failed', stage_message = '云端处理失败，已全额退还点数', progress = 1.0,
               error_message = ?, credits_refunded = credits_charged, updated_at = ?
           WHERE id = ? AND credits_settled = 0 AND credits_refunded = 0`,
        )
          .bind(errMsg, now, job.id)
          .run();
        if (upd.meta.changes > 0) {
          await env.DB.batch([
            env.DB.prepare('UPDATE users SET credits_balance = credits_balance + ? WHERE user_id = ?').bind(
              job.credits_charged,
              job.user_id,
            ),
            env.DB.prepare(
              'INSERT INTO credit_ledger (user_id, delta, reason, ref_id, created_at) VALUES (?, ?, ?, ?, ?)',
            ).bind(job.user_id, job.credits_charged, 'job_refund', job.id, now),
          ]);
        }
      } else {
        const nextProgress = Math.min(0.92, Math.max(job.progress + 0.03, 0.35));
        await env.DB.prepare(
          'UPDATE jobs SET status = ?, stage_message = ?, progress = ?, updated_at = ? WHERE id = ?',
        )
          .bind('inpainting', '火山引擎 AI MediaKit v5 正在逐帧无痕重绘背景…', nextProgress, now, job.id)
          .run();
      }

      const refreshed = await env.DB.prepare('SELECT * FROM jobs WHERE id = ?').bind(job.id).first<JobRow>();
      return jsonResponse(toJobDto(refreshed!));
    }

    // 10. StoreKit 2 IAP receipt verification (idempotent)
    if (request.method === 'POST' && path === '/v1/iap/verify') {
      const body = (await request.json()) as { signed_transaction_info?: string };
      if (!body.signed_transaction_info) return errorResponse('缺少 signed_transaction_info', 400);
      const tx = decodeUnverifiedJwsPayload(body.signed_transaction_info);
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
        isSubscription: product.kind === 'subscription',
        expiresAt,
      });
      return jsonResponse(toWalletDto(wallet));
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
};
