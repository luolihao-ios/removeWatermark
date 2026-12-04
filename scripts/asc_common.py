"""App Store Connect REST API v1 公共上传与平台隔离校验组件。"""
import hashlib
import json
from pathlib import Path
import time
import urllib.error
import urllib.request
import jwt

EXPECTED_BUNDLE_ID = 'com.luolihao.watermarklab'
EXPECTED_APP_ID = '6832294428'
ASC_BASE = 'https://api.appstoreconnect.apple.com/v1'


def file_md5_and_size(artifact_path):
    """流式计算文件的 MD5（十六进制）与字节大小。"""
    artifact_path = Path(artifact_path)
    digest = hashlib.md5()
    total = 0
    with artifact_path.open('rb') as stream:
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


def upload_chunk(artifact_path, operation, retries=3):
    """按 Apple 返回的 uploadOperations 上传单个分片。"""
    offset = int(operation['offset'])
    length = int(operation['length'])
    method = operation.get('method', 'PUT')
    url = operation['url']
    headers = {h['name']: h['value'] for h in operation.get('requestHeaders', [])}
    headers['Content-Length'] = str(length)
    with Path(artifact_path).open('rb') as stream:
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


def check_app_and_build(token, bundle_id, build_version, platform, app_id=EXPECTED_APP_ID):
    """按平台严格隔离校验 App 记录及同平台构建号是否重复。"""
    apps = asc_request('GET', f'apps?filter[bundleId]={bundle_id}', token).get('data', [])
    if len(apps) != 1 or apps[0].get('id') != app_id:
        raise RuntimeError(f'App Store Connect 记录不匹配：期望 {app_id}，实际 {apps}')

    existing = asc_request(
        'GET',
        f'builds?filter[app]={app_id}&filter[version]={build_version}&filter[preReleaseVersion.platform]={platform}',
        token,
    ).get('data', [])
    if existing:
        raise RuntimeError(f'{platform} 构建号 {build_version} 已存在于 App Store Connect，请先生成新的构建号。')


def submit_build_upload(artifact_path, bundle_id, short_version, build_version, platform, uti,
                        key_id, issuer_id, key_path, app_id=EXPECTED_APP_ID,
                        poll_seconds=60, check_only=False):
    artifact_path = Path(artifact_path) if artifact_path else None
    private_key = Path(key_path).read_bytes()
    token = make_jwt(key_id, issuer_id, private_key)

    check_app_and_build(token, bundle_id, build_version, platform, app_id=app_id)
    if check_only:
        print(f'{platform} 上传前检测通过：{bundle_id} v{short_version or "-"} ({build_version}) 可用')
        return {
            'bundle_id': bundle_id,
            'short_version': short_version,
            'build_version': build_version,
            'platform': platform,
            'state': 'CHECK_ONLY_PASSED',
        }

    if artifact_path is None:
        raise ValueError('非 check-only 模式必须提供安装包路径')

    md5_hex, file_size = file_md5_and_size(artifact_path)
    print(f'开始直传 {platform} TestFlight：{bundle_id} v{short_version} ({build_version})，大小 {file_size / (1024 * 1024):.1f} MB')
    upload_resp = asc_request('POST', 'buildUploads', token, {
        'data': {
            'type': 'buildUploads',
            'attributes': {
                'cfBundleShortVersionString': short_version,
                'cfBundleVersion': build_version,
                'platform': platform,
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
                'fileName': artifact_path.name,
                'fileSize': file_size,
                'uti': uti,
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
        upload_chunk(artifact_path, op)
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
            raise RuntimeError(f'App Store Connect {platform} 构建校验失败（{state_name}）：{json.dumps(errors, ensure_ascii=False)}')
        if state_name == 'COMPLETE' or time.monotonic() >= deadline:
            break
        if state_name not in ('AWAITING_UPLOAD', 'PROCESSING'):
            break
        time.sleep(5)

    print(f'{platform} 上传提交成功：buildUpload={build_upload_id}，当前状态={state_name}，v{short_version} ({build_version})')
    return {
        'build_upload_id': build_upload_id,
        'file_id': file_id,
        'bundle_id': bundle_id,
        'short_version': short_version,
        'build_version': build_version,
        'platform': platform,
        'state': state_name,
    }
