from __future__ import annotations

import asyncio
import base64
import hashlib
import hmac
import logging
import re
import secrets
import time
from datetime import datetime, timedelta, timezone
from typing import Any

import httpx
import jwt
from fastapi import HTTPException, status
from sqlalchemy import func, or_, select, update
from sqlalchemy.exc import IntegrityError
from sqlalchemy.ext.asyncio import AsyncSession

from app.config import get_settings
from app.db.models import (
    AppSetting,
    Briefing,
    EmailAccount,
    LocationSnapshot,
    MemoryItem,
    ModelProvider,
    StreamMessage,
    SyncedEmail,
    SyncedEvent,
    User,
    UserSession,
    new_shortcut_token,
)
from app.schemas import (
    AppleAuthRequest,
    AuthResponse,
    ChangePasswordRequest,
    LoginRequest,
    RegisterRequest,
    UserOut,
)

from app.services.device_service import (
    mark_device_offline_if_no_active_sessions,
    upsert_device_from_auth,
)

logger = logging.getLogger(__name__)

EMAIL_RE = re.compile(r"^[^@\s]+@[^@\s]+\.[^@\s]+$")
USERNAME_RE = re.compile(r"^[a-zA-Z0-9._-]{3,32}$")

APPLE_JWKS_URL = "https://appleid.apple.com/auth/keys"
APPLE_ISSUER = "https://appleid.apple.com"
_apple_jwks_cache: tuple[float, dict[str, Any]] | None = None
_APPLE_JWKS_TTL_SECONDS = 3600.0


def user_to_out(user: User) -> UserOut:
    return UserOut(
        id=user.id,
        email=user.email,
        username=user.username,
        display_name=user.display_name,
        is_admin=user.is_admin,
        has_password=bool(user.password_hash),
        has_apple_linked=bool(user.apple_sub),
        shortcut_token=user.shortcut_token,
        created_at=user.created_at,
    )


def hash_password(password: str) -> str:
    salt = secrets.token_bytes(16)
    n, r, p = 2**14, 8, 1
    dk = hashlib.scrypt(password.encode("utf-8"), salt=salt, n=n, r=r, p=p, dklen=32)
    salt_b64 = base64.b64encode(salt).decode("ascii")
    dk_b64 = base64.b64encode(dk).decode("ascii")
    return f"scrypt${n}${r}${p}${salt_b64}${dk_b64}"


def verify_password(password: str, stored_hash: str) -> bool:
    if not stored_hash or not stored_hash.startswith("scrypt$"):
        return False
    try:
        _, n_s, r_s, p_s, salt_b64, dk_b64 = stored_hash.split("$", 5)
        salt = base64.b64decode(salt_b64)
        expected = base64.b64decode(dk_b64)
        dk = hashlib.scrypt(
            password.encode("utf-8"),
            salt=salt,
            n=int(n_s),
            r=int(r_s),
            p=int(p_s),
            dklen=len(expected),
        )
        return hmac.compare_digest(dk, expected)
    except Exception:
        return False


def hash_session_token(raw_token: str) -> str:
    return hashlib.sha256(raw_token.encode("utf-8")).hexdigest()


def _normalize_email(raw: str | None) -> str | None:
    if raw is None:
        return None
    cleaned = raw.strip().lower()
    return cleaned or None


def _normalize_username(raw: str | None) -> str | None:
    if raw is None:
        return None
    cleaned = raw.strip().lower()
    return cleaned or None


async def _is_first_user(db: AsyncSession) -> bool:
    res = await db.execute(select(func.count(User.id)))
    return (res.scalar() or 0) == 0


async def claim_legacy_data(db: AsyncSession, user_id: str) -> None:
    """Assign all pre-multi-user rows (user_id IS NULL) to the first admin user."""
    legacy_tables = [
        StreamMessage,
        MemoryItem,
        Briefing,
        SyncedEvent,
        ModelProvider,
        AppSetting,
        EmailAccount,
        SyncedEmail,
        LocationSnapshot,
    ]
    for model in legacy_tables:
        await db.execute(
            update(model).where(model.user_id.is_(None)).values(user_id=user_id)
        )


