from __future__ import annotations

import base64
import hashlib

from cryptography.fernet import Fernet, InvalidToken, MultiFernet

from app.config import get_settings

_SECRET_PREFIX = "enc:v1:"


def _derive_fernet_key(material: str, salt: str) -> bytes:
    digest = hashlib.sha256(f"{salt}:{material}".encode("utf-8")).digest()
    return base64.urlsafe_b64encode(digest)


def build_multi_fernet(legacy_salt: str = "nomi-secret-v1") -> MultiFernet:
    """Build a MultiFernet instance preferring NOMI_ENCRYPTION_KEY with fallback to legacy keys.

    - Primary key: derived from NOMI_ENCRYPTION_KEY when set, otherwise NOMI_ACCESS_TOKEN.
    - Fallback keys: legacy salt derived from NOMI_ACCESS_TOKEN so rotating keys or introducing
      NOMI_ENCRYPTION_KEY does not break decryption of previously persisted credentials.
    """
    cfg = get_settings()
    keys: list[Fernet] = []
    seen: set[bytes] = set()

    def _add(material: str, salt: str) -> None:
        m = (material or "").strip()
        if not m:
            return
        k = _derive_fernet_key(m, salt)
        if k not in seen:
            seen.add(k)
            keys.append(Fernet(k))

    primary_material = cfg.encryption_key.strip() or cfg.access_token.strip() or "nomi-fallback-key"
    _add(primary_material, legacy_salt)
    if cfg.encryption_key.strip() and cfg.access_token.strip():
        _add(cfg.access_token.strip(), legacy_salt)
    # Also support default unified salt when decrypting cross-migrated secrets
    if legacy_salt != "nomi-secret-v1":
        _add(primary_material, "nomi-secret-v1")
        if cfg.access_token.strip():
            _add(cfg.access_token.strip(), "nomi-secret-v1")

    return MultiFernet(keys)


def encrypt_fernet(plaintext: str, *, legacy_salt: str = "nomi-secret-v1") -> str:
    """Encrypt a secret into a bare Fernet token (compatible with existing connector fields)."""
    raw = (plaintext or "").strip()
    if not raw:
        return ""
    return build_multi_fernet(legacy_salt).encrypt(raw.encode("utf-8")).decode("ascii")


def decrypt_fernet(ciphertext: str, *, legacy_salt: str = "nomi-secret-v1") -> str:
    """Decrypt a bare Fernet token; returns empty string on invalid token."""
    raw = (ciphertext or "").strip()
    if not raw:
        return ""
    try:
        return build_multi_fernet(legacy_salt).decrypt(raw.encode("ascii")).decode("utf-8")
    except (InvalidToken, ValueError, Exception):
        return ""


def encrypt_secret(plaintext: str) -> str:
    """Encrypt a secret with `enc:v1:` prefix for transparent migration of formerly plaintext columns."""
    raw = (plaintext or "").strip()
    if not raw:
        return ""
    if raw.startswith(_SECRET_PREFIX):
        return raw
    token = encrypt_fernet(raw, legacy_salt="nomi-secret-v1")
    return f"{_SECRET_PREFIX}{token}"


def decrypt_secret(stored: str) -> str:
    """Decrypt an `enc:v1:` value or return legacy plaintext as-is for zero-downtime migration."""
    raw = (stored or "").strip()
    if not raw:
        return ""
    if not raw.startswith(_SECRET_PREFIX):
        return raw
    token = raw[len(_SECRET_PREFIX) :]
    return decrypt_fernet(token, legacy_salt="nomi-secret-v1")
