"""校验 iOS / macOS App Store 签名描述文件，生成导出配置。"""
import argparse
from datetime import datetime
import hashlib
import os
from pathlib import Path
import plistlib
import sys

BUNDLE_ID = 'com.luolihao.watermarklab'
TEAM_ID = '5J4K4PZHCV'


def _validate_common(profile, expected_app_id_key, now=None):
    now = now or datetime.utcnow()
    if TEAM_ID not in profile.get('TeamIdentifier', []):
        raise ValueError('描述文件团队不匹配')
    entitlements = profile.get('Entitlements', {})
    if entitlements.get(expected_app_id_key) != f'{TEAM_ID}.{BUNDLE_ID}':
        raise ValueError('描述文件不是净帧专用 App ID')
    if entitlements.get('get-task-allow') or profile.get('ProvisionedDevices') or profile.get('ProvisionsAllDevices'):
        raise ValueError('必须使用 App Store 分发描述文件')
    if profile.get('ExpirationDate', datetime.min) <= now:
        raise ValueError('描述文件已经过期')
    if not profile.get('DeveloperCertificates') or not profile.get('UUID'):
        raise ValueError('描述文件缺少签名证书或 UUID')


def validate_profile(profile, now=None):
    """校验 iOS App Store 描述文件（保持向后兼容）。"""
    _validate_common(profile, 'application-identifier', now=now)


def validate_macos_profile(profile, now=None):
    """校验 macOS App Store 描述文件。"""
    _validate_common(profile, 'com.apple.application-identifier', now=now)


def export_options(uuid):
    """生成 iOS App Store 导出配置（保持向后兼容）。"""
    return {'method': 'app-store-connect', 'signingStyle': 'manual', 'teamID': TEAM_ID,
            'signingCertificate': 'Apple Distribution', 'uploadSymbols': True,
            'provisioningProfiles': {BUNDLE_ID: uuid}}


def macos_export_options(uuid, installer_cert='3rd Party Mac Developer Installer'):
    """生成 macOS App Store .pkg 导出配置。"""
    return {'method': 'app-store-connect', 'signingStyle': 'manual', 'teamID': TEAM_ID,
            'signingCertificate': 'Apple Distribution',
            'installerSigningCertificate': installer_cert,
            'uploadSymbols': True,
            'provisioningProfiles': {BUNDLE_ID: uuid}}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description='校验签名描述文件并生成 ExportOptions.plist')
    parser.add_argument('profile_plist')
    parser.add_argument('export_plist')
    parser.add_argument('--platform', choices=['ios', 'macos'], default='ios')
    parser.add_argument('--installer-cert', default='3rd Party Mac Developer Installer')
    args = parser.parse_args()

    profile = plistlib.loads(Path(args.profile_plist).read_bytes())
    if args.platform == 'macos':
        validate_macos_profile(profile)
        options = macos_export_options(profile['UUID'], installer_cert=args.installer_cert)
        label = 'macOS App Store'
    else:
        validate_profile(profile)
        options = export_options(profile['UUID'])
        label = 'iOS App Store'

    Path(args.export_plist).write_bytes(plistlib.dumps(options))
    fingerprint = hashlib.sha1(profile['DeveloperCertificates'][0]).hexdigest().upper()
    with open(os.environ['GITHUB_ENV'], 'a', encoding='utf8') as output:
        output.write(f"PROFILE_UUID={profile['UUID']}\nCERT_SHA1={fingerprint}\n")
    print(f"专用 {label} 描述文件验证通过：{profile['Name']}")
