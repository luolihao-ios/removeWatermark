from pathlib import Path
from typing import Optional
import boto3
from botocore.config import Config

from .config import Settings


class StorageService:
    def __init__(self, settings: Settings):
        self.settings = settings
        self.use_r2 = bool(
            settings.r2_endpoint_url
            and settings.r2_access_key_id
            and settings.r2_secret_access_key
            and settings.r2_bucket
        )
        self.local_root = Path(settings.local_storage_dir).resolve()
        self.local_root.mkdir(parents=True, exist_ok=True)
        self._s3 = None
        if self.use_r2:
            self._s3 = boto3.client(
                's3',
                endpoint_url=settings.r2_endpoint_url,
                aws_access_key_id=settings.r2_access_key_id,
                aws_secret_access_key=settings.r2_secret_access_key,
                config=Config(signature_version='s3v4'),
                region_name='auto',
            )

    def _safe_local_path(self, object_key: str) -> Path:
        clean = object_key.lstrip('/')
        resolved = (self.local_root / clean).resolve()
        if not resolved.is_relative_to(self.local_root):
            raise ValueError('无效的对象存储路径')
        resolved.parent.mkdir(parents=True, exist_ok=True)
        return resolved

    def presign_upload(self, object_key: str, content_type: str, base_url: str) -> tuple[str, str]:
        if self.use_r2 and self._s3 is not None:
            put_url = self._s3.generate_presigned_url(
                'put_object',
                Params={'Bucket': self.settings.r2_bucket, 'Key': object_key, 'ContentType': content_type},
                ExpiresIn=900,
            )
            get_url = self.presign_download(object_key, base_url)
            return put_url, get_url
        root = base_url.rstrip('/')
        url = f'{root}/v1/storage/local/{object_key}'
        return url, url

    def presign_download(self, object_key: str, base_url: str) -> str:
        if self.use_r2 and self._s3 is not None:
            if self.settings.r2_public_base_url:
                return f'{self.settings.r2_public_base_url}/{object_key}'
            return self._s3.generate_presigned_url(
                'get_object',
                Params={'Bucket': self.settings.r2_bucket, 'Key': object_key},
                ExpiresIn=3600,
            )
        return f'{base_url.rstrip("/")}/v1/storage/local/{object_key}'

    def write_local_bytes(self, object_key: str, data: bytes):
        path = self._safe_local_path(object_key)
        path.write_bytes(data)

    def read_local_bytes(self, object_key: str) -> Optional[bytes]:
        path = self._safe_local_path(object_key)
        if not path.exists():
            return None
        return path.read_bytes()

    def upload_result_bytes(self, object_key: str, data: bytes, base_url: str) -> str:
        if self.use_r2 and self._s3 is not None:
            self._s3.put_object(
                Bucket=self.settings.r2_bucket,
                Key=object_key,
                Body=data,
                ContentType='video/mp4',
            )
            return self.presign_download(object_key, base_url)
        self.write_local_bytes(object_key, data)
        return self.presign_download(object_key, base_url)

    def download_input_bytes(self, object_key: str) -> Optional[bytes]:
        if self.use_r2 and self._s3 is not None:
            resp = self._s3.get_object(Bucket=self.settings.r2_bucket, Key=object_key)
            return resp['Body'].read()
        return self.read_local_bytes(object_key)
