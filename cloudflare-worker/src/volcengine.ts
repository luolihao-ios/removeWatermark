import { MAX_CLIP_SECONDS } from './billing.js';

export interface ParsedIntent {
  start: number;
  end: number;
  target: string;
  confidence: number;
  exceeds_limit: boolean;
  explanation: string;
}

export interface EraseBox {
  top_left_x: number;
  top_left_y: number;
  bottom_right_x: number;
  bottom_right_y: number;
}

export interface MediaKitConfig {
  baseUrl: string;
  apiKey: string;
  modelVersion: string;
  outputEncodeMode: string;
}

export interface ArkConfig {
  baseUrl: string;
  apiKey: string;
  llmModel: string;
}

function parseTimestampToken(token: string): number | null {
  const clean = token.trim();
  if (clean.includes(':')) {
    const parts = clean.split(':').map((p) => Number(p));
    if (parts.some((n) => Number.isNaN(n))) return null;
    if (parts.length === 2) return parts[0] * 60 + parts[1];
    if (parts.length === 3) return parts[0] * 3600 + parts[1] * 60 + parts[2];
    return null;
  }
  const n = Number(clean);
  return Number.isFinite(n) ? n : null;
}

export function inferRegionBoxFromText(text: string, tapX?: number | null, tapY?: number | null): EraseBox[] | null {
  if (typeof tapX === 'number' && typeof tapY === 'number' && Number.isFinite(tapX) && Number.isFinite(tapY)) {
    const halfW = 0.22;
    const halfH = 0.14;
    const x1 = Math.round(Math.max(0, Math.min(0.95, tapX - halfW)) * 10000) / 10000;
    const y1 = Math.round(Math.max(0, Math.min(0.95, tapY - halfH)) * 10000) / 10000;
    const x2 = Math.round(Math.min(1, Math.max(x1 + 0.05, tapX + halfW)) * 10000) / 10000;
    const y2 = Math.round(Math.min(1, Math.max(y1 + 0.05, tapY + halfH)) * 10000) / 10000;
    return [{ top_left_x: x1, top_left_y: y1, bottom_right_x: x2, bottom_right_y: y2 }];
  }
  const lowered = text.toLowerCase();
  // 如果提到滚动/飘动/全屏，不要限制局部框
  if (/滚动|飘动|移动|跳动|全屏|满屏|scrolling|moving|floating/.test(lowered)) {
    return null;
  }
  if (/左上角|左上|top.?left/.test(lowered)) {
    return [{ top_left_x: 0.0, top_left_y: 0.0, bottom_right_x: 0.5, bottom_right_y: 0.22 }];
  }
  if (/右上角|右上|top.?right/.test(lowered)) {
    return [{ top_left_x: 0.5, top_left_y: 0.0, bottom_right_x: 1.0, bottom_right_y: 0.22 }];
  }
  if (/左下角|左下|bottom.?left/.test(lowered)) {
    return [{ top_left_x: 0.0, top_left_y: 0.78, bottom_right_x: 0.5, bottom_right_y: 1.0 }];
  }
  if (/右下角|右下|bottom.?right/.test(lowered)) {
    return [{ top_left_x: 0.5, top_left_y: 0.78, bottom_right_x: 1.0, bottom_right_y: 1.0 }];
  }
  return null;
}

export function selectEraseMode(target: string): 'Subtitle' | 'Text' {
  const lowered = target.toLowerCase();
  if (
    (lowered.includes('subtitle') || lowered.includes('字幕')) &&
    !/(watermark|logo|corner|水印|台标|角标|滚动|全屏|文字|text|top.?left|top.?right|左上|右上)/.test(lowered)
  ) {
    return 'Subtitle';
  }
  return 'Text';
}

