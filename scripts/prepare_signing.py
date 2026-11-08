"""将既有 P12 转为 macOS security import 兼容容器，不更换证书或私钥。"""
import os
from pathlib import Path
import plistlib
import secrets
import sys
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.serialization import pkcs12


def prepare_import(source, password, destination, expected_fingerprint=None):
    source, destination = Path(source), Path(destination)
    if source.resolve() == destination.resolve() or destination.exists():
        raise ValueError('拒绝覆盖已有签名材料')
    try:
        key, cert, chain = pkcs12.load_key_and_certificates(source.read_bytes(), password.encode('utf8'))
        if key is None or cert is None:
            raise ValueError('缺少私钥或证书')
        public_format = serialization.PublicFormat.SubjectPublicKeyInfo
        if (key.public_key().public_bytes(serialization.Encoding.DER, public_format) !=
                cert.public_key().public_bytes(serialization.Encoding.DER, public_format)):
            raise ValueError('证书与私钥不匹配')
    except Exception:
        raise ValueError('现有 P12 未通过密码、私钥及证书完整性校验') from None
    fingerprint = cert.fingerprint(hashes.SHA1()).hex().upper()
    if expected_fingerprint is not None and fingerprint != expected_fingerprint.upper():
        raise ValueError('签名证书与净帧描述文件不匹配')
    temporary_password = secrets.token_urlsafe(36)
    encryption = (serialization.PrivateFormat.PKCS12.encryption_builder().kdf_rounds(50000)
                  .key_cert_algorithm(pkcs12.PBES.PBESv1SHA1And3KeyTripleDESCBC)
                  .hmac_hash(hashes.SHA1()).build(temporary_password.encode('ascii')))
    normalized = pkcs12.serialize_key_and_certificates(b'WatermarkLab signing', key, cert, chain, encryption)
    with destination.open('xb') as stream:
        destination.chmod(0o600)
        stream.write(normalized)
    return temporary_password, fingerprint


if __name__ == '__main__':
    profile = plistlib.loads(Path(sys.argv[3]).read_bytes())
    expected = hashes.Hash(hashes.SHA1())
    expected.update(profile['DeveloperCertificates'][0])
    password, fingerprint = prepare_import(sys.argv[1], os.environ['CERTIFICATE_PASSWORD'], sys.argv[2],
                                           expected.finalize().hex())
    print(f'::add-mask::{password}')
    with open(os.environ['GITHUB_ENV'], 'a') as output:
        output.write(f'IMPORT_CERTIFICATE_PASSWORD={password}\n')
    print(f'P12 完整性与描述文件匹配检查通过；兼容容器已生成；证书指纹 {fingerprint}')
