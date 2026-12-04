from datetime import datetime, timedelta
import importlib.util
import json
from pathlib import Path
import unittest

ROOT = Path(__file__).resolve().parents[1]


class ReleaseInputsTests(unittest.TestCase):
    def setUp(self):
        spec = importlib.util.spec_from_file_location('release_inputs', ROOT / 'scripts/release_inputs.py')
        self.module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.module)
        self.now = datetime(2026, 11, 9)
        self.profile = {'TeamIdentifier': ['5J4K4PZHCV'],
                        'ExpirationDate': self.now + timedelta(days=30),
                        'Entitlements': {'application-identifier': '5J4K4PZHCV.com.luolihao.watermarklab',
                                         'get-task-allow': False},
                        'DeveloperCertificates': [b'certificate'], 'UUID': 'profile-uuid'}

    def test_exact_app_store_profile_is_accepted(self):
        self.module.validate_profile(self.profile, self.now)

    def test_another_apps_profile_is_rejected(self):
        self.profile['Entitlements']['application-identifier'] = '5J4K4PZHCV.com.luolihao.dualcapture'
        with self.assertRaises(ValueError):
            self.module.validate_profile(self.profile, self.now)

    def test_development_and_expired_profiles_are_rejected(self):
        self.profile['Entitlements']['get-task-allow'] = True
        with self.assertRaises(ValueError):
            self.module.validate_profile(self.profile, self.now)
        self.profile['Entitlements']['get-task-allow'] = False
        self.profile['ExpirationDate'] = self.now - timedelta(seconds=1)
        with self.assertRaises(ValueError):
            self.module.validate_profile(self.profile, self.now)

    def test_export_options_use_this_app_only(self):
        result = self.module.export_options('profile-uuid')
        self.assertEqual(result['provisioningProfiles'], {'com.luolihao.watermarklab': 'profile-uuid'})
        self.assertEqual(result['method'], 'app-store-connect')

    def test_macos_profile_and_export_options_are_separate_from_ios(self):
        mac_profile = {
            'TeamIdentifier': ['5J4K4PZHCV'],
            'ExpirationDate': self.now + timedelta(days=30),
            'Entitlements': {'com.apple.application-identifier': '5J4K4PZHCV.com.luolihao.watermarklab',
                             'get-task-allow': False},
            'DeveloperCertificates': [b'certificate'],
            'UUID': 'mac-profile-uuid',
        }
        self.module.validate_macos_profile(mac_profile, self.now)
        # iOS 描述文件不能通过 macOS 校验
        with self.assertRaises(ValueError):
            self.module.validate_macos_profile(self.profile, self.now)
        # macOS 描述文件也不能混用 iOS 校验
        with self.assertRaises(ValueError):
            self.module.validate_profile(mac_profile, self.now)

        mac_export = self.module.macos_export_options('mac-profile-uuid')
        self.assertEqual(mac_export['provisioningProfiles'], {'com.luolihao.watermarklab': 'mac-profile-uuid'})
        self.assertEqual(mac_export['installerSigningCertificate'], '3rd Party Mac Developer Installer')
        self.assertEqual(mac_export['method'], 'app-store-connect')

    def test_every_icon_is_opaque_and_matches_declared_pixel_size(self):
        folder = ROOT / 'ios/WatermarkLab/Assets.xcassets/AppIcon.appiconset'
        contents = json.loads((folder / 'Contents.json').read_text(encoding='utf8'))
        self.assertTrue(any(x['idiom'] == 'ios-marketing' for x in contents['images']))
        for item in contents['images']:
            data = (folder / item['filename']).read_bytes()
            self.assertEqual(data[:8], b'\x89PNG\r\n\x1a\n')
            expected = int(float(item['size'].split('x')[0]) * float(item['scale'][:-1]))
            self.assertEqual(int.from_bytes(data[16:20], 'big'), expected)
            self.assertEqual(int.from_bytes(data[20:24], 'big'), expected)
            self.assertEqual(data[25], 2, '图标必须为不透明 RGB')


if __name__ == '__main__':
    unittest.main()
