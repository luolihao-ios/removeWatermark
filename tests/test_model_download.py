import hashlib
import importlib.util
from pathlib import Path
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class ModelDownloadTests(unittest.TestCase):
    def setUp(self):
        spec = importlib.util.spec_from_file_location('download_model', ROOT / 'scripts/download_model.py')
        self.module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.module)

    def test_valid_file_is_reused_without_network(self):
        with tempfile.TemporaryDirectory() as folder:
            target = Path(folder) / 'weight.bin'
            target.write_bytes(b'actual weights')
            digest = hashlib.sha256(b'actual weights').hexdigest()
            self.module.fetch_verified('invalid://no-network', target, digest, len(b'actual weights'))
            self.assertEqual(target.read_bytes(), b'actual weights')

    def test_bad_download_never_replaces_existing_file(self):
        with tempfile.TemporaryDirectory() as folder:
            source = Path(folder) / 'source.bin'
            source.write_bytes(b'corrupt')
            target = Path(folder) / 'weight.bin'
            target.write_bytes(b'previous version')
            with self.assertRaises(ValueError):
                self.module.fetch_verified(source.as_uri(), target, '0' * 64, 7)
            self.assertEqual(target.read_bytes(), b'previous version')
            self.assertFalse(target.with_suffix('.bin.part').exists())

    def test_wrong_size_is_rejected_even_with_matching_hash(self):
        with tempfile.TemporaryDirectory() as folder:
            source = Path(folder) / 'source.bin'
            source.write_bytes(b'weights')
            target = Path(folder) / 'weight.bin'
            with self.assertRaises(ValueError):
                self.module.fetch_verified(source.as_uri(), target, hashlib.sha256(b'weights').hexdigest(), 100)
            self.assertFalse(target.exists())


if __name__ == '__main__':
    unittest.main()
