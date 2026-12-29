"""McDonald's China (麦当劳中国) MCP connector service for Nomi.

Connects to McDonald's China official MCP Streamable HTTP endpoint
(`https://mcp.mcd.cn`, with automatic fallback to
`https://mcp.mcd.cn/mcp-servers/mcd-mcp`) using a per-user personal MCP Token
obtained from McDonald's China MCP Open Platform (`https://open.mcd.cn/mcp`).

Security & multi-user isolation:
- Each user's MCP Token is encrypted at rest with Fernet (key derived from
  server secret with a dedicated domain salt) and stored in `AppSetting`
  (`key="mcdonalds_config"`) scoped strictly to `user_id`.
- Plaintext tokens are never returned by any API endpoint after saving.
- Order creation / cancellation / points redemption write tools are guarded
  both in the planner prompt and by code-level refusal when the user asks
  not to place an order directly.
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
from typing import Any, Literal

import httpx
from cryptography.fernet import Fernet, InvalidToken
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.config import get_settings
from app.db.models import AppSetting
from app.llm.router import LLMRouter, ProviderSpec, llm_router
from app.schemas import (
    LocationSnapshotOut,
    McDonaldsConfigOut,
    McDonaldsConnectResponse,
    McDonaldsTestResponse,
)

logger = logging.getLogger(__name__)

MCDONALDS_SETTING_KEY = "mcdonalds_config"
MCDONALDS_MCP_URL = "https://mcp.mcd.cn"
MCDONALDS_MCP_FALLBACK_URL = "https://mcp.mcd.cn/mcp-servers/mcd-mcp"
MCDONALDS_AUTH_URL = "https://open.mcd.cn/mcp"
MCDONALDS_DOC_URL = "https://open.mcd.cn/mcp/doc"

MCP_PROTOCOL_VERSIONS = ("2025-03-26", "2024-11-05")
TOOL_CACHE_TTL_SECONDS = 30 * 60
MAX_TOOL_ROUNDS = 6
MAX_CALLS_PER_ROUND = 3
MAX_SINGLE_TOOL_OUTPUT_CHARS = 12000
MAX_TOTAL_CONTEXT_CHARS = 24000

AuthHeaderMode = Literal["bearer", "raw"]

# Keywords that strongly indicate a chat turn involves McDonald's
_MCD_STRONG_KEYWORDS = (
    "麦当劳",
    "麦门",
    "金拱门",
    "麦乐送",
    "麦咖啡",
    "mccafe",
    "mcdonalds",
    "mcdonald",
    "mcd-mcp",
    "open.mcd.cn",
    "mcp.mcd.cn",
    "巨无霸",
    "板烧鸡腿堡",
    "麦辣鸡腿堡",
    "麦辣鸡翅",
    "麦旋风",
    "麦乐鸡",
    "双层吉士",
    "吉士汉堡",
    "随心配",
    "麦香鱼",
    "麦香鸡",
    "安格斯",
    "麦满分",
    "脆汁鸡",
    "麦麦脆汁鸡",
    "培根蔬萃",
    "穷鬼套餐",
    "麦当劳优惠券",
    "麦当劳积分",
    "麦当劳门店",
)

_MCD_CONTEXT_HINTS = (
    "麦当劳",
    "麦门",
    "麦乐送",
    "麦咖啡",
    "巨无霸",
    "板烧",
    "麦辣",
    "麦旋风",
    "麦乐鸡",
    "随心配",
    "mcd",
)

_MCD_FOLLOWUP_HINTS = (
    "第1",
    "第2",
    "第3",
    "第 1",
    "第 2",
    "第 3",
    "第一个",
    "第二个",
    "第三个",
    "这家",
    "那家",
    "这个",
    "那个",
    "门店",
    "自取",
    "到店",
    "外送",
    "外卖",
    "得来速",
    "菜单",
    "套餐",
    "单品",
    "汉堡",
    "薯条",
    "可乐",
    "咖啡",
    "优惠券",
    "卡包",
    "领券",
    "积分",
    "兑换",
    "算价",
    "多少钱",
    "价格",
    "搭配",
    "怎么吃",
    "卡路里",
    "热量",
    "营养",
    "下单",
    "确认下单",
    "取消订单",
    "订单",
    "地址",
    "换成",
    "加上",
    "再来",
    "继续",
    "看看",
)

# Explicit phrases indicating user does NOT want to place an order or spend points yet
_NO_ORDER_INTENT_HINTS = (
    "不直接下单",
    "不要下单",
    "先不下单",
    "别下单",
    "暂不下单",
    "不要直接下单",
    "只算价",
    "试算",
    "先看看",
    "先帮我算",
    "别扣积分",
    "不要兑换",
)

# Tool name patterns that mutate orders / points (strictly guarded)
_STRICT_WRITE_TOOL_KEYWORDS = (
    "create-order",
    "create_order",
    "submit-order",
    "submit_order",
    "place-order",
    "place_order",
    "cancel-order",
    "cancel_order",
    "redeem",
    "exchange",
    "consume-point",
    "consume_point",
    "mall-order",
    "mall_order",
)

_COMMAND_PREFIX_RE = re.compile(
    r"^(npx|npm|pnpm|yarn|curl|wget|bash|sh|zsh|openclaw|mcporter|git|brew|pip|uv|python|node|sudo|https?://)\b",
    re.IGNORECASE,
)
_ENV_EXPORT_RE = re.compile(
    r"""^(?:export\s+)?(?:MCD|MCDONALDS|MCD_MCP)[A-Z0-9_]*\s*=\s*["']?([^"'\s]+)["']?$""",
    re.IGNORECASE,
)


class McDonaldsError(Exception):
    def __init__(self, message: str, status: int = 0, is_auth_error: bool = False) -> None:
        super().__init__(message)
        self.status = status
        self.is_auth_error = is_auth_error


@dataclass
class McDonaldsStoredConfig:
    is_enabled: bool = False
    token: str = ""
    endpoint_url: str = MCDONALDS_MCP_URL
    auth_header_mode: AuthHeaderMode = "bearer"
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
# Encryption Helpers
# ============================================================================


def _get_fernet():
    from app.services.crypto import build_multi_fernet

    return build_multi_fernet("nomi-mcdonalds-token-v1")


def encrypt_token(plain: str) -> str:
    if not plain:
        return ""
    return _get_fernet().encrypt(plain.encode("utf-8")).decode("ascii")


def decrypt_token(cipher: str) -> str:
    if not cipher:
        return ""
    return _get_fernet().decrypt(cipher.encode("ascii")).decode("utf-8")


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


def _extract_token_from_json_obj(obj: Any) -> str | None:
    """Recursively look for an Authorization or token field inside pasted MCP JSON config."""
    if not isinstance(obj, dict):
        return None
    for key in ("Authorization", "authorization", "token", "mcpToken", "mcp_token"):
        val = obj.get(key)
        if isinstance(val, str) and val.strip():
            return val.strip()
    for val in obj.values():
        if isinstance(val, dict):
            found = _extract_token_from_json_obj(val)
            if found:
                return found
    return None


def sanitize_token_input(raw: str) -> tuple[str, AuthHeaderMode | None]:
    """Clean pasted MCP Token input (also supports pasting Authorization header or MCP JSON)."""
    text = (raw or "").strip()
    if not text:
        raise McDonaldsError("请粘贴麦当劳中国 MCP Token。")

    # Allow users who pasted `export MCD_MCP_TOKEN="..."`
    env_match = _ENV_EXPORT_RE.match(text)
    if env_match:
        text = env_match.group(1).strip()

    # Allow users who pasted the full MCP JSON config block from open.mcd.cn
    if text.startswith("{") and text.endswith("}"):
        try:
            parsed = json.loads(text)
            candidate = _extract_token_from_json_obj(parsed)
            if candidate:
                text = candidate
        except json.JSONDecodeError:
            pass

    # Strip surrounding quotes
    if len(text) >= 2 and text[0] == text[-1] and text[0] in ("'", '"', "`"):
        text = text[1:-1].strip()

    # Reject shell/install commands or multi-line garbage
    if _COMMAND_PREFIX_RE.match(text) or "\n" in text:
        raise McDonaldsError(
            "你粘贴的内容看起来不是有效的 MCP Token。请前往麦当劳中国 MCP 平台「控制台」，复制完整的 MCP Token。"
        )

    preferred_mode: AuthHeaderMode | None = None
    if re.match(r"^Bearer\s+", text, re.IGNORECASE):
        text = re.sub(r"^Bearer\s+", "", text, flags=re.IGNORECASE).strip()
        preferred_mode = "bearer"

    if any(ch.isspace() for ch in text):
        raise McDonaldsError(
            "MCP Token 格式无效（包含多余空格）。请确认仅粘贴了完整的 MCP Token。"
        )

    if len(text) < 8:
        raise McDonaldsError("MCP Token 长度过短，请确认已完整复制麦当劳中国 MCP Token。")

    return text, preferred_mode


# ============================================================================
# Per-User Config Persistence
# ============================================================================


def stored_config_to_out(cfg: McDonaldsStoredConfig) -> McDonaldsConfigOut:
    tool_names = [
        str(t.get("name"))
        for t in cfg.tools
        if isinstance(t, dict) and t.get("name")
    ]
    return McDonaldsConfigOut(
        is_connected=cfg.is_connected,
        is_enabled=cfg.is_enabled and cfg.is_connected,
        has_token=cfg.has_token,
        server_name=cfg.server_name,
        tool_count=len(tool_names),
        tool_names=tool_names,
        connected_at=cfg.connected_at,
        last_verified_at=cfg.last_verified_at,
        last_error=cfg.last_error,
        auth_url=MCDONALDS_AUTH_URL,
        doc_url=MCDONALDS_DOC_URL,
    )


async def get_mcdonalds_stored_config(
    db: AsyncSession, user_id: str
) -> McDonaldsStoredConfig:
    res = await db.execute(
        select(AppSetting).where(
            AppSetting.user_id == user_id,
            AppSetting.key == MCDONALDS_SETTING_KEY,
        )
    )
    row = res.scalar_one_or_none()
    if row is None:
        return McDonaldsStoredConfig()

    try:
        raw = json.loads(row.value_json)
        if not isinstance(raw, dict):
            return McDonaldsStoredConfig()
    except Exception:
        return McDonaldsStoredConfig()

    cipher = str(raw.get("token_encrypted") or "").strip()
    token = ""
    decrypt_failed = False
    if cipher:
        try:
            token = decrypt_token(cipher)
        except (InvalidToken, Exception):
            decrypt_failed = True

    mode_raw = str(raw.get("auth_header_mode") or "bearer").lower()
    auth_mode: AuthHeaderMode = "raw" if mode_raw == "raw" else "bearer"

    tools_raw = raw.get("tools")
    tools: list[dict[str, Any]] = (
        [t for t in tools_raw if isinstance(t, dict) and t.get("name")]
        if isinstance(tools_raw, list)
        else []
    )

    last_error = str(raw.get("last_error") or "")
    if decrypt_failed and not last_error:
        last_error = "本地加密凭据无法解密，请重新连接麦当劳中国。"

    return McDonaldsStoredConfig(
        is_enabled=bool(raw.get("is_enabled", False)) and not decrypt_failed,
        token=token,
        endpoint_url=str(raw.get("endpoint_url") or MCDONALDS_MCP_URL).strip()
        or MCDONALDS_MCP_URL,
        auth_header_mode=auth_mode,
        server_name=str(raw.get("server_name") or ""),
        tools=tools,
        connected_at=_parse_iso_dt(raw.get("connected_at")),
        last_verified_at=_parse_iso_dt(raw.get("last_verified_at")),
        last_error=last_error,
        token_decrypt_failed=decrypt_failed,
    )


async def _save_mcdonalds_stored_config(
    db: AsyncSession, user_id: str, cfg: McDonaldsStoredConfig
) -> None:
    payload = {
        "is_enabled": cfg.is_enabled,
        "token_encrypted": encrypt_token(cfg.token) if cfg.token else "",
        "endpoint_url": cfg.endpoint_url or MCDONALDS_MCP_URL,
        "auth_header_mode": cfg.auth_header_mode,
        "server_name": cfg.server_name,
        "tools": cfg.tools,
        "connected_at": _iso_dt(cfg.connected_at),
        "last_verified_at": _iso_dt(cfg.last_verified_at),
        "last_error": cfg.last_error,
    }
    payload_json = json.dumps(payload, ensure_ascii=False)

    res = await db.execute(
        select(AppSetting).where(
            AppSetting.user_id == user_id,
            AppSetting.key == MCDONALDS_SETTING_KEY,
        )
    )
    row = res.scalar_one_or_none()
    if row is None:
        db.add(
            AppSetting(
                user_id=user_id,
                key=MCDONALDS_SETTING_KEY,
                value_json=payload_json,
            )
        )
    else:
        row.value_json = payload_json
    await db.commit()


async def get_mcdonalds_config(
    db: AsyncSession, user_id: str
) -> McDonaldsConfigOut:
    cfg = await get_mcdonalds_stored_config(db, user_id)
    return stored_config_to_out(cfg)


async def update_mcdonalds_enabled(
    db: AsyncSession, user_id: str, is_enabled: bool
) -> McDonaldsConfigOut:
    cfg = await get_mcdonalds_stored_config(db, user_id)
    if not cfg.is_connected:
        return stored_config_to_out(cfg)
    cfg.is_enabled = is_enabled
    await _save_mcdonalds_stored_config(db, user_id, cfg)
    return stored_config_to_out(cfg)


async def delete_mcdonalds_config(db: AsyncSession, user_id: str) -> None:
    res = await db.execute(
        select(AppSetting).where(
            AppSetting.user_id == user_id,
            AppSetting.key == MCDONALDS_SETTING_KEY,
        )
    )
    row = res.scalar_one_or_none()
    if row is not None:
        await db.delete(row)
        await db.commit()


# ============================================================================
# MCP Streamable HTTP Client
# ============================================================================


def _parse_sse_jsonrpc(raw_text: str, expected_id: int | str | None = None) -> dict[str, Any]:
    """Extract JSON-RPC payload from an MCP Streamable HTTP text/event-stream response."""
    messages: list[dict[str, Any]] = []
    data_lines: list[str] = []

    def flush() -> None:
        if not data_lines:
            return
        joined = "\n".join(data_lines).strip()
        data_lines.clear()
        if not joined or joined == "[DONE]":
            return
        try:
            obj = json.loads(joined)
            if isinstance(obj, dict):
                messages.append(obj)
        except json.JSONDecodeError:
            pass

    for line in raw_text.splitlines():
        if line.startswith("data:"):
            data_lines.append(line[5:].lstrip())
        elif not line.strip():
            flush()
    flush()

    if expected_id is not None:
        for msg in reversed(messages):
            if msg.get("id") == expected_id:
                return msg
    for msg in reversed(messages):
        if "result" in msg or "error" in msg:
            return msg
    return messages[-1] if messages else {}


def _build_auth_header(token: str, mode: AuthHeaderMode) -> str:
    return f"Bearer {token}" if mode == "bearer" else token


def _extract_http_error(resp: httpx.Response) -> str:
    try:
        data = resp.json()
        if isinstance(data, dict):
            for key in ("error_description", "message", "detail", "error"):
                val = data.get(key)
                if isinstance(val, str) and val.strip():
                    return val.strip()[:240]
                if isinstance(val, dict) and isinstance(val.get("message"), str):
                    return val["message"].strip()[:240]
    except Exception:
        pass
    return resp.text.strip()[:240]


class McDonaldsMCPClient:
    """Async Streamable HTTP MCP client for McDonald's China (`https://mcp.mcd.cn`)."""

    def __init__(
        self,
        token: str,
        auth_header_mode: AuthHeaderMode = "bearer",
        endpoint_url: str = MCDONALDS_MCP_URL,
        timeout: float = 25.0,
    ) -> None:
        self.token = token.strip()
        self.auth_header_mode: AuthHeaderMode = auth_header_mode
        self.endpoint_url = endpoint_url.strip() or MCDONALDS_MCP_URL
        self.timeout = timeout
        self.session_id: str | None = None
        self.protocol_version: str = MCP_PROTOCOL_VERSIONS[0]
        self.server_name: str = ""
        self._req_id: int = 0
        self._client: httpx.AsyncClient | None = None

    async def __aenter__(self) -> "McDonaldsMCPClient":
        self._client = httpx.AsyncClient(timeout=self.timeout, follow_redirects=True)
        return self

    async def __aexit__(self, exc_type, exc, tb) -> None:
        if self._client is not None:
            await self._client.aclose()
            self._client = None

    def _next_id(self) -> int:
        self._req_id += 1
        return self._req_id

    def _headers(self) -> dict[str, str]:
        headers = {
            "Content-Type": "application/json",
            "Accept": "application/json, text/event-stream",
            "Authorization": _build_auth_header(self.token, self.auth_header_mode),
        }
        if self.session_id:
            headers["Mcp-Session-Id"] = self.session_id
        if self.protocol_version:
            headers["MCP-Protocol-Version"] = self.protocol_version
        return headers

    async def _post_rpc(
        self,
        method: str,
        params: dict[str, Any] | None = None,
        is_notification: bool = False,
    ) -> dict[str, Any]:
        if self._client is None:
            raise McDonaldsError("麦当劳 MCP 客户端尚未初始化")

        req_id = None if is_notification else self._next_id()
        payload: dict[str, Any] = {"jsonrpc": "2.0", "method": method}
        if req_id is not None:
            payload["id"] = req_id
        if params is not None:
            payload["params"] = params

        try:
            resp = await self._client.post(
                self.endpoint_url,
                headers=self._headers(),
                json=payload,
            )
        except httpx.TimeoutException as exc:
            raise McDonaldsError("连接麦当劳中国 MCP 服务超时，请稍后重试。") from exc
        except Exception as exc:
            raise McDonaldsError(f"无法连接麦当劳中国 MCP 服务：{exc}") from exc

        sid = resp.headers.get("mcp-session-id")
        if sid:
            self.session_id = sid

        if resp.status_code in (401, 403):
            detail = _extract_http_error(resp)
            raise McDonaldsError(
                f"麦当劳 MCP Token 无效或已过期（{detail or f'HTTP {resp.status_code}'}），请前往麦当劳中国 MCP 平台重新获取。",
                status=resp.status_code,
                is_auth_error=True,
            )

        if resp.status_code == 429:
            raise McDonaldsError(
                "麦当劳 MCP 请求过于频繁（已触发限流），请稍后再试。",
                status=429,
            )

        if is_notification and resp.status_code in (200, 202, 204):
            return {}

        if resp.is_error:
            detail = _extract_http_error(resp)
            raise McDonaldsError(
                f"麦当劳 MCP 服务返回错误（HTTP {resp.status_code}）：{detail or '请稍后重试'}",
                status=resp.status_code,
            )

        raw_text = resp.text.strip()
        if not raw_text:
            return {}

        ctype = (resp.headers.get("content-type") or "").lower()
        if "text/event-stream" in ctype or raw_text.startswith("event:") or raw_text.startswith("data:"):
            parsed = _parse_sse_jsonrpc(raw_text, expected_id=req_id)
        else:
            try:
                parsed = resp.json()
            except Exception as exc:
                raise McDonaldsError(f"麦当劳 MCP 响应解析失败：{exc}") from exc

        if not isinstance(parsed, dict):
            raise McDonaldsError("麦当劳 MCP 返回了非预期的响应格式。")

        if "error" in parsed and parsed["error"] is not None:
            err = parsed["error"]
            if isinstance(err, dict):
                code = err.get("code")
                msg = str(err.get("message") or "未知错误")
                is_auth = code in (-32001, 401, 403) or "token" in msg.lower() or "auth" in msg.lower()
                raise McDonaldsError(f"麦当劳接口错误：{msg}", is_auth_error=is_auth)
            raise McDonaldsError(f"麦当劳接口错误：{err}")

        return parsed

    async def initialize(self) -> dict[str, Any]:
        last_exc: Exception | None = None
        for ver in MCP_PROTOCOL_VERSIONS:
            self.protocol_version = ver
            try:
                resp = await self._post_rpc(
                    "initialize",
                    {
                        "protocolVersion": ver,
                        "capabilities": {},
                        "clientInfo": {"name": "Nomi", "version": "0.3.0"},
                    },
                )
                result = resp.get("result") or {}
                if isinstance(result, dict):
                    if isinstance(result.get("protocolVersion"), str):
                        self.protocol_version = result["protocolVersion"]
                    server_info = result.get("serverInfo")
                    if isinstance(server_info, dict):
                        self.server_name = str(server_info.get("name") or "")
                try:
                    await self._post_rpc("notifications/initialized", is_notification=True)
                except Exception:
                    pass
                return result if isinstance(result, dict) else {}
            except McDonaldsError as exc:
                if exc.is_auth_error:
                    raise
                last_exc = exc
                continue
        if last_exc is not None:
            raise last_exc
        return {}

    async def list_tools(self) -> list[dict[str, Any]]:
        tools: list[dict[str, Any]] = []
        cursor: str | None = None
        for _ in range(5):
            params = {"cursor": cursor} if cursor else {}
            resp = await self._post_rpc("tools/list", params)
            result = resp.get("result") or {}
            if not isinstance(result, dict):
                break
            batch = result.get("tools") or []
            if isinstance(batch, list):
                for item in batch:
                    if isinstance(item, dict) and item.get("name"):
                        tools.append(
                            {
                                "name": str(item["name"]),
                                "description": str(item.get("description") or "").strip(),
                                "inputSchema": item.get("inputSchema")
                                if isinstance(item.get("inputSchema"), dict)
                                else {"type": "object", "properties": {}},
                            }
                        )
            next_cursor = result.get("nextCursor")
            if not next_cursor or not isinstance(next_cursor, str):
                break
            cursor = next_cursor
        return tools

    async def call_tool(self, name: str, arguments: dict[str, Any] | None = None) -> tuple[str, bool]:
        resp = await self._post_rpc(
            "tools/call",
            {
                "name": name,
                "arguments": arguments if isinstance(arguments, dict) else {},
            },
        )
        result = resp.get("result") or {}
        if not isinstance(result, dict):
            return json.dumps(result, ensure_ascii=False), False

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
        return "\n".join(parts).strip(), is_error


