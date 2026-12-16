from dataclasses import dataclass
import os
from pathlib import Path


def _load_dotenv_if_present() -> None:
    """Lightweight .env loader (does not override already-exported env vars)."""
    env_path = Path(__file__).resolve().parent.parent / '.env'
    if not env_path.is_file():
        return
    for raw_line in env_path.read_text(encoding='utf-8').splitlines():
        line = raw_line.strip()
        if not line or line.startswith('#') or '=' not in line:
            continue
        k, v = line.split('=', 1)
        k = k.strip()
        v = v.strip().strip('"').strip("'")
        if k and k not in os.environ:
            os.environ[k] = v


@dataclass(frozen=True)
class Settings:
    mock_mode: bool = True
    database_path: Path = Path('./data/watermarklab.db')
    local_storage_dir: Path = Path('./data/storage')
    jwt_secret: str = 'dev-change-me-in-production'

    openai_api_key: str = ''
    openai_base_url: str = 'https://api.openai.com/v1'
    openai_model: str = 'gpt-4o-mini'

    ark_base_url: str = 'https://ark.cn-beijing.volces.com/api/v3'
    ark_api_key: str = ''
    ark_llm_model: str = 'doubao-seed-2-1-turbo-260628'
    ark_video_model: str = 'doubao-seedance-2-5-260628'

    mediakit_base_url: str = 'https://mediakit.cn-beijing.volces.com'
    mediakit_api_key: str = ''
    mediakit_erase_model_version: str = 'v5'
    mediakit_output_encode_mode: str = 'Quality'

    fal_key: str = ''
    fal_sam2_model: str = 'fal-ai/sam2/video'
    fal_inpaint_model: str = 'fal-ai/propainter'

    r2_endpoint_url: str = ''
    r2_access_key_id: str = ''
    r2_secret_access_key: str = ''
    r2_bucket: str = 'watermarklab-clips'
    r2_public_base_url: str = ''

    apple_bundle_id: str = 'com.luolihao.watermarklab'
    apple_shared_env: str = 'Sandbox'

    @classmethod
    def from_env(cls) -> 'Settings':
        _load_dotenv_if_present()
        return cls(
            mock_mode=os.environ.get('MOCK_MODE', 'true').strip().lower() in ('1', 'true', 'yes'),
            database_path=Path(os.environ.get('DATABASE_PATH', './data/watermarklab.db')),
            local_storage_dir=Path(os.environ.get('LOCAL_STORAGE_DIR', './data/storage')),
            jwt_secret=os.environ.get('JWT_SECRET', 'dev-change-me-in-production'),
            openai_api_key=os.environ.get('OPENAI_API_KEY', '').strip(),
            openai_base_url=os.environ.get('OPENAI_BASE_URL', 'https://api.openai.com/v1').strip().rstrip('/'),
            openai_model=os.environ.get('OPENAI_MODEL', 'gpt-4o-mini').strip(),
            ark_base_url=os.environ.get('ARK_BASE_URL', 'https://ark.cn-beijing.volces.com/api/v3').strip().rstrip('/'),
            ark_api_key=(
                os.environ.get('ARK_API_KEY', '').strip()
                or os.environ.get('VOLCENGINE_API_KEY', '').strip()
                or os.environ.get('MEDIAKIT_API_KEY', '').strip()
            ),
            ark_llm_model=os.environ.get('ARK_LLM_MODEL', 'doubao-seed-2-1-turbo-260628').strip(),
            ark_video_model=os.environ.get('ARK_VIDEO_MODEL', 'doubao-seedance-2-0-mini-260615').strip(),
            mediakit_base_url=os.environ.get('MEDIAKIT_BASE_URL', 'https://mediakit.cn-beijing.volces.com').strip().rstrip('/'),
            mediakit_api_key=(
                os.environ.get('MEDIAKIT_API_KEY', '').strip()
                or os.environ.get('VOLCENGINE_API_KEY', '').strip()
                or os.environ.get('ARK_API_KEY', '').strip()
            ),
            mediakit_erase_model_version=os.environ.get('MEDIAKIT_ERASE_MODEL_VERSION', 'v5').strip() or 'v5',
            mediakit_output_encode_mode=os.environ.get('MEDIAKIT_OUTPUT_ENCODE_MODE', 'Quality').strip() or 'Quality',
            fal_key=os.environ.get('FAL_KEY', '').strip(),
            fal_sam2_model=os.environ.get('FAL_SAM2_MODEL', 'fal-ai/sam2/video').strip(),
            fal_inpaint_model=os.environ.get('FAL_INPAINT_MODEL', 'fal-ai/propainter').strip(),
            r2_endpoint_url=os.environ.get('R2_ENDPOINT_URL', '').strip(),
            r2_access_key_id=os.environ.get('R2_ACCESS_KEY_ID', '').strip(),
            r2_secret_access_key=os.environ.get('R2_SECRET_ACCESS_KEY', '').strip(),
            r2_bucket=os.environ.get('R2_BUCKET', 'watermarklab-clips').strip(),
            r2_public_base_url=os.environ.get('R2_PUBLIC_BASE_URL', '').strip().rstrip('/'),
            apple_bundle_id=os.environ.get('APPLE_BUNDLE_ID', 'com.luolihao.watermarklab').strip(),
            apple_shared_env=os.environ.get('APPLE_SHARED_ENV', 'Sandbox').strip(),
        )
