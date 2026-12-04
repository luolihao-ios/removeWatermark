from pathlib import Path
import struct
import sys
import tempfile
import unittest
from unittest import mock
import zlib

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'scripts'))
import asc_common
import upload_macos_testflight


def _make_fake_xar_pkg(path: Path, bundle_id='com.luolihao.watermarklab', short_version='0.1.0', build_version='12'):
    distribution_xml = (
        f'<?xml version="1.0" encoding="utf-8"?>'
        f'<installer-gui-script minSpecVersion="1">'
        f'<pkg-ref id="{bundle_id}">'
        f'<bundle-version>'
        f'<bundle id="{bundle_id}" CFBundleShortVersionString="{short_version}" CFBundleVersion="{build_version}" path="WatermarkLab.app"/>'
        f'</bundle-version>'
        f'</pkg-ref>'
        f'</installer-gui-script>'
    ).encode('utf8')
    import gzip
    gzipped_dist = gzip.compress(distribution_xml)
    toc_xml = (
        f'<?xml version="1.0" encoding="UTF-8"?>'
        f'<xar><toc><file id="1"><name>Distribution</name><type>file</type>'
        f'<data><length>{len(gzipped_dist)}</length><offset>0</offset>'
        f'<size>{len(distribution_xml)}</size><encoding style="application/x-gzip"/></data>'
        f'</file></toc></xar>'
    ).encode('utf8')
    toc_comp = zlib.compress(toc_xml)
    header = struct.pack('>4sHHQQI', b'xar!', 28, 1, len(toc_comp), len(toc_xml), 1)
    path.write_bytes(header + toc_comp + gzipped_dist)


class UploadMacOSTestFlightTests(unittest.TestCase):
    def test_read_pkg_metadata_extracts_versions_and_rejects_wrong_bundle_or_non_xar(self):
        with tempfile.TemporaryDirectory() as tmp:
            good = Path(tmp) / 'WatermarkLab.pkg'
            _make_fake_xar_pkg(good, short_version='0.1.0', build_version='15')
            self.assertEqual(
                upload_macos_testflight.read_pkg_metadata(good),
                ('com.luolihao.watermarklab', '0.1.0', '15'),
            )

            other = Path(tmp) / 'other.pkg'
            _make_fake_xar_pkg(other, bundle_id='com.example.other')
            with self.assertRaises(ValueError):
                upload_macos_testflight.read_pkg_metadata(other)

            not_xar = Path(tmp) / 'fake.ipa'
            not_xar.write_bytes(b'PK\x03\x04not-a-pkg')
            with self.assertRaises(ValueError):
                upload_macos_testflight.read_pkg_metadata(not_xar)

    def test_macos_precheck_and_pkg_upload_use_mac_os_platform_only(self):
        with tempfile.TemporaryDirectory() as tmp:
            pkg = Path(tmp) / 'WatermarkLab.pkg'
            _make_fake_xar_pkg(pkg, short_version='0.1.0', build_version='21')
            key_file = Path(tmp) / 'AuthKey.p8'
            key_file.write_text('FAKE-KEY')
            expected_md5, expected_size = asc_common.file_md5_and_size(pkg)

            calls = []

            def fake_asc_request(method, path, token, payload=None):
                calls.append((method, path, payload))
                if method == 'GET' and path.startswith('apps?'):
                    return {'data': [{'id': '6832294428'}]}
                if method == 'GET' and path.startswith('builds?'):
                    self.assertIn('filter[preReleaseVersion.platform]=MAC_OS', path)
                    return {'data': []}
                if method == 'POST' and path == 'buildUploads':
                    self.assertEqual(payload['data']['attributes']['platform'], 'MAC_OS')
                    return {'data': {'id': 'mac-upload-1'}}
                if method == 'POST' and path == 'buildUploadFiles':
                    self.assertEqual(payload['data']['attributes']['uti'], 'com.apple.pkg')
                    return {
                        'data': {
                            'id': 'mac-file-1',
                            'attributes': {
                                'uploadOperations': [
                                    {'method': 'PUT', 'url': 'https://example.invalid/mac-part1', 'offset': 0, 'length': expected_size, 'requestHeaders': []}
                                ]
                            },
                        }
                    }
                if method == 'PATCH' and path == 'buildUploadFiles/mac-file-1':
                    return {'data': {'id': 'mac-file-1'}}
                if method == 'GET' and path == 'buildUploads/mac-upload-1':
                    return {'data': {'attributes': {'state': {'state': 'COMPLETE', 'errors': []}}}}
                raise AssertionError(f'Unexpected call: {method} {path}')

            uploaded_ops = []

            def fake_upload_chunk(path, op):
                uploaded_ops.append((Path(path), op))
                return 200

            with mock.patch.object(asc_common, 'make_jwt', return_value='jwt-token'), \
                 mock.patch.object(asc_common, 'asc_request', side_effect=fake_asc_request), \
                 mock.patch.object(asc_common, 'upload_chunk', side_effect=fake_upload_chunk):
                pre = upload_macos_testflight.check_macos_build_available('21', 'KEY1', 'ISS1', key_file)
                self.assertEqual(pre['platform'], 'MAC_OS')
                self.assertEqual(pre['state'], 'CHECK_ONLY_PASSED')
                self.assertEqual(len(uploaded_ops), 0)

                res = upload_macos_testflight.upload_pkg(pkg, 'KEY1', 'ISS1', key_file, poll_seconds=5)

            self.assertEqual(res['platform'], 'MAC_OS')
            self.assertEqual(res['state'], 'COMPLETE')
            self.assertEqual(len(uploaded_ops), 1)
            patch_call = [c for c in calls if c[0] == 'PATCH'][0]
            self.assertEqual(patch_call[2]['data']['attributes']['sourceFileChecksums']['file'], {'hash': expected_md5, 'algorithm': 'MD5'})


if __name__ == '__main__':
    unittest.main()
