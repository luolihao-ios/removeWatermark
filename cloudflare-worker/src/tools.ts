export type ToolId =
  | 'erase_watermark'
  | 'enhance_video'
  | 'auto_subtitle'
  | 'portrait_matte'
  | 'erase_image';

export interface ToolCatalogItem {
  id: ToolId;
  title: string;
  subtitle: string;
  media_type: 'video' | 'image';
  icon: string;
  accent: string;
  mediakit_upload_tool: string;
  credits_per_second: number;
  fixed_credits: number;
  needs_audio: boolean;
  is_sync: boolean;
  badge: string;
}

export const TOOL_CATALOG: ToolCatalogItem[] = [
  {
    id: 'erase_watermark',
    title: '去字幕水印',
    subtitle: 'AI MediaKit v5 无痕擦除滚动文字、硬字幕与角标',
    media_type: 'video',
    icon: 'wand.and.stars',
    accent: 'teal',
    mediakit_upload_tool: 'erase-video-subtitle-pro',
    credits_per_second: 2,
    fixed_credits: 0,
    needs_audio: false,
    is_sync: false,
    badge: '最热门',
  },
  {
    id: 'enhance_video',
    title: '画质增强',
    subtitle: '模糊视频一键超清修复、去噪锐化提升细节',
    media_type: 'video',
    icon: 'sparkles',
    accent: 'indigo',
    mediakit_upload_tool: 'enhance-video',
    credits_per_second: 2,
    fixed_credits: 0,
    needs_audio: false,
    is_sync: false,
    badge: '高清修复',
  },
  {
    id: 'auto_subtitle',
    title: 'AI 自动字幕',
    subtitle: '自动识别视频语音并精准烧录中英文字幕',
    media_type: 'video',
    icon: 'captions.bubble',
    accent: 'orange',
    mediakit_upload_tool: 'asr-subtitles',
    credits_per_second: 1,
    fixed_credits: 0,
    needs_audio: true,
    is_sync: false,
    badge: '口播神器',
  },
  {
    id: 'portrait_matte',
    title: '人像抠图',
    subtitle: '免绿幕一键抠出视频人像并替换纯色背景',
    media_type: 'video',
    icon: 'person.crop.rectangle.badge.plus',
    accent: 'purple',
    mediakit_upload_tool: 'matte-portrait-video',
    credits_per_second: 2,
    fixed_credits: 0,
    needs_audio: false,
    is_sync: false,
    badge: '免绿幕',
  },
  {
    id: 'erase_image',
    title: '图片消除',
    subtitle: '框选或一键无痕去除图片图标、Logo、文字与路人',
    media_type: 'image',
    icon: 'photo.badge.minus',
    accent: 'pink',
    mediakit_upload_tool: 'erase-image',
    credits_per_second: 0,
    fixed_credits: 2,
    needs_audio: false,
    is_sync: true,
    badge: '秒出图',
  },
];

export const TOOL_MAP: Record<ToolId, ToolCatalogItem> = Object.fromEntries(
  TOOL_CATALOG.map((t) => [t.id, t]),
) as Record<ToolId, ToolCatalogItem>;

export function resolveTool(raw?: string | null): ToolCatalogItem {
  const key = (raw || 'erase_watermark').trim() as ToolId;
  return TOOL_MAP[key] ?? TOOL_MAP.erase_watermark;
}
