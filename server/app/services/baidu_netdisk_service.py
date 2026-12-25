"""Baidu Netdisk (百度网盘) MCP connector service for Nomi.

Connects to Baidu Netdisk official MCP HTTP+SSE endpoint
(`https://mcp-pan.baidu.com/sse?access_token=<AccessToken>`) using a per-user
personal OAuth Access Token obtained from Baidu Netdisk Open Platform
personal experience authorization page.

Protocol notes:
- Baidu Netdisk's hosted MCP server uses the MCP HTTP+SSE transport:
  1. `GET /sse?access_token=<token>` opens an event stream and returns
     `event: endpoint` + `data: /message?sessionId=<id>`.
  2. JSON-RPC requests (`initialize`, `notifications/initialized`, `tools/list`,
     `tools/call`) are sent via `POST <endpoint>` while reading matched JSON-RPC
     responses from the open SSE stream.
- Invalid or expired tokens are rejected immediately on `GET /sse` with HTTP 400
  (`errno: 2003`, `show_msg: "auth fail:token fail"`).

Security & write guardrails:
- Each user's Access Token is encrypted at rest with Fernet (key derived from
  server secret with a dedicated domain salt) and stored in `AppSetting`
  (`key="baidu_netdisk_config"`) scoped strictly to `user_id`.
- Plaintext tokens are never returned by any API endpoint or logged in error
  messages (query parameters are always redacted).
- Read-only queries and light writes (create folder, rename/move/copy, upload
  by URL/text) are permitted on demand; high-risk operations (file deletion
  `file_del` and external share link creation `file_sharelink_set`) are guarded
  both in the planner prompt and at the code level until explicitly confirmed
  by the user.
"""

from __future__ import annotations

import asyncio
import base64
import hashlib
import json
import logging
import re
import time
from dataclasses import dataclass, field
from datetime import datetime, timezone
from typing import Any
from urllib.parse import parse_qs, urlencode, urljoin, urlparse

import httpx
from cryptography.fernet import Fernet, InvalidToken
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.config import get_settings
from app.db.models import AppSetting
from app.llm.router import LLMRouter, ProviderSpec, llm_router
from app.schemas import (
    BaiduNetdiskConfigOut,
    BaiduNetdiskConnectResponse,
    BaiduNetdiskTestResponse,
)

logger = logging.getLogger(__name__)

BAIDU_NETDISK_SETTING_KEY = "baidu_netdisk_config"
BAIDU_NETDISK_MCP_URL = "https://mcp-pan.baidu.com/sse"
BAIDU_NETDISK_AUTH_URL = (
    "https://openapi.baidu.com/oauth/2.0/authorize"
    "?response_type=token&client_id=QHOuRXiepJBMjtk0esLhrPoNlQyYd0mF"
    "&redirect_uri=oob&scope=basic,netdisk"
)
BAIDU_NETDISK_REVOKE_URL = "https://passport.baidu.com/v6/appAuthority"

MCP_PROTOCOL_VERSION = "2024-11-05"
TOOL_CACHE_TTL_SECONDS = 30 * 60
MAX_TOOL_ROUNDS = 5
MAX_CALLS_PER_ROUND = 3
MAX_SINGLE_TOOL_OUTPUT_CHARS = 12000
MAX_TOTAL_CONTEXT_CHARS = 24000

# Keywords strongly indicating a chat turn involves Baidu Netdisk
_NETDISK_STRONG_KEYWORDS = (
    "百度网盘",
    "百度云",
    "度盘",
    "网盘",
    "pan.baidu.com",
    "mcp-pan.baidu.com",
    "baidu netdisk",
    "baidupan",
    "bdpan",
    "网盘容量",
    "网盘空间",
    "网盘文件",
    "网盘里",
    "网盘中",
    "搜网盘",
    "查网盘",
    "找网盘",
    "存到网盘",
    "传到网盘",
    "分享链接",
)

_NETDISK_SOFT_NOUNS = (
    "文件",
    "文件夹",
    "目录",
    "pdf",
    "视频",
    "照片",
    "图片",
    "资料",
    "电子书",
    "压缩包",
    "字幕",
    "录音",
    "容量",
    "空间",
)

_NETDISK_SOFT_VERBS = (
    "查",
    "找",
    "搜",
    "列出",
    "看看",
    "重命名",
    "移动",
    "复制",
    "删除",
    "新建",
    "创建",
    "分享",
    "上传",
    "整理",
    "汇总",
)

_NETDISK_CONTEXT_HINTS = (
    "百度网盘",
    "百度云",
    "度盘",
    "网盘",
    "pan.baidu.com",
    "fsid",
)

_NETDISK_FOLLOWUP_HINTS = (
    "第1",
    "第2",
    "第3",
    "第 1",
    "第 2",
    "第 3",
    "第一个",
    "第二个",
    "第三个",
    "这个",
    "那个",
    "这份",
    "这些",
    "里面",
    "目录",
    "文件夹",
    "重命名",
    "移动",
    "复制",
    "删除",
    "删掉",
    "确认",
    "确定",
    "好的",
    "分享",
    "外链",
    "详情",
    "摘要",
    "继续",
    "下一页",
    "看看",
)

# High-risk write tools requiring explicit user confirmation
_HIGH_RISK_DELETE_KEYWORDS = ("file_del", "delete", "remove")
_HIGH_RISK_SHARE_KEYWORDS = ("file_sharelink", "sharelink", "share")

# Explicit phrases forbidding high-risk actions
_FORBID_HIGH_RISK_HINTS = (
    "不要删除",
    "别删",
    "先不删",
    "别删除",
    "暂不删除",
    "不要分享",
    "别分享",
    "先不分享",
    "暂不分享",
    "只查看",
    "先看看",
)