export function fallbackParseIntent(
  prompt: string,
  videoDuration: number,
  currentPosition = 0,
  tapX?: number | null,
  tapY?: number | null,
): ParsedIntent {
  const duration = Math.max(0.2, Number(videoDuration) || 5.0);
  const pos = Math.max(0, Math.min(currentPosition || 0, Math.max(0, duration - 0.5)));

  let start: number | null = null;
  let end: number | null = null;

  // Also recognize Chinese numerals in fallback (e.g. "前四秒" / "第两秒到第五秒")
  const zhNums: Record<string, string> = { 零: '0', 一: '1', 二: '2', 两: '2', 三: '3', 四: '4', 五: '5', 六: '6', 七: '7', 八: '8', 九: '9', 十: '10' };
  const normalizedPrompt = prompt.replace(/[零一二两三四五六七八九十]/g, (ch) => zhNums[ch] ?? ch);

  const rangeMatch = normalizedPrompt.match(
    /(?:第\s*)?(\d+(?::\d{1,2})?(?:\.\d+)?)\s*(?:秒|s|sec)?\s*(?:到|至|-|~|to)\s*(?:第\s*)?(\d+(?::\d{1,2})?(?:\.\d+)?)\s*(?:秒|s|sec)?/i,
  );
  if (rangeMatch) {
    const sVal = parseTimestampToken(rangeMatch[1]);
    const eVal = parseTimestampToken(rangeMatch[2]);
    if (sVal !== null && eVal !== null && eVal > sVal) {
      start = sVal;
      end = eVal;
    }
  }

  if (start === null) {
    const firstMatch = normalizedPrompt.match(/(?:前|first)\s*(\d+(?:\.\d+)?)\s*(?:秒|s|sec)?/i);
    if (firstMatch) {
      start = 0;
      end = Number(firstMatch[1]);
    }
  }

  if (start === null) {
    const lastMatch = normalizedPrompt.match(/(?:最后|后|last)\s*(\d+(?:\.\d+)?)\s*(?:秒|s|sec)?/i);
    if (lastMatch) {
      const span = Number(lastMatch[1]);
      end = duration;
      start = Math.max(0, duration - span);
    }
  }

  if (start === null && /全程|整段|整个视频|all|entire|whole/i.test(prompt)) {
    start = 0;
    end = duration;
  }

  if (start === null || end === null) {
    start = Math.round(pos * 100) / 100;
    end = Math.round(Math.min(duration, start + 5.0) * 100) / 100;
    if (end - start < 0.5) {
      start = Math.max(0, Math.round((duration - Math.min(duration, 5.0)) * 100) / 100);
      end = Math.round(duration * 100) / 100;
    }
  }

  start = Math.round(Math.max(0, Math.min(start, duration)) * 100) / 100;
  end = Math.round(Math.max(Math.min(duration, start + 0.5), Math.min(end, duration)) * 100) / 100;
  const exceeds = end - start > MAX_CLIP_SECONDS;

  let target = prompt.trim() || '文字水印或字幕';
  if (typeof tapX === 'number' && typeof tapY === 'number') {
    target = `${target} (${tapX.toFixed(2)}, ${tapY.toFixed(2)})`;
  }

  const explanation =
    `已解析时间段 ${start.toFixed(1)}s ~ ${end.toFixed(1)}s（${(end - start).toFixed(1)}s），目标：${target}` +
    (exceeds ? `；超过单次 ${Math.trunc(MAX_CLIP_SECONDS)} 秒上限，请缩减区间` : '');

  return {
    start,
    end,
    target,
    confidence: rangeMatch ? 0.88 : 0.78,
    exceeds_limit: exceeds,
    explanation,
  };
}