async def _probe_mcp_token(
    token: str,
    preferred_mode: AuthHeaderMode | None = None,
    endpoint_url: str | None = None,
) -> tuple[str, AuthHeaderMode, str, list[dict[str, Any]]]:
    """Verify a McDonald's MCP Token live via initialize + tools/list.

    Tries primary endpoint (`https://mcp.mcd.cn`) first and falls back to
    `https://mcp.mcd.cn/mcp-servers/mcd-mcp` on non-auth 404/405 errors.
    """
    endpoints: list[str] = []
    for ep in (endpoint_url, MCDONALDS_MCP_URL, MCDONALDS_MCP_FALLBACK_URL):
        if ep and ep not in endpoints:
            endpoints.append(ep)

    modes: list[AuthHeaderMode] = (
        ["bearer", "raw"] if preferred_mode != "raw" else ["raw", "bearer"]
    )
    last_err: McDonaldsError | None = None

    for ep in endpoints:
        for mode in modes:
            try:
                async with McDonaldsMCPClient(
                    token=token,
                    auth_header_mode=mode,
                    endpoint_url=ep,
                    timeout=20.0,
                ) as client:
                    await client.initialize()
                    tools = await client.list_tools()
                    return ep, mode, client.server_name or "麦当劳中国 MCP", tools
            except McDonaldsError as exc:
                last_err = exc
                if exc.is_auth_error:
                    # Try alternate auth header mode on same endpoint
                    continue
                if exc.status in (404, 405):
                    # Try fallback endpoint path
                    break
                raise
    assert last_err is not None
    raise last_err