# Explicit confirmation phrases in the current turn
_EXPLICIT_DELETE_CONFIRM_HINTS = (
    "确认删除",
    "确定删除",
    "确认删掉",
    "确定删掉",
    "同意删除",
    "直接删除",
    "直接删掉",
    "删吧",
    "删了吧",
    "可以删除",
    "请删除",
    "是的，删除",
    "是的,删除",
    "好，删除",
    "好,删除",
    "confirm delete",
)

_EXPLICIT_SHARE_CONFIRM_HINTS = (
    "确认分享",
    "确定分享",
    "确认生成分享",
    "确定生成分享",
    "同意分享",
    "直接分享",
    "直接生成分享",
    "分享吧",
    "可以分享",
    "生成分享链接吧",
    "是的，分享",
    "是的,分享",
    "confirm share",
)

_SHORT_CONFIRM_REPLIES = (
    "确认",
    "确定",
    "好的",
    "好",
    "可以",
    "同意",
    "是的",
    "执行吧",
    "继续",
    "没问题",
    "yes",
    "ok",
    "confirm",
)

_ASSISTANT_CONFIRM_PROMPT_HINTS = (
    "请确认",
    "是否确认",
    "确认要删除",
    "确认删除",
    "确认要分享",
    "确认分享",
    "外链分享",
    "不可逆",
    "高风险",
    "确认后再执行",
)

_COMMAND_PREFIX_RE = re.compile(
    r"^(npx|npm|pnpm|yarn|curl|wget|bash|sh|zsh|git|brew|pip|uv|python|node|sudo)\b",
    re.IGNORECASE,
)
_ENV_EXPORT_RE = re.compile(
    r"""^(?:export\s+)?(?:BAIDU|BAIDU_NETDISK|NETDISK)[A-Z0-9_]*\s*=\s*["']?([^"'\s]+)["']?$""",
    re.IGNORECASE,
)
_ACCESS_TOKEN_KV_RE = re.compile(r"access_token=([^&\s\"'#}]+)", re.IGNORECASE)


class BaiduNetdiskError(Exception):
    def __init__(self, message: str, status: int = 0, is_auth_error: bool = False) -> None:
        super().__init__(message)
        self.status = status
        self.is_auth_error = is_auth_error


@dataclass
class BaiduNetdiskStoredConfig:
    is_enabled: bool = False
    token: str = ""
    endpoint_url: str = BAIDU_NETDISK_MCP_URL
    server_name: str = ""
    tools: list[dict[str, Any]] = field(default_factory=list)
    connected_at: datetime | None = None
    last_verified_at: datetime | None = None
    last_error: str = ""
    token_decrypt_failed: bool = False

    @property
    def has_token(self) -> bool:
        return bool(self.token.strip())

    @property
    def is_connected(self) -> bool:
        return self.has_token and not self.token_decrypt_failed


# ============================================================================
# Encryption & Redaction Helpers
# ============================================================================


def _get_fernet() -> Fernet:
    secret = get_settings().access_token or "nomi-dev-token"
    digest = hashlib.sha256(f"nomi-baidu-netdisk-token-v1:{secret}".encode("utf-8")).digest()
    key = base64.urlsafe_b64encode(digest)
    return Fernet(key)


def encrypt_token(plain: str) -> str:
    if not plain:
        return ""
    return _get_fernet().encrypt(plain.encode("utf-8")).decode("ascii")


def decrypt_token(cipher: str) -> str:
    if not cipher:
        return ""
    return _get_fernet().decrypt(cipher.encode("ascii")).decode("utf-8")


def _redact_token(text: str, token: str) -> str:
    result = text or ""
    if token:
        result = result.replace(token, "***")
    return _ACCESS_TOKEN_KV_RE.sub("access_token=***", result)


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


# ============================================================================
# Token Sanitization
# ============================================================================


def _extract_token_from_url_or_params(raw: str) -> str | None:
    """Extract access_token from OAuth redirect URL (#access_token=...) or SSE URL (?access_token=...)."""
    parsed = urlparse(raw)
    if parsed.fragment:
        frag_qs = parse_qs(parsed.fragment)
        vals = frag_qs.get("access_token")
        if vals and vals[0].strip():
            return vals[0].strip()
    if parsed.query:
        qs = parse_qs(parsed.query)
        vals = qs.get("access_token")
        if vals and vals[0].strip():
            return vals[0].strip()
    match = _ACCESS_TOKEN_KV_RE.search(raw)
    if match:
        return match.group(1).strip()
    return None


def sanitize_token_input(raw_token: str) -> str:
    """Extract and validate a Baidu Netdisk OAuth Access Token from user input.

    Supports:
    - Raw Access Token (e.g. `121.xxxx...`)
    - Full OAuth redirect URL (`https://openapi.baidu.com/oauth/2.0/login_success#access_token=...`)
    - MCP SSE URL (`https://mcp-pan.baidu.com/sse?access_token=...`)
    - JSON config snippet containing `url` or `access_token` / `token`
    - `access_token=...` or `export BAIDU_NETDISK_ACCESS_TOKEN=...`
    - `Bearer <token>`
    """
    text = (raw_token or "").strip()
    if not text:
        raise BaiduNetdiskError("请先粘贴百度网盘 Access Token 或授权后跳转的完整链接。")

    # Handle JSON snippet (e.g., Cursor mcp.json or token object)
    if text.startswith("{") and text.endswith("}"):
        try:
            obj = json.loads(text)
            if isinstance(obj, dict):
                # Direct token keys
                for key in ("access_token", "token", "BAIDU_NETDISK_ACCESS_TOKEN"):
                    val = obj.get(key)
                    if isinstance(val, str) and val.strip():
                        text = val.strip()
                        break
                else:
                    # Nested mcpServers url
                    raw_dump = json.dumps(obj, ensure_ascii=False)
                    match = _ACCESS_TOKEN_KV_RE.search(raw_dump)
                    if match:
                        text = match.group(1).strip()
        except json.JSONDecodeError:
            pass

    # Handle env export line
    env_match = _ENV_EXPORT_RE.match(text)
    if env_match:
        text = env_match.group(1).strip()

    # Strip surrounding quotes
    if len(text) >= 2 and text[0] == text[-1] and text[0] in ("'", '"', "`"):
        text = text[1:-1].strip()

    # Extract from URL / query / fragment if present
    if "access_token=" in text.lower():
        extracted = _extract_token_from_url_or_params(text)
        if extracted:
            text = extracted
    elif text.lower().startswith(("http://", "https://")):
        raise BaiduNetdiskError(
            "你粘贴的链接中不包含 access_token。请在百度授权页点击「授权」后，复制跳转后的完整地址栏链接或其中的 access_token。"
        )

    if _COMMAND_PREFIX_RE.match(text) or "\n" in text:
        raise BaiduNetdiskError(
            "你粘贴的内容像是终端命令而非 Access Token，请粘贴百度授权跳转链接或纯 Access Token。"
        )

    if re.match(r"^Bearer\s+", text, re.IGNORECASE):
        text = re.sub(r"^Bearer\s+", "", text, flags=re.IGNORECASE).strip()

    if any(ch.isspace() for ch in text):
        raise BaiduNetdiskError("Access Token 格式无效（包含空格），请检查是否完整复制。")

    if len(text) < 12:
        raise BaiduNetdiskError("Access Token 长度过短，请确认已完整复制百度网盘 Access Token。")

    return text