export async function parseIntentWithDoubao(
  prompt: string,
  videoDuration: number,
  currentPosition: number,
  ark: ArkConfig,
  tapX?: number | null,
  tapY?: number | null,
  fetchFn: typeof fetch = fetch,
): Promise<ParsedIntent> {
  if (!ark.apiKey) {
    return fallbackParseIntent(prompt, videoDuration, currentPosition, tapX, tapY);
  }

  const tools = [
    {
      type: 'function',
      function: {
        name: 'extract_video_removal_intent',
        description: 'Extract clip start/end seconds and removal target description for AI MediaKit v5 video text/watermark erasure.',
        parameters: {
          type: 'object',
          properties: {
            start: { type: 'number', description: 'Clip start time in seconds (>= 0)' },
            end: { type: 'number', description: 'Clip end time in seconds (<= video_duration)' },
            target: {
              type: 'string',
              description: 'Concise Chinese description preserving whether it is subtitle/watermark/scrolling text and any corner location (左上角/右上角/左下角/右下角/底部/全屏)',
            },
            explanation: { type: 'string', description: 'Short friendly Chinese confirmation shown to user' },
          },
          required: ['start', 'end', 'target'],
        },
      },
    },
  ];

  const userCtx =
    `视频总长 ${videoDuration.toFixed(2)} 秒，用户当前播放位置 ${currentPosition.toFixed(2)} 秒。` +
    (typeof tapX === 'number' && typeof tapY === 'number'
      ? ` 用户在画面上点击了归一化坐标 (${tapX.toFixed(2)}, ${tapY.toFixed(2)})。`
      : '') +
    ` 如果用户未说具体秒数且视频超过5秒，默认从当前位置截取最多5秒；若视频不超过15秒且用户说“全程/全部/去水印”，则取0到总时长。用户指令：${prompt}`;

  try {
    const resp = await fetchFn(`${ark.baseUrl.replace(/\/$/, '')}/chat/completions`, {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${ark.apiKey}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify({
        model: ark.llmModel,
        thinking: { type: 'disabled' },
        messages: [
          {
            role: 'system',
            content: '你是净帧 AI 视频去水印助手的意图解析器，必须通过调用 extract_video_removal_intent 函数返回精准的时间区间与目标描述。',
          },
          { role: 'user', content: userCtx },
        ],
        tools,
        tool_choice: { type: 'function', function: { name: 'extract_video_removal_intent' } },
      }),
    });

    if (!resp.ok) {
      const errText = await resp.text().catch(() => '');
      console.warn('Doubao Ark non-OK:', resp.status, errText.slice(0, 200));
      return fallbackParseIntent(prompt, videoDuration, currentPosition, tapX, tapY);
    }
    const data = (await resp.json()) as {
      choices?: Array<{ message?: { tool_calls?: Array<{ function?: { arguments?: string } }> } }>;
    };
    const argStr = data.choices?.[0]?.message?.tool_calls?.[0]?.function?.arguments;
    if (!argStr) {
      console.warn('Doubao Ark missing tool_calls:', JSON.stringify(data).slice(0, 200));
      return fallbackParseIntent(prompt, videoDuration, currentPosition, tapX, tapY);
    }
    const args = JSON.parse(argStr) as { start: number; end: number; target: string; explanation?: string };
    const start = Math.round(Math.max(0, Math.min(Number(args.start) || 0, videoDuration)) * 100) / 100;
    const end =
      Math.round(Math.max(Math.min(videoDuration, start + 0.5), Math.min(Number(args.end) || videoDuration, videoDuration)) * 100) / 100;
    const exceeds = end - start > MAX_CLIP_SECONDS;
    const target = String(args.target || prompt).trim() || '文字水印或字幕';
    const explanation =
      String(args.explanation || `豆包 AI 已解析 ${start.toFixed(1)}s ~ ${end.toFixed(1)}s，目标：${target}`) +
      (exceeds ? `（超过单次 ${Math.trunc(MAX_CLIP_SECONDS)} 秒上限，请缩减区间）` : '');

    return {
      start,
      end,
      target,
      confidence: 0.96,
      exceeds_limit: exceeds,
      explanation,
    };
  } catch (err) {
    console.warn('Doubao Ark exception:', err instanceof Error ? err.message : String(err));
    return fallbackParseIntent(prompt, videoDuration, currentPosition, tapX, tapY);
  }
}

function mediaKitHeaders(apiKey: string): Record<string, string> {
  return {
    Authorization: `Bearer ${apiKey}`,
    'Content-Type': 'application/json',
    Accept: 'application/json',
    'X-Amk-Cli-Runtime': 'jingzhen-worker',
    'X-Amk-Task-Source': 'cli',
  };
}

function extractMediaKitError(payload: Record<string, unknown>): string | null {
  const err = payload.error;
  if (err) {
    if (typeof err === 'object' && err !== null) {
      const obj = err as Record<string, unknown>;
      return String(obj.message || obj.code || JSON.stringify(obj));
    }
    return String(err);
  }
  if (payload.success === false) {
    return String(payload.message || JSON.stringify(payload));
  }
  return null;
}

export async function requestMediaKitUploadUrl(
  cfg: MediaKitConfig,
  fetchFn: typeof fetch = fetch,
): Promise<{ fileId: string; uploadUrl: string }> {
  if (!cfg.apiKey) {
    throw new Error('服务端未配置 VOLCENGINE_API_KEY');
  }
  const resp = await fetchFn(`${cfg.baseUrl.replace(/\/$/, '')}/api/v1/tools-sync/request-media-upload-url`, {
    method: 'POST',
    headers: mediaKitHeaders(cfg.apiKey),
    body: JSON.stringify({ tool_name: 'erase-video-subtitle-pro' }),
  });
  const payload = (await resp.json()) as Record<string, unknown>;
  if (!resp.ok) {
    throw new Error(`AI MediaKit 申请上传地址失败（HTTP ${resp.status}）：${extractMediaKitError(payload) || ''}`);
  }
  const err = extractMediaKitError(payload);
  if (err) {
    throw new Error(`AI MediaKit 申请上传地址失败：${err}`);
  }
  const result = (payload.result || payload.data || payload) as Record<string, unknown>;
  const fileId = String(result.file_id || '').trim();
  const uploadUrl = String(result.upload_url || '').trim();
  if (!fileId || !uploadUrl) {
    throw new Error('AI MediaKit 上传地址响应缺少 file_id 或 upload_url');
  }
  return { fileId, uploadUrl };
}

