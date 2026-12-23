export const PRIVACY_HTML = `<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width,initial-scale=1" />
  <title>净帧 · 隐私政策</title>
  <style>
    body { font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", sans-serif; max-width: 760px; margin: 32px auto; padding: 0 20px; line-height: 1.7; color: #1d1d1f; }
    h1 { font-size: 24px; } h2 { font-size: 18px; margin-top: 24px; } p, li { font-size: 15px; color: #3a3a3c; }
  </style>
</head>
<body>
  <h1>净帧（JingZhen）隐私政策</h1>
  <p>最后更新日期：2026 年 12 月 17 日</p>
  <h2>1. 我们收集哪些信息</h2>
  <ul>
    <li><strong>账号与设备标识</strong>：当您匿名体验时，仅使用保存在本机 Keychain 的随机设备标识发放一次新机试用点数；当您使用「通过 Apple 登录」时，仅存储 Apple 提供的匿名唯一标识（sub）与可选邮箱，用于跨设备/网页端同步积分与订阅权益。</li>
    <li><strong>音视频与图片素材</strong>：您选择的视频切片或图片仅用于执行您主动发起的 AI 消除、画质增强、字幕识别或人像抠图任务，通过加密 HTTPS 传输至云端处理引擎，临时结果链接 24 小时后自动失效，我们不会将您的素材用于模型训练或公开展示。</li>
    <li><strong>内购与交易记录</strong>：Apple StoreKit 2 交易凭证仅用于验证并向您的账号发放对应积分或会员权益。</li>
  </ul>
  <h2>2. 账号删除与数据清除</h2>
  <p>您可随时在 App「设置 → 注销账号并清除数据」中一键永久删除服务端账号、积分流水与任务记录。</p>
  <h2>3. 联系我们</h2>
  <p>如有隐私相关疑问，请发送邮件至：luolihao1234@gmail.com</p>
</body>
</html>`;

export const TERMS_HTML = `<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width,initial-scale=1" />
  <title>净帧 · 用户协议与订阅说明</title>
  <style>
    body { font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", sans-serif; max-width: 760px; margin: 32px auto; padding: 0 20px; line-height: 1.7; color: #1d1d1f; }
    h1 { font-size: 24px; } h2 { font-size: 18px; margin-top: 24px; } p, li { font-size: 15px; color: #3a3a3c; }
  </style>
</head>
<body>
  <h1>净帧（JingZhen）用户服务协议</h1>
  <p>最后更新日期：2026 年 12 月 17 日</p>
  <h2>1. 合法使用承诺</h2>
  <p>您应保证上传处理的视频与图片素材为您合法拥有或已获授权的内容，不得用于侵犯他人版权、肖像权或其他违法违规用途。</p>
  <h2>2. 算力点数与自动续费订阅说明</h2>
  <ul>
    <li>云端 AI 处理按视频切片时长或图片张数扣除对应算力点数；若云端任务因异常失败，系统将自动 100% 全额退还冻结的点数。</li>
    <li>Pro 会员订阅（连续包周 / 包月 / 包年）通过您的 Apple ID 账户扣款；订阅会在当前周期结束前 24 小时自动续费，您可随时在 iPhone「设置 → Apple ID → 订阅」中取消。</li>
    <li>消耗型算力加油包（100 点 / 500 点）永久有效，跨设备登录同一 Apple 账号自动同步。</li>
  </ul>
  <h2>3. 联系方式</h2>
  <p>客服与反馈邮箱：luolihao1234@gmail.com</p>
</body>
</html>`;