async def create_session(
    db: AsyncSession,
    user: User,
    device_name: str = "",
    device_id: str = "",
    device_type: str = "",
    model_name: str = "",
    os_name: str = "",
    os_version: str = "",
) -> AuthResponse:
    cfg = get_settings()
    now = datetime.now(timezone.utc)
    expires_at = now + timedelta(days=cfg.session_ttl_days)
    raw_token = f"nomi_sess_{secrets.token_urlsafe(32)}"
    clean_device_id = device_id.strip()[:80]
    sess = UserSession(
        user_id=user.id,
        token_hash=hash_session_token(raw_token),
        device_id=clean_device_id,
        device_name=device_name.strip()[:120],
        expires_at=expires_at,
        created_at=now,
        last_used_at=now,
    )
    db.add(sess)
    if clean_device_id:
        await upsert_device_from_auth(
            db,
            user_id=user.id,
            device_id=clean_device_id,
            device_name=device_name,
            device_type=device_type,
            model_name=model_name,
            os_name=os_name,
            os_version=os_version,
        )
    await db.commit()
    return AuthResponse(
        access_token=raw_token,
        expires_at=expires_at,
        user=user_to_out(user),
    )


async def resolve_session_user(db: AsyncSession, raw_token: str) -> tuple[User, UserSession] | None:
    if not raw_token:
        return None
    token_hash = hash_session_token(raw_token)
    res = await db.execute(
        select(UserSession).where(
            UserSession.token_hash == token_hash,
            UserSession.revoked_at.is_(None),
        )
    )
    sess = res.scalar_one_or_none()
    if sess is None:
        return None

    now = datetime.now(timezone.utc)
    exp = sess.expires_at if sess.expires_at.tzinfo else sess.expires_at.replace(tzinfo=timezone.utc)
    if exp <= now:
        return None

    user_res = await db.execute(select(User).where(User.id == sess.user_id))
    user = user_res.scalar_one_or_none()
    if user is None:
        return None

    # Sliding window touch (update at most once per hour to avoid excessive writes)
    last_used = (
        sess.last_used_at
        if sess.last_used_at.tzinfo
        else sess.last_used_at.replace(tzinfo=timezone.utc)
    )
    if (now - last_used).total_seconds() > 3600:
        cfg = get_settings()
        sess.last_used_at = now
        sess.expires_at = now + timedelta(days=cfg.session_ttl_days)
        await db.commit()

    return user, sess


async def resolve_shortcut_user(db: AsyncSession, candidate_token: str) -> User | None:
    if not candidate_token:
        return None

    # 1. Per-user shortcut token
    res = await db.execute(select(User).where(User.shortcut_token == candidate_token))
    user = res.scalar_one_or_none()
    if user is not None:
        return user

    # 2. Legacy global NOMI_ACCESS_TOKEN -> map to first admin user
    cfg = get_settings()
    if cfg.access_token and secrets.compare_digest(candidate_token, cfg.access_token):
        admin_res = await db.execute(
            select(User).where(User.is_admin.is_(True)).order_by(User.created_at.asc()).limit(1)
        )
        admin = admin_res.scalar_one_or_none()
        if admin is not None:
            return admin

    return None


async def register_user(db: AsyncSession, payload: RegisterRequest) -> AuthResponse:
    email = _normalize_email(payload.email)
    username = _normalize_username(payload.username)

    if not email and not username:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="请至少填写邮箱或用户名",
        )
    if email and not EMAIL_RE.match(email):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="邮箱格式不正确",
        )
    if username and not USERNAME_RE.match(username):
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="用户名需为 3-32 位字母、数字或 ._-",
        )

    if email:
        ex = await db.execute(select(User).where(User.email == email))
        if ex.scalar_one_or_none() is not None:
            raise HTTPException(
                status_code=status.HTTP_409_CONFLICT,
                detail="该邮箱已被注册",
            )
    if username:
        ex = await db.execute(select(User).where(User.username == username))
        if ex.scalar_one_or_none() is not None:
            raise HTTPException(
                status_code=status.HTTP_409_CONFLICT,
                detail="该用户名已被使用",
            )

    is_first = await _is_first_user(db)
    display_name = (
        payload.display_name.strip()
        or username
        or (email.split("@", 1)[0] if email else "朋友")
    )[:80]

    pw_hash = await asyncio.to_thread(hash_password, payload.password)
    user = User(
        email=email,
        username=username,
        password_hash=pw_hash,
        display_name=display_name,
        is_admin=is_first,
        shortcut_token=new_shortcut_token(),
    )
    db.add(user)
    try:
        await db.flush()
    except IntegrityError as exc:
        await db.rollback()
        raise HTTPException(
            status_code=status.HTTP_409_CONFLICT,
            detail="该邮箱或用户名已被注册",
        ) from exc

    if is_first:
        await claim_legacy_data(db, user.id)
        logger.info("First admin user %s registered and claimed legacy data", user.id)

    await db.commit()
    await db.refresh(user)
    return await create_session(
        db,
        user,
        device_name=payload.device_name,
        device_id=payload.device_id,
        device_type=payload.device_type,
        model_name=payload.model_name,
        os_name=payload.os_name,
        os_version=payload.os_version,
    )