# ============================================================================
# Connect & Test APIs
# ============================================================================


async def connect_mcdonalds(
    db: AsyncSession, user_id: str, raw_token: str
) -> McDonaldsConnectResponse:
    """Validate & verify a McDonald's MCP Token live; save encrypted ONLY if verification succeeds."""
    current = await get_mcdonalds_stored_config(db, user_id)
    try:
        clean_token, preferred_mode = sanitize_token_input(raw_token)
        endpoint_url, mode, server_name, tools = await _probe_mcp_token(
            clean_token,
            preferred_mode=preferred_mode,
            endpoint_url=current.endpoint_url or MCDONALDS_MCP_URL,
        )
    except McDonaldsError as exc:
        return McDonaldsConnectResponse(
            ok=False,
            message=str(exc),
            config=stored_config_to_out(current),
        )
    except Exception as exc:
        return McDonaldsConnectResponse(
            ok=False,
            message=f"连接验证失败：{exc}",
            config=stored_config_to_out(current),
        )

    now = datetime.now(timezone.utc)
    updated = McDonaldsStoredConfig(
        is_enabled=True,
        token=clean_token,
        endpoint_url=endpoint_url,
        auth_header_mode=mode,
        server_name=server_name,
        tools=tools,
        connected_at=current.connected_at or now,
        last_verified_at=now,
        last_error="",
    )
    await _save_mcdonalds_stored_config(db, user_id, updated)
    out = stored_config_to_out(updated)
    return McDonaldsConnectResponse(
        ok=True,
        message=f"连接成功 · 已验证 {server_name}（可用 {out.tool_count} 项麦当劳服务能力）",
        config=out,
    )