# ============================================================================
# Per-User Config Persistence
# ============================================================================


def stored_config_to_out(cfg: BaiduNetdiskStoredConfig) -> BaiduNetdiskConfigOut:
    tool_names = [
        str(t.get("name"))
        for t in cfg.tools
        if isinstance(t, dict) and t.get("name")
    ]
    return BaiduNetdiskConfigOut(
        is_connected=cfg.is_connected,
        is_enabled=cfg.is_enabled and cfg.is_connected,
        has_token=cfg.has_token,
        server_name=cfg.server_name,
        tool_count=len(tool_names),
        tool_names=tool_names,
        connected_at=cfg.connected_at,
        last_verified_at=cfg.last_verified_at,
        last_error=cfg.last_error,
        auth_url=BAIDU_NETDISK_AUTH_URL,
        revoke_url=BAIDU_NETDISK_REVOKE_URL,
    )


async def get_baidu_netdisk_stored_config(
    db: AsyncSession, user_id: str
) -> BaiduNetdiskStoredConfig:
    res = await db.execute(
        select(AppSetting).where(
            AppSetting.user_id == user_id,
            AppSetting.key == BAIDU_NETDISK_SETTING_KEY,
        )
    )
    row = res.scalar_one_or_none()
    if row is None:
        return BaiduNetdiskStoredConfig()

    try:
        raw = json.loads(row.value_json)
        if not isinstance(raw, dict):
            return BaiduNetdiskStoredConfig()
    except Exception:
        return BaiduNetdiskStoredConfig()

    cipher = str(raw.get("token_encrypted") or "").strip()
    token = ""
    decrypt_failed = False
    if cipher:
        try:
            token = decrypt_token(cipher)
        except (InvalidToken, Exception):
            decrypt_failed = True

    tools_raw = raw.get("tools")
    tools: list[dict[str, Any]] = (
        [t for t in tools_raw if isinstance(t, dict) and t.get("name")]
        if isinstance(tools_raw, list)
        else []
    )

    last_error = str(raw.get("last_error") or "")
    if decrypt_failed and not last_error:
        last_error = "本地加密凭据无法解密，请重新连接百度网盘。"

    return BaiduNetdiskStoredConfig(
        is_enabled=bool(raw.get("is_enabled", False)) and not decrypt_failed,
        token=token,
        endpoint_url=str(raw.get("endpoint_url") or BAIDU_NETDISK_MCP_URL).strip()
        or BAIDU_NETDISK_MCP_URL,
        server_name=str(raw.get("server_name") or ""),
        tools=tools,
        connected_at=_parse_iso_dt(raw.get("connected_at")),
        last_verified_at=_parse_iso_dt(raw.get("last_verified_at")),
        last_error=last_error,
        token_decrypt_failed=decrypt_failed,
    )


async def _save_baidu_netdisk_stored_config(
    db: AsyncSession, user_id: str, cfg: BaiduNetdiskStoredConfig
) -> None:
    payload = {
        "is_enabled": cfg.is_enabled,
        "token_encrypted": encrypt_token(cfg.token) if cfg.token else "",
        "endpoint_url": cfg.endpoint_url or BAIDU_NETDISK_MCP_URL,
        "server_name": cfg.server_name,
        "tools": cfg.tools,
        "connected_at": _iso_dt(cfg.connected_at),
        "last_verified_at": _iso_dt(cfg.last_verified_at),
        "last_error": _redact_token(cfg.last_error, cfg.token),
    }
    payload_json = json.dumps(payload, ensure_ascii=False)

    res = await db.execute(
        select(AppSetting).where(
            AppSetting.user_id == user_id,
            AppSetting.key == BAIDU_NETDISK_SETTING_KEY,
        )
    )
    row = res.scalar_one_or_none()
    if row is None:
        db.add(
            AppSetting(
                user_id=user_id,
                key=BAIDU_NETDISK_SETTING_KEY,
                value_json=payload_json,
            )
        )
    else:
        row.value_json = payload_json
    await db.commit()


async def get_baidu_netdisk_config(
    db: AsyncSession, user_id: str
) -> BaiduNetdiskConfigOut:
    cfg = await get_baidu_netdisk_stored_config(db, user_id)
    return stored_config_to_out(cfg)