export async function submitMediaKitErase(
  cfg: MediaKitConfig,
  params: {
    videoUrl: string;
    target: string;
    tapX?: number | null;
    tapY?: number | null;
  },
  fetchFn: typeof fetch = fetch,
): Promise<{ taskId: string; mode: 'Subtitle' | 'Text' }> {
  if (!cfg.apiKey) {
    throw new Error('服务端未配置 VOLCENGINE_API_KEY');
  }
  const mode = selectEraseMode(params.target);
  const boxes = inferRegionBoxFromText(params.target, params.tapX, params.tapY);

  const body: Record<string, unknown> = {
    video_url: params.videoUrl,
    mode,
    model_version: cfg.modelVersion || 'v5',
    output_encode_mode: cfg.outputEncodeMode || 'Quality',
  };
  if (boxes && boxes.length > 0) {
    body.erase_ratio_location = boxes;
  }

  const resp = await fetchFn(`${cfg.baseUrl.replace(/\/$/, '')}/api/v1/tools/erase-video-subtitle-pro`, {
    method: 'POST',
    headers: mediaKitHeaders(cfg.apiKey),
    body: JSON.stringify(body),
  });
  const payload = (await resp.json()) as Record<string, unknown>;
  if (!resp.ok) {
    throw new Error(`AI MediaKit 提交擦除失败（HTTP ${resp.status}）：${extractMediaKitError(payload) || ''}`);
  }
  const err = extractMediaKitError(payload);
  if (err) {
    throw new Error(`AI MediaKit 提交擦除失败：${err}`);
  }
  const result = (payload.result || payload.data || {}) as Record<string, unknown>;
  const taskId = String(payload.task_id || result.task_id || payload.id || '').trim();
  if (!taskId) {
    throw new Error('AI MediaKit 未返回 task_id');
  }
  return { taskId, mode };
}

export interface MediaKitTaskStatus {
  status: 'running' | 'completed' | 'failed';
  rawStatus: string;
  videoUrl: string | null;
  errorMessage: string | null;
}

export async function queryMediaKitTask(
  cfg: MediaKitConfig,
  taskId: string,
  fetchFn: typeof fetch = fetch,
): Promise<MediaKitTaskStatus> {
  const resp = await fetchFn(`${cfg.baseUrl.replace(/\/$/, '')}/api/v1/tasks/${encodeURIComponent(taskId)}`, {
    method: 'GET',
    headers: mediaKitHeaders(cfg.apiKey),
  });
  const payload = (await resp.json()) as Record<string, unknown>;
  if (!resp.ok) {
    throw new Error(`查询 AI MediaKit 任务失败（HTTP ${resp.status}）：${extractMediaKitError(payload) || ''}`);
  }
  const result = (payload.result || payload.data || {}) as Record<string, unknown>;
  const rawStatus = String(payload.status || result.status || '').trim().toLowerCase();

  if (rawStatus === 'completed' || rawStatus === 'succeeded' || rawStatus === 'success' || rawStatus === 'finished') {
    const videoUrl = String(payload.video_url || result.video_url || result.output_url || '').trim() || null;
    if (!videoUrl) {
      return {
        status: 'failed',
        rawStatus,
        videoUrl: null,
        errorMessage: 'AI MediaKit 任务完成但未返回视频地址',
      };
    }
    return { status: 'completed', rawStatus, videoUrl, errorMessage: null };
  }
  if (rawStatus === 'failed' || rawStatus === 'canceled' || rawStatus === 'cancelled' || rawStatus === 'error') {
    return {
      status: 'failed',
      rawStatus,
      videoUrl: null,
      errorMessage: extractMediaKitError(payload) || `云端擦除任务失败（${rawStatus}）`,
    };
  }
  return { status: 'running', rawStatus: rawStatus || 'running', videoUrl: null, errorMessage: null };
}
