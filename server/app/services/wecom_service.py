"""WeCom (企业微信) AI Bot CLI Gateway connector service for Nomi.

Implements the official WeCom CLI external QR authorization & gateway protocol
(`WecomTeam/wecom-cli`, MIT):
1. QR Auth:
   - Create session: `GET https://work.weixin.qq.com/ai/qc/generate?source=wecom_cli_external&plat=1`
   - Poll result:    `GET https://work.weixin.qq.com/ai/qc/query_result?scode=<scode>`
   - Browser page:   `https://work.weixin.qq.com/ai/qc/gen?source=wecom_cli_external&scode=<scode>`
2. Bootstrap Bearer Token:
   - `POST https://qyapi.weixin.qq.com/cgi-bin/aibot/cli/get_cli_config`
   - Signed with `sha256_hex(secret + bot_id + time + nonce)`
3. Dynamic Service Discovery & Invocation:
   - Discovery: `POST https://qyapi.weixin.qq.com/cli/service/discovery`
   - Invoke:    `POST https://qyapi.weixin.qq.com/cli<method.path>` with
                `Authorization: Bearer <token>` and `{"payload": "<json>"}`
   - Silent refresh on `errcode == 853004` using stored encrypted `(bot_id, secret)`.

Security & multi-user isolation:
- Each user's `bot_id`, `secret`, and `bearer_token` are encrypted at rest with
  Fernet and stored in `AppSetting` (`key="wecom_config"`) scoped strictly to `user_id`.
- Plaintext secrets/tokens are never returned by any API endpoint.
"""

from __future__ import annotations

import asyncio
import base64
import hashlib
import json
import logging
import re
import secrets
import time
from dataclasses import dataclass, field
from datetime import datetime, timezone
from typing import Any, Literal
from urllib.parse import urlparse

import httpx
from cryptography.fernet import Fernet, InvalidToken
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.config import get_settings
from app.db.models import AppSetting
from app.llm.router import LLMRouter, ProviderSpec, llm_router
from app.schemas import (
    WeComConfigOut,
    WeComConnectResponse,
    WeComQrPollResponse,
    WeComQrStartResponse,
    WeComTestResponse,
)

logger = logging.getLogger(__name__)

WECOM_SETTING_KEY = "wecom_config"
WECOM_QR_SOURCE = "wecom_cli_external"
WECOM_QR_GENERATE_URL = "https://work.weixin.qq.com/ai/qc/generate"
WECOM_QR_QUERY_URL = "https://work.weixin.qq.com/ai/qc/query_result"
WECOM_QR_PAGE_URL = "https://work.weixin.qq.com/ai/qc/gen"
WECOM_AUTH_ENDPOINT = "https://qyapi.weixin.qq.com/cgi-bin/aibot/cli/get_cli_config"
WECOM_CLI_BASE_URL = "https://qyapi.weixin.qq.com/cli"
WECOM_TOKEN_EXPIRED_ERRCODE = 853004

DISCOVERY_CACHE_TTL_SECONDS = 30 * 60
MAX_TOOL_ROUNDS = 5
MAX_CALLS_PER_ROUND = 3
MAX_SINGLE_TOOL_OUTPUT_CHARS = 12000
MAX_TOTAL_CONTEXT_CHARS = 24000
MAX_LONG_TASK_POLL_ROUNDS = 12

BindSourceKind = Literal["none", "qrcode", "manual"]

# Process-level caches for public WeCom discovery metadata
_CATALOG_CACHE: tuple[float, list[dict[str, Any]]] | None = None
_SERVICE_SCHEMA_CACHE: dict[str, tuple[float, dict[str, Any]]] = {}

# Keywords indicating a chat turn relates to WeCom
_WECOM_STRONG_KEYWORDS = (
    "企业微信",
    "企微",
    "wecom",
    "wxwork",
    "微盘",
    "企微日程",
    "企微待办",
    "企微会议",
    "企微邮件",
    "企微文档",
    "企微消息",
    "企微群",
    "企业微信日程",
    "企业微信待办",
    "企业微信会议",
    "企业微信邮件",
    "企业微信文档",
    "企业微信消息",
    "企业微信微盘",
    "企业微信通讯录",
    "企业微信群",
    "智能主页",
)

_WECOM_FOLLOWUP_HINTS = (
    "第1",
    "第2",
    "第3",
    "第 1",
    "第 2",
    "第 3",
    "第一个",
    "第二个",
    "第三个",
    "那个",
    "这条",
    "这份",
    "这个",
    "上面",
    "刚才",
    "继续",
    "展开",
    "详细",
    "总结",
    "提炼",
    "纪要",
    "转写",
    "待办",
    "日程",
    "会议",
    "完成",
    "标记",
    "发消息",
    "回复",
    "更新",
)

# Service routing hints for selecting relevant services from the 14 WeCom services
_SERVICE_KEYWORD_MAP: dict[str, tuple[str, ...]] = {
    "calendar": ("日程", "日历", "安排", "排期", "忙闲", "闲忙", "会议室", "本周", "明天", "下周", "schedule", "calendar"),
    "todo": ("待办", "任务", "逾期", "截止", "todo", "清单", "提醒"),
    "meeting": ("会议", "纪要", "转写", "预约会议", "参会", "录制", "meeting"),
    "chat": ("聊天", "会话", "群聊", "消息记录", "工作消息", "群消息", "chat"),
    "message": ("发送消息", "发消息", "推送", "通知", "发给", "发到群", "message"),
    "mail": ("邮件", "邮箱", "收件箱", "发邮件", "回复邮件", "mail"),
    "doc": ("文档", "word", "doc", "纪要文档", "在线文档"),
    "sheet": ("表格", "excel", "csv", "工作表", "sheet"),
    "smartsheet": ("智能表格", "多维表", "smartsheet"),
    "smartpage": ("智能主页", "smartpage"),
    "disk": ("微盘", "网盘", "文件", "disk"),
    "contact": ("通讯录", "同事", "成员", "联系人", "部门", "找人", "谁", "contact"),
    "identity": ("我是谁", "当前用户", "账号", "身份", "identity"),
}


