"""生成可重复构建的不透明净帧图标；需 Pillow，仅在开发时运行。"""
import json
from pathlib import Path
from PIL import Image, ImageDraw

root = Path(__file__).resolve().parents[1] / 'ios/WatermarkLab/Assets.xcassets'
folder = root / 'AppIcon.appiconset'
folder.mkdir(parents=True, exist_ok=True)
(root / 'Contents.json').write_text(json.dumps({'info': {'author': 'xcode', 'version': 1}}), encoding='utf8')
image = Image.new('RGB', (1024, 1024), '#087F84')
draw = ImageDraw.Draw(image)
draw.rounded_rectangle((205, 275, 805, 755), radius=90, fill='#126B73', outline='#FFFFFF', width=42)
draw.polygon([(450, 405), (450, 625), (625, 515)], fill='#FFFFFF')
draw.ellipse((670, 190, 890, 410), fill='#087F84')
draw.polygon([(780, 192), (802, 269), (880, 291), (802, 313), (780, 391), (758, 313), (680, 291), (758, 269)], fill='#A0F9DA')
specs = [('iphone', 20, [2, 3]), ('iphone', 29, [2, 3]), ('iphone', 40, [2, 3]), ('iphone', 60, [2, 3]),
         ('ipad', 20, [1, 2]), ('ipad', 29, [1, 2]), ('ipad', 40, [1, 2]), ('ipad', 76, [1, 2]),
         ('ipad', 83.5, [2]), ('ios-marketing', 1024, [1]),
         ('mac', 16, [1, 2]), ('mac', 32, [1, 2]), ('mac', 128, [1, 2]),
         ('mac', 256, [1, 2]), ('mac', 512, [1, 2])]
entries = []
for idiom, size, scales in specs:
    for scale in scales:
        filename = f'{idiom}-{size}@{scale}x.png'
        pixels = int(size * scale)
        image.resize((pixels, pixels), Image.Resampling.LANCZOS).save(folder / filename)
        entries.append({'idiom': idiom, 'size': f'{size}x{size}', 'scale': f'{scale}x', 'filename': filename})
(folder / 'Contents.json').write_text(json.dumps({'images': entries, 'info': {'author': 'xcode', 'version': 1}}, indent=2), encoding='utf8')
print(f'已生成 {len(entries)} 个 App 图标。')