async def test_mcdonalds_connection(
    db: AsyncSession, user_id: str, raw_token: str = ""
) -> McDonaldsTestResponse:
    stored = await get_mcdonalds_stored_config(db, user_id)
    using_saved = not raw_token.strip()
    try:
        if using_saved:
            if not stored.is_connected:
                return McDonaldsTestResponse(
                    ok=False,
                    message="尚未连接麦当劳中国，请先粘贴 MCP Token 进行验证。",
                )
            token_to_test = stored.token
            preferred_mode: AuthHeaderMode | None = stored.auth_header_mode
        else:
            token_to_test, preferred_mode = sanitize_token_input(raw_token)

        endpoint_url, mode, server_name, tools = await _probe_mcp_token(
            token_to_test,
            preferred_mode=preferred_mode,
            endpoint_url=stored.endpoint_url or MCDONALDS_MCP_URL,
        )
    except McDonaldsError as exc:
        if using_saved and stored.is_connected:
            stored.last_error = str(exc)
            await _save_mcdonalds_stored_config(db, user_id, stored)
        return McDonaldsTestResponse(ok=False, message=str(exc))
    except Exception as exc:
        return McDonaldsTestResponse(ok=False, message=f"连接验证失败：{exc}")

    if using_saved and stored.is_connected:
        stored.endpoint_url = endpoint_url
        stored.auth_header_mode = mode
        stored.server_name = server_name
        stored.tools = tools
        stored.last_verified_at = datetime.now(timezone.utc)
        stored.last_error = ""
        await _save_mcdonalds_stored_config(db, user_id, stored)

    names = [str(t["name"]) for t in tools if isinstance(t, dict) and t.get("name")]
    return McDonaldsTestResponse(
        ok=True,
        message=f"连接正常 · {server_name}（可用 {len(names)} 项麦当劳服务能力）",
        server_name=server_name,
        tool_count=len(names),
        tool_names=names,
    )