class WeComError(Exception):
    def __init__(
        self,
        message: str,
        status: int = 0,
        errcode: int | None = None,
        is_auth_error: bool = False,
    ) -> None:
        super().__init__(message)
        self.status = status
        self.errcode = errcode
        self.is_auth_error = is_auth_error


@dataclass
class WeComStoredConfig:
    is_enabled: bool = False
    bot_id: str = ""
    secret: str = ""
    bearer_token: str = ""
    bind_source: BindSourceKind = "none"
    service_names: list[str] = field(default_factory=list)
    connected_at: datetime | None = None
    last_verified_at: datetime | None = None
    last_error: str = ""
    decrypt_failed: bool = False

    @property
    def has_credentials(self) -> bool:
        return bool(self.bot_id.strip() and self.secret.strip())

    @property
    def is_connected(self) -> bool:
        return self.has_credentials and not self.decrypt_failed


# ============================================================================
# Encryption & Formatting Helpers
# ============================================================================


def _get_fernet():
    from app.services.crypto import build_multi_fernet

    return build_multi_fernet("nomi-wecom-token-v1")


def encrypt_value(plain: str) -> str:
    if not plain:
        return ""
    return _get_fernet().encrypt(plain.encode("utf-8")).decode("ascii")


def decrypt_value(cipher: str) -> str:
    if not cipher:
        return ""
    return _get_fernet().decrypt(cipher.encode("ascii")).decode("utf-8")


def mask_bot_id(bot_id: str) -> str:
    clean = (bot_id or "").strip()
    if not clean:
        return ""
    if len(clean) <= 8:
        return clean[:2] + "****"
    return f"{clean[:4]}••••{clean[-4:]}"


def _parse_iso_dt(value: Any) -> datetime | None:
    if not value or not isinstance(value, str):
        return None
    try:
        dt = datetime.fromisoformat(value)
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=timezone.utc)
        return dt
    except ValueError:
        return None


def _iso_dt(value: datetime | None) -> str | None:
    if value is None:
        return None
    if value.tzinfo is None:
        value = value.replace(tzinfo=timezone.utc)
    return value.isoformat()


def compute_bootstrap_signature(secret: str, bot_id: str, timestamp: int, nonce: str) -> str:
    """Algorithm from WecomTeam/wecom-cli: sha256_hex(secret + bot_id + time + nonce)."""
    raw = f"{secret}{bot_id}{timestamp}{nonce}".encode("utf-8")
    return hashlib.sha256(raw).hexdigest()


def _generate_nonce(prefix: str = "cli") -> str:
    ts_ms = int(time.time() * 1000)
    rand_hex = secrets.token_hex(4)
    return f"{prefix}_{ts_ms}_{rand_hex}"


# ============================================================================
# Per-User Config Persistence
# ============================================================================


def stored_config_to_out(cfg: WeComStoredConfig) -> WeComConfigOut:
    services = [s for s in cfg.service_names if isinstance(s, str) and s]
    return WeComConfigOut(
        is_connected=cfg.is_connected,
        is_enabled=cfg.is_enabled and cfg.is_connected,
        has_credentials=cfg.has_credentials,
        bot_id_masked=mask_bot_id(cfg.bot_id) if cfg.is_connected else "",
        bind_source=cfg.bind_source if cfg.is_connected else "none",
        service_count=len(services),
        service_names=services,
        connected_at=cfg.connected_at,
        last_verified_at=cfg.last_verified_at,
        last_error=cfg.last_error,
    )


async def get_wecom_stored_config(db: AsyncSession, user_id: str) -> WeComStoredConfig:
    res = await db.execute(
        select(AppSetting).where(
            AppSetting.user_id == user_id,
            AppSetting.key == WECOM_SETTING_KEY,
        )
    )
    row = res.scalar_one_or_none()
    if row is None:
        return WeComStoredConfig()

    try:
        raw = json.loads(row.value_json)
        if not isinstance(raw, dict):
            return WeComStoredConfig()
    except Exception:
        return WeComStoredConfig()

    decrypt_failed = False
    bot_id = ""
    secret = ""
    bearer_token = ""
    try:
        if raw.get("bot_id_encrypted"):
            bot_id = decrypt_value(str(raw["bot_id_encrypted"]))
        if raw.get("secret_encrypted"):
            secret = decrypt_value(str(raw["secret_encrypted"]))
        if raw.get("token_encrypted"):
            bearer_token = decrypt_value(str(raw["token_encrypted"]))
    except (InvalidToken, Exception):
        decrypt_failed = True

    bind_raw = str(raw.get("bind_source") or "none").lower()
    bind_source: BindSourceKind = (
        bind_raw if bind_raw in ("qrcode", "manual") else "none"  # type: ignore[assignment]
    )

    services_raw = raw.get("service_names")
    service_names = (
        [str(s) for s in services_raw if isinstance(s, str) and s]
        if isinstance(services_raw, list)
        else []
    )

    last_error = str(raw.get("last_error") or "")
    if decrypt_failed and not last_error:
        last_error = "本地加密凭据无法解密，请重新扫码连接企业微信。"

    return WeComStoredConfig(
        is_enabled=bool(raw.get("is_enabled", False)) and not decrypt_failed,
        bot_id=bot_id,
        secret=secret,
        bearer_token=bearer_token,
        bind_source=bind_source,
        service_names=service_names,
        connected_at=_parse_iso_dt(raw.get("connected_at")),
        last_verified_at=_parse_iso_dt(raw.get("last_verified_at")),
        last_error=last_error,
        decrypt_failed=decrypt_failed,
    )


