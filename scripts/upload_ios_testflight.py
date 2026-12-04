"""iOS 专用：在本机校验 .ipa 并直传 Apple TestFlight（不经由 GitHub）。"""
import argparse
import os
from pathlib import Path
import plistlib
import sys
import zipfile

import asc_common

EXPECTED_BUNDLE_ID = asc_common.EXPECTED_BUNDLE_ID
EXPECTED_APP_ID = asc_common.EXPECTED_APP_ID
file_md5_and_size = asc_common.file_md5_and_size
make_jwt = asc_common.make_jwt
asc_request = asc_common.asc_request
upload_chunk = asc_common.upload_chunk


def read_ipa_metadata(ipa_path):
    """解析 .ipa 内的 Payload/*.app/Info.plist 并校验 Bundle ID。"""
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
        raise ValueError(f'iOS IPA Bundle ID 不匹配：期望 {EXPECTED_BUNDLE_ID}，实际 {bundle_id}')
    if not short_version or not build_version:
        raise ValueError('iOS IPA Info.plist 缺少版本号或构建号')
    return bundle_id, short_version, build_version


def upload_ipa(ipa_path, key_id, issuer_id, key_path, app_id=EXPECTED_APP_ID,
               poll_seconds=60, check_only=False):
    bundle_id, short_version, build_version = read_ipa_metadata(ipa_path)
    return asc_common.submit_build_upload(
        artifact_path=ipa_path,
        bundle_id=bundle_id,
        short_version=short_version,
        build_version=build_version,
        platform='IOS',
        uti='com.apple.ipa',
        key_id=key_id,
        issuer_id=issuer_id,
        key_path=key_path,
        app_id=app_id,
        poll_seconds=poll_seconds,
        check_only=check_only,
    )


def main():
    parser = argparse.ArgumentParser(description='iOS 专用：本机校验已签名 .ipa 并直传 TestFlight')
    parser.add_argument('--ipa', required=True, help='已签名 .ipa 文件路径')
    parser.add_argument('--key-id', default=os.environ.get('ASC_KEY_ID'), help='App Store Connect API Key ID')
    parser.add_argument('--issuer-id', default=os.environ.get('ASC_ISSUER_ID'), help='App Store Connect Issuer ID')
    parser.add_argument('--key-path', default=os.environ.get('ASC_KEY_PATH'), help='.p8 私钥文件路径')
    parser.add_argument('--poll-seconds', type=int, default=60, help='提交后轮询等待状态秒数')
    parser.add_argument('--check-only', action='store_true', help='仅执行 iOS 上传前检查，不实际上传')
    args = parser.parse_args()
    if not args.key_id or not args.issuer_id or not args.key_path:
        print('请通过参数或环境变量 ASC_KEY_ID / ASC_ISSUER_ID / ASC_KEY_PATH 提供凭据。', file=sys.stderr)
        sys.exit(2)
    upload_ipa(
        args.ipa,
        args.key_id,
        args.issuer_id,
        args.key_path,
        poll_seconds=args.poll_seconds,
        check_only=args.check_only,
    )


if __name__ == '__main__':
    main()
