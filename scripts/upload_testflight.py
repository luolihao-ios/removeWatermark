"""直接通过 App Store Connect REST API v1 从本机上传已签名 IPA 到 TestFlight，不经由 GitHub。"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import sys
import time
import urllib.error
import urllib.request
import zipfile
import jwt

EXPECTED_BUNDLE_ID = 'com.luolihao.watermarklab'
EXPECTED_APP_ID = '6832294428'
ASC_BASE = 'https://api.appstoreconnect.apple.com/v1'


def read_ipa_metadata(ipa_path):
    """解析 IPA 内的 Info.plist 并校验 Bundle ID。"""
    ipa_path = Path(ipa_path)
    with zipfile.ZipFile(ipa_path, 'r') as zf:
        plist_names = [
            name for name in zf.namelist()
            if name.startswith('Payload/') and name.endswith('.app/Info.plist') and name.count('/') == 2
        ]
        if not plist_names:
            raise ValueError('IPA 中未找到 Payload/*.app/Info.plist')
        info = plistlib.loads(zf.read(plist_names[0]))
    bundle_id = info.get('CFBundleIdentifier', '')
    short_version = str(info.get('CFBundleShortVersionString', '')).strip()
    build_version = str(info.get('CFBundleVersion', '')).strip()
    if bundle_id != EXPECTED_BUNDLE_ID:
        raise ValueError(f'IPA Bundle ID 不匹配：期望 {EXPECTED_BUNDLE_ID}，实际 {bundle_id}')
    if not short_version or not build_version:
        raise ValueError('IPA Info.plist 缺少版本号或构建号')
    return bundle_id, short_version, build_version


def file_md5_and_size(ipa_path):
    """流式计算 IPA 的 MD5（十六进制）与文件字节大小。"""
    ipa_path = Path(ipa_path)
    digest = hashlib.md5()
    total = 0
    with ipa_path.open('rb') as stream:
        while True:
            chunk = stream.read(4 * 1024 * 1024)
            if not chunk:
                break
            digest.update(chunk)
            total += len(chunk)
    return digest.hexdigest(), total


def make_jwt(key_id, issuer_id, private_key_pem, ttl=900):
    now = int(time.time())
    return jwt.encode(
        {'iss': issuer_id, 'iat': now, 'exp': now + ttl, 'aud': 'appstoreconnect-v1'},
        private_key_pem,
        algorithm='ES256',
        headers={'kid': key_id, 'typ': 'JWT'},
    )


def asc_request(method, path, token, payload=None):
    url = f"{ASC_BASE}/{path.lstrip('/')}"
    headers = {'Authorization': f'Bearer {token}', 'Accept': 'application/json'}
    data = None
    if payload is not None:
        data = json.dumps(payload).encode('utf8')
        headers['Content-Type'] = 'application/json'
    req = urllib.request.Request(url, data=data, method=method, headers=headers)
    try:
        with urllib.request.urlopen(req, timeout=60) as resp:
            raw = resp.read().decode('utf8')
            return json.loads(raw) if raw else {}
    except urllib.error.HTTPError as exc:
        body = exc.read().decode('utf8', errors='replace')
        raise RuntimeError(f'App Store Connect {method} {path} 失败（HTTP {exc.code}）：{body}') from exc


def upload_chunk(ipa_path, operation, retries=3):
    """按 Apple 返回的 uploadOperations 上传单个分片。"""
    offset = int(operation['offset'])
    length = int(operation['length'])
    method = operation.get('method', 'PUT')
    url = operation['url']
    headers = {h['name']: h['value'] for h in operation.get('requestHeaders', [])}
    headers['Content-Length'] = str(length)
    with Path(ipa_path).open('rb') as stream:
        stream.seek(offset)
        chunk = stream.read(length)
    if len(chunk) != length:
        raise ValueError(f'分片读取长度不符：期望 {length}，实际 {len(chunk)}')

    last_error = None
    for attempt in range(1, retries + 1):
        req = urllib.request.Request(url, data=chunk, method=method, headers=headers)
        try:
            with urllib.request.urlopen(req, timeout=180) as resp:
                resp.read()
                return resp.status
        except urllib.error.HTTPError as exc:
            body = exc.read().decode('utf8', errors='replace')
            last_error = RuntimeError(f'分片上传 HTTP {exc.code}：{body}')
            if exc.code < 500 or attempt == retries:
                raise last_error from exc
        except urllib.error.URLError as exc:
            last_error = exc
            if attempt == retries:
                raise
        time.sleep(attempt * 2)
    raise last_error


def upload_ipa(ipa_path, key_id, issuer_id, key_path, app_id=EXPECTED_APP_ID, poll_seconds=60):
    ipa_path = Path(ipa_path)
    bundle_id, short_version, build_version = read_ipa_metadata(ipa_path)
    md5_hex, file_size = file_md5_and_size(ipa_path)
    private_key = Path(key_path).read_bytes()
    token = make_jwt(key_id, issuer_id, private_key)

    apps = asc_request('GET', f'apps?filter[bundleId]={bundle_id}', token).get('data', [])
    if len(apps) != 1 or apps[0].get('id') != app_id:
        raise RuntimeError(f'App Store Connect 记录不匹配：期望 {app_id}，实际 {apps}')

    existing = asc_request('GET', f'builds?filter[app]={app_id}&filter[version]={build_version}', token).get('data', [])
    if existing:
        raise RuntimeError(f'构建号 {build_version} 已存在于 App Store Connect，请先生成新的构建号。')

    print(f'开始直传 TestFlight：{bundle_id} v{short_version} ({build_version})，大小 {file_size / (1024 * 1024):.1f} MB')
    upload_resp = asc_request('POST', 'buildUploads', token, {
        'data': {
            'type': 'buildUploads',
            'attributes': {
                'cfBundleShortVersionString': short_version,
                'cfBundleVersion': build_version,
                'platform': 'IOS',
            },
            'relationships': {
                'app': {'data': {'type': 'apps', 'id': app_id}},
            },
        },
    })
    build_upload_id = upload_resp['data']['id']

    file_resp = asc_request('POST', 'buildUploadFiles', token, {
        'data': {
            'type': 'buildUploadFiles',
            'attributes': {
                'assetType': 'ASSET',
                'fileName': ipa_path.name,
                'fileSize': file_size,
                'uti': 'com.apple.ipa',
            },
            'relationships': {
                'buildUpload': {'data': {'type': 'buildUploads', 'id': build_upload_id}},
            },
        },
    })
    file_id = file_resp['data']['id']
    operations = file_resp['data']['attributes'].get('uploadOperations', [])
    if not operations:
        raise RuntimeError('App Store Connect 未返回分片上传地址（uploadOperations）')

    for idx, op in enumerate(operations, start=1):
        upload_chunk(ipa_path, op)
        print(f'分片上传完成 [{idx}/{len(operations)}]')

    asc_request('PATCH', f'buildUploadFiles/{file_id}', token, {
        'data': {
            'type': 'buildUploadFiles',
            'id': file_id,
            'attributes': {
                'uploaded': True,
                'sourceFileChecksums': {
                    'file': {'hash': md5_hex, 'algorithm': 'MD5'},
                },
            },
        },
    })

    state_name = 'UPLOAD_SUBMITTED'
    deadline = time.monotonic() + max(0, poll_seconds)
    while True:
        status_resp = asc_request('GET', f'buildUploads/{build_upload_id}', token)
        attrs = status_resp.get('data', {}).get('attributes', {})
        state_obj = attrs.get('state', {})
        state_name = state_obj.get('state') if isinstance(state_obj, dict) else str(state_obj)
        errors = state_obj.get('errors', []) if isinstance(state_obj, dict) else []
        if errors or state_name == 'FAILED':
            raise RuntimeError(f'App Store Connect 构建校验失败（{state_name}）：{json.dumps(errors, ensure_ascii=False)}')
        if state_name in ('COMPLETE',) or time.monotonic() >= deadline:
            break
        if state_name not in ('AWAITING_UPLOAD', 'PROCESSING'):
            break
        time.sleep(5)

    print(f'上传提交成功：buildUpload={build_upload_id}，当前状态={state_name}，v{short_version} ({build_version})')
    return {
        'build_upload_id': build_upload_id,
        'file_id': file_id,
        'bundle_id': bundle_id,
        'short_version': short_version,
        'build_version': build_version,
        'state': state_name,
    }


def main():
    parser = argparse.ArgumentParser(description='本机直传已签名 IPA 到 Apple TestFlight（不经由 GitHub）')
    parser.add_argument('--ipa', required=True, help='已签名 IPA 文件路径')
    parser.add_argument('--key-id', default=os.environ.get('ASC_KEY_ID'), help='App Store Connect API Key ID')
    parser.add_argument('--issuer-id', default=os.environ.get('ASC_ISSUER_ID'), help='App Store Connect Issuer ID')
    parser.add_argument('--key-path', default=os.environ.get('ASC_KEY_PATH'), help='.p8 私钥文件路径')
    parser.add_argument('--poll-seconds', type=int, default=60, help='提交后轮询等待状态秒数')
    args = parser.parse_args()
    if not args.key_id or not args.issuer_id or not args.key_path:
        print('请通过参数或环境变量 ASC_KEY_ID / ASC_ISSUER_ID / ASC_KEY_PATH 提供凭据。', file=sys.stderr)
        sys.exit(2)
    upload_ipa(args.ipa, args.key_id, args.issuer_id, args.key_path, poll_seconds=args.poll_seconds)


if __name__ == '__main__':
    main()