async def _save_wecom_stored_config(
    db: AsyncSession, user_id: str, cfg: WeComStoredConfig
) -> None:
    payload = {
        "is_enabled": cfg.is_enabled,
        "bot_id_encrypted": encrypt_value(cfg.bot_id) if cfg.bot_id else "",
        "secret_encrypted": encrypt_value(cfg.secret) if cfg.secret else "",
        "token_encrypted": encrypt_value(cfg.bearer_token) if cfg.bearer_token else "",
        "bind_source": cfg.bind_source,
        "service_names": cfg.service_names,
        "connected_at": _iso_dt(cfg.connected_at),
        "last_verified_at": _iso_dt(cfg.last_verified_at),
        "last_error": cfg.last_error,
    }
    payload_json = json.dumps(payload, ensure_ascii=False)

    res = await db.execute(
        select(AppSetting).where(
            AppSetting.user_id == user_id,
            AppSetting.key == WECOM_SETTING_KEY,
        )
    )
    row = res.scalar_one_or_none()
    if row is None:
        db.add(
            AppSetting(
                user_id=user_id,
                key=WECOM_SETTING_KEY,
                value_json=payload_json,
            )
        )
    else:
        row.value_json = payload_json
    await db.commit()


async def get_wecom_config(db: AsyncSession, user_id: str) -> WeComConfigOut:
    cfg = await get_wecom_stored_config(db, user_id)
    return stored_config_to_out(cfg)


async def update_wecom_enabled(
    db: AsyncSession, user_id: str, is_enabled: bool
) -> WeComConfigOut:
    cfg = await get_wecom_stored_config(db, user_id)
    if not cfg.is_connected:
        return stored_config_to_out(cfg)
    cfg.is_enabled = is_enabled
    await _save_wecom_stored_config(db, user_id, cfg)
    return stored_config_to_out(cfg)


async def delete_wecom_config(db: AsyncSession, user_id: str) -> None:
    res = await db.execute(
        select(AppSetting).where(
            AppSetting.user_id == user_id,
            AppSetting.key == WECOM_SETTING_KEY,
        )
    )
    row = res.scalar_one_or_none()
    if row is not None:
        await db.delete(row)
        await db.commit()


# ============================================================================
# QR Code Session & Auth Bootstrap
# ============================================================================


async def start_wecom_qr_session(plat: int = 1) -> WeComQrStartResponse:
    """Create a WeCom QR authorization session (`wecom_cli_external`)."""
    url = f"{WECOM_QR_GENERATE_URL}?source={WECOM_QR_SOURCE}&plat={plat}"
    try:
        async with httpx.AsyncClient(timeout=15.0, follow_redirects=True) as client:
            resp = await client.get(url)
            resp.raise_for_status()
            body = resp.json()
    except httpx.TimeoutException:
        return WeComQrStartResponse(ok=False, message="获取企业微信二维码超时，请稍后重试。")
    except Exception as exc:
        return WeComQrStartResponse(ok=False, message=f"获取企业微信二维码失败：{exc}")

    data = body.get("data") if isinstance(body, dict) else None
    if not isinstance(data, dict):
        return WeComQrStartResponse(ok=False, message="企业微信二维码接口返回格式异常。")

    scode = str(data.get("scode") or "").strip()
    auth_url = str(data.get("auth_url") or "").strip()
    if not scode or not auth_url:
        return WeComQrStartResponse(ok=False, message="未获取到有效的扫码会话，请重试。")

    page_url = f"{WECOM_QR_PAGE_URL}?source={WECOM_QR_SOURCE}&scode={scode}"
    return WeComQrStartResponse(
        ok=True,
        scode=scode,
        auth_url=auth_url,
        page_url=page_url,
        expires_in_seconds=300,
        message="请使用企业微信扫描二维码完成智能机器人授权。",
    )


async def bootstrap_wecom_token(
    bot_id: str,
    secret: str,
    bind_source: int = 2,
) -> str:
    """Exchange `(bot_id, secret)` for a Bearer token via `get_cli_config`."""
    clean_bot_id = bot_id.strip()
    clean_secret = secret.strip()
    if not clean_bot_id or not clean_secret:
        raise WeComError("Bot ID 和 Secret 不能为空。", is_auth_error=True)

    ts = int(time.time())
    nonce = _generate_nonce("cli")
    signature = compute_bootstrap_signature(clean_secret, clean_bot_id, ts, nonce)

    payload = {
        "bot_id": clean_bot_id,
        "time": ts,
        "nonce": nonce,
        "signature": signature,
        "bind_source": bind_source,
    }
    try:
        async with httpx.AsyncClient(timeout=20.0, follow_redirects=True) as client:
            resp = await client.post(
                WECOM_AUTH_ENDPOINT,
                headers={"Content-Type": "application/json"},
                json=payload,
            )
            resp.raise_for_status()
            body = resp.json()
    except httpx.TimeoutException as exc:
        raise WeComError("企业微信鉴权超时，请稍后重试。") from exc
    except Exception as exc:
        raise WeComError(f"企业微信鉴权请求失败：{exc}") from exc

    if not isinstance(body, dict):
        raise WeComError("企业微信鉴权返回了非预期的响应格式。")

    errcode = int(body.get("errcode") or 0)
    if errcode != 0:
        errmsg = str(body.get("errmsg") or "鉴权失败")
        raise WeComError(
            f"企业微信鉴权失败（{errcode}）：{errmsg}",
            errcode=errcode,
            is_auth_error=True,
        )

    token = str(body.get("token") or "").strip()
    if not token:
        raise WeComError("企业微信鉴权成功但未返回访问令牌。", is_auth_error=True)
    return token