async def update_baidu_netdisk_enabled(
    db: AsyncSession, user_id: str, is_enabled: bool
) -> BaiduNetdiskConfigOut:
    cfg = await get_baidu_netdisk_stored_config(db, user_id)
    if not cfg.is_connected:
        return stored_config_to_out(cfg)
    cfg.is_enabled = is_enabled
    await _save_baidu_netdisk_stored_config(db, user_id, cfg)
    return stored_config_to_out(cfg)


async def delete_baidu_netdisk_config(db: AsyncSession, user_id: str) -> None:
    res = await db.execute(
        select(AppSetting).where(
            AppSetting.user_id == user_id,
            AppSetting.key == BAIDU_NETDISK_SETTING_KEY,
        )
    )
    row = res.scalar_one_or_none()
    if row is not None:
        await db.delete(row)
        await db.commit()


# ============================================================================
# MCP HTTP+SSE Client
# ============================================================================


def _parse_baidu_http_error(body_text: str, status_code: int, token: str) -> tuple[str, bool]:
    """Parse Baidu Netdisk MCP error payload and classify auth failures."""
    safe_body = _redact_token(body_text.strip(), token)
    is_auth = status_code in (401, 403)
    detail = safe_body[:240]

    try:
        data = json.loads(safe_body)
        if isinstance(data, dict):
            errno = data.get("errno")
            show_msg = str(
                data.get("show_msg")
                or data.get("error_msg")
                or data.get("message")
                or data.get("detail")
                or ""
            ).strip()
            if errno in (2003, -6, 110, 111) or any(
                k in show_msg.lower() for k in ("auth fail", "token", "unauthorized", "expired")
            ):
                is_auth = True
            if show_msg:
                detail = show_msg[:240]
    except Exception:
        if any(k in safe_body.lower() for k in ("auth fail", "token fail", "invalid token")):
            is_auth = True

    if is_auth:
        msg = "百度网盘 Access Token 无效或已过期，请重新打开授权页获取新的 Token。"
        if detail and "auth fail" not in detail.lower() and "token fail" not in detail.lower():
            msg = f"{msg}（{detail}）"
        return msg, True

    return f"百度网盘 MCP 服务请求失败（HTTP {status_code}）{f'：{detail}' if detail else ''}", False


