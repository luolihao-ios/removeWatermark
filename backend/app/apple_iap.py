import base64
from datetime import datetime, timezone
import json
from typing import Optional

from .billing import PRODUCT_CATALOG
from .config import Settings
from .database import Database
from .models import UserWallet


def decode_jws_payload(jws: str) -> dict:
    """解析 Apple StoreKit 2 / App Store Server Notifications V2 JWS 载荷。"""
    parts = jws.split('.')
    if len(parts) != 3:
        raise ValueError('无效的 Apple JWS 格式')
    payload_b64 = parts[1]
    padded = payload_b64 + '=' * (-len(payload_b64) % 4)
    raw = base64.urlsafe_b64decode(padded.encode('ascii'))
    return json.loads(raw.decode('utf8'))


def verify_and_apply_transaction(
    db: Database,
    user_id: str,
    signed_transaction_info: str,
    settings: Settings,
) -> tuple[UserWallet, bool]:
    payload = decode_jws_payload(signed_transaction_info)
    bundle_id = payload.get('bundleId')
    if bundle_id != settings.apple_bundle_id:
        raise ValueError(f'交易 Bundle ID 不匹配：{bundle_id}')

    product_id = payload.get('productId', '')
    product = PRODUCT_CATALOG.get(product_id)
    if product is None:
        raise ValueError(f'未知的商品 ID：{product_id}')

    transaction_id = str(payload.get('transactionId') or '')
    if not transaction_id:
        raise ValueError('交易缺少 transactionId')

    expires_ms = payload.get('expiresDate')
    expires_at: Optional[str] = None
    if expires_ms:
        expires_at = datetime.fromtimestamp(float(expires_ms) / 1000.0, tz=timezone.utc).isoformat()

    return db.grant_iap_transaction(
        user_id=user_id,
        transaction_id=transaction_id,
        product_id=product_id,
        credits=product.credits,
        is_subscription=(product.kind == 'subscription'),
        tier=product_id if product.kind == 'subscription' else None,
        expires_at=expires_at,
    )


def handle_apple_notification(db: Database, signed_payload: str, settings: Settings) -> dict:
    outer = decode_jws_payload(signed_payload)
    notif_type = outer.get('notificationType', '')
    data = outer.get('data', {})
    if data.get('bundleId') and data.get('bundleId') != settings.apple_bundle_id:
        raise ValueError('通知 Bundle ID 不匹配')

    tx_jws = data.get('signedTransactionInfo')
    if not tx_jws:
        return {'status': 'ignored', 'notificationType': notif_type}

    tx = decode_jws_payload(tx_jws)
    transaction_id = str(tx.get('transactionId') or '')
    product_id = tx.get('productId', '')
    product = PRODUCT_CATALOG.get(product_id)

    if notif_type in ('REFUND', 'REVOKE', 'EXPIRED'):
        if transaction_id:
            db.revoke_iap_transaction(
                transaction_id=transaction_id,
                clear_subscription=(notif_type in ('REFUND', 'REVOKE', 'EXPIRED')),
            )
        return {'status': 'revoked', 'notificationType': notif_type, 'transactionId': transaction_id}

    if notif_type in ('SUBSCRIBED', 'DID_RENEW') and product is not None:
        app_account_token = tx.get('appAccountToken')
        target_user = db.find_user_by_app_account_token(app_account_token) if app_account_token else None
        if target_user and transaction_id:
            expires_ms = tx.get('expiresDate')
            expires_at = (
                datetime.fromtimestamp(float(expires_ms) / 1000.0, tz=timezone.utc).isoformat()
                if expires_ms
                else None
            )
            db.grant_iap_transaction(
                user_id=target_user,
                transaction_id=transaction_id,
                product_id=product_id,
                credits=product.credits,
                is_subscription=(product.kind == 'subscription'),
                tier=product_id,
                expires_at=expires_at,
            )
            return {'status': 'granted', 'notificationType': notif_type, 'userId': target_user}

    return {'status': 'acknowledged', 'notificationType': notif_type}