async def poll_wecom_qr_session(
    db: AsyncSession,
    user_id: str,
    scode: str,
) -> WeComQrPollResponse:
    """Poll QR scan status once; on success, bootstrap token and persist encrypted config."""
    clean_scode = (scode or "").strip()
    if not clean_scode:
        return WeComQrPollResponse(status="error", message="缺少扫码会话码 scode。")

    url = f"{WECOM_QR_QUERY_URL}?scode={clean_scode}"
    try:
        async with httpx.AsyncClient(timeout=15.0, follow_redirects=True) as client:
            resp = await client.get(url)
            resp.raise_for_status()
            body = resp.json()
    except httpx.TimeoutException:
        return WeComQrPollResponse(status="pending", message="等待扫码中…")
    except Exception as exc:
        return WeComQrPollResponse(status="error", message=f"查询扫码状态失败：{exc}")

    data = body.get("data") if isinstance(body, dict) else None
    if not isinstance(data, dict):
        return WeComQrPollResponse(status="pending", message="等待企业微信扫码确认…")

    raw_status = str(data.get("status") or "").strip().lower()
    if raw_status in ("expired", "timeout", "cancel", "cancelled", "invalid"):
        return WeComQrPollResponse(status="expired", message="二维码已过期或已取消，请刷新重试。")

    if raw_status != "success":
        return WeComQrPollResponse(status="pending", message="等待企业微信扫码确认…")

    bot_info = data.get("bot_info")
    if not isinstance(bot_info, dict):
        return WeComQrPollResponse(status="error", message="扫码成功但未获取到机器人凭据。")

    bot_id = str(bot_info.get("botid") or "").strip()
    secret = str(bot_info.get("secret") or "").strip()
    if not bot_id or not secret:
        return WeComQrPollResponse(status="error", message="扫码成功但 Bot ID 或 Secret 缺失。")

    try:
        token = await bootstrap_wecom_token(bot_id, secret, bind_source=2)
    except WeComError as exc:
        return WeComQrPollResponse(status="error", message=str(exc))

    service_names = await _discover_service_names_safe()
    current = await get_wecom_stored_config(db, user_id)
    now = datetime.now(timezone.utc)
    updated = WeComStoredConfig(
        is_enabled=True,
        bot_id=bot_id,
        secret=secret,
        bearer_token=token,
        bind_source="qrcode",
        service_names=service_names or current.service_names,
        connected_at=current.connected_at or now,
        last_verified_at=now,
        last_error="",
    )
    await _save_wecom_stored_config(db, user_id, updated)
    out = stored_config_to_out(updated)
    return WeComQrPollResponse(
        status="success",
        message=f"连接成功 · 已接入企业微信智能机器人（可用 {out.service_count} 项办公服务）",
        config=out,
    )


async def connect_wecom_manual(
    db: AsyncSession,
    user_id: str,
    bot_id: str,
    secret: str,
) -> WeComConnectResponse:
    """Verify manually entered Bot ID + Secret and persist encrypted config."""
    current = await get_wecom_stored_config(db, user_id)
    clean_bot_id = (bot_id or "").strip()
    clean_secret = (secret or "").strip()
    if not clean_bot_id or not clean_secret:
        return WeComConnectResponse(
            ok=False,
            message="请完整填写智能机器人的 Bot ID 和 Secret。",
            config=stored_config_to_out(current),
        )

    try:
        token = await bootstrap_wecom_token(clean_bot_id, clean_secret, bind_source=1)
    except WeComError as exc:
        return WeComConnectResponse(
            ok=False,
            message=str(exc),
            config=stored_config_to_out(current),
        )

    service_names = await _discover_service_names_safe()
    now = datetime.now(timezone.utc)
    updated = WeComStoredConfig(
        is_enabled=True,
        bot_id=clean_bot_id,
        secret=clean_secret,
        bearer_token=token,
        bind_source="manual",
        service_names=service_names or current.service_names,
        connected_at=current.connected_at or now,
        last_verified_at=now,
        last_error="",
    )
    await _save_wecom_stored_config(db, user_id, updated)
    out = stored_config_to_out(updated)
    return WeComConnectResponse(
        ok=True,
        message=f"连接成功 · 已验证企业微信机器人（可用 {out.service_count} 项办公服务）",
        config=out,
    )


async def test_wecom_connection(db: AsyncSession, user_id: str) -> WeComTestResponse:
    stored = await get_wecom_stored_config(db, user_id)
    if not stored.is_connected:
        return WeComTestResponse(
            ok=False,
            message="尚未连接企业微信，请先扫码授权或手动配置 Bot ID / Secret。",
        )

    bind_num = 2 if stored.bind_source == "qrcode" else 1
    try:
        token = await bootstrap_wecom_token(stored.bot_id, stored.secret, bind_source=bind_num)
        services = await discover_wecom_services(force_refresh=True)
        service_names = [str(s.get("name")) for s in services if isinstance(s, dict) and s.get("name")]
    except WeComError as exc:
        stored.last_error = str(exc)
        await _save_wecom_stored_config(db, user_id, stored)
        return WeComTestResponse(ok=False, message=str(exc))
    except Exception as exc:
        return WeComTestResponse(ok=False, message=f"测试连接失败：{exc}")

    stored.bearer_token = token
    stored.service_names = service_names or stored.service_names
    stored.last_verified_at = datetime.now(timezone.utc)
    stored.last_error = ""
    await _save_wecom_stored_config(db, user_id, stored)
    return WeComTestResponse(
        ok=True,
        message=f"连接正常 · 已刷新访问令牌（可用 {len(stored.service_names)} 项企业微信服务）",
        service_count=len(stored.service_names),
        service_names=stored.service_names,
    )


# ============================================================================
# WeCom Gateway Protocol Client (Discovery + Method Invocation + 853004 Refresh)
# ============================================================================


def _decode_nested_gateway_response(url: str, body: Any) -> dict[str, Any]:
    """Decode `{errcode, errmsg, results_json}` → inner `ApiResponse` dict."""
    if not isinstance(body, dict):
        raise WeComError(f"企业微信网关返回格式异常（{url}）。")

    errcode = int(body.get("errcode") or 0)
    if errcode != 0:
        errmsg = str(body.get("errmsg") or "未知错误")
        is_auth = errcode in (WECOM_TOKEN_EXPIRED_ERRCODE, 40001, 40014, 42001, 853000)
        raise WeComError(
            f"企业微信网关错误（{errcode}）：{errmsg}",
            errcode=errcode,
            is_auth_error=is_auth,
        )

    results_json = body.get("results_json")
    if not isinstance(results_json, str):
        raise WeComError("企业微信网关响应缺少 results_json 字段。")

    try:
        inner = json.loads(results_json)
    except json.JSONDecodeError as exc:
        raise WeComError(f"解析 results_json 失败：{exc}") from exc

    if not isinstance(inner, dict):
        raise WeComError("企业微信网关 results_json 内容格式异常。")

    error_obj = inner.get("error")
    if isinstance(error_obj, dict):
        inner_code = int(error_obj.get("code") or 0)
        if inner_code != 0:
            inner_msg = str(error_obj.get("message") or "接口调用失败")
            raise WeComError(
                f"企业微信接口错误（{inner_code}）：{inner_msg}",
                errcode=inner_code,
                is_auth_error=inner_code in (WECOM_TOKEN_EXPIRED_ERRCODE, 40001, 40014, 42001),
            )

    return inner


