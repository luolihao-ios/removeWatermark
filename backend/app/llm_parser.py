import json
import re
from typing import Optional
import httpx

from .billing import MAX_CLIP_SECONDS
from .config import Settings
from .models import ParsedIntent


def _parse_timestamp_token(token: str) -> Optional[float]:
    token = token.strip()
    if ':' in token:
        parts = token.split(':')
        try:
            if len(parts) == 2:
                return float(parts[0]) * 60 + float(parts[1])
            if len(parts) == 3:
                return float(parts[0]) * 3600 + float(parts[1]) * 60 + float(parts[2])
        except ValueError:
            return None
    try:
        return float(token)
    except ValueError:
        return None


def _extract_target_text(prompt: str, tap_x: Optional[float], tap_y: Optional[float]) -> str:
    cleaned = prompt
    patterns = [
        r'把|将|请|帮我|麻烦|去掉|去除|消除|擦除|抹掉|移除|删除|里的|里面的|画面中|视频中|视频里|的',
        r'第?\s*\d+(?:\.\d+)?(?::\d+(?:\.\d+)?)?\s*(?:秒|s|sec)?\s*(?:到|至|-|~|to)\s*第?\s*\d+(?:\.\d+)?(?::\d+(?:\.\d+)?)?\s*(?:秒|s|sec)?',
        r'前\s*\d+(?:\.\d+)?\s*(?:秒|s)',
        r'(?:后|最后)\s*\d+(?:\.\d+)?\s*(?:秒|s)',
        r'from\s+\d+(?:\.\d+)?\s*(?:s|sec)?\s+to\s+\d+(?:\.\d+)?\s*(?:s|sec)?',
        r'remove|erase|delete|clean|the|in|from|video|clip|during|around',
        r'[，。！？、,.!?]',
    ]
    for pat in patterns:
        cleaned = re.sub(pat, ' ', cleaned, flags=re.IGNORECASE)
    cleaned = ' '.join(cleaned.split()).strip()

    zh_map = {
        '水印': 'watermark logo',
        '角标': 'corner watermark logo',
        '台标': 'tv station logo',
        'logo': 'logo watermark',
        '字幕': 'subtitle text',
        '路人': 'passerby person',
        '行人': 'pedestrian person',
        '人': 'person',
        '车': 'car',
        '文字': 'text overlay',
        '二维码': 'qr code',
        '马赛克': 'mosaic',
    }
    lowered = cleaned.lower()
    mapped = []
    for k, v in zh_map.items():
        if k in lowered:
            mapped.append(v)
    if mapped:
        target = ', '.join(dict.fromkeys(mapped))
    elif cleaned:
        target = cleaned
    else:
        target = 'watermark or unwanted object'

    if tap_x is not None and tap_y is not None:
        target = f'{target} near ({tap_x:.2f}, {tap_y:.2f})'
    return target


def fallback_parse_intent(
    prompt: str,
    video_duration: float,
    current_position: float = 0.0,
    tap_x: Optional[float] = None,
    tap_y: Optional[float] = None,
) -> ParsedIntent:
    duration = max(0.2, float(video_duration))
    pos = max(0.0, min(current_position, max(0.0, duration - 0.5)))
    start: Optional[float] = None
    end: Optional[float] = None

    # 1. 显式起止区间：第3秒到第9秒 / 3s-9s / 0:03到0:09 / from 3 to 9
    range_match = re.search(
        r'(?:第\s*)?(\d+(?::\d{1,2})?(?:\.\d+)?)\s*(?:秒|s|sec)?\s*(?:到|至|-|~|to)\s*(?:第\s*)?(\d+(?::\d{1,2})?(?:\.\d+)?)\s*(?:秒|s|sec)?',
        prompt,
        flags=re.IGNORECASE,
    )
    if range_match:
        s_val = _parse_timestamp_token(range_match.group(1))
        e_val = _parse_timestamp_token(range_match.group(2))
        if s_val is not None and e_val is not None and e_val > s_val:
            start, end = s_val, e_val

    # 2. 前 N 秒 / first N s
    if start is None:
        first_match = re.search(r'(?:前|first)\s*(\d+(?:\.\d+)?)\s*(?:秒|s|sec)?', prompt, flags=re.IGNORECASE)
        if first_match:
            start = 0.0
            end = float(first_match.group(1))

    # 3. 最后/后 N 秒 / last N s
    if start is None:
        last_match = re.search(r'(?:最后|后|last)\s*(\d+(?:\.\d+)?)\s*(?:秒|s|sec)?', prompt, flags=re.IGNORECASE)
        if last_match:
            span = float(last_match.group(1))
            end = duration
            start = max(0.0, duration - span)

    # 4. 全程 / whole video
    if start is None and re.search(r'全程|整段|整个视频|all|entire|whole', prompt, flags=re.IGNORECASE):
        start = 0.0
        end = duration

    # 5. 默认取当前预览位置起最多 5 秒
    if start is None or end is None:
        start = round(pos, 2)
        end = round(min(duration, start + 5.0), 2)
        if end - start < 0.5:
            start = max(0.0, round(duration - min(duration, 5.0), 2))
            end = round(duration, 2)

    start = round(max(0.0, min(start, duration)), 2)
    end = round(max(min(duration, start + 0.5), min(end, duration)), 2)
    exceeds = (end - start) > MAX_CLIP_SECONDS
    target = _extract_target_text(prompt, tap_x, tap_y)
    explanation = (
        f'已解析时间段 {start:.1f}s ~ {end:.1f}s（{end - start:.1f}s），目标：{target}'
        + (f'；超过单次 {int(MAX_CLIP_SECONDS)} 秒上限，请缩减区间' if exceeds else '')
    )
    return ParsedIntent(
        start=start,
        end=end,
        target=target,
        confidence=0.88 if range_match else 0.78,
        exceeds_limit=exceeds,
        explanation=explanation,
    )


