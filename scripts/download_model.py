"""构建时下载固定版本模型；不在 App 运行时联网。"""
import argparse
import hashlib
import json
from pathlib import Path
import urllib.request

ROOT = Path(__file__).resolve().parents[1]


def valid_file(path, sha256, size):
    if not path.is_file() or path.stat().st_size != size:
        return False
    with path.open('rb') as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest() == sha256


def fetch_verified(url, target, sha256, size):
    target = Path(target)
    if valid_file(target, sha256, size):
        return
    target.parent.mkdir(parents=True, exist_ok=True)
    partial = target.with_suffix(target.suffix + '.part')
    try:
        with urllib.request.urlopen(url, timeout=120) as response, partial.open('wb') as output:
            while chunk := response.read(1024 * 1024):
                output.write(chunk)
        if not valid_file(partial, sha256, size):
            raise ValueError(f'模型文件大小或 SHA-256 不匹配：{target.name}')
        partial.replace(target)
    finally:
        partial.unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--verify-only', action='store_true')
    args = parser.parse_args()
    manifest = json.loads((ROOT / 'models/lama.json').read_text(encoding='utf-8'))
    package = ROOT / 'ios/WatermarkLab/Resources' / manifest['package']
    base = f"https://huggingface.co/{manifest['repository']}/resolve/{manifest['revision']}/{manifest['package']}"
    for entry in manifest['files']:
        relative = Path(entry['path'])
        if relative.is_absolute() or '..' in relative.parts:
            raise ValueError('模型清单路径不合法')
        target = package / relative
        if args.verify_only:
            if not valid_file(target, entry['sha256'], entry['size']):
                raise ValueError(f'模型文件缺失或损坏：{entry["path"]}')
        else:
            print(f'检查/下载 {entry["path"]} ({entry["size"]:,} bytes)', flush=True)
            fetch_verified(f"{base}/{entry['path']}", target, entry['sha256'], entry['size'])
    print('LaMa 模型全部通过 SHA-256 校验。')


if __name__ == '__main__':
    main()