class BaiduNetdiskMCPClient:
    """Async MCP client implementing the HTTP+SSE transport for Baidu Netdisk."""

    def __init__(
        self,
        token: str,
        endpoint_url: str = BAIDU_NETDISK_MCP_URL,
        timeout: float = 25.0,
    ) -> None:
        self.token = token
        self.endpoint_url = (endpoint_url or BAIDU_NETDISK_MCP_URL).strip()
        self.timeout = timeout
        self.server_name: str = ""
        self._client: httpx.AsyncClient | None = None
        self._sse_cm: Any = None
        self._sse_resp: httpx.Response | None = None
        self._reader_task: asyncio.Task[None] | None = None
        self._post_url: str = ""
        self._endpoint_ready = asyncio.Event()
        self._stream_error: Exception | None = None
        self._pending: dict[int | str, asyncio.Future[dict[str, Any]]] = {}
        self._next_id = 1

    def _build_sse_url(self) -> str:
        sep = "&" if "?" in self.endpoint_url else "?"
        return f"{self.endpoint_url}{sep}{urlencode({'access_token': self.token})}"

    async def __aenter__(self) -> "BaiduNetdiskMCPClient":
        self._client = httpx.AsyncClient(
            timeout=httpx.Timeout(self.timeout, connect=10.0, read=None),
            follow_redirects=True,
        )
        sse_url = self._build_sse_url()
        try:
            self._sse_cm = self._client.stream(
                "GET",
                sse_url,
                headers={
                    "Accept": "text/event-stream",
                    "Cache-Control": "no-cache",
                },
            )
            self._sse_resp = await self._sse_cm.__aenter__()
        except httpx.TimeoutException as exc:
            await self._cleanup()
            raise BaiduNetdiskError("连接百度网盘 MCP 服务超时，请稍后重试。") from exc
        except httpx.HTTPError as exc:
            await self._cleanup()
            raise BaiduNetdiskError(
                f"无法连接百度网盘 MCP 服务：{_redact_token(str(exc), self.token)}"
            ) from exc

        if self._sse_resp.status_code != 200:
            raw_bytes = await self._sse_resp.aread()
            body_text = raw_bytes.decode("utf-8", errors="replace")
            status = self._sse_resp.status_code
            await self._cleanup()
            msg, is_auth = _parse_baidu_http_error(body_text, status, self.token)
            raise BaiduNetdiskError(msg, status=status, is_auth_error=is_auth)

        self._reader_task = asyncio.create_task(self._read_sse_loop())
        try:
            await asyncio.wait_for(self._endpoint_ready.wait(), timeout=min(self.timeout, 15.0))
        except asyncio.TimeoutError as exc:
            await self._cleanup()
            raise BaiduNetdiskError("百度网盘 MCP SSE 握手超时（未收到会话端点）。") from exc

        if self._stream_error is not None:
            err = self._stream_error
            await self._cleanup()
            if isinstance(err, BaiduNetdiskError):
                raise err
            raise BaiduNetdiskError(
                f"百度网盘 MCP SSE 连接中断：{_redact_token(str(err), self.token)}"
            ) from err

        if not self._post_url:
            await self._cleanup()
            raise BaiduNetdiskError("百度网盘 MCP 未返回有效的消息端点地址。")

        return self

    async def __aexit__(self, exc_type, exc, tb) -> None:
        await self._cleanup()

    async def _cleanup(self) -> None:
        if self._reader_task is not None and not self._reader_task.done():
            self._reader_task.cancel()
            try:
                await self._reader_task
            except (asyncio.CancelledError, Exception):
                pass
        self._reader_task = None

        if self._sse_cm is not None:
            try:
                await self._sse_cm.__aexit__(None, None, None)
            except Exception:
                pass
        self._sse_cm = None
        self._sse_resp = None

        if self._client is not None:
            try:
                await self._client.aclose()
            except Exception:
                pass
        self._client = None

        for fut in list(self._pending.values()):
            if not fut.done():
                fut.cancel()
        self._pending.clear()

    async def _read_sse_loop(self) -> None:
        assert self._sse_resp is not None
        event_type = "message"
        data_lines: list[str] = []

        def flush_event() -> None:
            nonlocal event_type
            if not data_lines:
                event_type = "message"
                return
            payload = "\n".join(data_lines).strip()
            data_lines.clear()
            current_event = event_type
            event_type = "message"
            if not payload or payload == "[DONE]":
                return

            if current_event == "endpoint" or (
                not self._post_url and (payload.startswith("/") or payload.startswith("http"))
            ):
                self._post_url = urljoin(self.endpoint_url, payload)
                self._endpoint_ready.set()
                return

            try:
                obj = json.loads(payload)
            except json.JSONDecodeError:
                return
            if not isinstance(obj, dict):
                return
            msg_id = obj.get("id")
            if msg_id is not None and msg_id in self._pending:
                fut = self._pending.pop(msg_id)
                if not fut.done():
                    fut.set_result(obj)

        try:
            async for raw_line in self._sse_resp.aiter_lines():
                line = raw_line.rstrip("\r")
                if not line:
                    flush_event()
                    continue
                if line.startswith(":"):
                    continue
                if line.startswith("event:"):
                    event_type = line[6:].strip() or "message"
                elif line.startswith("data:"):
                    data_lines.append(line[5:].lstrip())
            flush_event()
        except asyncio.CancelledError:
            return
        except Exception as exc:
            self._stream_error = exc
        finally:
            if not self._endpoint_ready.is_set():
                if self._stream_error is None:
                    self._stream_error = BaiduNetdiskError("百度网盘 MCP SSE 连接意外关闭。")
                self._endpoint_ready.set()
            fail_exc = self._stream_error or BaiduNetdiskError("百度网盘 MCP SSE 连接已断开。")
            for fut in list(self._pending.values()):
                if not fut.done():
                    fut.set_exception(fail_exc)
            self._pending.clear()

    async def _rpc(
        self,
        method: str,
        params: dict[str, Any] | None = None,
        *,
        is_notification: bool = False,
    ) -> dict[str, Any]:
        assert self._client is not None
        req_id: int | None = None
        payload: dict[str, Any] = {"jsonrpc": "2.0", "method": method}
        if not is_notification:
            req_id = self._next_id
            self._next_id += 1
            payload["id"] = req_id
        if params is not None:
            payload["params"] = params

        fut: asyncio.Future[dict[str, Any]] | None = None
        if req_id is not None:
            loop = asyncio.get_running_loop()
            fut = loop.create_future()
            self._pending[req_id] = fut

        try:
            resp = await self._client.post(
                self._post_url,
                headers={
                    "Content-Type": "application/json",
                    "Accept": "application/json, text/event-stream",
                },
                json=payload,
                timeout=self.timeout,
            )
        except httpx.TimeoutException as exc:
            if req_id is not None:
                self._pending.pop(req_id, None)
            raise BaiduNetdiskError("调用百度网盘 MCP 超时，请稍后重试。") from exc
        except httpx.HTTPError as exc:
            if req_id is not None:
                self._pending.pop(req_id, None)
            raise BaiduNetdiskError(
                f"百度网盘 MCP 网络请求失败：{_redact_token(str(exc), self.token)}"
            ) from exc

        if resp.status_code not in (200, 202, 204):
            if req_id is not None:
                self._pending.pop(req_id, None)
            msg, is_auth = _parse_baidu_http_error(resp.text, resp.status_code, self.token)
            raise BaiduNetdiskError(msg, status=resp.status_code, is_auth_error=is_auth)

        if is_notification or req_id is None:
            return {}

        # Some servers return JSON-RPC directly in the POST 200 body; others push via SSE
        content_type = (resp.headers.get("content-type") or "").lower()
        body_text = (resp.text or "").strip()
        if resp.status_code == 200 and body_text and "json" in content_type:
            try:
                direct = resp.json()
                if isinstance(direct, dict) and (
                    "result" in direct or "error" in direct
                ):
                    self._pending.pop(req_id, None)
                    return self._unwrap_rpc_result(direct)
            except Exception:
                pass

        assert fut is not None
        try:
            msg = await asyncio.wait_for(fut, timeout=self.timeout)
        except asyncio.TimeoutError as exc:
            self._pending.pop(req_id, None)
            raise BaiduNetdiskError(f"等待百度网盘 MCP `{method}` 响应超时。") from exc
        except BaiduNetdiskError:
            raise
        except Exception as exc:
            raise BaiduNetdiskError(
                f"百度网盘 MCP `{method}` 调用失败：{_redact_token(str(exc), self.token)}"
            ) from exc

        return self._unwrap_rpc_result(msg)

    def _unwrap_rpc_result(self, data: dict[str, Any]) -> dict[str, Any]:
        if "error" in data and data["error"]:
            err = data["error"]
            code = err.get("code", 0) if isinstance(err, dict) else 0
            msg = err.get("message", str(err)) if isinstance(err, dict) else str(err)
            msg = _redact_token(str(msg), self.token)
            lower = msg.lower()
            is_auth = code in (-32001, 401, 403, 2003) or any(
                k in lower for k in ("unauth", "token", "forbidden", "expired", "auth fail")
            )
            raise BaiduNetdiskError(
                f"百度网盘 MCP 错误：{msg}",
                status=401 if is_auth else 0,
                is_auth_error=is_auth,
            )
        result = data.get("result")
        return result if isinstance(result, dict) else {}

    async def initialize(self) -> dict[str, Any]:
        result = await self._rpc(
            "initialize",
            {
                "protocolVersion": MCP_PROTOCOL_VERSION,
                "capabilities": {},
                "clientInfo": {"name": "nomi-server", "version": "1.0.0"},
            },
        )
        server_info = result.get("serverInfo")
        if isinstance(server_info, dict) and server_info.get("name"):
            self.server_name = str(server_info["name"])
        try:
            await self._rpc("notifications/initialized", is_notification=True)
        except Exception:
            pass
        return result

    async def list_tools(self) -> list[dict[str, Any]]:
        result = await self._rpc("tools/list", {})
        tools = result.get("tools")
        if not isinstance(tools, list):
            return []
        normalized: list[dict[str, Any]] = []
        for item in tools:
            if not isinstance(item, dict) or not item.get("name"):
                continue
            normalized.append(
                {
                    "name": str(item["name"]),
                    "description": str(item.get("description") or ""),
                    "inputSchema": (
                        item.get("inputSchema")
                        if isinstance(item.get("inputSchema"), dict)
                        else {}
                    ),
                }
            )
        return normalized

    async def call_tool(
        self, name: str, arguments: dict[str, Any] | None = None
    ) -> tuple[str, bool]:
        result = await self._rpc(
            "tools/call",
            {"name": name, "arguments": arguments or {}},
        )
        is_error = bool(result.get("isError", False))
        content_items = result.get("content")
        parts: list[str] = []
        if isinstance(content_items, list):
            for item in content_items:
                if isinstance(item, dict):
                    kind = item.get("type")
                    if kind == "text" and item.get("text") is not None:
                        parts.append(str(item["text"]))
                    elif kind == "resource" and isinstance(item.get("resource"), dict):
                        res_text = item["resource"].get("text")
                        if res_text:
                            parts.append(str(res_text))
                    else:
                        parts.append(json.dumps(item, ensure_ascii=False))
                elif isinstance(item, str):
                    parts.append(item)
        if not parts and result.get("structuredContent") is not None:
            parts.append(json.dumps(result["structuredContent"], ensure_ascii=False))
        if not parts:
            parts.append(json.dumps(result, ensure_ascii=False))
        return _redact_token("\n".join(parts).strip(), self.token), is_error


