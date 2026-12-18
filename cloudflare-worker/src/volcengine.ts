import { MAX_CLIP_SECONDS } from './billing.js';
import { ToolId } from './tools.js';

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

export interface SubtitleCue {
  subtitle_text: string;
  start_time: number;
  end_time: number;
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
  unlimitedBeta = false,
): ParsedIntent {
  const duration = Math.max(0.2, Number(videoDuration) || 5.0);
  const pos = Math.max(0, Math.min(currentPosition || 0, Math.max(0, duration - 0.5)));

  let start: number | null = null;
  let end: number | null = null;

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
    if (unlimitedBeta) {
      start = 0;
      end = Math.round(duration * 100) / 100;
    } else {
      start = Math.round(pos * 100) / 100;
      end = Math.round(Math.min(duration, start + 5.0) * 100) / 100;
      if (end - start < 0.5) {
        start = Math.max(0, Math.round((duration - Math.min(duration, 5.0)) * 100) / 100);
        end = Math.round(duration * 100) / 100;
      }
    }
  }

  start = Math.round(Math.max(0, Math.min(start, duration)) * 100) / 100;
  end = Math.round(Math.max(Math.min(duration, start + 0.5), Math.min(end, duration)) * 100) / 100;
  const exceeds = unlimitedBeta ? false : end - start > MAX_CLIP_SECONDS;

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
  unlimitedBeta = false,
): Promise<ParsedIntent> {
  if (!ark.apiKey) {
    return fallbackParseIntent(prompt, videoDuration, currentPosition, tapX, tapY, unlimitedBeta);
  }

  const tools = [
    {
      type: 'function',
      function: {
        name: 'extract_video_removal_intent',
        description: 'Extract clip start/end seconds and target description for AI MediaKit video editing.',
        parameters: {
          type: 'object',
          properties: {
            start: { type: 'number', description: 'Clip start time in seconds (>= 0)' },
            end: { type: 'number', description: 'Clip end time in seconds (<= video_duration)' },
            target: {
              type: 'string',
              description: 'Concise Chinese target description preserving corner location if specified',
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
    (unlimitedBeta
      ? ` 当前为不限时测试版：如果用户未说具体秒数或说“全程/全部”，请直接取 0 到视频总时长 ${videoDuration.toFixed(2)} 秒。用户指令：${prompt}`
      : ` 如果用户未说具体秒数且视频超过5秒，默认从当前位置截取最多5秒；若视频不超过15秒且用户说“全程/全部”，则取0到总时长。用户指令：${prompt}`);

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
            content: '你是净帧 AI 视频工坊的意图解析器，必须通过调用 extract_video_removal_intent 函数返回精准的时间区间与目标描述。',
          },
          { role: 'user', content: userCtx },
        ],
        tools,
        tool_choice: { type: 'function', function: { name: 'extract_video_removal_intent' } },
      }),
    });

    if (!resp.ok) {
      return fallbackParseIntent(prompt, videoDuration, currentPosition, tapX, tapY, unlimitedBeta);
    }
    const data = (await resp.json()) as {
      choices?: Array<{ message?: { tool_calls?: Array<{ function?: { arguments?: string } }> } }>;
    };
    const argStr = data.choices?.[0]?.message?.tool_calls?.[0]?.function?.arguments;
    if (!argStr) {
      return fallbackParseIntent(prompt, videoDuration, currentPosition, tapX, tapY, unlimitedBeta);
    }
    const args = JSON.parse(argStr) as { start: number; end: number; target: string; explanation?: string };
    const start = Math.round(Math.max(0, Math.min(Number(args.start) || 0, videoDuration)) * 100) / 100;
    const end =
      Math.round(Math.max(Math.min(videoDuration, start + 0.5), Math.min(Number(args.end) || videoDuration, videoDuration)) * 100) / 100;
    const exceeds = unlimitedBeta ? false : end - start > MAX_CLIP_SECONDS;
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
  } catch {
    return fallbackParseIntent(prompt, videoDuration, currentPosition, tapX, tapY, unlimitedBeta);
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
  toolName = 'erase-video-subtitle-pro',
  fetchFn: typeof fetch = fetch,
): Promise<{ fileId: string; uploadUrl: string }> {
  if (!cfg.apiKey) {
    throw new Error('服务端未配置 VOLCENGINE_API_KEY');
  }
  const resp = await fetchFn(`${cfg.baseUrl.replace(/\/$/, '')}/api/v1/tools-sync/request-media-upload-url`, {
    method: 'POST',
    headers: mediaKitHeaders(cfg.apiKey),
    body: JSON.stringify({ tool_name: toolName }),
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

export interface ToolSubmitResult {
  isSyncCompleted: boolean;
  taskId: string | null;
  resultUrl: string | null;
  stageMessage: string;
}

export async function submitMediaKitTool(
  cfg: MediaKitConfig,
  toolId: ToolId,
  params: {
    mediaUrl: string;
    target: string;
    resolutionTier?: string;
    tapX?: number | null;
    tapY?: number | null;
    options?: Record<string, unknown>;
  },
  fetchFn: typeof fetch = fetch,
): Promise<ToolSubmitResult> {
  if (!cfg.apiKey) {
    throw new Error('服务端未配置 VOLCENGINE_API_KEY');
  }
  const base = cfg.baseUrl.replace(/\/$/, '');
  const opts = params.options || {};

  // Tool 5: erase_image (SYNC!)
  if (toolId === 'erase_image') {
    const rawScene = String(opts.scene || '').trim();
    const area = opts.selected_area as EraseBox | undefined;
    const standardScene =
      rawScene === 'full_screen_icon_erase' || rawScene === 'full_screen_text_erase' || rawScene === 'selected_area_erase'
        ? rawScene
        : area
          ? 'selected_area_erase'
          : 'full_screen_text_erase';

    const body: Record<string, unknown> = {
      image_url: params.mediaUrl,
      tool_version: 'standard',
      standard_scene: standardScene,
      output_format: 'png',
    };
    if (standardScene === 'selected_area_erase' && area) {
      body.selected_area = area;
    }

    const resp = await fetchFn(`${base}/api/v1/tools-sync/erase-image`, {
      method: 'POST',
      headers: mediaKitHeaders(cfg.apiKey),
      body: JSON.stringify(body),
    });
    const payload = (await resp.json()) as Record<string, unknown>;
    if (!resp.ok) {
      throw new Error(`图片消除失败（HTTP ${resp.status}）：${extractMediaKitError(payload) || ''}`);
    }
    const err = extractMediaKitError(payload);
    if (err) throw new Error(`图片消除失败：${err}`);
    const resObj = (payload.result || payload.data || payload) as Record<string, unknown>;
    const imageUrl = String(resObj.image_url || payload.image_url || '').trim();
    if (!imageUrl) throw new Error('图片消除未返回结果地址');
    return {
      isSyncCompleted: true,
      taskId: String(payload.task_id || ''),
      resultUrl: imageUrl,
      stageMessage: '火山引擎 AI 图片无痕消除完成',
    };
  }

  let endpointPath = '/api/v1/tools/erase-video-subtitle-pro';
  let body: Record<string, unknown> = {};
  let stageMessage = '火山引擎 AI MediaKit 正在处理…';

  if (toolId === 'erase_watermark') {
    const mode = selectEraseMode(params.target);
    const boxes = inferRegionBoxFromText(params.target, params.tapX, params.tapY);
    endpointPath = '/api/v1/tools/erase-video-subtitle-pro';
    body = {
      video_url: params.mediaUrl,
      mode,
      model_version: cfg.modelVersion || 'v5',
      output_encode_mode: cfg.outputEncodeMode || 'Quality',
    };
    if (boxes && boxes.length > 0) body.erase_ratio_location = boxes;
    stageMessage = `火山引擎 AI MediaKit v5（${mode}）正在识别并无痕重绘…`;
  } else if (toolId === 'enhance_video') {
    endpointPath = '/api/v1/tools/enhance-video';
    const style = opts.enhance_style === 'natural' ? 'natural' : 'hd';
    const scene = typeof opts.scene === 'string' && ['common', 'ugc', 'short_series', 'aigc', 'old_film'].includes(opts.scene)
      ? opts.scene
      : 'common';
    body = {
      video_url: params.mediaUrl,
      tool_version: 'standard',
      enhance_style: style,
      scene,
      bitrate_level: 'high',
      resolution: params.resolutionTier === '4k' ? '4k' : '1080p',
    };
    stageMessage = '火山引擎 AI 正在进行超清画质增强与去噪锐化…';
  } else if (toolId === 'auto_subtitle') {
    endpointPath = '/api/v1/tools/asr-subtitles';
    body = {
      video_url: params.mediaUrl,
    };
    if (typeof opts.language === 'string' && opts.language) {
      body.language = opts.language;
    }
    stageMessage = '第 1/2 步：火山引擎 ASR 正在精准识别语音时间轴…';
  } else if (toolId === 'portrait_matte') {
    endpointPath = '/api/v1/tools/matte-portrait-video';
    const bg = typeof opts.background_color === 'string' && ['green', 'white', 'black'].includes(opts.background_color)
      ? opts.background_color
      : 'green';
    body = {
      video_url: params.mediaUrl,
      format: 'MP4',
      background_color: bg,
    };
    stageMessage = '火山引擎 AI 正在逐帧精准抠出人像并合成背景…';
  }

  const resp = await fetchFn(`${base}${endpointPath}`, {
    method: 'POST',
    headers: mediaKitHeaders(cfg.apiKey),
    body: JSON.stringify(body),
  });
  const payload = (await resp.json()) as Record<string, unknown>;
  if (!resp.ok) {
    throw new Error(`AI MediaKit 提交失败（HTTP ${resp.status}）：${extractMediaKitError(payload) || ''}`);
  }
  const err = extractMediaKitError(payload);
  if (err) {
    throw new Error(`AI MediaKit 提交失败：${err}`);
  }
  const result = (payload.result || payload.data || {}) as Record<string, unknown>;
  const taskId = String(payload.task_id || result.task_id || payload.id || '').trim();
  if (!taskId) {
    throw new Error('AI MediaKit 未返回 task_id');
  }
  return {
    isSyncCompleted: false,
    taskId,
    resultUrl: null,
    stageMessage,
  };
}

export async function submitBurnSubtitles(
  cfg: MediaKitConfig,
  videoUrl: string,
  subtitles: SubtitleCue[],
  options: Record<string, unknown> = {},
  fetchFn: typeof fetch = fetch,
): Promise<string> {
  const base = cfg.baseUrl.replace(/\/$/, '');
  const cleanSubs = subtitles
    .filter((s) => s && typeof s.subtitle_text === 'string' && s.subtitle_text.trim().length > 0 && s.end_time > s.start_time)
    .map((s) => ({
      subtitle_text: s.subtitle_text.trim(),
      start_time: Number(s.start_time),
      end_time: Number(s.end_time),
    }));
  if (cleanSubs.length === 0) {
    throw new Error('未在视频中识别到有效人声对白，无法生成字幕');
  }

  const pos =
    typeof options.subtitle_pos_preset === 'string' &&
    ['bottom_center', 'top_center', 'center', 'lower_third'].includes(options.subtitle_pos_preset)
      ? options.subtitle_pos_preset
      : 'bottom_center';
  const fontType =
    typeof options.subtitle_font_type === 'string' &&
    ['sy_black', 'pm_zhengdao', 'zhanku_kuaile'].includes(options.subtitle_font_type)
      ? options.subtitle_font_type
      : 'sy_black';

  const resp = await fetchFn(`${base}/api/v1/tools/add-subtitle-to-video`, {
    method: 'POST',
    headers: mediaKitHeaders(cfg.apiKey),
    body: JSON.stringify({
      video_url: videoUrl,
      subtitles: cleanSubs,
      subtitle_pos_preset: pos,
      subtitle_font_type: fontType,
      subtitle_font_color: '#FFFFFFFF',
    }),
  });
  const payload = (await resp.json()) as Record<string, unknown>;
  if (!resp.ok) {
    throw new Error(`字幕烧录提交失败（HTTP ${resp.status}）：${extractMediaKitError(payload) || ''}`);
  }
  const err = extractMediaKitError(payload);
  if (err) throw new Error(`字幕烧录提交失败：${err}`);
  const result = (payload.result || payload.data || {}) as Record<string, unknown>;
  const taskId = String(payload.task_id || result.task_id || payload.id || '').trim();
  if (!taskId) throw new Error('字幕烧录未返回 task_id');
  return taskId;
}

export interface MediaKitTaskStatus {
  status: 'running' | 'completed' | 'failed';
  rawStatus: string;
  videoUrl: string | null;
  subtitles: SubtitleCue[] | null;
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
    const videoUrl = String(payload.video_url || result.video_url || result.image_url || result.output_url || '').trim() || null;
    const rawSubs = Array.isArray(result.subtitles)
      ? (result.subtitles as SubtitleCue[])
      : Array.isArray(payload.subtitles)
        ? (payload.subtitles as SubtitleCue[])
        : null;
    return { status: 'completed', rawStatus, videoUrl, subtitles: rawSubs, errorMessage: null };
  }
  if (rawStatus === 'failed' || rawStatus === 'canceled' || rawStatus === 'cancelled' || rawStatus === 'error') {
    return {
      status: 'failed',
      rawStatus,
      videoUrl: null,
      subtitles: null,
      errorMessage: extractMediaKitError(payload) || `云端处理任务失败（${rawStatus}）`,
    };
  }
  return { status: 'running', rawStatus: rawStatus || 'running', videoUrl: null, subtitles: null, errorMessage: null };
}