export const ADMIN_HTML = `<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width,initial-scale=1" />
  <title>净帧 · 老板数据看板</title>
  <style>
    body { font-family: -apple-system, BlinkMacSystemFont, "PingFang SC", sans-serif; background: #0f172a; color: #e2e8f0; margin: 0; padding: 24px; }
    .wrap { max-width: 980px; margin: 0 auto; }
    .card { background: #1e293b; border: 1px solid #334155; border-radius: 14px; padding: 18px; margin-bottom: 16px; }
    .grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(180px, 1fr)); gap: 12px; }
    .metric { font-size: 28px; font-weight: 700; color: #38bdf8; margin-top: 6px; }
    .label { font-size: 13px; color: #94a3b8; }
    input, button { padding: 8px 12px; border-radius: 8px; border: 1px solid #475569; background: #0f172a; color: #fff; font-size: 14px; }
    button { background: #0ea5e9; border: none; cursor: pointer; font-weight: 600; }
    button:hover { background: #0284c7; }
    table { width: 100%; border-collapse: collapse; font-size: 13px; margin-top: 10px; }
    th, td { text-align: left; padding: 8px; border-bottom: 1px solid #334155; }
    .row { display: flex; gap: 8px; flex-wrap: wrap; align-items: center; }
  </style>
</head>
<body>
  <div class="wrap">
    <h2>净帧 AI 工坊 · 老板经营看板</h2>
    <div class="card row">
      <input id="token" type="password" placeholder="输入 ADMIN_TOKEN" style="flex:1;min-width:220px" />
      <button onclick="loadStats()">登录并刷新</button>
    </div>
    <div id="content" style="display:none">
      <div class="grid" id="metrics"></div>
      <div class="card">
        <h3>快捷运营操作</h3>
        <div class="row" style="margin-bottom:10px">
          <input id="grantUser" placeholder="user_id（从下方列表复制）" style="min-width:200px" />
          <input id="grantDelta" type="number" value="50" style="width:90px" />
          <button onclick="grantCredits()">手动加/减积分</button>
        </div>
        <div class="row">
          <span class="label">每日全站任务上限：</span>
          <input id="dailyCap" type="number" style="width:100px" />
          <button onclick="updateCap()">更新熔断上限</button>
        </div>
      </div>
      <div class="card">
        <h3>最近 20 条云端任务</h3>
        <table id="jobsTable"><thead><tr><th>时间</th><th>工具</th><th>状态</th><th>时长/点</th><th>用户</th><th>错误</th></tr></thead><tbody></tbody></table>
      </div>
      <div class="card">
        <h3>最近 20 个用户</h3>
        <table id="usersTable"><thead><tr><th>账号 / 设备标识</th><th>身份类型</th><th>剩余积分</th><th>创建时间</th><th>快捷操作</th></tr></thead><tbody></tbody></table>
      </div>
    </div>
  </div>
  <script>
    const saved = localStorage.getItem('jz_admin_tok') || '';
    document.getElementById('token').value = saved;
    if (saved) loadStats();
    function authHeaders() {
      const t = document.getElementById('token').value.trim();
      localStorage.setItem('jz_admin_tok', t);
      return { 'Authorization': 'Bearer ' + t, 'Content-Type': 'application/json' };
    }
    function fmtAccount(u) {
      if (u.email) return u.email;
      if (u.apple_sub) return 'Apple (' + String(u.apple_sub).slice(0, 10) + '…)';
      if (u.device_id) return '游客设备 (' + String(u.device_id).slice(0, 14) + '…)';
      return u.user_id || '-';
    }
    function fmtType(u) {
      if (u.apple_sub && u.email_linked) return 'Apple + 邮箱';
      if (u.apple_sub) return 'Apple ID';
      if (u.email_linked) return '邮箱密码';
      return 'iPhone 游客';
    }
    function pickUser(uid) {
      document.getElementById('grantUser').value = uid;
      document.getElementById('grantUser').scrollIntoView({ behavior: 'smooth', block: 'center' });
    }
    async function loadStats() {
      const r = await fetch('/admin/api/stats', { headers: authHeaders() });
      if (!r.ok) { alert('鉴权失败：' + r.status); return; }
      const d = await r.json();
      document.getElementById('content').style.display = 'block';
      document.getElementById('dailyCap').value = d.daily_job_limit;
      const cards = [
        ['总用户数', d.total_users],
        ['Apple / 邮箱注册', (d.apple_users || 0) + ' / ' + (d.email_users || 0)],
        ['纯游客设备', d.guest_users || 0],
        ['今日任务 / 上限', d.today_jobs + ' / ' + d.daily_job_limit],
        ['累计完成 / 失败', d.completed_jobs + ' / ' + d.failed_jobs],
        ['估算火山成本 (¥)', '¥' + d.estimated_volc_rmb.toFixed(2)],
        ['累计内购订单 ($)', '$' + d.total_iap_usd.toFixed(2)],
      ];
      document.getElementById('metrics').innerHTML = cards.map(([k,v]) => '<div class="card"><div class="label">'+k+'</div><div class="metric">'+v+'</div></div>').join('');
      document.querySelector('#jobsTable tbody').innerHTML = d.recent_jobs.map(j =>
        '<tr><td>'+j.created_at.slice(5,16)+'</td><td>'+j.tool_id+'</td><td>'+j.status+'</td><td>'+(j.end_sec-j.start_sec).toFixed(1)+'s / '+j.credits_charged+'点</td><td>'+fmtAccount(j)+'</td><td>'+(j.error_message||'')+'</td></tr>'
      ).join('');
      document.querySelector('#usersTable tbody').innerHTML = d.recent_users.map(u =>
        '<tr><td>'+fmtAccount(u)+'</td><td>'+fmtType(u)+'</td><td>'+u.credits_balance+'</td><td>'+u.created_at.slice(5,16)+'</td><td><button data-uid="'+u.user_id+'" onclick="pickUser(this.dataset.uid)" style="padding:4px 10px;font-size:12px;">选中调分</button></td></tr>'
      ).join('');
    }
    async function grantCredits() {
      const user_id = document.getElementById('grantUser').value.trim();
      const delta = Number(document.getElementById('grantDelta').value);
      const r = await fetch('/admin/api/credits', { method: 'POST', headers: authHeaders(), body: JSON.stringify({ user_id, delta }) });
      alert(r.ok ? '已更新积分' : ('失败：' + await r.text()));
      if (r.ok) loadStats();
    }
    async function updateCap() {
      const daily_job_limit = Number(document.getElementById('dailyCap').value);
      const r = await fetch('/admin/api/settings', { method: 'POST', headers: authHeaders(), body: JSON.stringify({ daily_job_limit }) });
      alert(r.ok ? '已更新每日上限' : ('失败：' + await r.text()));
      if (r.ok) loadStats();
    }
  </script>
</body>
</html>`;
