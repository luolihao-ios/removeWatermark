from datetime import datetime, timedelta, timezone
import importlib.util
from pathlib import Path
import tempfile
import unittest
from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import rsa
from cryptography.hazmat.primitives.serialization import pkcs12
from cryptography.x509.oid import NameOID

ROOT = Path(__file__).resolve().parents[1]


class PrepareSigningTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
        name = x509.Name([x509.NameAttribute(NameOID.COMMON_NAME, '仅测试证书')])
        now = datetime.now(timezone.utc)
        cls.cert = (x509.CertificateBuilder().subject_name(name).issuer_name(name)
                    .public_key(cls.key.public_key()).serial_number(1234)
                    .not_valid_before(now - timedelta(days=1)).not_valid_after(now + timedelta(days=1))
                    .sign(cls.key, hashes.SHA256()))

    def setUp(self):
        spec = importlib.util.spec_from_file_location('prepare_signing', ROOT / 'scripts/prepare_signing.py')
        self.module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.module)

    def original(self):
        return pkcs12.serialize_key_and_certificates(b'test', self.key, self.cert, None,
                                                     serialization.BestAvailableEncryption(b'original-password'))

    def test_conversion_preserves_exact_certificate_and_private_key(self):
        with tempfile.TemporaryDirectory() as folder:
            source, destination = Path(folder) / 'original.p12', Path(folder) / 'compatible.p12'
            original = self.original()
            source.write_bytes(original)
            password, fingerprint = self.module.prepare_import(source, 'original-password', destination)
            key, cert, _ = pkcs12.load_key_and_certificates(destination.read_bytes(), password.encode())
            self.assertEqual(cert.public_bytes(serialization.Encoding.DER), self.cert.public_bytes(serialization.Encoding.DER))
            self.assertEqual(key.private_numbers(), self.key.private_numbers())
            self.assertEqual(fingerprint, self.cert.fingerprint(hashes.SHA1()).hex().upper())
            self.assertEqual(source.read_bytes(), original)
            self.assertNotEqual(password, 'original-password')

    def test_invalid_password_leaves_no_output_and_does_not_disclose_password(self):
        with tempfile.TemporaryDirectory() as folder:
            source, destination = Path(folder) / 'original.p12', Path(folder) / 'compatible.p12'
            source.write_bytes(self.original())
            with self.assertRaises(ValueError) as caught:
                self.module.prepare_import(source, 'wrong-secret-password', destination)
            self.assertFalse(destination.exists())
            self.assertNotIn('wrong-secret-password', str(caught.exception))

    def test_existing_material_must_never_be_overwritten(self):
        with tempfile.TemporaryDirectory() as folder:
            source = Path(folder) / 'original.p12'
            original = self.original()
            source.write_bytes(original)
            with self.assertRaises(ValueError):
                self.module.prepare_import(source, 'original-password', source)
            destination = Path(folder) / 'existing.p12'
            destination.write_bytes(b'keep')
            with self.assertRaises(ValueError):
                self.module.prepare_import(source, 'original-password', destination)
            self.assertEqual(source.read_bytes(), original)
            self.assertEqual(destination.read_bytes(), b'keep')

    def test_certificate_mismatch_is_rejected_before_writing_output(self):
        with tempfile.TemporaryDirectory() as folder:
            source, destination = Path(folder) / 'original.p12', Path(folder) / 'compatible.p12'
            source.write_bytes(self.original())
            with self.assertRaises(ValueError):
                self.module.prepare_import(source, 'original-password', destination, '0' * 40)
            self.assertFalse(destination.exists())


if __name__ == '__main__':
    unittest.main()