# ============================================================================
# Chat Intent Detection & Multi-Step MCP Tool Agent
# ============================================================================


def is_mcdonalds_related_turn(
    user_text: str,
    recent_messages: list[tuple[str, str]] | None = None,
    last_turn_used_mcdonalds: bool = False,
) -> bool:
    text = (user_text or "").strip()
    if not text:
        return False
    lower = text.lower()

    if any(kw in lower for kw in _MCD_STRONG_KEYWORDS):
        return True

    if last_turn_used_mcdonalds:
        if len(text) <= 100 and any(h in lower for h in _MCD_FOLLOWUP_HINTS):
            return True

    if recent_messages:
        last_two = " ".join(msg for _, msg in recent_messages[-2:]).lower()
        if any(h in last_two for h in _MCD_CONTEXT_HINTS) and any(
            h in lower for h in _MCD_FOLLOWUP_HINTS
        ):
            return True

    return False


def _is_strict_write_tool(tool_name: str) -> bool:
    lower = (tool_name or "").strip().lower()
    return any(kw in lower for kw in _STRICT_WRITE_TOOL_KEYWORDS)


def _user_forbids_direct_order(user_text: str) -> bool:
    lower = (user_text or "").strip().lower()
    return any(hint in lower for hint in _NO_ORDER_INTENT_HINTS)