async def parse_removal_intent(
    prompt: str,
    video_duration: float,
    current_position: float,
    settings: Settings,
    tap_x: Optional[float] = None,
    tap_y: Optional[float] = None,
) -> ParsedIntent:
    llm_api_key = settings.openai_api_key or settings.ark_api_key
    llm_base_url = settings.openai_base_url if settings.openai_api_key else settings.ark_base_url
    llm_model = settings.openai_model if settings.openai_api_key else settings.ark_llm_model

    if not llm_api_key or settings.mock_mode:
        return fallback_parse_intent(prompt, video_duration, current_position, tap_x, tap_y)

    tools = [
        {
            'type': 'function',
            'function': {
                'name': 'extract_video_removal_intent',
                'description': 'Extract start/end seconds and target object description for Grounded-SAM2 video inpainting.',
                'parameters': {
                    'type': 'object',
                    'properties': {
                        'start': {'type': 'number', 'description': 'Clip start in seconds >= 0'},
                        'end': {'type': 'number', 'description': 'Clip end in seconds <= video_duration'},
                        'target': {'type': 'string', 'description': 'Concise English noun phrase for Grounded-SAM2'},
                        'explanation': {'type': 'string', 'description': 'Short Chinese confirmation for user'},
                    },
                    'required': ['start', 'end', 'target'],
                },
            },
        }
    ]
    user_ctx = (
        f'视频总长 {video_duration:.2f} 秒，用户当前停留在 {current_position:.2f} 秒。'
        + (f' 用户点击位置归一化坐标 ({tap_x:.2f}, {tap_y:.2f})。' if tap_x is not None and tap_y is not None else '')
        + f' 用户指令：{prompt}'
    )
    try:
        async with httpx.AsyncClient(timeout=20.0) as client:
            resp = await client.post(
                f'{llm_base_url}/chat/completions',
                headers={'Authorization': f'Bearer {llm_api_key}'},
                json={
                    'model': llm_model,
                    'messages': [
                        {'role': 'system', 'content': 'You extract video object removal parameters using the provided function.'},
                        {'role': 'user', 'content': user_ctx},
                    ],
                    'tools': tools,
                    'tool_choice': {'type': 'function', 'function': {'name': 'extract_video_removal_intent'}},
                },
            )
            resp.raise_for_status()
            data = resp.json()
            tool_calls = data['choices'][0]['message']['tool_calls']
            args = json.loads(tool_calls[0]['function']['arguments'])
            start = round(max(0.0, min(float(args['start']), video_duration)), 2)
            end = round(max(min(video_duration, start + 0.5), min(float(args['end']), video_duration)), 2)
            exceeds = (end - start) > MAX_CLIP_SECONDS
            target = str(args['target']).strip() or 'unwanted object'
            return ParsedIntent(
                start=start,
                end=end,
                target=target,
                confidence=0.95,
                exceeds_limit=exceeds,
                explanation=str(args.get('explanation') or f'已解析 {start:.1f}s ~ {end:.1f}s，目标：{target}'),
            )
    except Exception:
        return fallback_parse_intent(prompt, video_duration, current_position, tap_x, tap_y)