async def _probe_mcp_token(
    token: str,
    endpoint_url: str = BAIDU_NETDISK_MCP_URL,
) -> tuple[str, list[dict[str, Any]]]:
    """Verify a Baidu Netdisk Access Token live via SSE connect + initialize + tools/list."""
    async with BaiduNetdiskMCPClient(
        token=token,
        endpoint_url=endpoint_url,
        timeout=20.0,
    ) as client:
        await client.initialize()
        tools = await client.list_tools()
        return client.server_name or "百度网盘 MCP", tools


# ============================================================================
# Connect & Test APIs
# ============================================================================


async def connect_baidu_netdisk(
    db: AsyncSession, user_id: str, raw_token: str
) -> BaiduNetdiskConnectResponse:
    """Validate & verify a Baidu Netdisk Access Token live; save encrypted ONLY on success."""
    current = await get_baidu_netdisk_stored_config(db, user_id)
    try:
        clean_token = sanitize_token_input(raw_token)
        server_name, tools = await _probe_mcp_token(
            clean_token,
            endpoint_url=current.endpoint_url or BAIDU_NETDISK_MCP_URL,
        )
    except BaiduNetdiskError as exc:
        return BaiduNetdiskConnectResponse(
            ok=False,
            message=str(exc),
            config=stored_config_to_out(current),
        )
    except Exception as exc:
        return BaiduNetdiskConnectResponse(
            ok=False,
            message=f"连接验证失败：{_redact_token(str(exc), raw_token)}",
            config=stored_config_to_out(current),
        )

    now = datetime.now(timezone.utc)
    updated = BaiduNetdiskStoredConfig(
        is_enabled=True,
        token=clean_token,
        endpoint_url=current.endpoint_url or BAIDU_NETDISK_MCP_URL,
        server_name=server_name,
        tools=tools,
        connected_at=current.connected_at or now,
        last_verified_at=now,
        last_error="",
    )
    await _save_baidu_netdisk_stored_config(db, user_id, updated)
    out = stored_config_to_out(updated)
    return BaiduNetdiskConnectResponse(
        ok=True,
        message=f"连接成功 · 已验证 {server_name}（可用 {out.tool_count} 项网盘能力）",
        config=out,
    )


async def test_baidu_netdisk_connection(
    db: AsyncSession, user_id: str, raw_token: str = ""
) -> BaiduNetdiskTestResponse:
    stored = await get_baidu_netdisk_stored_config(db, user_id)
    using_saved = not raw_token.strip()
    try:
        if using_saved:
            if not stored.is_connected:
                return BaiduNetdiskTestResponse(
                    ok=False,
                    message="尚未连接百度网盘，请先授权并粘贴 Access Token。",
                )
            token_to_test = stored.token
        else:
            token_to_test = sanitize_token_input(raw_token)

        server_name, tools = await _probe_mcp_token(
            token_to_test,
            endpoint_url=stored.endpoint_url or BAIDU_NETDISK_MCP_URL,
        )
    except BaiduNetdiskError as exc:
        if using_saved and stored.is_connected:
            stored.last_error = str(exc)
            await _save_baidu_netdisk_stored_config(db, user_id, stored)
        return BaiduNetdiskTestResponse(ok=False, message=str(exc))
    except Exception as exc:
        return BaiduNetdiskTestResponse(
            ok=False,
            message=f"连接验证失败：{_redact_token(str(exc), raw_token)}",
        )

    if using_saved and stored.is_connected:
        stored.server_name = server_name
        stored.tools = tools
        stored.last_verified_at = datetime.now(timezone.utc)
        stored.last_error = ""
        await _save_baidu_netdisk_stored_config(db, user_id, stored)

    names = [str(t["name"]) for t in tools if isinstance(t, dict) and t.get("name")]
    return BaiduNetdiskTestResponse(
        ok=True,
        message=f"连接正常 · {server_name}（可用 {len(names)} 项网盘能力）",
        server_name=server_name,
        tool_count=len(names),
        tool_names=names,
    )