async def login_user(db: AsyncSession, payload: LoginRequest) -> AuthResponse:
    ident = payload.identifier.strip().lower()
    if not ident:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="请输入邮箱或用户名",
        )

    res = await db.execute(
        select(User).where(or_(User.email == ident, User.username == ident))
    )
    user = res.scalar_one_or_none()
    password_ok = (
        await asyncio.to_thread(verify_password, payload.password, user.password_hash)
        if user is not None
        else False
    )
    if user is None or not password_ok:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="账号或密码错误",
        )

    return await create_session(
        db,
        user,
        device_name=payload.device_name,
        device_id=payload.device_id,
        device_type=payload.device_type,
        model_name=payload.model_name,
        os_name=payload.os_name,
        os_version=payload.os_version,
    )


from app.services.http_client import get_http_client

_APPLE_JWKS_LOCK: asyncio.Lock | None = None


def _get_apple_jwks_lock() -> asyncio.Lock:
    global _APPLE_JWKS_LOCK
    if _APPLE_JWKS_LOCK is None:
        _APPLE_JWKS_LOCK = asyncio.Lock()
    return _APPLE_JWKS_LOCK


async def _fetch_apple_jwks(force_refresh: bool = False) -> dict[str, Any]:
    global _apple_jwks_cache
    now = time.monotonic()
    if (
        not force_refresh
        and _apple_jwks_cache is not None
        and (now - _apple_jwks_cache[0]) < _APPLE_JWKS_TTL_SECONDS
    ):
        return _apple_jwks_cache[1]

    async with _get_apple_jwks_lock():
        now = time.monotonic()
        if (
            not force_refresh
            and _apple_jwks_cache is not None
            and (now - _apple_jwks_cache[0]) < _APPLE_JWKS_TTL_SECONDS
        ):
            return _apple_jwks_cache[1]
        resp = await get_http_client().get(APPLE_JWKS_URL, timeout=10.0)
        resp.raise_for_status()
        jwks = resp.json()
        _apple_jwks_cache = (now, jwks)
        return jwks


async def verify_apple_identity_token(identity_token: str) -> dict[str, Any]:
    """Verify Apple identity_token JWT signature, issuer, audience, and expiry."""
    cfg = get_settings()
    try:
        header = jwt.get_unverified_header(identity_token)
        kid = header.get("kid")
        alg = header.get("alg")
    except Exception as exc:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail=f"无效的 Apple Identity Token：{exc}",
        ) from exc

    if alg != "RS256":
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="不支持的 Apple Token 签名算法",
        )

    jwks = await _fetch_apple_jwks(force_refresh=False)
    matching_key = next(
        (k for k in jwks.get("keys", []) if k.get("kid") == kid), None
    )
    if matching_key is None:
        jwks = await _fetch_apple_jwks(force_refresh=True)
        matching_key = next(
            (k for k in jwks.get("keys", []) if k.get("kid") == kid), None
        )
    if matching_key is None:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="未找到匹配的 Apple 公钥，请重试",
        )

    try:
        public_key = jwt.algorithms.RSAAlgorithm.from_jwk(matching_key)
        claims = jwt.decode(
            identity_token,
            key=public_key,
            algorithms=["RS256"],
            audience=cfg.apple_bundle_id,
            issuer=APPLE_ISSUER,
        )
    except jwt.ExpiredSignatureError as exc:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Apple 登录凭证已过期，请重新登录",
        ) from exc
    except Exception as exc:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail=f"Apple 登录验证失败：{exc}",
        ) from exc

    if not claims.get("sub"):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Apple 凭证缺少用户标识",
        )
    return claims


