import assert from 'node:assert/strict';
import test from 'node:test';
import { execSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

const tmpOut = fs.mkdtempSync(path.join(os.tmpdir(), 'jingzhen-worker-test-'));
execSync(
  `npx tsc src/index.ts src/auth.ts src/apple_verify.ts src/billing.ts src/pages.ts src/tools.ts src/volcengine.ts --outDir "${tmpOut}" --module NodeNext --moduleResolution NodeNext --target ES2022 --types @cloudflare/workers-types --skipLibCheck`,
  { cwd: path.resolve(import.meta.dirname, '..'), stdio: 'inherit' },
);

const { handleRequest } = await import(`file:///${path.join(tmpOut, 'index.js').replace(/\\/g, '/')}`);
const { inferRegionBoxFromText, selectEraseMode } = await import(`file:///${path.join(tmpOut, 'volcengine.js').replace(/\\/g, '/')}`);

class MockD1 {
  constructor() {
    this.users = new Map();
    this.jobs = new Map();
    this.ledger = [];
    this.iap = new Map();
    this.daily = new Map();
    this.settings = new Map();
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
        if (s.startsWith('SELECT * FROM users WHERE apple_sub = ?')) {
          for (const u of db.users.values()) if (u.apple_sub === a[0]) return { ...u };
          return null;
        }
        if (s.startsWith('SELECT user_id FROM users WHERE LOWER(email) = ?')) {
          for (const u of db.users.values()) if (u.email && u.email.toLowerCase() === a[0]) return { user_id: u.user_id };
          return null;
        }
        if (s.startsWith('SELECT * FROM users WHERE LOWER(email) = ?')) {
          for (const u of db.users.values()) if (u.email && u.email.toLowerCase() === a[0]) return { ...u };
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
        if (s.startsWith('SELECT value FROM app_settings')) {
          return db.settings.has('daily_job_limit') ? { value: db.settings.get('daily_job_limit') } : null;
        }
        if (s.startsWith('SELECT jobs_count')) {
          return db.daily.get(a[0]) || null;
        }
        return null;
      },
      async all() {
        return { results: [] };
      },
      async run() {
        const s = sql.replace(/\s+/g, ' ').trim();
        const a = this._args;
        if (s.startsWith('UPDATE users SET email = ?, password_hash = ?')) {
          const u = db.users.get(a[4]);
          if (u) {
            u.email = a[0];
            u.password_hash = a[1];
            u.display_name = u.display_name || a[2];
            u.app_account_token = u.app_account_token || a[3];
            return { meta: { changes: 1 } };
          }
          return { meta: { changes: 0 } };
        }
        if (s.startsWith('INSERT INTO users')) {
          if (s.includes('password_hash')) {
            db.users.set(a[0], {
              user_id: a[0],
              device_id: a[1],
              apple_sub: null,
              email: a[2],
              password_hash: a[3],
              display_name: a[4],
              app_account_token: a[5],
              credits_balance: a[6],
              is_pro: 0,
              subscription_tier: null,
              subscription_expires_at: null,
              trial_granted: a[7],
              created_at: a[8],
            });
            return { meta: { changes: 1 } };
          }
          db.users.set(a[0], {
            user_id: a[0],
            device_id: a[1],
            apple_sub: null,
            email: null,
            password_hash: null,
            display_name: null,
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
            tool_id: a[2],
            pipeline_step: 1,
            options_json: a[3],
            object_key: a[4],
            mediakit_task_id: a[5],
            status: a[6],
            stage_message: a[7],
            progress: a[8],
            start_sec: a[9],
            end_sec: a[10],
            target: a[11],
            credits_charged: a[12],
            credits_refunded: 0,
            credits_settled: a[13],
            result_url: a[14],
            error_message: null,
            created_at: a[15],
            updated_at: a[16],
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
        if (s.startsWith('UPDATE jobs SET pipeline_step = 2')) {
          const j = db.jobs.get(a[2]);
          if (j) {
            j.pipeline_step = 2;
            j.mediakit_task_id = a[0];
            j.progress = 0.58;
            return { meta: { changes: 1 } };
          }
          return { meta: { changes: 0 } };
        }
        if (s.startsWith("UPDATE jobs SET status = 'completed'")) {
          const j = db.jobs.get(a[2]);
          if (j && j.credits_settled === 0 && j.credits_refunded === 0) {
            j.status = 'completed';
            j.progress = 1.0;
            j.result_url = a[0];
            j.credits_settled = 1;
            return { meta: { changes: 1 } };
          }
          return { meta: { changes: 0 } };
        }
        if (s.startsWith("UPDATE jobs SET status = 'failed'")) {
          const j = db.jobs.get(a[2]);
          if (j && j.credits_settled === 0 && j.credits_refunded === 0) {
            j.status = 'failed';
            j.error_message = a[0];
            j.credits_refunded = j.credits_charged;
            return { meta: { changes: 1 } };
          }
          return { meta: { changes: 0 } };
        }
        if (s.startsWith('DELETE FROM')) {
          if (s.includes('FROM users')) db.users.delete(a[0]);
          return { meta: { changes: 1 } };
        }
        return { meta: { changes: 1 } };
      },
    };
  }
  async batch(stmts) {
    const out = [];
    for (const s of stmts) out.push(await s.run());
    return out;
  }
}

test('5 launch tools catalog, sync erase_image, 2-stage auto_subtitle, JWS rejection & compliance pages', async () => {
  const db = new MockD1();
  const env = {
    DB: db,
    VOLCENGINE_API_KEY: 'fake-volc-key',
    JWT_SECRET: 'unit-test-secret-0123456789',
    ADMIN_TOKEN: 'secret-admin-tok',
    DAILY_GLOBAL_JOB_LIMIT: '50',
  };

  assert.equal(selectEraseMode('去掉底部字幕'), 'Subtitle');
  assert.equal(inferRegionBoxFromText('去掉全屏滚动水印'), null);

  // Compliance pages & /v1/tools
  const priv = await handleRequest(new Request('https://api.example/privacy'), env);
  assert.equal(priv.status, 200);
  const terms = await handleRequest(new Request('https://api.example/terms'), env);
  assert.equal(terms.status, 200);
  const tools = await (await handleRequest(new Request('https://api.example/v1/tools'), env)).json();
  assert.equal(tools.tools.length, 5);
  assert.deepEqual(
    tools.tools.map((t) => t.id),
    ['erase_watermark', 'enhance_video', 'auto_subtitle', 'portrait_matte', 'erase_image'],
  );

  // Auth (new user receives 20 trial credits = 10s watermark removal)
  const authData = await (
    await handleRequest(
      new Request('https://api.example/v1/auth/anonymous', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ device_id: 'iphone-v4-test' }),
      }),
      env,
    )
  ).json();
  assert.equal(authData.wallet.credits_balance, 20);
  assert.equal(authData.products.length, 3);
  const authHeader = { Authorization: `Bearer ${authData.access_token}`, 'Content-Type': 'application/json' };

  const mockFetch = async (url, init) => {
    const u = String(url);
    if (u.endsWith('/api/v1/tools-sync/erase-image')) {
      const body = JSON.parse(init.body);
      assert.equal(body.standard_scene, 'selected_area_erase');
      return new Response(JSON.stringify({ success: true, result: { image_url: 'https://cdn.volc/erased.png' } }), { status: 200 });
    }
    if (u.endsWith('/api/v1/tools/asr-subtitles')) {
      return new Response(JSON.stringify({ success: true, task_id: 'asr-1' }), { status: 200 });
    }
    if (u.endsWith('/api/v1/tasks/asr-1')) {
      return new Response(
        JSON.stringify({
          status: 'completed',
          result: { subtitles: [{ subtitle_text: '你好世界', start_time: 0.2, end_time: 2.0 }] },
        }),
        { status: 200 },
      );
    }
    if (u.endsWith('/api/v1/tools/add-subtitle-to-video')) {
      const body = JSON.parse(init.body);
      assert.equal(body.subtitles[0].subtitle_text, '你好世界');
      return new Response(JSON.stringify({ success: true, task_id: 'burn-1' }), { status: 200 });
    }
    if (u.endsWith('/api/v1/tasks/burn-1')) {
      return new Response(
        JSON.stringify({ status: 'completed', result: { video_url: 'https://cdn.volc/subtitled.mp4' } }),
        { status: 200 },
      );
    }
    throw new Error('Unexpected fetch: ' + u);
  };

  // Sync Tool 5: erase_image (2 credits)
  const imgJob = await (
    await handleRequest(
      new Request('https://api.example/v1/jobs', {
        method: 'POST',
        headers: authHeader,
        body: JSON.stringify({
          tool_id: 'erase_image',
          object_key: 'mediakit://img-1',
          options: {
            scene: 'selected_area_erase',
            selected_area: { top_left_x: 0.1, top_left_y: 0.1, bottom_right_x: 0.4, bottom_right_y: 0.3 },
          },
        }),
      }),
      env,
      mockFetch,
    )
  ).json();
  assert.equal(imgJob.status, 'completed');
  assert.equal(imgJob.credits_charged, 2);
  assert.equal(imgJob.result_url, 'https://cdn.volc/erased.png');

  // 2-Stage Tool 3: auto_subtitle (4s = 4 credits)
  const subJob = await (
    await handleRequest(
      new Request('https://api.example/v1/jobs', {
        method: 'POST',
        headers: authHeader,
        body: JSON.stringify({ tool_id: 'auto_subtitle', object_key: 'mediakit://vid-1', start: 0, end: 4 }),
      }),
      env,
      mockFetch,
    )
  ).json();
  assert.equal(subJob.status, 'inpainting');
  assert.equal(subJob.credits_charged, 4);

  // Poll 1: ASR completes -> automatically triggers Stage 2 burn
  const p1 = await (await handleRequest(new Request(`https://api.example/v1/jobs/${subJob.id}`, { headers: authHeader }), env, mockFetch)).json();
  assert.equal(p1.status, 'inpainting');
  // Poll 2: Burn completes -> settles
  const p2 = await (await handleRequest(new Request(`https://api.example/v1/jobs/${subJob.id}`, { headers: authHeader }), env, mockFetch)).json();
  assert.equal(p2.status, 'completed');
  assert.equal(p2.result_url, 'https://cdn.volc/subtitled.mp4');

  // Forged IAP JWS without Apple x5c chain MUST be rejected in production!
  const forged = await handleRequest(
    new Request('https://api.example/v1/iap/verify', {
      method: 'POST',
      headers: authHeader,
      body: JSON.stringify({ signed_transaction_info: 'eyJhbGciOiJFUzI1NiJ9.eyJwcm9kdWN0SWQiOiJjb20ubHVvbGloYW8ud2F0ZXJtYXJrbGFiLmNyZWRpdHMuMTAwIn0.ZmFrZQ' }),
    }),
    env,
  );
  assert.equal(forged.status, 400);

  // Account deletion (App Store 5.1.1(v))
  const del = await handleRequest(new Request('https://api.example/v1/me', { method: 'DELETE', headers: authHeader }), env);
  assert.equal(del.status, 200);
});