# ============================================================================
# Chat Intent Detection, Write Safety Guards & Multi-Step MCP Agent
# ============================================================================


def is_baidu_netdisk_related_turn(
    user_text: str,
    recent_messages: list[tuple[str, str]] | None = None,
    last_turn_used_netdisk: bool = False,
) -> bool:
    text = (user_text or "").strip()
    if not text:
        return False
    lower = text.lower()

    if any(kw in lower for kw in _NETDISK_STRONG_KEYWORDS):
        return True

    has_noun = any(n in lower for n in _NETDISK_SOFT_NOUNS)
    has_verb = any(v in lower for v in _NETDISK_SOFT_VERBS)

    if last_turn_used_netdisk:
        if len(text) <= 100 and (
            any(h in lower for h in _NETDISK_FOLLOWUP_HINTS) or has_noun or has_verb
        ):
            return True

    if recent_messages:
        last_two = " ".join(msg for _, msg in recent_messages[-2:]).lower()
        if any(h in last_two for h in _NETDISK_CONTEXT_HINTS) and (
            any(h in lower for h in _NETDISK_FOLLOWUP_HINTS) or has_noun or has_verb
        ):
            return True

    return False


def _high_risk_category(tool_name: str) -> str | None:
    """Classify whether a tool is a high-risk delete or share operation."""
    lower = (tool_name or "").strip().lower()
    if any(kw in lower for kw in _HIGH_RISK_DELETE_KEYWORDS):
        return "delete"
    if any(kw in lower for kw in _HIGH_RISK_SHARE_KEYWORDS):
        return "share"
    return None


def _is_high_risk_confirmed(
    category: str,
    user_text: str,
    recent_messages: list[tuple[str, str]] | None = None,
) -> bool:
    """Code-level check: require explicit user confirmation for delete & external share."""
    text = (user_text or "").strip()
    lower = text.lower()

    if any(hint in lower for hint in _FORBID_HIGH_RISK_HINTS):
        return False

    if category == "delete":
        if any(hint in lower for hint in _EXPLICIT_DELETE_CONFIRM_HINTS):
            return True
    elif category == "share":
        if any(hint in lower for hint in _EXPLICIT_SHARE_CONFIRM_HINTS):
            return True

    # Allow short confirmation replies only when the immediately preceding assistant
    # message explicitly asked the user to confirm this operation.
    if recent_messages:
        last_assistant = ""
        for role, msg in reversed(recent_messages[-4:]):
            if role == "assistant":
                last_assistant = msg
                break
        if last_assistant and any(h in last_assistant for h in _ASSISTANT_CONFIRM_PROMPT_HINTS):
            normalized = re.sub(r"[\s，。！？!?,.\-~]+", "", lower)
            if normalized in _SHORT_CONFIRM_REPLIES or (
                len(normalized) <= 12
                and any(normalized.startswith(r) for r in _SHORT_CONFIRM_REPLIES)
            ):
                return True

    return False


def _format_tools_for_planner(tools: list[dict[str, Any]]) -> str:
    lines: list[str] = []
    for t in tools[:40]:
        name = str(t.get("name") or "")
        if not name:
            continue
        desc = str(t.get("description") or "").replace("\n", " ").strip()[:180]
        schema = t.get("inputSchema") if isinstance(t.get("inputSchema"), dict) else {}
        props = schema.get("properties") if isinstance(schema.get("properties"), dict) else {}
        required = set(schema.get("required") or []) if isinstance(schema.get("required"), list) else set()

        param_parts: list[str] = []
        for pname, pdef in list(props.items())[:12]:
            if not isinstance(pdef, dict):
                continue
            ptype = str(pdef.get("type") or "any")
            req_mark = "*" if pname in required else ""
            pdesc = str(pdef.get("description") or "").replace("\n", " ").strip()[:60]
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


def _format_tool_results_for_prompt(
    trace_entries: list[dict[str, Any]],
) -> str:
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