async def login_with_apple(db: AsyncSession, payload: AppleAuthRequest) -> AuthResponse:
    claims = await verify_apple_identity_token(payload.identity_token)
    apple_sub = str(claims["sub"]).strip()
    jwt_email = _normalize_email(claims.get("email"))
    email_verified_raw = claims.get("email_verified")
    # Apple signed JWT may omit email_verified in legacy/mock payloads; reject explicit false,
    # and NEVER trust unsigned HTTP body payload.email for account auto-merge.
    email_explicitly_unverified = (
        email_verified_raw is False
        or (
            email_verified_raw is not None
            and str(email_verified_raw).strip().lower() in ("false", "0", "")
        )
    )
    verified_email = jwt_email if (jwt_email and not email_explicitly_unverified) else None

    # 1. Existing user by apple_sub
    res = await db.execute(select(User).where(User.apple_sub == apple_sub))
    user = res.scalar_one_or_none()

    # 2. Auto-merge by email ONLY when Apple JWT explicitly carries a verified email
    # and the target account is not already bound to another Apple ID.
    if user is None and verified_email:
        email_res = await db.execute(select(User).where(User.email == verified_email))
        existing_email_user = email_res.scalar_one_or_none()
        if existing_email_user is not None and not existing_email_user.apple_sub:
            existing_email_user.apple_sub = apple_sub
            if payload.full_name.strip() and existing_email_user.display_name == "朋友":
                existing_email_user.display_name = payload.full_name.strip()[:80]
            await db.commit()
            await db.refresh(existing_email_user)
            user = existing_email_user

    # 3. Create new user (avoid colliding with an existing unmerged email)
    if user is None:
        new_user_email = verified_email
        if new_user_email is None and jwt_email:
            dup_check = await db.execute(select(User.id).where(User.email == jwt_email))
            if dup_check.scalar_one_or_none() is None:
                new_user_email = jwt_email
        is_first = await _is_first_user(db)
        display_name = (
            payload.full_name.strip()
            or (new_user_email.split("@", 1)[0] if new_user_email else "Nomi 用户")
        )[:80]
        user = User(
            email=new_user_email,
            username=None,
            password_hash="",
            apple_sub=apple_sub,
            display_name=display_name,
            is_admin=is_first,
            shortcut_token=new_shortcut_token(),
        )
        db.add(user)
        await db.flush()
        if is_first:
            await claim_legacy_data(db, user.id)
            logger.info("First admin user %s created via Apple Sign In and claimed legacy data", user.id)
        await db.commit()
        await db.refresh(user)

    return await create_session(
        db,
        user,
        device_name=payload.device_name,
        device_id=payload.device_id,
        device_type=payload.device_type,
        model_name=payload.model_name,
        os_name=payload.os_name,
        os_version=payload.os_version,
    )


async def revoke_session(db: AsyncSession, sess: UserSession) -> None:
    sess.revoked_at = datetime.now(timezone.utc)
    await db.flush()
    if sess.device_id:
        await mark_device_offline_if_no_active_sessions(db, sess.user_id, sess.device_id)
    await db.commit()


async def change_password(
    db: AsyncSession, user: User, payload: ChangePasswordRequest
) -> UserOut:
    if user.password_hash:
        ok = await asyncio.to_thread(verify_password, payload.current_password, user.password_hash)
        if not ok:
            raise HTTPException(
                status_code=status.HTTP_400_BAD_REQUEST,
                detail="当前密码不正确",
            )
    user.password_hash = await asyncio.to_thread(hash_password, payload.new_password)
    await db.commit()
    await db.refresh(user)
    return user_to_out(user)


async def rotate_shortcut_token(db: AsyncSession, user: User) -> str:
    user.shortcut_token = new_shortcut_token()
    await db.commit()
    await db.refresh(user)
    return user.shortcut_token