def _extract_result_value(inner: dict[str, Any]) -> Any:
    raw_result = inner.get("result")
    if isinstance(raw_result, str):
        try:
            return json.loads(raw_result)
        except json.JSONDecodeError:
            return raw_result
    if raw_result is not None:
        return raw_result
    return inner


async def discover_wecom_services(force_refresh: bool = False) -> list[dict[str, Any]]:
    """Fetch the list of available WeCom CLI services from `/cli/service/discovery`."""
    global _CATALOG_CACHE
    now = time.monotonic()
    if (
        not force_refresh
        and _CATALOG_CACHE is not None
        and (now - _CATALOG_CACHE[0]) < DISCOVERY_CACHE_TTL_SECONDS
    ):
        return _CATALOG_CACHE[1]

    url = f"{WECOM_CLI_BASE_URL}/service/discovery"
    async with httpx.AsyncClient(timeout=15.0, follow_redirects=True) as client:
        resp = await client.post(
            url,
            headers={"Content-Type": "application/json"},
            json={"payload": "{}"},
        )
        resp.raise_for_status()
        inner = _decode_nested_gateway_response(url, resp.json())
        catalog = _extract_result_value(inner)

    items = catalog.get("items") if isinstance(catalog, dict) else []
    services = [item for item in items if isinstance(item, dict) and item.get("name")] if isinstance(items, list) else []
    _CATALOG_CACHE = (now, services)
    return services


async def _discover_service_names_safe() -> list[str]:
    try:
        services = await discover_wecom_services()
        return [str(s["name"]) for s in services if s.get("name")]
    except Exception as exc:
        logger.warning("WeCom service discovery failed: %s", exc)
        return []


async def discover_service_schema(
    service_name: str,
    bearer_token: str = "",
    force_refresh: bool = False,
) -> dict[str, Any]:
    """Fetch a single service's discovery schema (cached for 30 min)."""
    now = time.monotonic()
    cached = _SERVICE_SCHEMA_CACHE.get(service_name)
    if (
        not force_refresh
        and cached is not None
        and (now - cached[0]) < DISCOVERY_CACHE_TTL_SECONDS
    ):
        return cached[1]

    url = f"{WECOM_CLI_BASE_URL}/service/discovery"
    headers = {"Content-Type": "application/json"}
    if bearer_token:
        headers["Authorization"] = f"Bearer {bearer_token}"

    async with httpx.AsyncClient(timeout=15.0, follow_redirects=True) as client:
        resp = await client.post(
            url,
            headers=headers,
            json={"payload": json.dumps({"service": service_name}, ensure_ascii=False)},
        )
        resp.raise_for_status()
        inner = _decode_nested_gateway_response(url, resp.json())
        schema_doc = _extract_result_value(inner)

    if isinstance(schema_doc, dict):
        _SERVICE_SCHEMA_CACHE[service_name] = (now, schema_doc)
        return schema_doc
    return {}


def _resolve_schema_ref(schemas: dict[str, Any], ref_obj: Any, depth: int = 0) -> dict[str, Any]:
    if depth > 4 or not isinstance(ref_obj, dict):
        return {}
    ref_name = ref_obj.get("$ref")
    if isinstance(ref_name, str) and ref_name in schemas and isinstance(schemas[ref_name], dict):
        return _resolve_schema_ref(schemas, schemas[ref_name], depth + 1)
    return ref_obj


def flatten_service_methods(service_name: str, schema_doc: dict[str, Any]) -> list[dict[str, Any]]:
    """Flatten Google-Discovery-style nested resources/methods into planner-friendly tool specs."""
    methods_out: list[dict[str, Any]] = []
    schemas = schema_doc.get("schemas") if isinstance(schema_doc.get("schemas"), dict) else {}
    service_base_url = schema_doc.get("baseUrl") or schema_doc.get("base_url") or ""

    def walk(node: dict[str, Any], prefix: list[str]) -> None:
        raw_methods = node.get("methods")
        if isinstance(raw_methods, dict):
            for m_name, m_def in raw_methods.items():
                if not isinstance(m_def, dict):
                    continue
                path = str(m_def.get("path") or "").strip()
                if not path:
                    continue
                tool_id = ".".join([service_name, *prefix, str(m_name)])
                req_schema = _resolve_schema_ref(schemas, m_def.get("request"))
                methods_out.append(
                    {
                        "name": tool_id,
                        "service": service_name,
                        "path": path,
                        "base_url": str(m_def.get("base_url") or m_def.get("baseUrl") or service_base_url or ""),
                        "description": str(m_def.get("description") or "").strip(),
                        "inputSchema": req_schema if isinstance(req_schema, dict) else {},
                    }
                )
        raw_resources = node.get("resources")
        if isinstance(raw_resources, dict):
            for r_name, r_def in raw_resources.items():
                if isinstance(r_def, dict):
                    walk(r_def, [*prefix, str(r_name)])

    walk(schema_doc, [])
    return methods_out


