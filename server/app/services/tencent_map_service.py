"""Tencent Map (腾讯地图 / 腾讯位置服务) MCP connector service for Nomi.

Connects to Tencent Location Service official MCP Streamable HTTP endpoint
(`https://mcp.map.qq.com/mcp?key=<KEY>&format=0`) using a per-user developer
WebServiceAPI Key obtained from Tencent LBS Console (`https://lbs.qq.com`).

Verification strategy:
- The Tencent Map MCP handshake only checks key syntax on `initialize`/`tools/list`.
  Therefore live verification performs a dual check:
  1. Direct WebServiceAPI probe (`apis.map.qq.com`) to verify key validity,
     WebServiceAPI enablement, IP/whitelist authorization, and quota.
  2. Live MCP `initialize` + `tools/list` against `mcp.map.qq.com/mcp` to discover
     available map tools (place search, routing, geocoding, weather, etc.).

Security & multi-user isolation:
- Each user's developer Key is encrypted at rest with Fernet (key derived from
  server secret with a dedicated domain salt) and stored in `AppSetting`
  (`key="tencent_map_config"`) scoped strictly to `user_id`.
- Plaintext keys are never returned by any API endpoint after saving.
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
from urllib.parse import urlencode

import httpx
from cryptography.fernet import Fernet, InvalidToken
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.config import get_settings
from app.db.models import AppSetting
from app.llm.router import LLMRouter, ProviderSpec, llm_router
from app.services.http_client import redact_secrets
from app.schemas import (
    LocationSnapshotOut,
    TencentMapConfigOut,
    TencentMapConnectResponse,
    TencentMapTestResponse,
)

logger = logging.getLogger(__name__)

TENCENT_MAP_SETTING_KEY = "tencent_map_config"
TENCENT_MAP_MCP_BASE_URL = "https://mcp.map.qq.com/mcp"
TENCENT_MAP_WS_BASE_URL = "https://apis.map.qq.com"

TENCENT_MAP_GUIDE_URL = "https://lbs.qq.com/service/webService/webServiceGuide/webServiceOverview"
TENCENT_MAP_QUICK_KEY_URL = "https://lbs.qq.com/dev/console/key/add"
TENCENT_MAP_FAQ_URL = "https://lbs.qq.com/faq/accountQuota/faqKey"
TENCENT_MAP_CONSOLE_URL = "https://lbs.qq.com/dev/console/application/mine"

MCP_PROTOCOL_VERSIONS = ("2025-03-26", "2024-11-05")
TOOL_CACHE_TTL_SECONDS = 30 * 60
MAX_TOOL_ROUNDS = 5
MAX_CALLS_PER_ROUND = 3
MAX_SINGLE_TOOL_OUTPUT_CHARS = 10000
MAX_TOTAL_CONTEXT_CHARS = 22000

_BEARER_PREFIX_RE = re.compile(r"^bearer\s+", re.IGNORECASE)
_QUERY_PREFIX_RE = re.compile(r"^[?&]?(?:key|api_key|apikey|token)\s*=", re.IGNORECASE)
_URL_PREFIX_RE = re.compile(r"^https?://", re.IGNORECASE)
_ENV_EXPORT_RE = re.compile(r"^(?:export\s+)?[A-Z0-9_]+\s*=", re.IGNORECASE)
_VALID_KEY_CHARS_RE = re.compile(r"^[A-Za-z0-9_-]+$")

# Keywords that strongly indicate a map / place / routing / location query
_MAP_STRONG_KEYWORDS = (
    "腾讯地图",
    "腾讯位置",
    "tencent map",
    "路线",
    "规划路线",
    "怎么去",
    "怎么走",
    "如何去",
    "导航",
    "驾车",
    "开车去",
    "自驾",
    "步行去",
    "走过去",
    "骑行",
    "骑车去",
    "公交",
    "坐地铁",
    "地铁去",
    "换乘",
    "沿途",
    "顺路",
    "途经点",
    "路况",
    "堵不堵",
    "堵车",
    "过路费",
    "多远",
    "距离",
    "多久能到",
    "多久到",
    "要开多久",
    "要走多久",
    "经纬度",
    "坐标",
    "逆地址",
    "地址解析",
    "ip定位",
    "ip 定位",
    "我在哪",
    "我在哪儿",
    "我在哪里",
    "附近",
    "周边",
    "周围",
    "旁边",
    "这附近",
    "离我最近",
    "最近的",
    "directions",
    "nearby",
    "near me",
    "route to",
    "how far",
    "geocode",
)

_MAP_PLACE_NOUNS = (
    "餐厅",
    "饭店",
    "美食",
    "火锅",
    "烧烤",
    "咖啡",
    "咖啡馆",
    "奶茶",
    "酒吧",
    "酒店",
    "宾馆",
    "民宿",
    "景点",
    "公园",
    "博物馆",
    "商场",
    "超市",
    "便利店",
    "药店",
    "医院",
    "诊所",
    "银行",
    "atm",
    "加油站",
    "充电站",
    "充电桩",
    "停车场",
    "服务区",
    "地铁站",
    "火车站",
    "高铁站",
    "机场",
    "航站楼",
    "电影院",
    "健身房",
    "图书馆",
    "书店",
    "学校",
    "大厦",
    "广场",
    "地址",
    "位置",
    "在哪",
    "在哪里",
    "哪儿",
)

_MAP_PLACE_VERBS = (
    "找",
    "查",
    "搜",
    "推荐",
    "去",
    "到",
    "离",
    "有没有",
    "有哪些",
    "怎么",
    "哪家",
    "哪个",
    "定位",
    "规划",
    "算一下",
)

_WEATHER_FALLBACK_KEYWORDS = (
    "天气",
    "气温",
    "温度",
    "下雨",
    "降雨",
    "下雪",
    "带伞",
    "穿什么",
    "冷不冷",
    "热不热",
    "天气预报",
    "weather",
    "forecast",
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
    "这家",
    "那家",
    "这个",
    "那个",
    "换成",
    "改成",
    "步行",
    "地铁",
    "公交",
    "骑行",
    "开车",
    "驾车",
    "回程",
    "返程",
    "沿途",
    "顺路",
    "详细",
    "电话",
    "地址",
    "怎么去",
    "多远",
    "多久",
    "明天出发",
    "现在出发",
)


class TencentMapError(Exception):
    def __init__(self, message: str, status: int = 0, is_auth_error: bool = False) -> None:
        super().__init__(message)
        self.status = status
        self.is_auth_error = is_auth_error


@dataclass
class TencentMapStoredConfig:
    is_enabled: bool = False
    api_key: str = ""
    endpoint_url: str = TENCENT_MAP_MCP_BASE_URL
    server_name: str = ""
    tools: list[dict[str, Any]] = field(default_factory=list)
    connected_at: datetime | None = None
    last_verified_at: datetime | None = None
    last_error: str = ""
    key_decrypt_failed: bool = False

    @property
    def has_key(self) -> bool:
        return bool(self.api_key.strip())

    @property
    def is_connected(self) -> bool:
        return self.has_key and not self.key_decrypt_failed


# ============================================================================
# Encryption & Sanitization Helpers
# ============================================================================


def _get_fernet():
    from app.services.crypto import build_multi_fernet

    return build_multi_fernet("nomi-tencent-map-key-v1")


def encrypt_api_key(plain: str) -> str:
    if not plain:
        return ""
    return _get_fernet().encrypt(plain.encode("utf-8")).decode("ascii")


def decrypt_api_key(cipher: str) -> str:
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


def sanitize_api_key_input(raw: str) -> str:
    """Validate and clean pasted Tencent Location Service developer Key."""
    text = (raw or "").strip()
    if not text:
        raise TencentMapError("请粘贴完整的腾讯位置服务 Key。")

    # Strip surrounding quotes if accidentally copied
    if len(text) >= 2 and text[0] == text[-1] and text[0] in ("'", '"', "`"):
        text = text[1:-1].strip()

    if "\n" in text or "\r" in text:
        raise TencentMapError("请仅填入单行完整的原始 Key，不要粘贴多行文本或配置片段。")

    if _BEARER_PREFIX_RE.match(text):
        raise TencentMapError("请仅填入完整原始 Key，不要加 Bearer 前缀。")

    if _QUERY_PREFIX_RE.match(text) or _ENV_EXPORT_RE.match(text):
        raise TencentMapError("请仅填入完整原始 Key，不要加 key= 等查询参数名或变量名前缀。")

    if _URL_PREFIX_RE.match(text) or "map.qq.com" in text.lower():
        raise TencentMapError("请仅填入完整原始 Key，不要粘贴完整的接口 URL。")

    if any(ch.isspace() for ch in text):
        raise TencentMapError("Key 格式无效（包含空格），请确认仅粘贴了完整原始的腾讯位置服务 Key。")

    if len(text) < 10 or not _VALID_KEY_CHARS_RE.match(text):
        raise TencentMapError(
            "Key 格式无效，请确认已从腾讯位置服务控制台复制完整原始 Key（通常为由短横线分隔的字母数字串）。"
        )

    return text


# ============================================================================
# Per-User Config Persistence
# ============================================================================


def stored_config_to_out(cfg: TencentMapStoredConfig) -> TencentMapConfigOut:
    tool_names = [
        str(t.get("name"))
        for t in cfg.tools
        if isinstance(t, dict) and t.get("name")
    ]
    return TencentMapConfigOut(
        is_connected=cfg.is_connected,
        is_enabled=cfg.is_enabled and cfg.is_connected,
        has_key=cfg.has_key,
        server_name=cfg.server_name,
        tool_count=len(tool_names),
        tool_names=tool_names,
        connected_at=cfg.connected_at,
        last_verified_at=cfg.last_verified_at,
        last_error=cfg.last_error,
        guide_url=TENCENT_MAP_GUIDE_URL,
        quick_key_url=TENCENT_MAP_QUICK_KEY_URL,
        faq_url=TENCENT_MAP_FAQ_URL,
        console_url=TENCENT_MAP_CONSOLE_URL,
    )


async def get_tencent_map_stored_config(
    db: AsyncSession, user_id: str
) -> TencentMapStoredConfig:
    res = await db.execute(
        select(AppSetting).where(
            AppSetting.user_id == user_id,
            AppSetting.key == TENCENT_MAP_SETTING_KEY,
        )
    )
    row = res.scalar_one_or_none()
    if row is None:
        return TencentMapStoredConfig()

    try:
        raw = json.loads(row.value_json)
        if not isinstance(raw, dict):
            return TencentMapStoredConfig()
    except Exception:
        return TencentMapStoredConfig()

    cipher = str(raw.get("key_encrypted") or "").strip()
    api_key = ""
    decrypt_failed = False
    if cipher:
        try:
            api_key = decrypt_api_key(cipher)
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
        last_error = "本地加密凭据无法解密，请重新连接腾讯地图。"

    return TencentMapStoredConfig(
        is_enabled=bool(raw.get("is_enabled", False)) and not decrypt_failed,
        api_key=api_key,
        endpoint_url=str(raw.get("endpoint_url") or TENCENT_MAP_MCP_BASE_URL).strip()
        or TENCENT_MAP_MCP_BASE_URL,
        server_name=str(raw.get("server_name") or ""),
        tools=tools,
        connected_at=_parse_iso_dt(raw.get("connected_at")),
        last_verified_at=_parse_iso_dt(raw.get("last_verified_at")),
        last_error=last_error,
        key_decrypt_failed=decrypt_failed,
    )


async def _save_tencent_map_stored_config(
    db: AsyncSession, user_id: str, cfg: TencentMapStoredConfig
) -> None:
    payload = {
        "is_enabled": cfg.is_enabled,
        "key_encrypted": encrypt_api_key(cfg.api_key) if cfg.api_key else "",
        "endpoint_url": cfg.endpoint_url or TENCENT_MAP_MCP_BASE_URL,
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
            AppSetting.key == TENCENT_MAP_SETTING_KEY,
        )
    )
    row = res.scalar_one_or_none()
    if row is None:
        db.add(
            AppSetting(
                user_id=user_id,
                key=TENCENT_MAP_SETTING_KEY,
                value_json=payload_json,
            )
        )
    else:
        row.value_json = payload_json
    await db.commit()


async def get_tencent_map_config(
    db: AsyncSession, user_id: str
) -> TencentMapConfigOut:
    cfg = await get_tencent_map_stored_config(db, user_id)
    return stored_config_to_out(cfg)


async def update_tencent_map_enabled(
    db: AsyncSession, user_id: str, is_enabled: bool
) -> TencentMapConfigOut:
    cfg = await get_tencent_map_stored_config(db, user_id)
    if not cfg.is_connected:
        return stored_config_to_out(cfg)
    cfg.is_enabled = is_enabled
    await _save_tencent_map_stored_config(db, user_id, cfg)
    return stored_config_to_out(cfg)


async def delete_tencent_map_config(db: AsyncSession, user_id: str) -> None:
    res = await db.execute(
        select(AppSetting).where(
            AppSetting.user_id == user_id,
            AppSetting.key == TENCENT_MAP_SETTING_KEY,
        )
    )
    row = res.scalar_one_or_none()
    if row is not None:
        await db.delete(row)
        await db.commit()


# ============================================================================
# WebServiceAPI Live Key Validator + MCP Streamable HTTP Client
# ============================================================================


def _translate_ws_error(status: int, raw_message: str) -> TencentMapError:
    msg = (raw_message or "").strip()
    lower = msg.lower()

    if status == 311:
        return TencentMapError(
            "腾讯位置服务 Key 格式错误，请确认已复制完整原始 Key。",
            status=status,
            is_auth_error=True,
        )
    if status == 190:
        return TencentMapError(
            "腾讯位置服务 Key 无效或不存在，请检查是否完整复制。",
            status=status,
            is_auth_error=True,
        )
    if status == 192:
        return TencentMapError(
            "该 Key 已被禁用，请在腾讯位置服务控制台检查 Key 状态。",
            status=status,
            is_auth_error=True,
        )
    if status == 199 or "未开启webservice" in lower:
        return TencentMapError(
            "此 Key 未开启 WebServiceAPI 功能。请前往腾讯位置服务控制台 → 应用管理 → 我的应用，编辑该 Key 并勾选「WebServiceAPI」。",
            status=status,
            is_auth_error=True,
        )
    if status in (110, 111, 112) or "未被授权" in msg or "白名单" in msg:
        return TencentMapError(
            f"请求来源或服务器 IP 未被该 Key 授权（{msg or f'错误码 {status}'}）。请在控制台将 WebServiceAPI 的授权 IP / 域名白名单留空，或添加服务器公网 IP。",
            status=status,
            is_auth_error=True,
        )
    if status == 196 or "签名" in msg or "sig" in lower:
        return TencentMapError(
            "该 Key 当前启用了签名校验（SK），请前往腾讯位置服务控制台将 WebServiceAPI 校验方式切换为「域名白名单（留空）」后再连接。",
            status=status,
            is_auth_error=True,
        )
    if status in (120, 121) or "上限" in msg or "配额" in msg or "额度" in msg:
        return TencentMapError(
            f"该 Key 的官方调用额度已达上限或未分配配额（{msg or f'错误码 {status}'}），请在腾讯位置服务控制台确认额度分配。",
            status=status,
            is_auth_error=False,
        )
    return TencentMapError(
        f"腾讯位置服务验证失败（错误码 {status}：{msg or '未知错误'}）。",
        status=status,
        is_auth_error=status in (110, 111, 112, 190, 192, 196, 199, 311),
    )


async def verify_tencent_map_ws_key(api_key: str, timeout: float = 12.0) -> None:
    """Verify key authenticity and WebServiceAPI enablement against Tencent LBS WebServiceAPI."""
    probes = [
        f"{TENCENT_MAP_WS_BASE_URL}/ws/geocoder/v1/?{urlencode({'location': '39.908823,116.397470', 'key': api_key})}",
        f"{TENCENT_MAP_WS_BASE_URL}/ws/location/v1/ip?{urlencode({'key': api_key})}",
    ]

    last_err: TencentMapError | None = None
    async with httpx.AsyncClient(timeout=timeout, follow_redirects=True) as client:
        for idx, url in enumerate(probes):
            try:
                resp = await client.get(url)
            except httpx.TimeoutException as exc:
                raise TencentMapError("连接腾讯位置服务超时，请稍后重试。") from exc
            except Exception as exc:
                safe_msg = redact_secrets(str(exc), (api_key,))
                raise TencentMapError(f"无法连接腾讯位置服务：{safe_msg}") from exc

            if resp.status_code >= 500:
                last_err = TencentMapError(
                    f"腾讯位置服务暂时不可用（HTTP {resp.status_code}），请稍后重试。",
                    status=resp.status_code,
                )
                continue

            try:
                data = resp.json()
            except Exception as exc:
                raise TencentMapError(f"腾讯位置服务返回了非预期响应：{exc}") from exc

            if not isinstance(data, dict):
                raise TencentMapError("腾讯位置服务返回了非预期的数据结构。")

            status = int(data.get("status", -1))
            if status == 0:
                return

            err = _translate_ws_error(status, str(data.get("message") or ""))
            # Auth/key errors are definitive; fail fast on first probe
            if err.is_auth_error:
                raise err
            last_err = err
            # If the first probe hit a per-endpoint quota issue (e.g. 121), try fallback probe
            if idx == 0 and status in (120, 121):
                continue
            raise err

    if last_err is not None:
        raise last_err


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


class TencentMapMCPClient:
    """Async Streamable HTTP MCP client for Tencent Map (`https://mcp.map.qq.com/mcp`)."""

    def __init__(
        self,
        api_key: str,
        endpoint_url: str = TENCENT_MAP_MCP_BASE_URL,
        timeout: float = 22.0,
    ) -> None:
        self.api_key = api_key.strip()
        self.endpoint_url = (endpoint_url or TENCENT_MAP_MCP_BASE_URL).strip().rstrip("?")
        self.timeout = timeout
        self.session_id: str | None = None
        self.protocol_version: str = MCP_PROTOCOL_VERSIONS[0]
        self.server_name: str = ""
        self._req_id: int = 0
        self._client: httpx.AsyncClient | None = None

    async def __aenter__(self) -> "TencentMapMCPClient":
        self._client = httpx.AsyncClient(timeout=self.timeout, follow_redirects=True)
        return self

    async def __aexit__(self, exc_type, exc, tb) -> None:
        if self._client is not None:
            await self._client.aclose()
            self._client = None

    def _next_id(self) -> int:
        self._req_id += 1
        return self._req_id

    def _request_url(self) -> str:
        sep = "&" if "?" in self.endpoint_url else "?"
        qs = urlencode({"key": self.api_key, "format": "0"})
        return f"{self.endpoint_url}{sep}{qs}"

    def _headers(self) -> dict[str, str]:
        headers = {
            "Content-Type": "application/json",
            "Accept": "application/json, text/event-stream",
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
            raise TencentMapError("腾讯地图 MCP 客户端尚未初始化。")

        req_id = None if is_notification else self._next_id()
        payload: dict[str, Any] = {"jsonrpc": "2.0", "method": method}
        if req_id is not None:
            payload["id"] = req_id
        if params is not None:
            payload["params"] = params

        try:
            resp = await self._client.post(
                self._request_url(),
                headers=self._headers(),
                json=payload,
            )
        except httpx.TimeoutException as exc:
            raise TencentMapError("连接腾讯地图 MCP 服务超时，请稍后重试。") from exc
        except Exception as exc:
            safe_msg = redact_secrets(str(exc), (self.api_key,))
            raise TencentMapError(f"无法连接腾讯地图 MCP 服务：{safe_msg}") from exc

        sid = resp.headers.get("mcp-session-id")
        if sid:
            self.session_id = sid

        if resp.status_code in (400, 401, 403):
            detail = _extract_http_error(resp)
            if "invalid key" in detail.lower() or resp.status_code in (401, 403):
                raise TencentMapError(
                    f"腾讯位置服务 Key 无效或无权限（{detail or f'HTTP {resp.status_code}'}），请检查后重新输入。",
                    status=resp.status_code,
                    is_auth_error=True,
                )

        if is_notification and resp.status_code in (200, 202, 204):
            return {}

        if resp.is_error:
            detail = _extract_http_error(resp)
            raise TencentMapError(
                f"腾讯地图 MCP 服务返回错误（HTTP {resp.status_code}）：{detail or '请稍后重试'}",
                status=resp.status_code,
            )

        raw_text = resp.text.strip()
        if not raw_text:
            return {}

        ctype = (resp.headers.get("content-type") or "").lower()
        if "text/event-stream" in ctype or raw_text.startswith("event:") or raw_text.startswith("data:") or raw_text.startswith("id:"):
            parsed = _parse_sse_jsonrpc(raw_text, expected_id=req_id)
        else:
            try:
                parsed = resp.json()
            except Exception as exc:
                raise TencentMapError(f"腾讯地图 MCP 响应解析失败：{exc}") from exc

        if not isinstance(parsed, dict):
            raise TencentMapError("腾讯地图 MCP 返回了非预期的响应格式。")

        if "error" in parsed and parsed["error"] is not None:
            err = parsed["error"]
            if isinstance(err, dict):
                code = err.get("code")
                msg = str(err.get("message") or "未知错误")
                is_auth = code in (-32001, 401, 403) or "key" in msg.lower() or "auth" in msg.lower()
                raise TencentMapError(f"腾讯地图接口错误：{msg}", is_auth_error=is_auth)
            raise TencentMapError(f"腾讯地图接口错误：{err}")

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
                        self.server_name = str(
                            server_info.get("title") or server_info.get("name") or ""
                        )
                try:
                    await self._post_rpc("notifications/initialized", is_notification=True)
                except Exception:
                    pass
                return result if isinstance(result, dict) else {}
            except TencentMapError as exc:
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

    async def call_tool(
        self, name: str, arguments: dict[str, Any] | None = None
    ) -> tuple[str, bool]:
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


async def _probe_tencent_map_key(
    api_key: str,
    endpoint_url: str = TENCENT_MAP_MCP_BASE_URL,
) -> tuple[str, list[dict[str, Any]]]:
    """Perform dual verification: live WebServiceAPI check + MCP tools discovery."""
    await verify_tencent_map_ws_key(api_key)

    async with TencentMapMCPClient(
        api_key=api_key,
        endpoint_url=endpoint_url,
        timeout=20.0,
    ) as client:
        await client.initialize()
        tools = await client.list_tools()
        return client.server_name or "腾讯位置服务 MCP", tools


# ============================================================================
# Connect & Test APIs
# ============================================================================


async def connect_tencent_map(
    db: AsyncSession, user_id: str, raw_key: str
) -> TencentMapConnectResponse:
    """Validate & live-verify a Tencent LBS developer Key; save encrypted ONLY on success."""
    current = await get_tencent_map_stored_config(db, user_id)
    try:
        clean_key = sanitize_api_key_input(raw_key)
        server_name, tools = await _probe_tencent_map_key(
            clean_key,
            endpoint_url=current.endpoint_url or TENCENT_MAP_MCP_BASE_URL,
        )
    except TencentMapError as exc:
        return TencentMapConnectResponse(
            ok=False,
            message=str(exc),
            config=stored_config_to_out(current),
        )
    except Exception as exc:
        return TencentMapConnectResponse(
            ok=False,
            message=f"连接验证失败：{exc}",
            config=stored_config_to_out(current),
        )

    now = datetime.now(timezone.utc)
    updated = TencentMapStoredConfig(
        is_enabled=True,
        api_key=clean_key,
        endpoint_url=current.endpoint_url or TENCENT_MAP_MCP_BASE_URL,
        server_name=server_name,
        tools=tools,
        connected_at=current.connected_at or now,
        last_verified_at=now,
        last_error="",
    )
    await _save_tencent_map_stored_config(db, user_id, updated)
    out = stored_config_to_out(updated)
    return TencentMapConnectResponse(
        ok=True,
        message=f"连接成功 · 已验证 {server_name}（可用 {out.tool_count} 项地图能力）",
        config=out,
    )


async def test_tencent_map_connection(
    db: AsyncSession, user_id: str, raw_key: str = ""
) -> TencentMapTestResponse:
    stored = await get_tencent_map_stored_config(db, user_id)
    using_saved = not raw_key.strip()
    try:
        if using_saved:
            if not stored.is_connected:
                return TencentMapTestResponse(
                    ok=False,
                    message="尚未连接腾讯地图，请先填入腾讯位置服务 Key 进行验证。",
                )
            key_to_test = stored.api_key
        else:
            key_to_test = sanitize_api_key_input(raw_key)

        server_name, tools = await _probe_tencent_map_key(
            key_to_test,
            endpoint_url=stored.endpoint_url or TENCENT_MAP_MCP_BASE_URL,
        )
    except TencentMapError as exc:
        if using_saved and stored.is_connected:
            stored.last_error = str(exc)
            await _save_tencent_map_stored_config(db, user_id, stored)
        return TencentMapTestResponse(ok=False, message=str(exc))
    except Exception as exc:
        return TencentMapTestResponse(ok=False, message=f"连接验证失败：{exc}")

    if using_saved and stored.is_connected:
        stored.server_name = server_name
        stored.tools = tools
        stored.last_verified_at = datetime.now(timezone.utc)
        stored.last_error = ""
        await _save_tencent_map_stored_config(db, user_id, stored)

    names = [str(t["name"]) for t in tools if isinstance(t, dict) and t.get("name")]
    return TencentMapTestResponse(
        ok=True,
        message=f"连接正常 · {server_name}（可用 {len(names)} 项地图能力）",
        server_name=server_name,
        tool_count=len(names),
        tool_names=names,
    )


# ============================================================================
# Chat Intent Detection & Multi-Step MCP Tool Agent
# ============================================================================


def is_tencent_map_related_turn(
    user_text: str,
    recent_messages: list[tuple[str, str]] | None = None,
    last_turn_used_map: bool = False,
    allow_weather_fallback: bool = False,
) -> bool:
    text = (user_text or "").strip()
    if not text:
        return False
    lower = text.lower()

    if any(kw in lower for kw in _MAP_STRONG_KEYWORDS):
        return True

    has_noun = any(n in lower for n in _MAP_PLACE_NOUNS)
    has_verb = any(v in lower for v in _MAP_PLACE_VERBS)
    if has_noun and has_verb:
        return True

    if allow_weather_fallback and any(kw in lower for kw in _WEATHER_FALLBACK_KEYWORDS):
        return True

    if last_turn_used_map:
        if len(text) <= 80 and (
            any(h in lower for h in _FOLLOWUP_HINTS) or has_noun or has_verb
        ):
            return True

    if recent_messages:
        last_two = " ".join(msg for _, msg in recent_messages[-2:]).lower()
        if any(k in last_two for k in ("腾讯地图", "路线", "驾车", "步行", "地铁", "公交", "附近", "公里", "分钟")) and (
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
        required = (
            set(schema.get("required") or [])
            if isinstance(schema.get("required"), list)
            else set()
        )

        param_parts: list[str] = []
        for pname, pdef in list(props.items())[:12]:
            if not isinstance(pdef, dict):
                continue
            ptype = str(pdef.get("type") or "any")
            req_mark = "*" if pname in required else ""
            pdesc = str(pdef.get("description") or "").replace("\n", " ").strip()[:70]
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


def _format_latest_location_hint(latest_location: LocationSnapshotOut | None) -> str:
    if latest_location is None:
        return "（用户暂未上报设备当前位置）"
    parts: list[str] = []
    if latest_location.formatted_address:
        parts.append(f"地址：{latest_location.formatted_address}")
    elif latest_location.place_name or latest_location.locality:
        label = " ".join(
            p for p in (latest_location.administrative_area, latest_location.locality, latest_location.place_name) if p
        )
        parts.append(f"位置：{label}")
    parts.append(f"坐标（lat,lng）：{latest_location.latitude:.6f},{latest_location.longitude:.6f}")
    if latest_location.locality:
        parts.append(f"城市：{latest_location.locality}")
    return " | ".join(parts)


async def fetch_tencent_map_context_for_chat(
    db: AsyncSession,
    user_id: str,
    user_text: str,
    now_local: datetime,
    latest_location: LocationSnapshotOut | None = None,
    recent_messages: list[tuple[str, str]] | None = None,
    last_turn_used_map: bool = False,
    allow_weather_fallback: bool = False,
    provider: ProviderSpec | None = None,
    router: LLMRouter = llm_router,
) -> tuple[str, list[dict[str, Any]]]:
    """On-demand multi-step MCP agent for Tencent Map during a chat turn.

    Returns `(formatted_context_for_system_prompt, trace_metadata)`.
    """
    cfg = await get_tencent_map_stored_config(db, user_id)
    if not cfg.is_connected or not cfg.is_enabled:
        return "", []

    if not is_tencent_map_related_turn(
        user_text,
        recent_messages=recent_messages,
        last_turn_used_map=last_turn_used_map,
        allow_weather_fallback=allow_weather_fallback,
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

    location_hint = _format_latest_location_hint(latest_location)
    trace_entries: list[dict[str, Any]] = []
    seen_calls: set[str] = set()

    try:
        async with TencentMapMCPClient(
            api_key=cfg.api_key,
            endpoint_url=cfg.endpoint_url or TENCENT_MAP_MCP_BASE_URL,
            timeout=22.0,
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
                    await _save_tencent_map_stored_config(db, user_id, cfg)

            if not tools:
                return (
                    "腾讯地图连接器已开启，但未能拉取到可用 MCP 工具列表。请提醒用户在「应用与集成 → 腾讯地图」中测试连接或重新验证 Key。",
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
                planner_prompt = f"""你是 Nomi 的腾讯地图（腾讯位置服务）MCP 工具调度器。请根据用户最新消息、设备当前位置、最近对话和已有工具结果，决定下一步需要调用的腾讯地图工具，或判断是否已经足够回答用户。