test('UNLIMITED_BETA_MODE removes credit and 15s video duration caps', async () => {
  const db = new MockD1();
  const env = {
    DB: db,
    VOLCENGINE_API_KEY: 'fake-volc-key',
    JWT_SECRET: 'unit-test-secret-0123456789',
    UNLIMITED_BETA_MODE: 'true',
  };

  const authData = await (
    await handleRequest(
      new Request('https://api.example/v1/auth/anonymous', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ device_id: 'beta-unlimited-iphone' }),
      }),
      env,
    )
  ).json();
  assert.equal(authData.wallet.is_pro, true);
  assert.ok(authData.wallet.credits_balance >= 9999);
  const authHeader = { Authorization: `Bearer ${authData.access_token}`, 'Content-Type': 'application/json' };

  const quote = await (
    await handleRequest(
      new Request('https://api.example/v1/jobs/quote', {
        method: 'POST',
        headers: authHeader,
        body: JSON.stringify({ tool_id: 'erase_watermark', start: 0, end: 185, width: 1080, height: 1920, fps: 60 }),
      }),
      env,
    )
  ).json();
  assert.equal(quote.total_credits, 0);
  assert.equal(quote.sufficient_credits, true);
  assert.equal(quote.max_clip_seconds, 0);

  const mockFetch = async (url) => {
    if (String(url).endsWith('/api/v1/tools/erase-video-subtitle-pro')) {
      return new Response(JSON.stringify({ success: true, task_id: 'long-vid-task' }), { status: 200 });
    }
    throw new Error('Unexpected fetch: ' + url);
  };

  const longJob = await (
    await handleRequest(
      new Request('https://api.example/v1/jobs', {
        method: 'POST',
        headers: authHeader,
        body: JSON.stringify({ tool_id: 'erase_watermark', object_key: 'mediakit://long-1', start: 0, end: 185 }),
      }),
      env,
      mockFetch,
    )
  ).json();
  assert.equal(longJob.status, 'inpainting');
  assert.equal(longJob.credits_charged, 0);
});