async def fetch_baidu_netdisk_context_for_chat(
    db: AsyncSession,
    user_id: str,
    user_text: str,
    now_local: datetime,
    recent_messages: list[tuple[str, str]] | None = None,
    last_turn_used_netdisk: bool = False,
    provider: ProviderSpec | None = None,
    router: LLMRouter = llm_router,
) -> tuple[str, list[dict[str, Any]]]:
    """On-demand multi-step MCP agent for Baidu Netdisk during a chat turn.

    Returns `(formatted_context_for_system_prompt, trace_metadata)`.
    """
    cfg = await get_baidu_netdisk_stored_config(db, user_id)
    if not cfg.is_connected or not cfg.is_enabled:
        return "", []

    if not is_baidu_netdisk_related_turn(
        user_text,
        recent_messages=recent_messages,
        last_turn_used_netdisk=last_turn_used_netdisk,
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
        async with BaiduNetdiskMCPClient(
            token=cfg.token,
            endpoint_url=cfg.endpoint_url or BAIDU_NETDISK_MCP_URL,
            timeout=25.0,
        ) as client:
            await client.initialize()

            needs_tool_refresh = (
                not cfg.tools
                or cfg.last_verified_at is None
                or (datetime.now(timezone.utc) - cfg.last_verified_at).total_seconds()
                > TOOL_CACHE_TTL_SECONDS
            )
            tools = cfg.tools
            if needs_tool_refresh:
                live_tools = await client.list_tools()
                if live_tools:
                    tools = live_tools
                    cfg.tools = live_tools
                    cfg.server_name = client.server_name or cfg.server_name
                    cfg.last_verified_at = datetime.now(timezone.utc)
                    cfg.last_error = ""
                    await _save_baidu_netdisk_stored_config(db, user_id, cfg)

            if not tools:
                return (
                    "百度网盘连接器已开启，但未能拉取到可用 MCP 工具列表。请提醒用户在「应用与集成 → 百度网盘」中测试连接或重新授权。",
                    [],
                )

            valid_tool_names = {
                str(t["name"]) for t in tools if isinstance(t, dict) and t.get("name")
            }
            tools_catalog = _format_tools_for_planner(tools)

            for round_idx in range(MAX_TOOL_ROUNDS):
                observations_text = (
                    _format_tool_results_for_prompt(trace_entries)
                    if trace_entries
                    else "（尚未调用任何工具）"
                )
                planner_prompt = f"""你是 Nomi 的百度网盘 MCP 工具调度器。请根据用户最新消息、最近对话和已有工具结果，决定下一步需要调用的百度网盘工具，或判断是否已经足够回答用户。

当前本地时间：{now_local.strftime('%Y-%m-%d %H:%M (%A)')}

## 可用的百度网盘 MCP 工具（带 * 为必填参数）
{tools_catalog}

## 调度规则（严格遵守）
1. 仅返回纯 JSON 对象，不要输出任何额外解释。
2. 如果当前用户消息不需要操作或查询百度网盘，或已有工具结果已足够回答用户，返回：
   {{"action": "done", "reason": "简短原因"}}
3. 如果需要调用工具（每轮最多 {MAX_CALLS_PER_ROUND} 个），返回：
   {{"action": "call_tools", "calls": [{{"name": "工具名", "arguments": {{...}}}}]}}
4. 严禁编造文件路径、fsid、文件大小、摘要内容或分享链接；必须先通过列表/搜索/详情工具获取真实数据。
5. 权限与写操作安全护栏（非常重要）：
   - 只读查询（列表、详情、文件名搜索、语义搜索、用户信息、网盘容量）与轻写入（新建文件夹、通过 URL/文本上传、非覆盖式的重命名/移动/复制）在用户明确要求时可直接执行。
   - **高风险操作（删除文件 `file_del`、创建外链分享 `file_sharelink_set`）**：在用户尚未明确确认具体目标路径与操作前，**严禁调用**；应先查出目标文件的完整路径，然后返回 done 让最终回复列出路径并请用户明确确认。
   - 仅当用户已经明确确认删除或分享时，才调用 `file_del` 或 `file_sharelink_set`。
6. 不要重复调用已经执行过的相同工具和参数。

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
                    logger.warning(
                        "Baidu Netdisk planner call failed on round %d: %s",
                        round_idx + 1,
                        exc,
                    )
                    break

                parsed = _extract_json_object(raw_plan)
                if not parsed:
                    break

                action = str(parsed.get("action") or "").strip().lower()
                if action != "call_tools":
                    break

                raw_calls = parsed.get("calls")
                if not isinstance(raw_calls, list) or not raw_calls:
                    break

                executed_any = False
                for call in raw_calls[:MAX_CALLS_PER_ROUND]:
                    if not isinstance(call, dict):
                        continue
                    tool_name = str(call.get("name") or "").strip()
                    if tool_name not in valid_tool_names:
                        continue
                    args = call.get("arguments")
                    if not isinstance(args, dict):
                        args = {}

                    # Code-level safety guard for delete & external share
                    risk = _high_risk_category(tool_name)
                    if risk is not None and not _is_high_risk_confirmed(
                        risk, user_text, recent_messages=recent_messages
                    ):
                        action_label = "删除网盘文件" if risk == "delete" else "创建外链分享"
                        logger.info(
                            "Blocked Baidu Netdisk high-risk tool %s awaiting user confirmation",
                            tool_name,
                        )
                        trace_entries.append(
                            {
                                "tool": tool_name,
                                "arguments": args,
                                "is_error": True,
                                "elapsed_ms": 0,
                                "output": (
                                    f"安全护栏已拦截：`{tool_name}` 属于高风险操作（{action_label}），"
                                    "尚未收到用户明确确认。请先向用户清晰列出拟操作的文件路径与影响，请用户明确确认后再执行。"
                                ),
                            }
                        )
                        continue

                    dedup_key = (
                        f"{tool_name}:{json.dumps(args, sort_keys=True, ensure_ascii=False)}"
                    )
                    if dedup_key in seen_calls:
                        continue
                    seen_calls.add(dedup_key)
                    executed_any = True

                    started = time.monotonic()
                    try:
                        output_text, is_err = await client.call_tool(tool_name, args)
                    except BaiduNetdiskError as exc:
                        if exc.is_auth_error:
                            raise
                        output_text = str(exc)
                        is_err = True
                    except Exception as exc:
                        output_text = f"工具调用异常：{_redact_token(str(exc), cfg.token)}"
                        is_err = True

                    elapsed_ms = int((time.monotonic() - started) * 1000)
                    trace_entries.append(
                        {
                            "tool": tool_name,
                            "arguments": args,
                            "is_error": is_err,
                            "elapsed_ms": elapsed_ms,
                            "output": output_text,
                        }
                    )

                if not executed_any:
                    break

    except BaiduNetdiskError as exc:
        logger.warning("Baidu Netdisk MCP error for user %s: %s", user_id, exc)
        if exc.is_auth_error:
            cfg.last_error = str(exc)
            await _save_baidu_netdisk_stored_config(db, user_id, cfg)
            return (
                f"百度网盘连接器授权已失效或过期（{exc}）。请礼貌告知用户前往「应用与集成 → 百度网盘」重新授权并更新 Access Token。",
                [],
            )
        if not trace_entries:
            return (
                f"本次调用百度网盘服务失败：{exc}。请如实告知用户当前无法查询或操作百度网盘，切勿编造文件列表或内容。",
                [],
            )
    except Exception as exc:
        logger.warning(
            "Unexpected Baidu Netdisk MCP error for user %s: %s",
            user_id,
            _redact_token(str(exc), cfg.token),
        )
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