def _format_tools_for_planner(tools: list[dict[str, Any]]) -> str:
    lines: list[str] = []
    for t in tools[:50]:
        name = str(t.get("name") or "")
        if not name:
            continue
        desc = str(t.get("description") or "").replace("\n", " ").strip()[:180]
        schema = t.get("inputSchema") if isinstance(t.get("inputSchema"), dict) else {}
        props = schema.get("properties") if isinstance(schema.get("properties"), dict) else {}
        required = set(schema.get("required") or []) if isinstance(schema.get("required"), list) else set()

        param_parts: list[str] = []
        for pname, pdef in list(props.items())[:14]:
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


def _format_location_hint(latest_location: LocationSnapshotOut | None) -> str:
    if latest_location is None:
        return "（用户暂未上报设备位置）"
    parts: list[str] = []
    addr = (latest_location.formatted_address or "").strip()
    if addr:
        parts.append(f"地址：{addr}")
    place = (latest_location.place_name or "").strip()
    if place and place not in addr:
        parts.append(f"地点：{place}")
    city = (latest_location.locality or latest_location.administrative_area or "").strip()
    if city and city not in addr:
        parts.append(f"城市：{city}")
    parts.append(f"坐标：{latest_location.latitude:.6f}, {latest_location.longitude:.6f}")
    return "；".join(parts)