test('Email + password register upgrades guest wallet in-place & verifies login', async () => {
  const db = new MockD1();
  const env = {
    DB: db,
    VOLCENGINE_API_KEY: 'fake-volc-key',
    JWT_SECRET: 'unit-test-secret-0123456789',
  };

  // 1. Guest starts with 20 trial credits
  const guest = await (
    await handleRequest(
      new Request('https://api.example/v1/auth/anonymous', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ device_id: 'dev-email-test-1' }),
      }),
      env,
    )
  ).json();
  assert.equal(guest.wallet.is_guest, true);
  assert.equal(guest.wallet.credits_balance, 20);

  // 2. Register with email on same device -> upgrades in-place, keeps 20 credits (no duplicate trial)
  const reg = await (
    await handleRequest(
      new Request('https://api.example/v1/auth/email/register', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ email: 'Tester@Example.com', password: 'password123', device_id: 'dev-email-test-1' }),
      }),
      env,
    )
  ).json();
  assert.equal(reg.wallet.user_id, guest.wallet.user_id);
  assert.equal(reg.wallet.credits_balance, 20);
  assert.equal(reg.wallet.email_linked, true);
  assert.equal(reg.wallet.is_guest, false);

  // 3. Login with wrong password fails (401)
  const badLogin = await handleRequest(
    new Request('https://api.example/v1/auth/email/login', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ email: 'tester@example.com', password: 'wrongpassword' }),
    }),
    env,
  );
  assert.equal(badLogin.status, 401);

  // 4. Login with correct password succeeds
  const okLogin = await (
    await handleRequest(
      new Request('https://api.example/v1/auth/email/login', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ email: 'tester@example.com', password: 'password123' }),
      }),
      env,
    )
  ).json();
  assert.equal(okLogin.wallet.user_id, guest.wallet.user_id);
  assert.equal(okLogin.wallet.email, 'tester@example.com');
});
