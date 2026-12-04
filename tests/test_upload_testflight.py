import hashlib
from pathlib import Path
import plistlib
import sys
import tempfile
import unittest
from unittest import mock
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'scripts'))
import asc_common
import upload_testflight


def _make_fake_ipa(path: Path, bundle_id='com.luolihao.watermarklab', short_version='0.1.0', build_version='42', payload=b'IPA-BINARY-DATA'):
    plist_bytes = plistlib.dumps({
        'CFBundleIdentifier': bundle_id,
        'CFBundleShortVersionString': short_version,
        'CFBundleVersion': build_version,
    })
    with zipfile.ZipFile(path, 'w') as zf:
        zf.writestr('Payload/WatermarkLab.app/Info.plist', plist_bytes)
        zf.writestr('Payload/WatermarkLab.app/WatermarkLab', payload)


class UploadTestFlightTests(unittest.TestCase):
    def test_read_ipa_metadata_extracts_versions_and_rejects_other_bundle_id(self):
        with tempfile.TemporaryDirectory() as tmp:
            good = Path(tmp) / 'good.ipa'
            _make_fake_ipa(good, short_version='0.1.0', build_version='99')
            self.assertEqual(
                upload_testflight.read_ipa_metadata(good),
                ('com.luolihao.watermarklab', '0.1.0', '99'),
            )

            bad = Path(tmp) / 'bad.ipa'
            _make_fake_ipa(bad, bundle_id='com.example.other')
            with self.assertRaises(ValueError):
                upload_testflight.read_ipa_metadata(bad)

    def test_file_md5_and_size(self):
        with tempfile.TemporaryDirectory() as tmp:
            ipa = Path(tmp) / 'test.ipa'
            content = b'hello-watermark-lab' * 1024
            ipa.write_bytes(content)
            md5_hex, size = upload_testflight.file_md5_and_size(ipa)
            self.assertEqual(size, len(content))
            self.assertEqual(md5_hex, hashlib.md5(content).hexdigest())

    def test_upload_ipa_isolates_ios_platform_and_commits_with_md5(self):
        with tempfile.TemporaryDirectory() as tmp:
            ipa = Path(tmp) / 'WatermarkLab.ipa'
            _make_fake_ipa(ipa, short_version='0.1.0', build_version='88')
            key_file = Path(tmp) / 'AuthKey.p8'
            key_file.write_text('FAKE-KEY')
            expected_md5, expected_size = upload_testflight.file_md5_and_size(ipa)

            calls = []

            def fake_asc_request(method, path, token, payload=None):
                calls.append((method, path, payload))
                if method == 'GET' and path.startswith('apps?'):
                    return {'data': [{'id': '6832294428'}]}
                if method == 'GET' and path.startswith('builds?'):
                    self.assertIn('filter[preReleaseVersion.platform]=IOS', path)
                    return {'data': []}
                if method == 'POST' and path == 'buildUploads':
                    self.assertEqual(payload['data']['attributes']['platform'], 'IOS')
                    return {'data': {'id': 'upload-123'}}
                if method == 'POST' and path == 'buildUploadFiles':
                    self.assertEqual(payload['data']['attributes']['uti'], 'com.apple.ipa')
                    return {
                        'data': {
                            'id': 'file-456',
                            'attributes': {
                                'uploadOperations': [
                                    {'method': 'PUT', 'url': 'https://example.invalid/part1', 'offset': 0, 'length': expected_size, 'requestHeaders': []}
                                ]
                            },
                        }
                    }
                if method == 'PATCH' and path == 'buildUploadFiles/file-456':
                    return {'data': {'id': 'file-456'}}
                if method == 'GET' and path == 'buildUploads/upload-123':
                    return {'data': {'attributes': {'state': {'state': 'COMPLETE', 'errors': []}}}}
                raise AssertionError(f'Unexpected call: {method} {path}')

            uploaded_ops = []

            def fake_upload_chunk(path, op):
                uploaded_ops.append((Path(path), op))
                return 200

            with mock.patch.object(asc_common, 'make_jwt', return_value='jwt-token'), \
                 mock.patch.object(asc_common, 'asc_request', side_effect=fake_asc_request), \
                 mock.patch.object(asc_common, 'upload_chunk', side_effect=fake_upload_chunk):
                check_res = upload_testflight.upload_ipa(ipa, 'KEY1', 'ISS1', key_file, check_only=True)
                self.assertEqual(check_res['state'], 'CHECK_ONLY_PASSED')
                self.assertEqual(len(uploaded_ops), 0)

                result = upload_testflight.upload_ipa(ipa, 'KEY1', 'ISS1', key_file, poll_seconds=5)

            self.assertEqual(result['state'], 'COMPLETE')
            self.assertEqual(len(uploaded_ops), 1)
            patch_call = [c for c in calls if c[0] == 'PATCH'][0]
            self.assertEqual(patch_call[2]['data']['attributes']['uploaded'], True)
            self.assertEqual(patch_call[2]['data']['attributes']['sourceFileChecksums']['file'], {'hash': expected_md5, 'algorithm': 'MD5'})

            # 构建号已存在时必须拒绝上传
            def duplicate_asc_request(method, path, token, payload=None):
                if method == 'GET' and path.startswith('apps?'):
                    return {'data': [{'id': '6832294428'}]}
                if method == 'GET' and path.startswith('builds?'):
                    return {'data': [{'id': 'existing-build'}]}
                raise AssertionError('Should not proceed past duplicate build check')

            with mock.patch.object(asc_common, 'make_jwt', return_value='jwt-token'), \
                 mock.patch.object(asc_common, 'asc_request', side_effect=duplicate_asc_request):
                with self.assertRaises(RuntimeError):
                    upload_testflight.upload_ipa(ipa, 'KEY1', 'ISS1', key_file)


if __name__ == '__main__':
    unittest.main()
