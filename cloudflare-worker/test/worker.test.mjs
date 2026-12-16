import assert from 'node:assert/strict';
import test from 'node:test';
import { execSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

// Compile TypeScript to temp ESM JS for fast zero-dependency Node tests
const tmpOut = fs.mkdtempSync(path.join(os.tmpdir(), 'jingzhen-worker-test-'));
execSync(
  `npx tsc src/index.ts src/auth.ts src/billing.ts src/volcengine.ts --outDir "${tmpOut}" --module NodeNext --moduleResolution NodeNext --target ES2022 --types @cloudflare/workers-types --skipLibCheck`,
  { cwd: path.resolve(import.meta.dirname, '..'), stdio: 'inherit' },
);

const { handleRequest } = await import(`file:///${path.join(tmpOut, 'index.js').replace(/\\/g, '/')}`);
const { inferRegionBoxFromText, selectEraseMode } = await import(`file:///${path.join(tmpOut, 'volcengine.js').replace(/\\/g, '/')}`);

// Minimal in-memory SQLite-like D1 mock for testing all worker routes deterministically
class MockD1 {
  constructor() {
    this.users = new Map();
    this.jobs = new Map();
    this.ledger = [];
    this.iap = new Map();
    this.daily = new Map();
  }
  prepare(sql) {
    const db = this;
    return {
      _args: [],
      bind(...args) {
        this._args = args;
        return this;
      },
      async first() {
        const s = sql.replace(/\s+/g, ' ').trim();
        const a = this._args;
        if (s.startsWith('SELECT * FROM users WHERE device_id = ?')) {
          for (const u of db.users.values()) if (u.device_id === a[0]) return { ...u };
          return null;
        }
        if (s.startsWith('SELECT * FROM users WHERE user_id = ?')) {
          const u = db.users.get(a[0]);
          return u ? { ...u } : null;
        }
        if (s.startsWith('SELECT * FROM users WHERE app_account_token = ?')) {
          for (const u of db.users.values()) if (u.app_account_token === a[0]) return { ...u };
          return null;
        }
        if (s.startsWith('SELECT * FROM jobs WHERE id = ? AND user_id = ?')) {
          const j = db.jobs.get(a[0]);
          return j && j.user_id === a[1] ? { ...j } : null;
        }
        if (s.startsWith('SELECT * FROM jobs WHERE id = ?')) {
          const j = db.jobs.get(a[0]);
          return j ? { ...j } : null;
        }
        if (s.startsWith('SELECT transaction_id FROM iap_transactions WHERE transaction_id = ?')) {
          return db.iap.has(a[0]) ? { transaction_id: a[0] } : null;
        }
        if (s.startsWith('SELECT user_id, credits_granted, status FROM iap_transactions WHERE transaction_id = ?')) {
          return db.iap.get(a[0]) || null;
        }
        if (s.startsWith('SELECT jobs_count')) {
          return db.daily.get(a[0]) || null;
        }
        throw new Error('Unhandled first SQL: ' + s);
      },
      async run() {
        const s = sql.replace(/\s+/g, ' ').trim();
        const a = this._args;
        if (s.startsWith('INSERT INTO users')) {
          db.users.set(a[0], {
            user_id: a[0],
            device_id: a[1],
            app_account_token: a[2],
            credits_balance: a[3],
            is_pro: 0,
            subscription_tier: null,
            subscription_expires_at: null,
            trial_granted: 1,
            created_at: a[4],
          });
          return { meta: { changes: 1 } };
        }
        if (s.startsWith('INSERT INTO credit_ledger')) {
          db.ledger.push({ user_id: a[0], delta: a[1], reason: a[2], ref_id: a[3] });
          return { meta: { changes: 1 } };
        }
        if (s.startsWith('UPDATE users SET credits_balance = credits_balance - ? WHERE user_id = ? AND credits_balance >= ?')) {
          const u = db.users.get(a[1]);
          if (u && u.credits_balance >= a[2]) {
            u.credits_balance -= a[0];
            return { meta: { changes: 1 } };
          }
          return { meta: { changes: 0 } };
        }
        if (s.startsWith('UPDATE users SET credits_balance = credits_balance + ? WHERE user_id = ?')) {
          const u = db.users.get(a[1]);
          if (u) {
            u.credits_balance += a[0];
            return { meta: { changes: 1 } };
          }
          return { meta: { changes: 0 } };
        }
        if (s.startsWith('INSERT INTO jobs')) {
          db.jobs.set(a[0], {
            id: a[0],
            user_id: a[1],
            object_key: a[2],
            mediakit_task_id: a[3],
            status: 'inpainting',
            stage_message: a[4],
            progress: 0.28,
            start_sec: a[5],
            end_sec: a[6],
            target: a[7],
            credits_charged: a[8],
            credits_refunded: 0,
            credits_settled: 0,
            result_url: null,
            error_message: null,
            created_at: a[9],
            updated_at: a[10],
          });
          return { meta: { changes: 1 } };
        }
        if (s.startsWith('INSERT INTO daily_usage')) {
          const cur = db.daily.get(a[0]) || { jobs_count: 0, total_billable_seconds: 0 };
          cur.jobs_count += 1;
          cur.total_billable_seconds += a[1];
          db.daily.set(a[0], cur);
          return { meta: { changes: 1 } };
        }
        if (s.startsWith("UPDATE jobs SET status = 'completed'")) {
          const j = db.jobs.get(a[3]);
          if (j && j.credits_settled === 0 && j.credits_refunded === 0) {
            j.status = 'completed';
            j.stage_message = a[0];
            j.progress = 1.0;
            j.result_url = a[1];
            j.credits_settled = 1;
            return { meta: { changes: 1 } };
          }
          return { meta: { changes: 0 } };
        }
        if (s.startsWith("UPDATE jobs SET status = 'failed'")) {
          const j = db.jobs.get(a[2]);
          if (j && j.credits_settled === 0 && j.credits_refunded === 0) {
            j.status = 'failed';
            j.stage_message = '云端处理失败，已全额退还点数';
            j.progress = 1.0;
            j.error_message = a[0];
            j.credits_refunded = j.credits_charged;
            return { meta: { changes: 1 } };
          }
          return { meta: { changes: 0 } };
        }
        if (s.startsWith('UPDATE jobs SET status = ?')) {
          const j = db.jobs.get(a[4]);
          if (j) {
            j.status = a[0];
            j.stage_message = a[1];
            j.progress = a[2];
            return { meta: { changes: 1 } };
          }
          return { meta: { changes: 0 } };
        }
        if (s.startsWith('INSERT INTO iap_transactions')) {
          db.iap.set(a[0], { user_id: a[1], product_id: a[2], credits_granted: a[3], status: 'granted' });
          return { meta: { changes: 1 } };
        }
        throw new Error('Unhandled run SQL: ' + s);
      },
    };
  }
  async batch(stmts) {
    const out = [];
    for (const s of stmts) out.push(await s.run());
    return out;
  }
}

test('region & erase mode helpers work for Chinese prompts', () => {
  assert.equal(selectEraseMode('去掉底部字幕'), 'Subtitle');
  assert.equal(selectEraseMode('去掉右上角水印'), 'Text');
  assert.equal(selectEraseMode('去掉全屏滚动字幕'), 'Text');
  assert.equal(inferRegionBoxFromText('去掉全屏滚动水印'), null);
  const tr = inferRegionBoxFromText('去掉右上角水印');
  assert.equal(tr.length, 1);
  assert.equal(tr[0].top_left_x, 0.5);
  assert.equal(tr[0].bottom_right_y, 0.22);
});

test('full end-to-end Worker flow: auth, intent, presign, submit, poll settle & refund', async () => {
  const db = new MockD1();
  const env = {
    DB: db,
    VOLCENGINE_API_KEY: 'fake-volc-key',
    JWT_SECRET: 'unit-test-secret-0123456789',
    DAILY_GLOBAL_JOB_LIMIT: '50',
  };

  let mkPollCount = 0;
  let shouldFailJob = false;
  const mockFetch = async (url, init) => {
    const u = String(url);
    if (u.endsWith('/chat/completions')) {
      return new Response(
        JSON.stringify({
          choices: [
            {
              message: {
                tool_calls: [
                  {
                    function: {
                      arguments: JSON.stringify({
                        start: 1.0,
                        end: 5.0,
                        target: '右上角文字水印',
                        explanation: '豆包已解析 1.0s~5.0s，消除右上角文字水印',
                      }),
                    },
                  },
                ],
              },
            },
          ],
        }),
        { status: 200 },
      );
    }
    if (u.endsWith('/api/v1/tools-sync/request-media-upload-url')) {
      assert.equal(init.headers['X-Amk-Task-Source'], 'cli');
      return new Response(
        JSON.stringify({
          success: true,
          result: { file_id: 'mediakit://file-abc', upload_url: 'https://upload.volcvod.com/put' },
        }),
        { status: 200 },
      );
    }
    if (u.endsWith('/api/v1/tools/erase-video-subtitle-pro')) {
      const body = JSON.parse(init.body);
      assert.equal(body.model_version, 'v5');
      assert.ok(body.mode === 'Text' || body.mode === 'Subtitle');
      return new Response(JSON.stringify({ success: true, task_id: 'amk-task-1' }), { status: 200 });
    }
    if (u.includes('/api/v1/tasks/amk-task-1')) {
      mkPollCount += 1;
      if (shouldFailJob) {
        return new Response(JSON.stringify({ status: 'failed', error: { message: 'GPU error' } }), { status: 200 });
      }
      if (mkPollCount === 1) {
        return new Response(JSON.stringify({ status: 'running' }), { status: 200 });
      }
      return new Response(
        JSON.stringify({ status: 'completed', result: { video_url: 'https://cdn.volcvideo.com/out.mp4' } }),
        { status: 200 },
      );
    }
    throw new Error('Unexpected fetch: ' + u);
  };

  // 1. Auth
  const authRes = await handleRequest(
    new Request('https://api.example/v1/auth/anonymous', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ device_id: 'iphone-test-01' }),
    }),
    env,
    mockFetch,
  );
  assert.equal(authRes.status, 200);
  const authData = await authRes.json();
  assert.equal(authData.wallet.credits_balance, 10);
  const authHeader = { Authorization: `Bearer ${authData.access_token}`, 'Content-Type': 'application/json' };

  // 2. Intent parse via Doubao LLM
  const intentRes = await handleRequest(
    new Request('https://api.example/v1/intent/parse', {
      method: 'POST',
      headers: authHeader,
      body: JSON.stringify({ prompt: '把第1到5秒右上角水印去掉', video_duration: 12 }),
    }),
    env,
    mockFetch,
  );
  assert.equal(intentRes.status, 200);
  const intentData = await intentRes.json();
  assert.equal(intentData.start, 1.0);
  assert.equal(intentData.end, 5.0);

  // 3. Presign direct MediaKit upload URL
  const preRes = await handleRequest(
    new Request('https://api.example/v1/storage/presign-upload', {
      method: 'POST',
      headers: authHeader,
      body: JSON.stringify({ filename: 'clip.mp4' }),
    }),
    env,
    mockFetch,
  );
  assert.equal(preRes.status, 200);
  const preData = await preRes.json();
  assert.equal(preData.object_key, 'mediakit://file-abc');

  // 4. Create 4s job (8 credits frozen -> balance 2)
  const jobRes = await handleRequest(
    new Request('https://api.example/v1/jobs', {
      method: 'POST',
      headers: authHeader,
      body: JSON.stringify({
        object_key: preData.object_key,
        start: 1.0,
        end: 5.0,
        target: intentData.target,
        width: 1080,
        height: 1920,
        fps: 30,
        resolution_tier: '1080p',
      }),
    }),
    env,
    mockFetch,
  );
  assert.equal(jobRes.status, 200);
  const job = await jobRes.json();
  assert.equal(job.credits_charged, 8);

  // 5. First poll -> running, second poll -> completed + settled
  const p1 = await (await handleRequest(new Request(`https://api.example/v1/jobs/${job.id}`, { headers: authHeader }), env, mockFetch)).json();
  assert.equal(p1.status, 'inpainting');
  const p2 = await (await handleRequest(new Request(`https://api.example/v1/jobs/${job.id}`, { headers: authHeader }), env, mockFetch)).json();
  assert.equal(p2.status, 'completed');
  assert.equal(p2.result_url, 'https://cdn.volcvideo.com/out.mp4');

  const me = await (await handleRequest(new Request('https://api.example/v1/me', { headers: authHeader }), env, mockFetch)).json();
  assert.equal(me.credits_balance, 2);

  // 6. Test refund on failure with remaining 2 credits (1s job)
  shouldFailJob = true;
  const failJobRes = await handleRequest(
    new Request('https://api.example/v1/jobs', {
      method: 'POST',
      headers: authHeader,
      body: JSON.stringify({ object_key: preData.object_key, start: 0, end: 1.0, target: '字幕' }),
    }),
    env,
    mockFetch,
  );
  const failJob = await failJobRes.json();
  const polledFail = await (
    await handleRequest(new Request(`https://api.example/v1/jobs/${failJob.id}`, { headers: authHeader }), env, mockFetch)
  ).json();
  assert.equal(polledFail.status, 'failed');
  assert.equal(polledFail.credits_refunded, 2);

  const meAfterRefund = await (await handleRequest(new Request('https://api.example/v1/me', { headers: authHeader }), env, mockFetch)).json();
  assert.equal(meAfterRefund.credits_balance, 2);
});
