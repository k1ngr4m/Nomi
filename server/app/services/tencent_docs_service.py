"""Tencent Docs (腾讯文档) MCP connector service for Nomi.

Connects to Tencent Docs official MCP Streamable HTTP endpoint
(`https://docs.qq.com/openapi/mcp`) using a per-user personal Token
obtained from Tencent Docs OpenClaw/MCP auth page
(`https://docs.qq.com/scenario/open-claw.html?nlc=1`).

Security & multi-user isolation:
- Each user's Token is encrypted at rest with Fernet (key derived from server secret)
  and stored in `AppSetting` (`key="tencent_docs_config"`) scoped strictly to `user_id`.
- Plaintext tokens are never returned by any API endpoint after saving.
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
    TencentDocsConfigOut,
    TencentDocsConnectResponse,
    TencentDocsTestResponse,
)

logger = logging.getLogger(__name__)

TENCENT_DOCS_SETTING_KEY = "tencent_docs_config"
TENCENT_DOCS_MCP_URL = "https://docs.qq.com/openapi/mcp"
TENCENT_DOCS_AUTH_URL = "https://docs.qq.com/scenario/open-claw.html?nlc=1"

MCP_PROTOCOL_VERSIONS = ("2025-03-26", "2024-11-05")
TOOL_CACHE_TTL_SECONDS = 30 * 60
MAX_TOOL_ROUNDS = 5
MAX_CALLS_PER_ROUND = 3
MAX_SINGLE_TOOL_OUTPUT_CHARS = 12000
MAX_TOTAL_CONTEXT_CHARS = 24000

AuthHeaderMode = Literal["bearer", "raw"]

# Keywords that indicate a chat turn may involve Tencent Docs
_DOCS_STRONG_KEYWORDS = (
    "腾讯文档",
    "docs.qq.com",
    "tencent docs",
    "tencent-docs",
    "智能表格",
    "智能文档",
    "在线文档",
    "云文档",
    "文档空间",
    "会议文档",
    "会议纪要",
    "会议记录",
    "文档要点",
    "查找文档",
    "搜文档",
    "搜索文档",
    "找文档",
    "读文档",
    "看文档",
    "打开文档",
    "新建文档",
    "创建文档",
    "写文档",
    "更新文档",
    "编辑文档",
    "修改文档",
    "制作文档",
    "导出文档",
    "文档里",
    "文档中",
    "表格里",
    "表格中",
    "演示文稿",
    "smartsheet",
)

_DOCS_SOFT_NOUNS = (
    "文档",
    "表格",
    "幻灯片",
    "ppt",
    "周报",
    "日报",
    "月报",
    "纪要",
    "方案",
    "需求",
    "prd",
    "okr",
    "知识库",
    "文件夹",
    "清单",
    "待办",
    "合同",
    "报价单",
    "排期",
    "复盘",
)

_DOCS_SOFT_VERBS = (
    "查",
    "找",
    "搜",
    "读",
    "看",
    "总结",
    "提炼",
    "提取",
    "梳理",
    "整理",
    "编辑",
    "修改",
    "更新",
    "写入",
    "添加",
    "新增",
    "新建",
    "创建",
    "制作",
    "列出",
    "同步",
    "导入",
    "记录到",
    "存到",
    "放到",
)

_FOLLOWUP_HINTS = (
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
    "这份",
    "这篇",
    "这个",
    "上面",
    "刚才",
    "继续",
    "展开",
    "详细",
    "总结",
    "待办",
    "改一下",
    "更新",
    "写入",
    "读一下",
    "看看",
    "打开",
)

_COMMAND_PREFIX_RE = re.compile(
    r"^(npx|npm|pnpm|yarn|curl|wget|bash|sh|zsh|openclaw|mcporter|git|brew|pip|uv|python|node|sudo|https?://)\b",
    re.IGNORECASE,
)
_ENV_EXPORT_RE = re.compile(
    r"""^(?:export\s+)?TENCENT_DOCS_TOKEN\s*=\s*["']?([^"'\s]+)["']?$""",
    re.IGNORECASE,
)


class TencentDocsError(Exception):
    def __init__(self, message: str, status: int = 0, is_auth_error: bool = False) -> None:
        super().__init__(message)
        self.status = status
        self.is_auth_error = is_auth_error


@dataclass
class TencentDocsStoredConfig:
    is_enabled: bool = False
    token: str = ""
    endpoint_url: str = TENCENT_DOCS_MCP_URL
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

    return build_multi_fernet("nomi-tencent-docs-token-v1")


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


def sanitize_token_input(raw: str) -> tuple[str, AuthHeaderMode | None]:
    """Clean pasted token input and reject obvious shell/install commands."""
    text = (raw or "").strip()
    if not text:
        raise TencentDocsError("请粘贴腾讯文档 Token。")

    # Allow users who pasted `export TENCENT_DOCS_TOKEN="..."`
    env_match = _ENV_EXPORT_RE.match(text)
    if env_match:
        text = env_match.group(1).strip()

    # Allow users who pasted a small JSON block containing Authorization
    if text.startswith("{") and text.endswith("}"):
        try:
            parsed = json.loads(text)
            if isinstance(parsed, dict):
                candidate = (
                    parsed.get("Authorization")
                    or parsed.get("authorization")
                    or parsed.get("token")
                )
                if isinstance(candidate, str) and candidate.strip():
                    text = candidate.strip()
        except json.JSONDecodeError:
            pass

    # Strip surrounding quotes
    if len(text) >= 2 and text[0] == text[-1] and text[0] in ("'", '"', "`"):
        text = text[1:-1].strip()

    # Check if user accidentally pasted install/update commands from box 1 or 2
    if _COMMAND_PREFIX_RE.match(text) or "\n" in text:
        raise TencentDocsError(
            "你粘贴的内容像是安装或更新指令，请回到腾讯文档授权说明页，仅复制「龙虾原生接入流程」第 3 个框中的 Token。"
        )

    preferred_mode: AuthHeaderMode | None = None
    if re.match(r"^Bearer\s+", text, re.IGNORECASE):
        text = re.sub(r"^Bearer\s+", "", text, flags=re.IGNORECASE).strip()
        preferred_mode = "bearer"

    if any(ch.isspace() for ch in text):
        raise TencentDocsError(
            "Token 格式无效（包含空格或命令参数）。请确认仅复制了「龙虾原生接入流程」第 3 个框中的纯 Token。"
        )

    if len(text) < 8:
        raise TencentDocsError("Token 长度过短，请确认已完整复制腾讯文档 Token。")

    return text, preferred_mode


# ============================================================================
# Per-User Config Persistence
# ============================================================================


def stored_config_to_out(cfg: TencentDocsStoredConfig) -> TencentDocsConfigOut:
    tool_names = [
        str(t.get("name"))
        for t in cfg.tools
        if isinstance(t, dict) and t.get("name")
    ]
    return TencentDocsConfigOut(
        is_connected=cfg.is_connected,
        is_enabled=cfg.is_enabled and cfg.is_connected,
        has_token=cfg.has_token,
        server_name=cfg.server_name,
        tool_count=len(tool_names),
        tool_names=tool_names,
        connected_at=cfg.connected_at,
        last_verified_at=cfg.last_verified_at,
        last_error=cfg.last_error,
        auth_url=TENCENT_DOCS_AUTH_URL,
    )


async def get_tencent_docs_stored_config(
    db: AsyncSession, user_id: str
) -> TencentDocsStoredConfig:
    res = await db.execute(
        select(AppSetting).where(
            AppSetting.user_id == user_id,
            AppSetting.key == TENCENT_DOCS_SETTING_KEY,
        )
    )
    row = res.scalar_one_or_none()
    if row is None:
        return TencentDocsStoredConfig()

    try:
        raw = json.loads(row.value_json)
        if not isinstance(raw, dict):
            return TencentDocsStoredConfig()
    except Exception:
        return TencentDocsStoredConfig()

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
        last_error = "本地加密凭据无法解密，请重新连接腾讯文档。"

    return TencentDocsStoredConfig(
        is_enabled=bool(raw.get("is_enabled", False)) and not decrypt_failed,
        token=token,
        endpoint_url=str(raw.get("endpoint_url") or TENCENT_DOCS_MCP_URL).strip()
        or TENCENT_DOCS_MCP_URL,
        auth_header_mode=auth_mode,
        server_name=str(raw.get("server_name") or ""),
        tools=tools,
        connected_at=_parse_iso_dt(raw.get("connected_at")),
        last_verified_at=_parse_iso_dt(raw.get("last_verified_at")),
        last_error=last_error,
        token_decrypt_failed=decrypt_failed,
    )


async def _save_tencent_docs_stored_config(
    db: AsyncSession, user_id: str, cfg: TencentDocsStoredConfig
) -> None:
    payload = {
        "is_enabled": cfg.is_enabled,
        "token_encrypted": encrypt_token(cfg.token) if cfg.token else "",
        "endpoint_url": cfg.endpoint_url or TENCENT_DOCS_MCP_URL,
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
            AppSetting.key == TENCENT_DOCS_SETTING_KEY,
        )
    )
    row = res.scalar_one_or_none()
    if row is None:
        db.add(
            AppSetting(
                user_id=user_id,
                key=TENCENT_DOCS_SETTING_KEY,
                value_json=payload_json,
            )
        )
    else:
        row.value_json = payload_json
    await db.commit()


async def get_tencent_docs_config(
    db: AsyncSession, user_id: str
) -> TencentDocsConfigOut:
    cfg = await get_tencent_docs_stored_config(db, user_id)
    return stored_config_to_out(cfg)


async def update_tencent_docs_enabled(
    db: AsyncSession, user_id: str, is_enabled: bool
) -> TencentDocsConfigOut:
    cfg = await get_tencent_docs_stored_config(db, user_id)
    if not cfg.is_connected:
        return stored_config_to_out(cfg)
    cfg.is_enabled = is_enabled
    await _save_tencent_docs_stored_config(db, user_id, cfg)
    return stored_config_to_out(cfg)


async def delete_tencent_docs_config(db: AsyncSession, user_id: str) -> None:
    res = await db.execute(
        select(AppSetting).where(
            AppSetting.user_id == user_id,
            AppSetting.key == TENCENT_DOCS_SETTING_KEY,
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


class TencentDocsMCPClient:
    """Async Streamable HTTP MCP client for Tencent Docs (`https://docs.qq.com/openapi/mcp`)."""

    def __init__(
        self,
        token: str,
        auth_header_mode: AuthHeaderMode = "bearer",
        endpoint_url: str = TENCENT_DOCS_MCP_URL,
        timeout: float = 25.0,
    ) -> None:
        self.token = token.strip()
        self.auth_header_mode: AuthHeaderMode = auth_header_mode
        self.endpoint_url = endpoint_url.strip() or TENCENT_DOCS_MCP_URL
        self.timeout = timeout
        self.session_id: str | None = None
        self.protocol_version: str = MCP_PROTOCOL_VERSIONS[0]
        self.server_name: str = ""
        self._req_id: int = 0
        self._client: httpx.AsyncClient | None = None

    async def __aenter__(self) -> "TencentDocsMCPClient":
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
            raise TencentDocsError("MCP 客户端尚未初始化")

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
            raise TencentDocsError("连接腾讯文档服务超时，请稍后重试。") from exc
        except Exception as exc:
            raise TencentDocsError(f"无法连接腾讯文档服务：{exc}") from exc

        sid = resp.headers.get("mcp-session-id")
        if sid:
            self.session_id = sid

        if resp.status_code in (401, 403):
            detail = _extract_http_error(resp)
            raise TencentDocsError(
                f"腾讯文档 Token 无效或已过期（{detail or f'HTTP {resp.status_code}'}），请重新获取 Token。",
                status=resp.status_code,
                is_auth_error=True,
            )

        if is_notification and resp.status_code in (200, 202, 204):
            return {}

        if resp.is_error:
            detail = _extract_http_error(resp)
            raise TencentDocsError(
                f"腾讯文档服务返回错误（HTTP {resp.status_code}）：{detail or '请稍后重试'}",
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
                raise TencentDocsError(f"腾讯文档响应解析失败：{exc}") from exc

        if not isinstance(parsed, dict):
            raise TencentDocsError("腾讯文档 MCP 返回了非预期的响应格式。")

        if "error" in parsed and parsed["error"] is not None:
            err = parsed["error"]
            if isinstance(err, dict):
                code = err.get("code")
                msg = str(err.get("message") or "未知错误")
                is_auth = code in (-32001, 401, 403) or "token" in msg.lower() or "auth" in msg.lower()
                raise TencentDocsError(f"腾讯文档接口错误：{msg}", is_auth_error=is_auth)
            raise TencentDocsError(f"腾讯文档接口错误：{err}")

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
                        "clientInfo": {"name": "Nomi", "version": "0.2.0"},
                    },
                )
                result = resp.get("result") or {}
                if isinstance(result, dict):
                    if isinstance(result.get("protocolVersion"), str):
                        self.protocol_version = result["protocolVersion"]
                    server_info = result.get("serverInfo")
                    if isinstance(server_info, dict):
                        self.server_name = str(server_info.get("name") or "")
                # Best-effort initialized notification per MCP spec
                try:
                    await self._post_rpc("notifications/initialized", is_notification=True)
                except Exception:
                    pass
                return result if isinstance(result, dict) else {}
            except TencentDocsError as exc:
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


async def _probe_mcp_token(
    token: str,
    preferred_mode: AuthHeaderMode | None = None,
    endpoint_url: str = TENCENT_DOCS_MCP_URL,
) -> tuple[AuthHeaderMode, str, list[dict[str, Any]]]:
    """Verify a token by running MCP initialize + tools/list, trying Bearer then raw header."""
    modes: list[AuthHeaderMode] = (
        ["bearer", "raw"] if preferred_mode != "raw" else ["raw", "bearer"]
    )
    last_err: TencentDocsError | None = None
    for mode in modes:
        try:
            async with TencentDocsMCPClient(
                token=token,
                auth_header_mode=mode,
                endpoint_url=endpoint_url,
                timeout=20.0,
            ) as client:
                await client.initialize()
                tools = await client.list_tools()
                return mode, client.server_name or "腾讯文档 MCP", tools
        except TencentDocsError as exc:
            last_err = exc
            if exc.is_auth_error:
                continue
            raise
    assert last_err is not None
    raise last_err


# ============================================================================
# Connect & Test APIs
# ============================================================================


async def connect_tencent_docs(
    db: AsyncSession, user_id: str, raw_token: str
) -> TencentDocsConnectResponse:
    """Validate & verify a Tencent Docs Token live; save encrypted ONLY if verification succeeds."""
    current = await get_tencent_docs_stored_config(db, user_id)
    try:
        clean_token, preferred_mode = sanitize_token_input(raw_token)
        mode, server_name, tools = await _probe_mcp_token(
            clean_token,
            preferred_mode=preferred_mode,
            endpoint_url=current.endpoint_url or TENCENT_DOCS_MCP_URL,
        )
    except TencentDocsError as exc:
        return TencentDocsConnectResponse(
            ok=False,
            message=str(exc),
            config=stored_config_to_out(current),
        )
    except Exception as exc:
        return TencentDocsConnectResponse(
            ok=False,
            message=f"连接验证失败：{exc}",
            config=stored_config_to_out(current),
        )

    now = datetime.now(timezone.utc)
    updated = TencentDocsStoredConfig(
        is_enabled=True,
        token=clean_token,
        endpoint_url=current.endpoint_url or TENCENT_DOCS_MCP_URL,
        auth_header_mode=mode,
        server_name=server_name,
        tools=tools,
        connected_at=current.connected_at or now,
        last_verified_at=now,
        last_error="",
    )
    await _save_tencent_docs_stored_config(db, user_id, updated)
    out = stored_config_to_out(updated)
    return TencentDocsConnectResponse(
        ok=True,
        message=f"连接成功 · 已验证 {server_name}（可用 {out.tool_count} 项文档能力）",
        config=out,
    )


async def test_tencent_docs_connection(
    db: AsyncSession, user_id: str, raw_token: str = ""
) -> TencentDocsTestResponse:
    stored = await get_tencent_docs_stored_config(db, user_id)
    using_saved = not raw_token.strip()
    try:
        if using_saved:
            if not stored.is_connected:
                return TencentDocsTestResponse(
                    ok=False,
                    message="尚未连接腾讯文档，请先粘贴 Token 进行验证。",
                )
            token_to_test = stored.token
            preferred_mode: AuthHeaderMode | None = stored.auth_header_mode
        else:
            token_to_test, preferred_mode = sanitize_token_input(raw_token)

        mode, server_name, tools = await _probe_mcp_token(
            token_to_test,
            preferred_mode=preferred_mode,
            endpoint_url=stored.endpoint_url or TENCENT_DOCS_MCP_URL,
        )
    except TencentDocsError as exc:
        if using_saved and stored.is_connected:
            stored.last_error = str(exc)
            await _save_tencent_docs_stored_config(db, user_id, stored)
        return TencentDocsTestResponse(ok=False, message=str(exc))
    except Exception as exc:
        return TencentDocsTestResponse(ok=False, message=f"连接验证失败：{exc}")

    if using_saved and stored.is_connected:
        stored.auth_header_mode = mode
        stored.server_name = server_name
        stored.tools = tools
        stored.last_verified_at = datetime.now(timezone.utc)
        stored.last_error = ""
        await _save_tencent_docs_stored_config(db, user_id, stored)

    names = [str(t["name"]) for t in tools if isinstance(t, dict) and t.get("name")]
    return TencentDocsTestResponse(
        ok=True,
        message=f"连接正常 · {server_name}（可用 {len(names)} 项文档能力）",
        server_name=server_name,
        tool_count=len(names),
        tool_names=names,
    )


# ============================================================================
# Chat Intent Detection & Multi-Step MCP Tool Agent
# ============================================================================


def is_tencent_docs_related_turn(
    user_text: str,
    recent_messages: list[tuple[str, str]] | None = None,
    last_turn_used_docs: bool = False,
) -> bool:
    text = (user_text or "").strip()
    if not text:
        return False
    lower = text.lower()

    if any(kw in lower for kw in _DOCS_STRONG_KEYWORDS):
        return True

    has_noun = any(n in lower for n in _DOCS_SOFT_NOUNS)
    has_verb = any(v in lower for v in _DOCS_SOFT_VERBS)
    if has_noun and has_verb:
        return True

    if last_turn_used_docs:
        if len(text) <= 80 and (
            any(h in lower for h in _FOLLOWUP_HINTS) or has_noun or has_verb
        ):
            return True

    if recent_messages:
        last_two = " ".join(msg for _, msg in recent_messages[-2:]).lower()
        if ("腾讯文档" in last_two or "docs.qq.com" in last_two) and (
            any(h in lower for h in _FOLLOWUP_HINTS) or has_noun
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
    # Prefer fenced json block if present
    fenced = re.search(r"```(?:json)?\s*(\{[\s\S]*?\})\s*```", text)
    if fenced:
        try:
            obj = json.loads(fenced.group(1))
            if isinstance(obj, dict):
                return obj
        except json.JSONDecodeError:
            pass
    # Fallback: find outermost JSON object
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


async def fetch_tencent_docs_context_for_chat(
    db: AsyncSession,
    user_id: str,
    user_text: str,
    now_local: datetime,
    recent_messages: list[tuple[str, str]] | None = None,
    last_turn_used_docs: bool = False,
    provider: ProviderSpec | None = None,
    router: LLMRouter = llm_router,
) -> tuple[str, list[dict[str, Any]]]:
    """On-demand multi-step MCP agent for Tencent Docs during a chat turn.

    Returns `(formatted_context_for_system_prompt, trace_metadata)`.
    """
    cfg = await get_tencent_docs_stored_config(db, user_id)
    if not cfg.is_connected or not cfg.is_enabled:
        return "", []

    if not is_tencent_docs_related_turn(
        user_text,
        recent_messages=recent_messages,
        last_turn_used_docs=last_turn_used_docs,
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
        async with TencentDocsMCPClient(
            token=cfg.token,
            auth_header_mode=cfg.auth_header_mode,
            endpoint_url=cfg.endpoint_url or TENCENT_DOCS_MCP_URL,
            timeout=25.0,
        ) as client:
            await client.initialize()

            # Refresh tools list if empty or stale (> 30m)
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
                    await _save_tencent_docs_stored_config(db, user_id, cfg)

            if not tools:
                return (
                    "腾讯文档连接器已开启，但未能拉取到可用 MCP 工具列表。请提醒用户在「应用与集成 → 腾讯文档」中测试连接或重新授权。",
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
                planner_prompt = f"""你是 Nomi 的腾讯文档 MCP 工具调度器。请根据用户最新消息、最近对话和已有工具结果，决定下一步需要调用的腾讯文档工具，或判断是否已经足够回答用户。

