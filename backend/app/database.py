from datetime import datetime, timezone
from pathlib import Path
import sqlite3
import threading
from typing import Optional
import uuid

from .billing import TRIAL_CREDITS
from .models import CloudJob, UserWallet


def _now_iso() -> str:
    return datetime.now(timezone.utc).isoformat()


class Database:
    def __init__(self, db_path: Path):
        self.db_path = Path(db_path)
        self.db_path.parent.mkdir(parents=True, exist_ok=True)
        self._lock = threading.RLock()
        self._conn = sqlite3.connect(str(self.db_path), check_same_thread=False)
        self._conn.row_factory = sqlite3.Row
        self._init_schema()

    def close(self):
        with self._lock:
            self._conn.close()

    def _init_schema(self):
        with self._lock:
            self._conn.execute('PRAGMA journal_mode=WAL;')
            self._conn.executescript(
                """
                CREATE TABLE IF NOT EXISTS users (
                    user_id TEXT PRIMARY KEY,
                    device_id TEXT UNIQUE NOT NULL,
                    app_account_token TEXT,
                    credits_balance INTEGER NOT NULL DEFAULT 0,
                    is_pro INTEGER NOT NULL DEFAULT 0,
                    subscription_tier TEXT,
                    subscription_expires_at TEXT,
                    created_at TEXT NOT NULL
                );
                CREATE TABLE IF NOT EXISTS device_grants (
                    device_id TEXT PRIMARY KEY,
                    granted_at TEXT NOT NULL
                );
                CREATE TABLE IF NOT EXISTS credit_ledger (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    user_id TEXT NOT NULL,
                    job_id TEXT,
                    kind TEXT NOT NULL,
                    delta INTEGER NOT NULL,
                    note TEXT,
                    created_at TEXT NOT NULL
                );
                CREATE TABLE IF NOT EXISTS jobs (
                    id TEXT PRIMARY KEY,
                    user_id TEXT NOT NULL,
                    object_key TEXT NOT NULL,
                    status TEXT NOT NULL,
                    stage_message TEXT NOT NULL,
                    progress REAL NOT NULL DEFAULT 0,
                    start_sec REAL NOT NULL,
                    end_sec REAL NOT NULL,
                    target TEXT NOT NULL,
                    credits_charged INTEGER NOT NULL,
                    credits_refunded INTEGER NOT NULL DEFAULT 0,
                    result_url TEXT,
                    error_message TEXT,
                    created_at TEXT NOT NULL,
                    updated_at TEXT NOT NULL
                );
                CREATE TABLE IF NOT EXISTS iap_transactions (
                    transaction_id TEXT PRIMARY KEY,
                    user_id TEXT NOT NULL,
                    product_id TEXT NOT NULL,
                    credits_granted INTEGER NOT NULL,
                    revoked INTEGER NOT NULL DEFAULT 0,
                    created_at TEXT NOT NULL
                );
                """
            )
            self._conn.commit()

    def get_or_create_anonymous_user(self, device_id: str, app_account_token: Optional[str] = None) -> UserWallet:
        now = _now_iso()
        with self._lock:
            row = self._conn.execute('SELECT * FROM users WHERE device_id = ?', (device_id,)).fetchone()
            if row is None:
                user_id = f'u_{uuid.uuid4().hex[:16]}'
                grant_row = self._conn.execute(
                    'SELECT 1 FROM device_grants WHERE device_id = ?', (device_id,)
                ).fetchone()
                initial_credits = 0 if grant_row else TRIAL_CREDITS
                self._conn.execute(
                    'INSERT INTO users (user_id, device_id, app_account_token, credits_balance, created_at) VALUES (?, ?, ?, ?, ?)',
                    (user_id, device_id, app_account_token, initial_credits, now),
                )
                if initial_credits > 0:
                    self._conn.execute(
                        'INSERT INTO device_grants (device_id, granted_at) VALUES (?, ?)',
                        (device_id, now),
                    )
                    self._conn.execute(
                        'INSERT INTO credit_ledger (user_id, kind, delta, note, created_at) VALUES (?, ?, ?, ?, ?)',
                        (user_id, 'TRIAL_GRANT', initial_credits, '新设备注册体验赠送', now),
                    )
                self._conn.commit()
                row = self._conn.execute('SELECT * FROM users WHERE user_id = ?', (user_id,)).fetchone()
            elif app_account_token and not row['app_account_token']:
                self._conn.execute(
                    'UPDATE users SET app_account_token = ? WHERE user_id = ?',
                    (app_account_token, row['user_id']),
                )
                self._conn.commit()
                row = self._conn.execute('SELECT * FROM users WHERE user_id = ?', (row['user_id'],)).fetchone()
            return self._row_to_wallet(row)

    def get_wallet(self, user_id: str) -> Optional[UserWallet]:
        with self._lock:
            row = self._conn.execute('SELECT * FROM users WHERE user_id = ?', (user_id,)).fetchone()
            if row is None:
                return None
            return self._row_to_wallet(row)

    def find_user_by_app_account_token(self, token: str) -> Optional[str]:
        with self._lock:
            row = self._conn.execute('SELECT user_id FROM users WHERE app_account_token = ?', (token,)).fetchone()
            return row['user_id'] if row else None

    def _row_to_wallet(self, row: sqlite3.Row) -> UserWallet:
        granted = self._conn.execute(
            'SELECT 1 FROM device_grants WHERE device_id = ?', (row['device_id'],)
        ).fetchone() is not None
        return UserWallet(
            user_id=row['user_id'],
            credits_balance=int(row['credits_balance']),
            is_pro=bool(row['is_pro']),
            subscription_tier=row['subscription_tier'],
            subscription_expires_at=row['subscription_expires_at'],
            trial_granted=granted,
        )

    def freeze_credits(self, user_id: str, job_id: str, amount: int) -> bool:
        now = _now_iso()
        with self._lock:
            self._conn.execute('BEGIN IMMEDIATE')
            row = self._conn.execute('SELECT credits_balance FROM users WHERE user_id = ?', (user_id,)).fetchone()
            if row is None or int(row['credits_balance']) < amount:
                self._conn.rollback()
                return False
            self._conn.execute(
                'UPDATE users SET credits_balance = credits_balance - ? WHERE user_id = ?',
                (amount, user_id),
            )
            self._conn.execute(
                'INSERT INTO credit_ledger (user_id, job_id, kind, delta, note, created_at) VALUES (?, ?, ?, ?, ?, ?)',
                (user_id, job_id, 'FREEZE', -amount, '任务启动冻结算力点数', now),
            )
            self._conn.commit()
            return True

    def settle_credits(self, user_id: str, job_id: str, amount: int):
        now = _now_iso()
        with self._lock:
            existing = self._conn.execute(
                'SELECT 1 FROM credit_ledger WHERE job_id = ? AND kind = ?', (job_id, 'SETTLE')
            ).fetchone()
            if existing:
                return
            self._conn.execute(
                'INSERT INTO credit_ledger (user_id, job_id, kind, delta, note, created_at) VALUES (?, ?, ?, ?, ?, ?)',
                (user_id, job_id, 'SETTLE', 0, f'任务成功正式结算 {amount} 点', now),
            )
            self._conn.commit()

    def refund_credits(self, user_id: str, job_id: str, amount: int):
        now = _now_iso()
        with self._lock:
            self._conn.execute('BEGIN IMMEDIATE')
            existing = self._conn.execute(
                'SELECT 1 FROM credit_ledger WHERE job_id = ? AND kind = ?', (job_id, 'REFUND')
            ).fetchone()
            if existing:
                self._conn.rollback()
                return
            self._conn.execute(
                'UPDATE users SET credits_balance = credits_balance + ? WHERE user_id = ?',
                (amount, user_id),
            )
            self._conn.execute(
                'INSERT INTO credit_ledger (user_id, job_id, kind, delta, note, created_at) VALUES (?, ?, ?, ?, ?, ?)',
                (user_id, job_id, 'REFUND', amount, '云端任务失败全额退还点数', now),
            )
            self._conn.execute(
                'UPDATE jobs SET credits_refunded = ?, updated_at = ? WHERE id = ?',
                (amount, now, job_id),
            )
            self._conn.commit()

    def get_ledger(self, user_id: str) -> list[dict]:
        with self._lock:
            rows = self._conn.execute(
                'SELECT kind, delta, job_id, note, created_at FROM credit_ledger WHERE user_id = ? ORDER BY id DESC',
                (user_id,),
            ).fetchall()
            return [dict(r) for r in rows]

    def grant_iap_transaction(
        self,
        user_id: str,
        transaction_id: str,
        product_id: str,
        credits: int,
        is_subscription: bool,
        tier: Optional[str] = None,
        expires_at: Optional[str] = None,
    ) -> tuple[UserWallet, bool]:
        now = _now_iso()
        with self._lock:
            self._conn.execute('BEGIN IMMEDIATE')
            existing = self._conn.execute(
                'SELECT 1 FROM iap_transactions WHERE transaction_id = ?', (transaction_id,)
            ).fetchone()
            if existing:
                self._conn.rollback()
                row = self._conn.execute('SELECT * FROM users WHERE user_id = ?', (user_id,)).fetchone()
                return self._row_to_wallet(row), True

            self._conn.execute(
                'INSERT INTO iap_transactions (transaction_id, user_id, product_id, credits_granted, created_at) VALUES (?, ?, ?, ?, ?)',
                (transaction_id, user_id, product_id, credits, now),
            )
            if is_subscription:
                self._conn.execute(
                    'UPDATE users SET credits_balance = credits_balance + ?, is_pro = 1, subscription_tier = ?, subscription_expires_at = ? WHERE user_id = ?',
                    (credits, tier or product_id, expires_at, user_id),
                )
            else:
                self._conn.execute(
                    'UPDATE users SET credits_balance = credits_balance + ? WHERE user_id = ?',
                    (credits, user_id),
                )
            self._conn.execute(
                'INSERT INTO credit_ledger (user_id, kind, delta, note, created_at) VALUES (?, ?, ?, ?, ?)',
                (user_id, 'IAP_GRANT', credits, f'内购 {product_id} 到账', now),
            )
            self._conn.commit()
            row = self._conn.execute('SELECT * FROM users WHERE user_id = ?', (user_id,)).fetchone()
            return self._row_to_wallet(row), False

    def revoke_iap_transaction(self, transaction_id: str, clear_subscription: bool = False):
        now = _now_iso()
        with self._lock:
            self._conn.execute('BEGIN IMMEDIATE')
            tx = self._conn.execute(
                'SELECT * FROM iap_transactions WHERE transaction_id = ?', (transaction_id,)
            ).fetchone()
            if not tx or tx['revoked']:
                self._conn.rollback()
                return
            self._conn.execute(
                'UPDATE iap_transactions SET revoked = 1 WHERE transaction_id = ?', (transaction_id,)
            )
            user = self._conn.execute('SELECT * FROM users WHERE user_id = ?', (tx['user_id'],)).fetchone()
            if user:
                deduct = min(int(user['credits_balance']), int(tx['credits_granted']))
                if clear_subscription:
                    self._conn.execute(
                        'UPDATE users SET credits_balance = credits_balance - ?, is_pro = 0, subscription_tier = NULL WHERE user_id = ?',
                        (deduct, tx['user_id']),
                    )
                else:
                    self._conn.execute(
                        'UPDATE users SET credits_balance = credits_balance - ? WHERE user_id = ?',
                        (deduct, tx['user_id']),
                    )
                if deduct > 0:
                    self._conn.execute(
                        'INSERT INTO credit_ledger (user_id, kind, delta, note, created_at) VALUES (?, ?, ?, ?, ?)',
                        (tx['user_id'], 'IAP_REVOKE', -deduct, f'苹果退款撤回 {tx["product_id"]}', now),
                    )
            self._conn.commit()

    def create_job(self, job_id: str, user_id: str, object_key: str, start: float, end: float,
                   target: str, credits_charged: int) -> CloudJob:
        now = _now_iso()
        with self._lock:
            self._conn.execute(
                """
                INSERT INTO jobs (id, user_id, object_key, status, stage_message, progress,
                                  start_sec, end_sec, target, credits_charged, created_at, updated_at)
                VALUES (?, ?, ?, 'queued', '任务已提交，等待云端调度…', 0.05, ?, ?, ?, ?, ?, ?)
                """,
                (job_id, user_id, object_key, start, end, target, credits_charged, now, now),
            )
            self._conn.commit()
        return self.get_job(job_id)

    def update_job(self, job_id: str, *, status: str, stage_message: str, progress: float,
                   result_url: Optional[str] = None, error_message: Optional[str] = None):
        now = _now_iso()
        with self._lock:
            self._conn.execute(
                """
                UPDATE jobs
                SET status = ?, stage_message = ?, progress = ?,
                    result_url = COALESCE(?, result_url),
                    error_message = COALESCE(?, error_message),
                    updated_at = ?
                WHERE id = ?
                """,
                (status, stage_message, progress, result_url, error_message, now, job_id),
            )
            self._conn.commit()

    def get_job(self, job_id: str) -> Optional[CloudJob]:
        with self._lock:
            row = self._conn.execute('SELECT * FROM jobs WHERE id = ?', (job_id,)).fetchone()
            if row is None:
                return None
            return CloudJob(
                id=row['id'],
                status=row['status'],
                stage_message=row['stage_message'],
                progress=float(row['progress']),
                start=float(row['start_sec']),
                end=float(row['end_sec']),
                target=row['target'],
                credits_charged=int(row['credits_charged']),
                credits_refunded=int(row['credits_refunded']),
                result_url=row['result_url'],
                error_message=row['error_message'],
                created_at=row['created_at'],
                updated_at=row['updated_at'],
            )