class WeComGatewayClient:
    """Async HTTP client for invoking WeCom CLI gateway methods with 853004 auto-refresh."""

    def __init__(
        self,
        cfg: WeComStoredConfig,
        db: AsyncSession | None = None,
        user_id: str = "",
        timeout: float = 25.0,
    ) -> None:
        self.cfg = cfg
        self.db = db
        self.user_id = user_id
        self.timeout = timeout
        self._client: httpx.AsyncClient | None = None

    async def __aenter__(self) -> "WeComGatewayClient":
        self._client = httpx.AsyncClient(timeout=self.timeout, follow_redirects=True)
        return self

    async def __aexit__(self, exc_type, exc, tb) -> None:
        if self._client is not None:
            await self._client.aclose()
            self._client = None

    async def _ensure_token(self) -> str:
        if self.cfg.bearer_token.strip():
            return self.cfg.bearer_token.strip()
        return await self._refresh_token()

    async def _refresh_token(self) -> str:
        bind_num = 2 if self.cfg.bind_source == "qrcode" else 1
        new_token = await bootstrap_wecom_token(
            self.cfg.bot_id,
            self.cfg.secret,
            bind_source=bind_num,
        )
        self.cfg.bearer_token = new_token
        self.cfg.last_verified_at = datetime.now(timezone.utc)
        self.cfg.last_error = ""
        if self.db is not None and self.user_id:
            await _save_wecom_stored_config(self.db, self.user_id, self.cfg)
        return new_token

    async def _post_gateway(
        self,
        url: str,
        payload_dict: dict[str, Any],
        token: str,
        extra_headers: dict[str, str] | None = None,
    ) -> dict[str, Any]:
        if self._client is None:
            raise WeComError("WeCom 客户端尚未初始化。")
        headers = {
            "Content-Type": "application/json",
            "Authorization": f"Bearer {token}",
        }
        if extra_headers:
            headers.update(extra_headers)
        try:
            resp = await self._client.post(
                url,
                headers=headers,
                json={"payload": json.dumps(payload_dict, ensure_ascii=False)},
            )
        except httpx.TimeoutException as exc:
            raise WeComError("请求企业微信服务超时，请稍后重试。") from exc
        except Exception as exc:
            raise WeComError(f"无法连接企业微信服务：{exc}") from exc

        if resp.is_error:
            raise WeComError(
                f"企业微信服务返回 HTTP {resp.status_code}：{resp.text.strip()[:200]}",
                status=resp.status_code,
            )

        try:
            body = resp.json()
        except Exception as exc:
            raise WeComError(f"企业微信响应解析失败：{exc}") from exc

        return _decode_nested_gateway_response(url, body)

    async def _poll_long_task(self, base_url: str, original_url: str, inner: dict[str, Any], token: str) -> dict[str, Any]:
        taskid = str(inner.get("taskid") or "").strip()
        if not taskid:
            return inner
        poll_mode = str(inner.get("poll_mode") or "task_query").lower()
        poll_url = (
            original_url
            if poll_mode == "reuse_endpoint"
            else f"{base_url.rstrip('/')}/task/query"
        )
        for _ in range(MAX_LONG_TASK_POLL_ROUNDS):
            await asyncio.sleep(1.5)
            if poll_mode == "reuse_endpoint":
                polled = await self._post_gateway(
                    poll_url,
                    {},
                    token,
                    extra_headers={"X-Long-Poll-TaskId": taskid},
                )
            else:
                if self._client is None:
                    break
                resp = await self._client.post(
                    poll_url,
                    headers={
                        "Content-Type": "application/json",
                        "Authorization": f"Bearer {token}",
                    },
                    json={
                        "method": "PollClawLongTask",
                        "payload": json.dumps({"taskid": taskid}, ensure_ascii=False),
                    },
                )
                polled = _decode_nested_gateway_response(poll_url, resp.json())
            if polled.get("result") is not None or not polled.get("taskid"):
                return polled
        return inner

    async def invoke_method(
        self,
        path: str,
        arguments: dict[str, Any] | None = None,
        base_url: str = "",
    ) -> tuple[str, bool]:
        effective_base = (base_url or WECOM_CLI_BASE_URL).rstrip("/")
        parsed_base = urlparse(effective_base)
        base_host = (parsed_base.hostname or "").strip().lower().rstrip(".")
        if parsed_base.scheme != "https" or not (
            base_host == "weixin.qq.com" or base_host.endswith(".weixin.qq.com")
        ):
            raise WeComError("企微网关地址不在官方安全白名单内，已拒绝调用。")
        clean_path = "/" + path.lstrip("/")
        url = f"{effective_base}{clean_path}"
        args = arguments if isinstance(arguments, dict) else {}

        token = await self._ensure_token()
        try:
            inner = await self._post_gateway(url, args, token)
        except WeComError as exc:
            if exc.errcode == WECOM_TOKEN_EXPIRED_ERRCODE and self.cfg.has_credentials:
                logger.info("WeCom token expired (853004), silently refreshing for user %s", self.user_id)
                token = await self._refresh_token()
                inner = await self._post_gateway(url, args, token)
            else:
                raise

        if inner.get("taskid") and inner.get("result") is None:
            inner = await self._poll_long_task(effective_base, url, inner, token)

        val = _extract_result_value(inner)
        if isinstance(val, str):
            return val.strip(), False
        return json.dumps(val, ensure_ascii=False), False


# ============================================================================
# Chat Intent Detection & Multi-Step WeCom Tool Agent
# ============================================================================


def is_wecom_related_turn(
    user_text: str,
    recent_messages: list[tuple[str, str]] | None = None,
    last_turn_used_wecom: bool = False,
) -> bool:
    text = (user_text or "").strip()
    if not text:
        return False
    lower = text.lower()

    if any(kw in lower for kw in _WECOM_STRONG_KEYWORDS):
        return True

    if last_turn_used_wecom:
        if len(text) <= 80 and any(h in lower for h in _WECOM_FOLLOWUP_HINTS):
            return True

    if recent_messages:
        last_two = " ".join(msg for _, msg in recent_messages[-2:]).lower()
        if any(k in last_two for k in ("企业微信", "企微", "wecom")) and any(
            h in lower for h in _WECOM_FOLLOWUP_HINTS
        ):
            return True

    return False


def select_wecom_services_for_query(
    user_text: str,
    available_services: list[str],
    recent_messages: list[tuple[str, str]] | None = None,
) -> list[str]:
    """Pick the most relevant 1–4 WeCom services for the current turn."""
    combined = (user_text or "").lower()
    if recent_messages:
        combined += " " + " ".join(msg for _, msg in recent_messages[-2:]).lower()

    avail_set = set(available_services) if available_services else set(_SERVICE_KEYWORD_MAP.keys())
    scored: list[tuple[int, str]] = []
    for svc, kws in _SERVICE_KEYWORD_MAP.items():
        if svc not in avail_set:
            continue
        score = sum(1 for kw in kws if kw in combined)
        if score > 0:
            scored.append((score, svc))

    scored.sort(key=lambda item: item[0], reverse=True)
    selected = [svc for _, svc in scored[:3]]

    if not selected:
        # Default core productivity services if user mentions "企业微信" generically
        for fallback in ("calendar", "todo", "meeting", "chat"):
            if fallback in avail_set:
                selected.append(fallback)
        selected = selected[:3]

    # Include contact helper when scheduling/meeting/messaging people
    if any(s in selected for s in ("calendar", "meeting", "message", "mail")) and "contact" in avail_set:
        if "contact" not in selected and len(selected) < 4:
            selected.append("contact")

    return selected