async def fetch_mcdonalds_context_for_chat(
    db: AsyncSession,
    user_id: str,
    user_text: str,
    now_local: datetime,
    latest_location: LocationSnapshotOut | None = None,
    recent_messages: list[tuple[str, str]] | None = None,
    last_turn_used_mcdonalds: bool = False,
    provider: ProviderSpec | None = None,
    router: LLMRouter = llm_router,
) -> tuple[str, list[dict[str, Any]]]:
    """On-demand multi-step MCP agent for McDonald's China during a chat turn.

    Returns `(formatted_context_for_system_prompt, trace_metadata)`.
    """
    cfg = await get_mcdonalds_stored_config(db, user_id)
    if not cfg.is_connected or not cfg.is_enabled:
        return "", []

    if not is_mcdonalds_related_turn(
        user_text,
        recent_messages=recent_messages,
        last_turn_used_mcdonalds=last_turn_used_mcdonalds,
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
    location_hint = _format_location_hint(latest_location)
    forbid_direct_order = _user_forbids_direct_order(user_text)

    trace_entries: list[dict[str, Any]] = []
    seen_calls: set[str] = set()

    try:
        async with McDonaldsMCPClient(
            token=cfg.token,
            auth_header_mode=cfg.auth_header_mode,
            endpoint_url=cfg.endpoint_url or MCDONALDS_MCP_URL,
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
                    await _save_mcdonalds_stored_config(db, user_id, cfg)

            if not tools:
                return (
                    "麦当劳中国连接器已开启，但未能拉取到可用 MCP 工具列表。请提醒用户在「应用与集成 → 麦当劳」中测试连接或更新 MCP Token。",
                    [],
                )

            valid_tool_names = {str(t["name"]) for t in tools if isinstance(t, dict) and t.get("name")}
            tools_catalog = _format_tools_for_planner(tools)

            for round_idx in range(MAX_TOOL_ROUNDS):
                observations_text = (
                    _format_tool_results_for_prompt(trace_entries)
                    if trace_entries
                    else "（尚未调用任何工具）"
                )
                planner_prompt = f"""你是 Nomi 的麦当劳中国 MCP 工具调度器。请根据用户最新消息、最近对话、已知位置和已有工具结果，决定下一步需要调用的麦当劳工具，或判断是否已经足够回答用户。

当前本地时间：{now_local.strftime('%Y-%m-%d %H:%M (%A)')}
用户已知位置：{location_hint}

## 可用的麦当劳中国 MCP 工具（带 * 为必填参数）
{tools_catalog}

## 调度规则（严格遵守）
1. 仅返回纯 JSON 对象，不要输出任何额外解释。
2. 如果当前消息无需调用麦当劳工具，或已有工具结果已足够回答用户（例如已查到附近门店、优惠券、积分或已完成菜单查询与价格试算），返回：
   {{"action": "done", "reason": "简短原因"}}
3. 如果需要调用工具（每轮最多 {MAX_CALLS_PER_ROUND} 个），返回：
   {{"action": "call_tools", "calls": [{{"name": "工具名", "arguments": {{...}}}}]}}
4. 严禁编造门店编码（storeCode）、业务编码（beCode）、餐品编码、优惠券 ID、价格或订单号；必须先调用对应查询工具获取真实数据。
5. 字段映射注意：`query-meals` 返回的餐品标识通常是 `code`，在调用 `calculate-price` 或 `create-order` 时请严格按照工具参数 Schema 传入（常见要求为 `productCode`）。
6. 写操作安全护栏（非常重要）：
   - 当用户询问「怎么吃 / 搭配推荐 / 试算价格 / 看看菜单 / 不直接下单」时，**严禁**调用下单（`create-order`）、取消订单、积分兑换或商城消费工具，仅可查询门店、菜单、优惠券并调用 `calculate-price` 试算。
   - 只有在用户**明确确认**商品、数量、门店/取餐方式（或配送地址）及价格并要求立即下单/取消/兑换时，才允许调用下单、取消订单或积分兑换工具。
   - 仅当用户明确要求「领券 / 一键领券」时，才调用领券工具。
7. 若需要查附近门店但用户未在消息中提供位置且上方「用户已知位置」为空，可直接返回 done，由最终回复先向用户确认位置。
8. 不要重复调用已经执行过的相同工具和参数。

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
                    logger.warning("McDonald's planner call failed on round %d: %s", round_idx + 1, exc)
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

                from app.services.connector_common import (
                    classify_high_risk_tool,
                    execute_concurrent_calls,
                    is_high_risk_action_confirmed,
                )

                pending_calls: list[tuple[str, dict[str, Any]]] = []
                blocked_entries: list[dict[str, Any]] = []
                for call in raw_calls[:MAX_CALLS_PER_ROUND]:
                    if not isinstance(call, dict):
                        continue
                    tool_name = str(call.get("name") or "").strip()
                    if tool_name not in valid_tool_names:
                        continue
                    args = call.get("arguments")
                    if not isinstance(args, dict):
                        args = {}

                    # Code-level safety guard: require explicit user confirmation for order/redemption writes
                    risk_cat = classify_high_risk_tool(tool_name)
                    if (forbid_direct_order and _is_strict_write_tool(tool_name)) or (
                        (_is_strict_write_tool(tool_name) or risk_cat == "order")
                        and not is_high_risk_action_confirmed("order", user_text, recent_messages)
                    ):
                        logger.info(
                            "Blocked unconfirmed McDonald's write tool %s for user %s",
                            tool_name,
                            user_id,
                        )
                        blocked_entries.append(
                            {
                                "tool": tool_name,
                                "arguments": args,
                                "is_error": True,
                                "elapsed_ms": 0,
                                "output": (
                                    f"安全保护：麦当劳下单/兑换工具 {tool_name} 需要用户的明确确认，"
                                    "已拦截自动执行。请先向用户核对门店、餐品与价格并请用户确认下单。"
                                ),
                            }
                        )
                        continue

                    dedup_key = f"{tool_name}:{json.dumps(args, sort_keys=True, ensure_ascii=False)}"
                    if dedup_key in seen_calls:
                        continue
                    seen_calls.add(dedup_key)
                    pending_calls.append((tool_name, args))

                trace_entries.extend(blocked_entries)
                executed_any = bool(pending_calls)
                if not executed_any:
                    break

                async def _exec_mcd_call(
                    item: tuple[str, dict[str, Any]]
                ) -> dict[str, Any]:
                    t_name, t_args = item
                    started = time.monotonic()
                    try:
                        output_text, is_err = await client.call_tool(t_name, t_args)
                    except McDonaldsError as exc:
                        if exc.is_auth_error:
                            raise
                        output_text = str(exc)
                        is_err = True
                    except Exception as exc:
                        output_text = f"工具调用异常：{exc}"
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
                    pending_calls, _exec_mcd_call, max_concurrency=MAX_CALLS_PER_ROUND
                )
                trace_entries.extend(round_results)

    except McDonaldsError as exc:
        logger.warning("McDonald's MCP error for user %s: %s", user_id, exc)
        if exc.is_auth_error:
            cfg.last_error = str(exc)
            await _save_mcdonalds_stored_config(db, user_id, cfg)
            return (
                f"麦当劳中国 MCP 授权已失效或过期（{exc}）。请礼貌告知用户前往「应用与集成 → 麦当劳」更新 MCP Token。",
                [],
            )
        if not trace_entries:
            return (
                f"本次调用麦当劳中国服务失败：{exc}。请如实告知用户当前无法查询或操作麦当劳服务，切勿编造门店、菜单、优惠券或价格。",
                [],
            )
    except Exception as exc:
        logger.warning("Unexpected McDonald's MCP error for user %s: %s", user_id, exc)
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