当前本地时间：{now_local.strftime('%Y-%m-%d %H:%M (%A)')}
用户设备当前已知位置：{location_hint}

## 可用的腾讯地图 MCP 工具（带 * 为必填参数）
{tools_catalog}

## 调度规则（严格遵守）
1. 仅返回纯 JSON 对象，不要输出任何额外解释。
2. 如果当前用户消息不需要查询地图/地点/路线/位置/天气，或已有工具结果已足够回答用户，返回：
   {{"action": "done", "reason": "简短原因"}}
3. 如果需要调用工具（每轮最多 {MAX_CALLS_PER_ROUND} 个），返回：
   {{"action": "call_tools", "calls": [{{"name": "工具名", "arguments": {{...}}}}]}}
4. 腾讯地图的坐标格式一律为 `lat,lng`（**纬度在前，经度在后**，例如 `39.908823,116.397470`），严禁写反。
5. 如果用户提到「附近」「周边」「从我这里」「当前位置」且上方已有用户设备坐标，请直接使用该 `lat,lng` 作为中心点或起点；若无设备位置，可根据上下文城市或调用 `ipLocation` 参考。
6. 路线规划（`directionDriving` / `directionTransit` / `directionWalking` / `directionBicycling` / `futureDrivingDirection`）需要起终点经纬度：若起终点是地点名称或地址，请先在第一轮调用 `placeSuggestion` 或 `geocoder` 获取坐标，再在下一轮规划路线。
7. 沿途搜索（`placeAlongby`）需要先执行 `directionDriving` 获得 `route_id`，再在下一轮调用 `placeAlongby`。
8. 查询天气（`weather`）需要行政区划代码（`adcode`），可先通过 `geocoder` 或 `reverseGeocoder` 获取 `adcode`。
9. 不要编造坐标、距离、时间或 POI 详情；不要重复调用已经执行过的相同工具和参数。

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
                        "Tencent Map planner call failed on round %d: %s",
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

                from app.services.connector_common import execute_concurrent_calls

                pending_calls: list[tuple[str, dict[str, Any]]] = []
                for call in raw_calls[:MAX_CALLS_PER_ROUND]:
                    if not isinstance(call, dict):
                        continue
                    tool_name = str(call.get("name") or "").strip()
                    if tool_name not in valid_tool_names:
                        continue
                    args = call.get("arguments")
                    if not isinstance(args, dict):
                        args = {}

                    dedup_key = f"{tool_name}:{json.dumps(args, sort_keys=True, ensure_ascii=False)}"
                    if dedup_key in seen_calls:
                        continue
                    seen_calls.add(dedup_key)
                    pending_calls.append((tool_name, args))

                if not pending_calls:
                    break

                async def _exec_tmap_call(
                    item: tuple[str, dict[str, Any]]
                ) -> dict[str, Any]:
                    t_name, t_args = item
                    started = time.monotonic()
                    try:
                        output_text, is_err = await client.call_tool(t_name, t_args)
                    except TencentMapError as exc:
                        if exc.is_auth_error:
                            raise
                        output_text = redact_secrets(str(exc), (api_key,))
                        is_err = True
                    except Exception as exc:
                        output_text = f"工具调用异常：{redact_secrets(str(exc), (api_key,))}"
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
                    pending_calls, _exec_tmap_call, max_concurrency=MAX_CALLS_PER_ROUND
                )
                trace_entries.extend(round_results)

    except TencentMapError as exc:
        safe_err = redact_secrets(str(exc), (api_key,))
        logger.warning("Tencent Map MCP error for user %s: %s", user_id, safe_err)
        if exc.is_auth_error:
            cfg.last_error = safe_err
            await _save_tencent_map_stored_config(db, user_id, cfg)
            return (
                f"腾讯地图连接器 Key 鉴权失败或已失效（{safe_err}）。请礼貌告知用户前往「应用与集成 → 腾讯地图」检查并重新验证 Key。",
                [],
            )
        if not trace_entries:
            return (
                f"本次调用腾讯地图服务失败：{safe_err}。请如实告知用户当前无法查询腾讯地图，切勿编造地点、路线或距离信息。",
                [],
            )
    except Exception as exc:
        safe_err = redact_secrets(str(exc), (api_key,))
        logger.warning("Unexpected Tencent Map error for user %s: %s", user_id, safe_err)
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