def _format_methods_for_planner(methods: list[dict[str, Any]]) -> str:
    lines: list[str] = []
    for m in methods[:45]:
        name = str(m.get("name") or "")
        if not name:
            continue
        desc = str(m.get("description") or "").replace("\n", " ").strip()[:160]
        schema = m.get("inputSchema") if isinstance(m.get("inputSchema"), dict) else {}
        props = schema.get("properties") if isinstance(schema.get("properties"), dict) else {}
        required = set(schema.get("required") or []) if isinstance(schema.get("required"), list) else set()

        param_parts: list[str] = []
        for pname, pdef in list(props.items())[:10]:
            if not isinstance(pdef, dict):
                continue
            ptype = str(pdef.get("type") or "any")
            req_mark = "*" if pname in required else ""
            pdesc = str(pdef.get("description") or "").replace("\n", " ").strip()[:50]
            if pdesc:
                param_parts.append(f"{pname}{req_mark}({ptype}: {pdesc})")
            else:
                param_parts.append(f"{pname}{req_mark}({ptype})")
        params_str = ", ".join(param_parts) if param_parts else "无参数"
        lines.append(f"- `{name}`: {desc} | 参数: {params_str}")
    return "\n".join(lines)


def _extract_json_object(raw: str) -> dict[str, Any] | None:
    text = (raw or "").strip()
    if not text:
        return None
    fenced = re.search(r"```(?:json)?\s*(\{[\s\S]*?\})\s*```", text)
    if fenced:
        try:
            obj = json.loads(fenced.group(1))
            if isinstance(obj, dict):
                return obj
        except json.JSONDecodeError:
            pass
    start = text.find("{")
    end = text.rfind("}")
    if start != -1 and end > start:
        try:
            obj = json.loads(text[start : end + 1])
            if isinstance(obj, dict):
                return obj
        except json.JSONDecodeError:
            pass
    return None


def _truncate_text(text: str, limit: int) -> str:
    if len(text) <= limit:
        return text
    return text[:limit] + f"\n...（已截断，原始长度 {len(text)} 字符）"


def _format_tool_results_for_prompt(trace_entries: list[dict[str, Any]]) -> str:
    if not trace_entries:
        return ""
    blocks: list[str] = []
    total_len = 0
    for idx, entry in enumerate(trace_entries, start=1):
        name = entry["tool"]
        args_str = json.dumps(entry.get("arguments") or {}, ensure_ascii=False)
        status_label = "失败" if entry.get("is_error") else "成功"
        output = str(entry.get("output") or "").strip()
        remaining = max(800, MAX_TOTAL_CONTEXT_CHARS - total_len)
        clipped = _truncate_text(output, min(MAX_SINGLE_TOOL_OUTPUT_CHARS, remaining))
        block = f"### 步骤 {idx}：`{name}`（{status_label}）\n参数：`{args_str}`\n返回结果：\n{clipped}"
        blocks.append(block)
        total_len += len(block)
        if total_len >= MAX_TOTAL_CONTEXT_CHARS:
            break
    return "\n\n".join(blocks)


