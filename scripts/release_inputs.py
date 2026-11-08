"""校验本 App 的 App Store 签名描述文件，生成导出配置。"""
from datetime import datetime
import hashlib
import os
from pathlib import Path
import plistlib
import sys

BUNDLE_ID = 'com.luolihao.watermarklab'
TEAM_ID = '5J4K4PZHCV'


def validate_profile(profile, now=None):
    now = now or datetime.utcnow()
    if TEAM_ID not in profile.get('TeamIdentifier', []):
        raise ValueError('描述文件团队不匹配')
    entitlements = profile.get('Entitlements', {})
    if entitlements.get('application-identifier') != f'{TEAM_ID}.{BUNDLE_ID}':
        raise ValueError('描述文件不是净帧专用 App ID')
    if entitlements.get('get-task-allow') or profile.get('ProvisionedDevices') or profile.get('ProvisionsAllDevices'):
        raise ValueError('必须使用 App Store 分发描述文件')
    if profile.get('ExpirationDate', datetime.min) <= now:
        raise ValueError('描述文件已经过期')
    if not profile.get('DeveloperCertificates') or not profile.get('UUID'):
        raise ValueError('描述文件缺少签名证书或 UUID')


def export_options(uuid):
    return {'method': 'app-store-connect', 'signingStyle': 'manual', 'teamID': TEAM_ID,
            'signingCertificate': 'Apple Distribution', 'uploadSymbols': True,
            'provisioningProfiles': {BUNDLE_ID: uuid}}


if __name__ == '__main__':
    profile = plistlib.loads(Path(sys.argv[1]).read_bytes())
    validate_profile(profile)
    Path(sys.argv[2]).write_bytes(plistlib.dumps(export_options(profile['UUID'])))
    fingerprint = hashlib.sha1(profile['DeveloperCertificates'][0]).hexdigest().upper()
    with open(os.environ['GITHUB_ENV'], 'a') as output:
        output.write(f"PROFILE_UUID={profile['UUID']}\nCERT_SHA1={fingerprint}\n")
    print(f"专用 App Store 描述文件验证通过：{profile['Name']}")