当前本地时间：{now_local.strftime('%Y-%m-%d %H:%M (%A)')}

## 可用的腾讯文档 MCP 工具（带 * 为必填参数）
{tools_catalog}

## 调度规则（严格遵守）
1. 仅返回纯 JSON 对象，不要输出任何额外解释。
2. 如果当前用户消息不需要操作或查询腾讯文档，或已有工具结果已足够回答用户（例如：用户只要查找文档列表供选择且已查到匹配项，或已完成读取/编辑），返回：
   {{"action": "done", "reason": "简短原因"}}
3. 如果需要调用工具（每轮最多 {MAX_CALLS_PER_ROUND} 个），返回：
   {{"action": "call_tools", "calls": [{{"name": "工具名", "arguments": {{...}}}}]}}
4. 严禁编造文档 ID、URL 或未读取的内容；需要先搜索/列举确认文档，再按需读取其内容。
5. 若用户要求「总结文档要点」或「提取会议待办」：先找到匹配文档，再读取正文内容；若搜索返回多个同名/高度相似候选文档且无法确定是哪一篇，则停止调用，直接返回 done 让最终回复列出候选供用户选择。
6. 未收到用户明确要求修改/新建/删除文档时，严禁调用任何写入、更新、删除类工具。
7. 不要重复调用已经执行过的相同工具和参数。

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
                    logger.warning("Tencent Docs planner call failed on round %d: %s", round_idx + 1, exc)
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

                    risk_cat = classify_high_risk_tool(tool_name)
                    if risk_cat and not is_high_risk_action_confirmed(
                        risk_cat, user_text, recent_messages
                    ):
                        logger.info(
                            "Blocked unconfirmed Tencent Docs high-risk tool %s (%s) for user %s",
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
                                    f"安全保护：腾讯文档工具 {tool_name} 属于高风险操作（{risk_cat}），"
                                    "当前未检测到用户的明确二次确认，已拦截执行。请先向用户确认后再执行。"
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

                async def _exec_tdocs_call(
                    item: tuple[str, dict[str, Any]]
                ) -> dict[str, Any]:
                    t_name, t_args = item
                    started = time.monotonic()
                    try:
                        output_text, is_err = await client.call_tool(t_name, t_args)
                    except TencentDocsError as exc:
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
                    pending_calls, _exec_tdocs_call, max_concurrency=MAX_CALLS_PER_ROUND
                )
                trace_entries.extend(round_results)

    except TencentDocsError as exc:
        logger.warning("Tencent Docs MCP error for user %s: %s", user_id, exc)
        if exc.is_auth_error:
            cfg.last_error = str(exc)
            await _save_tencent_docs_stored_config(db, user_id, cfg)
            return (
                f"腾讯文档连接器授权已失效或过期（{exc}）。请礼貌告知用户前往「应用与集成 → 腾讯文档」重新获取并更新 Token。",
                [],
            )
        if not trace_entries:
            return (
                f"本次调用腾讯文档服务失败：{exc}。请如实告知用户当前无法读取或操作腾讯文档，切勿编造文档内容。",
                [],
            )
    except Exception as exc:
        logger.warning("Unexpected Tencent Docs error for user %s: %s", user_id, exc)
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