async def fetch_wecom_context_for_chat(
    db: AsyncSession,
    user_id: str,
    user_text: str,
    now_local: datetime,
    recent_messages: list[tuple[str, str]] | None = None,
    last_turn_used_wecom: bool = False,
    provider: ProviderSpec | None = None,
    router: LLMRouter = llm_router,
) -> tuple[str, list[dict[str, Any]]]:
    """On-demand multi-step tool agent for WeCom during a chat turn."""
    cfg = await get_wecom_stored_config(db, user_id)
    if not cfg.is_connected or not cfg.is_enabled:
        return "", []

    if not is_wecom_related_turn(
        user_text,
        recent_messages=recent_messages,
        last_turn_used_wecom=last_turn_used_wecom,
    ):
        return "", []

    if provider is None or not provider.api_key.strip():
        return "", []

    recent_ctx = ""
    if recent_messages:
        recent_ctx = "\n".join(
            f"{'用户' if role == 'user' else '助理'}：{msg[:300]}"
            for role, msg in recent_messages[-6:]
        )

    trace_entries: list[dict[str, Any]] = []
    seen_calls: set[str] = set()

    try:
        available_services = cfg.service_names or await _discover_service_names_safe()
        selected_services = select_wecom_services_for_query(
            user_text,
            available_services=available_services,
            recent_messages=recent_messages,
        )

        # Fetch schemas for selected services in parallel (cached for 30m)
        schema_docs = await asyncio.gather(
            *(
                discover_service_schema(svc, bearer_token=cfg.bearer_token)
                for svc in selected_services
            ),
            return_exceptions=True,
        )

        methods: list[dict[str, Any]] = []
        for svc, doc in zip(selected_services, schema_docs):
            if isinstance(doc, dict):
                methods.extend(flatten_service_methods(svc, doc))

        if not methods:
            return (
                "企业微信连接器已开启，但未能拉取到可用接口目录。请提醒用户在「应用与集成 → 企业微信」中测试连接或重新扫码授权。",
                [],
            )

        method_map = {m["name"]: m for m in methods}
        methods_catalog = _format_methods_for_planner(methods)

        async with WeComGatewayClient(cfg=cfg, db=db, user_id=user_id, timeout=25.0) as client:
            for round_idx in range(MAX_TOOL_ROUNDS):
                observations_text = (
                    _format_tool_results_for_prompt(trace_entries)
                    if trace_entries
                    else "（尚未调用任何工具）"
                )
                planner_prompt = f"""你是 Nomi 的企业微信（WeCom）工具调度器。请根据用户最新消息、最近对话和已有工具结果，决定下一步需要调用的企业微信接口，或判断是否已经足够回答用户。

当前本地时间：{now_local.strftime('%Y-%m-%d %H:%M (%A)')}（Unix 秒：{int(now_local.timestamp())}）

## 可用的企业微信接口（带 * 为必填参数）
{methods_catalog}

## 调度规则（严格遵守）
1. 仅返回纯 JSON 对象，不要输出任何额外解释。
2. 如果不需要调用或已有工具结果足够回答用户，返回：
   {{"action": "done", "reason": "简短原因"}}
3. 如果需要调用接口（每轮最多 {MAX_CALLS_PER_ROUND} 个），返回：
   {{"action": "call_tools", "calls": [{{"name": "接口名", "arguments": {{...}}}}]}}
4. 注意时间参数：若接口要求 Unix 时间戳（秒），请基于当前 Unix 秒精确换算（例如本周一 00:00 到周日 23:59）。
5. 严禁编造日程、待办、会议、消息或人员信息；必须先查询确认。
6. 未收到用户明确要求新建、修改、取消、删除或发送消息/邮件时，严禁调用任何写入、修改、删除、发送类接口。
7. 不要重复调用已经执行过的相同接口和参数。

## 最近对话
{recent_ctx or "（无）"}

## 用户最新消息
{user_text}

## 本轮已执行的工具结果（第 {round_idx + 1}/{MAX_TOOL_ROUNDS} 轮）
{observations_text}
"""
                try:
                    raw_plan = await asyncio.wait_for(
                        router.complete_chat(
                            provider,
                            [{"role": "user", "content": planner_prompt}],
                            temperature=0.0,
                        ),
                        timeout=18.0,
                    )
                except Exception as exc:
                    logger.warning("WeCom planner call failed on round %d: %s", round_idx + 1, exc)
                    break

                parsed = _extract_json_object(raw_plan)
                if not parsed:
                    break

                if str(parsed.get("action") or "").strip().lower() != "call_tools":
                    break

                raw_calls = parsed.get("calls")
                if not isinstance(raw_calls, list) or not raw_calls:
                    break

                from app.services.connector_common import (
                    classify_high_risk_tool,
                    execute_concurrent_calls,
                    is_high_risk_action_confirmed,
                )

                pending_calls: list[tuple[str, dict[str, Any], dict[str, Any]]] = []
                blocked_entries: list[dict[str, Any]] = []
                for call in raw_calls[:MAX_CALLS_PER_ROUND]:
                    if not isinstance(call, dict):
                        continue
                    tool_name = str(call.get("name") or "").strip()
                    method_spec = method_map.get(tool_name)
                    if method_spec is None:
                        continue
                    args = call.get("arguments")
                    if not isinstance(args, dict):
                        args = {}

                    risk_cat = classify_high_risk_tool(tool_name)
                    if risk_cat and not is_high_risk_action_confirmed(
                        risk_cat, user_text, recent_messages
                    ):
                        logger.info(
                            "Blocked unconfirmed WeCom high-risk tool %s (%s) for user %s",
                            tool_name,
                            risk_cat,
                            user_id,
                        )
                        blocked_entries.append(
                            {
                                "tool": tool_name,
                                "arguments": args,
                                "is_error": True,
                                "elapsed_ms": 0,
                                "output": (
                                    f"安全保护：工具 {tool_name} 属于高风险外部操作（{risk_cat}），"
                                    "当前未检测到用户的明确二次确认，已拦截执行。请先向用户说明操作内容并征得明确确认。"
                                ),
                            }
                        )
                        continue

                    dedup_key = f"{tool_name}:{json.dumps(args, sort_keys=True, ensure_ascii=False)}"
                    if dedup_key in seen_calls:
                        continue
                    seen_calls.add(dedup_key)
                    pending_calls.append((tool_name, method_spec, args))

                trace_entries.extend(blocked_entries)
                executed_any = bool(pending_calls)
                if not executed_any:
                    break

                async def _exec_wecom_call(
                    item: tuple[str, dict[str, Any], dict[str, Any]]
                ) -> dict[str, Any]:
                    t_name, m_spec, t_args = item
                    started = time.monotonic()
                    try:
                        output_text, is_err = await client.invoke_method(
                            path=m_spec["path"],
                            arguments=t_args,
                            base_url=m_spec.get("base_url") or "",
                        )
                    except WeComError as exc:
                        if exc.is_auth_error:
                            raise
                        output_text = str(exc)
                        is_err = True
                    except Exception as exc:
                        output_text = f"接口调用异常：{exc}"
                        is_err = True
                    elapsed_ms = int((time.monotonic() - started) * 1000)
                    return {
                        "tool": t_name,
                        "arguments": t_args,
                        "is_error": is_err,
                        "elapsed_ms": elapsed_ms,
                        "output": output_text,
                    }

                round_results = await execute_concurrent_calls(
                    pending_calls, _exec_wecom_call, max_concurrency=MAX_CALLS_PER_ROUND
                )
                trace_entries.extend(round_results)

                if not executed_any:
                    break

    except WeComError as exc:
        logger.warning("WeCom gateway error for user %s: %s", user_id, exc)
        if exc.is_auth_error:
            cfg.last_error = str(exc)
            await _save_wecom_stored_config(db, user_id, cfg)
            return (
                f"企业微信连接器授权已失效或过期（{exc}）。请礼貌告知用户前往「应用与集成 → 企业微信」重新扫码连接。",
                [],
            )
        if not trace_entries:
            return (
                f"本次调用企业微信服务失败：{exc}。请如实告知用户当前无法访问企业微信数据，切勿编造内容。",
                [],
            )
    except Exception as exc:
        logger.warning("Unexpected WeCom error for user %s: %s", user_id, exc)
        if not trace_entries:
            return "", []

    if not trace_entries:
        return "", []

    formatted = _format_tool_results_for_prompt(trace_entries)
    trace_meta = [
        {
            "tool": entry["tool"],
            "is_error": entry["is_error"],
            "elapsed_ms": entry["elapsed_ms"],
        }
        for entry in trace_entries
    ]
    return formatted, trace_meta
