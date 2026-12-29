"""SF Express (顺丰速运 / 丰桥开放平台) OpenAPI connector service for Nomi.

Phase 1 implements the read-only query suite + per-user parcel tracking book:
1. Route Tracking (`EXP_RECE_SEARCH_ROUTES`) — track up to 10 waybills per batch,
   supporting checkPhoneNo (last 4 digits) or monthly card verification, and
   automatically saving/updating tracked parcels in `sf_express_parcels`.
2. Estimated Delivery Time (`EXP_RECE_SEARCH_PROMITM`) — query promised delivery
   time (`promiseTm`) for a waybill.
3. Delivery Time & Freight Estimate (`EXP_RECE_QUERY_DELIVERTM`) — estimate
   freight and transit duration across SF Express products between two addresses.
4. Local Parcel Tracking Book — list, refresh active parcels, label, and remove
   previously queried SF Express waybills.

Authentication & gateways:
- Supports both production (`bspgw.sf-express.com` / `sfapi.sf-express.com`) and
  sandbox (`sfapi-sbox.sf-express.com`) environments.
- Live verification authenticates against SF Express OAuth2 (`/oauth2/accessToken`)
  with `(partnerID, secret=checkWord, grantType=password)`.
- Service calls (`/std/service`) prefer cached OAuth2 `accessToken` and fall back
  to standard SF MD5+Base64 `msgDigest` signing when needed.

Security & multi-user isolation:
- `check_word` and optional `monthly_card` are encrypted at rest with Fernet
  (derived from server secret with a dedicated domain salt) in `AppSetting`
  (`key="sf_express_config"`) scoped strictly to `user_id`.
- Plaintext secrets are never returned by API endpoints or logged.
"""

from __future__ import annotations

import asyncio
import base64
import hashlib
import json
import logging
import re
import time
import uuid
from dataclasses import dataclass, field
from datetime import datetime, timezone
from typing import Any, Literal
from urllib.parse import quote_plus

import httpx
from cryptography.fernet import InvalidToken
from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncSession

from app.db.models import AppSetting, SfExpressParcel
from app.llm.router import LLMRouter, ProviderSpec, llm_router
from app.schemas import (
    SfExpressConfigOut,
    SfExpressConnectResponse,
    SfExpressEnvProfileOut,
    SfExpressParcelOut,
    SfExpressParcelRefreshResponse,
    SfExpressTestResponse,
)
from app.services.connector_common import (
    execute_concurrent_calls,
    extract_json_value,
    iso_dt,
    parse_iso_dt,
    truncate_text,
)
from app.services.http_client import redact_secrets

logger = logging.getLogger(__name__)

SF_EXPRESS_SETTING_KEY = "sf_express_config"
SF_CONSOLE_URL = "https://open.sf-express.com/"
SF_DOC_URL = "https://open.sf-express.com/developSupport/734349"

SFEnvironment = Literal["production", "sandbox"]

SF_GATEWAYS: dict[SFEnvironment, dict[str, Any]] = {
    "production": {
        "service_url": "https://bspgw.sf-express.com/std/service",
        "oauth_urls": (
            "https://sfapi.sf-express.com/oauth2/accessToken",
            "https://bspgw.sf-express.com/oauth2/accessToken",
        ),
    },
    "sandbox": {
        "service_url": "https://sfapi-sbox.sf-express.com/std/service",
        "oauth_urls": ("https://sfapi-sbox.sf-express.com/oauth2/accessToken",),
    },
}

SERVICE_SEARCH_ROUTES = "EXP_RECE_SEARCH_ROUTES"
SERVICE_SEARCH_PROMITM = "EXP_RECE_SEARCH_PROMITM"
SERVICE_QUERY_DELIVERTM = "EXP_RECE_QUERY_DELIVERTM"

MAX_TOOL_ROUNDS = 4
MAX_CALLS_PER_ROUND = 3
MAX_SINGLE_TOOL_OUTPUT_CHARS = 8000
MAX_TOTAL_CONTEXT_CHARS = 18000
MAX_WAYBILLS_PER_BATCH = 10
TOKEN_REFRESH_BUFFER_SECONDS = 300

# Process-level OAuth2 token cache keyed by (env, partner_id, secret_sha256_prefix)
_ACCESS_TOKEN_CACHE: dict[tuple[str, str, str], tuple[str, float]] = {}

_WAYBILL_RE = re.compile(r"(?<![A-Za-z0-9])SF\d{10,16}(?!\d)", re.IGNORECASE)
_FOUR_DIGITS_RE = re.compile(r"^\d{4}$")
_FULL_PHONE_RE = re.compile(r"^\d{7,15}$")
_INLINE_PHONE_RE = re.compile(r"(?<!\d)\d{7,15}(?!\d)")
_INLINE_FOUR_DIGITS_RE = re.compile(r"(?<!\d)\d{4}(?!\d)")
_MONTHLY_CARD_RE = re.compile(r"^[A-Za-z0-9_-]{4,40}$")
_PARTNER_ID_RE = re.compile(r"^[A-Za-z0-9_.-]{2,100}$")

_SF_API_ERROR_HINTS: dict[str, str] = {
    "A1001": "必传参数不可为空，请检查请求参数。",
    "A1002": "请求时效已过期（timestamp 偏差过大），请检查服务器系统时间。",
    "A1003": "调用方 IP 不在顺丰开放平台白名单中，请在丰桥控制台配置服务器出口 IP。",
    "A1004": "当前应用尚未关联该接口权限，请在丰桥控制台为应用关联对应 API。",
    "A1005": "接口调用流量超限，请稍后再试。",
    "A1006": "数字签名校验失败，请核对校验码（CheckWord）与环境（沙箱/生产）是否匹配。",
    "A1007": "重复请求（requestID 重复）。",
    "A1008": "数据解密失败。",
    "A1009": "访问令牌（accessToken）无效或已过期。",
    "A1010": "客户编码（partnerID）不存在或与当前环境不匹配。",
    "A1011": "身份认证失败，请核对顾客编码（Partner ID）、校验码（CheckWord）以及沙箱/生产环境设置。",
}

_DELIVERED_OPCODES = {"80", "8000", "8001"}
_DELIVERING_OPCODES = {"44", "440", "204"}
_PICKUP_POINT_OPCODES = {"655", "657", "607"}
_COLLECTED_OPCODES = {"50", "54"}

_SF_STRONG_KEYWORDS = (
    "顺丰",
    "顺风速运",
    "sf速运",
    "sf express",
    "顺丰特快",
    "顺丰标快",
    "顺丰同城",
    "顺丰快递",
    "顺丰物流",
    "顺丰运费",
    "顺丰时效",
    "丰桥",
)

_PARCEL_INTENT_KEYWORDS = (
    "查快递",
    "查物流",
    "查包裹",
    "查单号",
    "快递单号",
    "运单号",
    "快递到哪",
    "包裹到哪",
    "物流进度",
    "物流轨迹",
    "物流信息",
    "物流状态",
    "派送时间",
    "预计派送",
    "派送",
    "几点派送",
    "几点送到",
    "什么时候送到",
    "预计送达",
    "几号能到",
    "几天能到",
    "已签收",
    "签收了吗",
    "揽收",
    "快递运费",
    "寄快递多少钱",
    "寄件多少钱",
    "快递费",
    "运费查询",
    "邮费",
    "我的快递",
    "我的包裹",
    "最近的快递",
    "快递更新",
    "快递状态",
    "包裹状态",
    "在途快递",
    "未签收",
)

_FOLLOWUP_HINTS = (
    "尾号",
    "后四位",
    "后4位",
    "手机号",
    "手机",
    "派送",
    "几点到",
    "什么时候到",
    "预计",
    "备注",
    "改名",
    "删除",
    "移除",
    "刷新",
    "更新",
    "再查",
    "特快",
    "标快",
    "运费",
    "多少钱",
    "公斤",
    "kg",
)

_SF_TOOL_SPECS: list[dict[str, Any]] = [
    {
        "name": "search_routes",
        "description": "查询顺丰运单的实时物流轨迹（EXP_RECE_SEARCH_ROUTES），单次最多 10 个单号，并自动保存到本地包裹追踪列表。",
        "parameters": {
            "tracking_numbers": "必填，字符串数组，顺丰运单号列表（如 ['SF1234567890123']，最多 10 个）",
            "check_phone_no": "可选，收/寄件人手机号或后 4 位（多个可用英文逗号分隔，传入完整手机号时系统会自动取后 4 位）；未传时自动使用用户已配置的默认手机号",
            "labels": "可选，对象映射 {运单号: 备注名}，例如用户提到“查一下我买的耳机 SF123...”时可记录备注",
        },
    },
    {
        "name": "search_promise_time",
        "description": "查询顺丰运单的预计派送/承诺送达时间（EXP_RECE_SEARCH_PROMITM）。注意：顺丰此接口按电话校验时必须传入完整手机号（如 13800138000），不支持仅传后 4 位。",
        "parameters": {
            "waybill_no": "必填，顺丰运单号",
            "check_phone_no": "可选，收/寄件人完整手机号（如 13800138000，多个可用英文逗号分隔；切勿截断为后 4 位）；未传时自动使用配置中的完整默认手机号或月结卡号",
        },
    },
    {
        "name": "query_deliver_time_and_price",
        "description": "查询两地之间寄顺丰各产品（特快、标快等）的预估运费与预计送达时效（EXP_RECE_QUERY_DELIVERTM）。",
        "parameters": {
            "src_province": "必填，原寄地省份（如 广东省、北京市）",
            "src_city": "必填，原寄地城市（如 深圳市、北京市）",
            "src_district": "可选，原寄地区/县（如 南山区）",
            "src_address": "可选，原寄地详细地址",
            "dest_province": "必填，目的地省份（如 北京市、上海市）",
            "dest_city": "必填，目的地城市（如 北京市、上海市）",
            "dest_district": "可选，目的地区/县（如 朝阳区）",
            "dest_address": "可选，目的地详细地址",
            "weight": "可选，包裹总重量（单位 kg，默认 1.0）",
            "business_type": "可选，产品代码（留空返回顺丰支持的全部产品对比）",
            "consigned_time": "可选，预计寄件时间 YYYY-MM-DD HH:MM:SS，默认当前时间",
        },
    },
    {
        "name": "list_tracked_parcels",
        "description": "查看用户本地保存的顺丰包裹追踪列表；当用户问「我的顺丰快递怎么样了 / 刷新一下在途快递」时，可设 refresh_active=true 自动批量刷新未签收包裹的最新轨迹。",
        "parameters": {
            "include_delivered": "可选，布尔值，是否包含已签收包裹，默认 true",
            "refresh_active": "可选，布尔值，是否先调用顺丰接口批量刷新未签收包裹，默认 false",
        },
    },
    {
        "name": "manage_tracked_parcel",
        "description": "为本地追踪的顺丰包裹设置备注名，或从追踪列表中删除指定运单。",
        "parameters": {
            "action": "必填，'label' 或 'remove'",
            "waybill_no": "必填，顺丰运单号",
            "label": "当 action='label' 时必填，备注名称（如 耳机、合同文件）",
        },
    },
]


class SfExpressError(Exception):
    """Error raised during SF Express OpenAPI calls or configuration validation."""

    def __init__(self, message: str, *, is_auth_error: bool = False, code: str = ""):
        super().__init__(message)
        self.is_auth_error = is_auth_error
        self.code = code


@dataclass
class SfExpressEnvProfile:
    partner_id: str = ""
    check_word: str = ""
    default_check_phone: str = ""
    monthly_card: str = ""
    connected_at: datetime | None = None
    last_verified_at: datetime | None = None
    last_error: str = ""

    @property
    def has_check_word(self) -> bool:
        return bool(self.check_word)

    @property
    def has_monthly_card(self) -> bool:
        return bool(self.monthly_card)

    @property
    def is_connected(self) -> bool:
        return bool(self.partner_id and self.check_word)


def _default_profiles() -> dict[SFEnvironment, SfExpressEnvProfile]:
    return {
        "production": SfExpressEnvProfile(),
        "sandbox": SfExpressEnvProfile(),
    }


@dataclass
class SfExpressStoredConfig:
    environment: SFEnvironment = "production"
    is_enabled: bool = False
    profiles: dict[SFEnvironment, SfExpressEnvProfile] = field(
        default_factory=_default_profiles
    )

    def profile_for(self, env: SFEnvironment) -> SfExpressEnvProfile:
        if env not in self.profiles:
            self.profiles[env] = SfExpressEnvProfile()
        return self.profiles[env]

    @property
    def active_profile(self) -> SfExpressEnvProfile:
        return self.profile_for(self.environment)

    @property
    def partner_id(self) -> str:
        return self.active_profile.partner_id

    @property
    def check_word(self) -> str:
        return self.active_profile.check_word

    @property
    def default_check_phone(self) -> str:
        return self.active_profile.default_check_phone

    @default_check_phone.setter
    def default_check_phone(self, value: str) -> None:
        self.active_profile.default_check_phone = value

    @property
    def monthly_card(self) -> str:
        return self.active_profile.monthly_card

    @monthly_card.setter
    def monthly_card(self, value: str) -> None:
        self.active_profile.monthly_card = value

    @property
    def connected_at(self) -> datetime | None:
        return self.active_profile.connected_at

    @property
    def last_verified_at(self) -> datetime | None:
        return self.active_profile.last_verified_at

    @last_verified_at.setter
    def last_verified_at(self, value: datetime | None) -> None:
        self.active_profile.last_verified_at = value

    @property
    def last_error(self) -> str:
        return self.active_profile.last_error

    @last_error.setter
    def last_error(self, value: str) -> None:
        self.active_profile.last_error = value

    @property
    def has_check_word(self) -> bool:
        return self.active_profile.has_check_word

    @property
    def has_monthly_card(self) -> bool:
        return self.active_profile.has_monthly_card

    @property
    def is_connected(self) -> bool:
        return self.active_profile.is_connected

    @property
    def any_connected(self) -> bool:
        return any(p.is_connected for p in self.profiles.values())


# ============================================================================
# Encryption & Sanitization Helpers
# ============================================================================


def _get_fernet():
    from app.services.crypto import build_multi_fernet

    return build_multi_fernet("nomi-sf-express-key-v1")


def encrypt_secret(plain: str) -> str:
    if not plain:
        return ""
    return _get_fernet().encrypt(plain.encode("utf-8")).decode("ascii")


def decrypt_secret(cipher: str) -> str:
    if not cipher:
        return ""
    return _get_fernet().decrypt(cipher.encode("ascii")).decode("utf-8")


def mask_monthly_card(card: str) -> str:
    cleaned = (card or "").strip()
    if not cleaned:
        return ""
    if len(cleaned) <= 4:
        return "*" * len(cleaned)
    if len(cleaned) <= 8:
        return f"{cleaned[:2]}****{cleaned[-2:]}"
    return f"{cleaned[:3]}****{cleaned[-4:]}"


def sanitize_partner_id(raw: str) -> str:
    text = (raw or "").strip().strip("'\"`")
    if not text:
        raise SfExpressError("请输入顺丰开放平台的顾客编码（Partner ID）。")
    if any(ch.isspace() for ch in text) or not _PARTNER_ID_RE.match(text):
        raise SfExpressError("顾客编码（Partner ID）格式无效，请检查是否有多余空格或无关字符。")
    return text


def sanitize_check_word(raw: str) -> str:
    text = (raw or "").strip().strip("'\"`")
    if not text:
        raise SfExpressError("请输入顺丰开放平台的校验码（CheckWord）。")
    if "\n" in text or "\r" in text or any(ch.isspace() for ch in text):
        raise SfExpressError("校验码（CheckWord）格式无效，请仅粘贴单行原始密钥。")
    if len(text) < 6:
        raise SfExpressError("校验码（CheckWord）长度过短，请确认已复制完整密钥。")
    return text


def sanitize_environment(raw: str | None) -> SFEnvironment:
    val = (raw or "production").strip().lower()
    if val not in ("production", "sandbox"):
        raise SfExpressError("环境设置仅支持 production（生产）或 sandbox（沙箱）。")
    return val  # type: ignore[return-value]


def sanitize_check_phone_list(raw: str | None) -> str:
    """Normalize optional phone verification values (full 7-15 digit phone or 4-digit suffix, comma separated).

    Full phone numbers are preserved intact because `EXP_RECE_SEARCH_PROMITM` requires full phone numbers,
    while `EXP_RECE_SEARCH_ROUTES` extracts the last 4 digits automatically.
    """
    text = (raw or "").strip()
    if not text:
        return ""
    parts = [p.strip() for p in re.split(r"[,，、;\s]+", text) if p.strip()]
    normalized: list[str] = []
    seen: set[str] = set()
    for part in parts:
        cleaned = re.sub(r"[-()（）+]", "", part)
        if cleaned.startswith("86") and len(cleaned) == 13:
            cleaned = cleaned[2:]
        if not (_FULL_PHONE_RE.match(cleaned) or _FOUR_DIGITS_RE.match(cleaned)):
            raise SfExpressError(
                f"手机号「{part}」格式无效：请填写完整手机号（如 13800138000）或 4 位尾号（多个用逗号隔开）。"
            )
        if cleaned not in seen:
            seen.add(cleaned)
            normalized.append(cleaned)
    return ",".join(normalized[:5])


def extract_phone_last4(phone_list_str: str) -> str:
    """Convert a comma-separated list of full phones / 4-digit suffixes into unique last-4 suffixes for route search."""
    if not phone_list_str:
        return ""
    parts = [p.strip() for p in phone_list_str.split(",") if p.strip()]
    suffixes: list[str] = []
    seen: set[str] = set()
    for part in parts:
        suffix = part[-4:] if len(part) >= 4 else part
        if _FOUR_DIGITS_RE.match(suffix) and suffix not in seen:
            seen.add(suffix)
            suffixes.append(suffix)
    return ",".join(suffixes[:5])


def extract_full_phones(phone_list_str: str) -> list[str]:
    """Return full phone numbers (7-15 digits) suitable for `EXP_RECE_SEARCH_PROMITM` checkNos."""
    if not phone_list_str:
        return []
    result: list[str] = []
    seen: set[str] = set()
    for part in phone_list_str.split(","):
        cleaned = part.strip()
        if _FULL_PHONE_RE.match(cleaned) and cleaned not in seen:
            seen.add(cleaned)
            result.append(cleaned)
    return result


def sanitize_monthly_card(raw: str | None) -> str:
    text = (raw or "").strip().strip("'\"`")
    if not text:
        return ""
    if not _MONTHLY_CARD_RE.match(text):
        raise SfExpressError("月结卡号格式无效，请检查是否包含非法字符或空格。")
    return text


def normalize_waybill_no(raw: str) -> str:
    cleaned = re.sub(r"\s+", "", (raw or "").strip()).upper()
    if not cleaned:
        raise SfExpressError("运单号不能为空。")
    if not re.match(r"^[A-Z0-9]{8,24}$", cleaned):
        raise SfExpressError(f"运单号「{cleaned}」格式无效。")
    return cleaned


def compute_msg_digest(msg_data: str, timestamp: str, check_word: str) -> str:
    """Compute standard SF Express Fengqiao msgDigest: Base64(MD5(urlencode(msgData+timestamp+checkWord)))."""
    raw_text = f"{msg_data}{timestamp}{check_word}"
    encoded = quote_plus(raw_text, encoding="utf-8")
    digest_bytes = hashlib.md5(encoded.encode("utf-8")).digest()
    return base64.b64encode(digest_bytes).decode("ascii")


def _classify_route_status(op_code: str, remark: str) -> tuple[str, bool]:
    code = (op_code or "").strip()
    text = (remark or "").strip()
    if code in _DELIVERED_OPCODES or any(
        kw in text for kw in ("已签收", "代收签收", "签收成功", "完成签收")
    ):
        return "已签收", True
    if code in _PICKUP_POINT_OPCODES or any(
        kw in text for kw in ("丰巢", "驿站", "合作点", "自提柜", "已代收", "待取")
    ):
        return "待取件", False
    if code in _DELIVERING_OPCODES or any(
        kw in text for kw in ("正在派送", "派件", "派送中", "准备派送")
    ):
        return "派送中", False
    if code in _COLLECTED_OPCODES or any(
        kw in text for kw in ("已收取快件", "已揽收", "已收件")
    ):
        return "已揽收", False
    if text or code:
        return "运输中", False
    return "暂无轨迹", False


def _sort_routes_desc(routes: list[dict[str, Any]]) -> list[dict[str, Any]]:
    def _sort_key(item: dict[str, Any]) -> str:
        return str(item.get("acceptTime") or item.get("accept_time") or "")

    return sorted(
        [r for r in routes if isinstance(r, dict)],
        key=_sort_key,
        reverse=True,
    )


def _parcel_to_out(row: SfExpressParcel) -> SfExpressParcelOut:
    return SfExpressParcelOut(
        waybill_no=row.waybill_no,
        label=row.label or "",
        status_text=row.status_text or "暂无轨迹",
        last_opcode=row.last_opcode or "",
        last_remark=row.last_remark or "",
        last_accept_address=row.last_accept_address or "",
        last_accept_time=row.last_accept_time or "",
        promise_time=row.promise_time or "",
        is_delivered=bool(row.is_delivered),
        last_queried_at=row.last_queried_at,
        updated_at=row.updated_at,
    )


# ============================================================================
# SF Express OpenAPI Client
# ============================================================================


class SfExpressClient:
    """Async HTTP client for SF Express Fengqiao OpenAPI (`/oauth2/accessToken` & `/std/service`)."""

    def __init__(
        self,
        *,
        partner_id: str,
        check_word: str,
        environment: SFEnvironment = "production",
        timeout: float = 18.0,
    ) -> None:
        self.partner_id = partner_id
        self.check_word = check_word
        self.environment: SFEnvironment = environment
        self.timeout = timeout
        self._secrets = (check_word,)

    def _cache_key(self) -> tuple[str, str, str]:
        secret_hash = hashlib.sha256(self.check_word.encode("utf-8")).hexdigest()[:16]
        return (self.environment, self.partner_id, secret_hash)

    def _gateway_config(self) -> dict[str, Any]:
        return SF_GATEWAYS[self.environment]

    async def fetch_access_token(self, *, force_refresh: bool = False) -> str:
        """Obtain and cache SF Express OAuth2 accessToken."""
        key = self._cache_key()
        now = time.monotonic()
        if not force_refresh:
            cached = _ACCESS_TOKEN_CACHE.get(key)
            if cached and cached[1] > now + TOKEN_REFRESH_BUFFER_SECONDS:
                return cached[0]

        oauth_urls: tuple[str, ...] = self._gateway_config()["oauth_urls"]
        payload = {
            "partnerID": self.partner_id,
            "secret": self.check_word,
            "grantType": "password",
        }
        headers = {"Content-Type": "application/x-www-form-urlencoded;charset=UTF-8"}

        last_network_err: str = ""
        async with httpx.AsyncClient(timeout=self.timeout) as client:
            for url in oauth_urls:
                try:
                    resp = await client.post(url, data=payload, headers=headers)
                except httpx.TimeoutException:
                    last_network_err = "请求顺丰鉴权接口超时，请稍后重试。"
                    continue
                except httpx.HTTPError as exc:
                    last_network_err = f"无法连接顺丰开放平台：{redact_secrets(str(exc), self._secrets)}"
                    continue

                if resp.status_code >= 500:
                    last_network_err = f"顺丰鉴权服务暂时不可用（HTTP {resp.status_code}）。"
                    continue

                try:
                    data = resp.json()
                except Exception:
                    last_network_err = f"顺丰鉴权返回异常响应（HTTP {resp.status_code}）。"
                    continue

                if not isinstance(data, dict):
                    last_network_err = "顺丰鉴权返回格式异常。"
                    continue

                api_code = str(data.get("apiResultCode") or "").strip()
                token = str(data.get("accessToken") or "").strip()
                if api_code == "A1000" and token:
                    expires_in = 7200
                    try:
                        raw_exp = int(data.get("expiresIn") or 7200)
                        if raw_exp > 60:
                            expires_in = raw_exp
                    except (TypeError, ValueError):
                        pass
                    _ACCESS_TOKEN_CACHE[key] = (token, now + expires_in)
                    return token

                raw_msg = str(data.get("apiErrorMsg") or "").strip()
                hint = _SF_API_ERROR_HINTS.get(api_code, "")
                detail = hint or raw_msg or f"鉴权失败（错误码 {api_code or resp.status_code}）"
                if raw_msg and hint and raw_msg not in hint:
                    detail = f"{hint}（{raw_msg}）"
                is_auth = api_code in {"A1003", "A1006", "A1009", "A1010", "A1011"}
                raise SfExpressError(
                    redact_secrets(detail, self._secrets),
                    is_auth_error=is_auth,
                    code=api_code,
                )

        raise SfExpressError(last_network_err or "无法获取顺丰 OAuth2 访问令牌。")

    async def call_service(
        self,
        service_code: str,
        msg_data_obj: dict[str, Any],
        *,
        prefer_oauth: bool = True,
    ) -> dict[str, Any]:
        """Invoke a Fengqiao `/std/service` API and unpack its nested `apiResultData`."""
        service_url: str = self._gateway_config()["service_url"]
        msg_data_str = json.dumps(msg_data_obj, ensure_ascii=False, separators=(",", ":"))

        access_token = ""
        if prefer_oauth:
            try:
                access_token = await self.fetch_access_token()
            except SfExpressError as exc:
                if exc.is_auth_error:
                    raise
                logger.info(
                    "SF OAuth2 unavailable (%s); falling back to msgDigest signing",
                    exc,
                )

        for attempt in range(2):
            timestamp = str(int(time.time()))
            form: dict[str, str] = {
                "partnerID": self.partner_id,
                "requestID": uuid.uuid4().hex,
                "serviceCode": service_code,
                "timestamp": timestamp,
                "msgData": msg_data_str,
            }
            if access_token:
                form["accessToken"] = access_token
            else:
                form["msgDigest"] = compute_msg_digest(
                    msg_data_str, timestamp, self.check_word
                )

            try:
                async with httpx.AsyncClient(timeout=self.timeout) as client:
                    resp = await client.post(
                        service_url,
                        data=form,
                        headers={
                            "Content-Type": "application/x-www-form-urlencoded;charset=UTF-8"
                        },
                    )
            except httpx.TimeoutException as exc:
                raise SfExpressError("请求顺丰接口超时，请稍后再试。") from exc
            except httpx.HTTPError as exc:
                raise SfExpressError(
                    f"顺丰网络请求失败：{redact_secrets(str(exc), self._secrets)}"
                ) from exc

            if resp.status_code != 200:
                raise SfExpressError(f"顺丰接口返回 HTTP {resp.status_code}。")

            try:
                outer = resp.json()
            except Exception as exc:
                raise SfExpressError("顺丰接口返回了非 JSON 响应。") from exc

            if not isinstance(outer, dict):
                raise SfExpressError("顺丰接口响应格式异常。")

            api_code = str(outer.get("apiResultCode") or "").strip()
            if api_code == "A1009" and access_token and attempt == 0:
                # Cached OAuth2 token expired early -> refresh once and retry
                access_token = await self.fetch_access_token(force_refresh=True)
                continue

            if api_code != "A1000":
                raw_msg = str(outer.get("apiErrorMsg") or "").strip()
                hint = _SF_API_ERROR_HINTS.get(api_code, "")
                detail = hint or raw_msg or f"顺丰网关返回错误（{api_code}）"
                if raw_msg and hint and raw_msg not in hint:
                    detail = f"{hint}（{raw_msg}）"
                is_auth = api_code in {"A1003", "A1006", "A1009", "A1010", "A1011"}
                raise SfExpressError(
                    redact_secrets(detail, self._secrets),
                    is_auth_error=is_auth,
                    code=api_code,
                )

            raw_result_data = outer.get("apiResultData")
            if isinstance(raw_result_data, str):
                try:
                    inner = json.loads(raw_result_data)
                except Exception as exc:
                    raise SfExpressError("解析顺丰业务数据（apiResultData）失败。") from exc
            elif isinstance(raw_result_data, dict):
                inner = raw_result_data
            else:
                inner = {}

            if not isinstance(inner, dict):
                raise SfExpressError("顺丰业务响应格式异常。")

            success = inner.get("success")
            err_code = str(inner.get("errorCode") or "").strip()
            err_msg = str(inner.get("errorMsg") or "").strip()
            if success is False or (err_code and err_code != "S0000"):
                msg = err_msg or f"顺丰业务错误（{err_code or 'UNKNOWN'}）"
                raise SfExpressError(
                    redact_secrets(msg, self._secrets),
                    is_auth_error=False,
                    code=err_code,
                )

            msg_data = inner.get("msgData")
            if isinstance(msg_data, str):
                try:
                    msg_data = json.loads(msg_data)
                except Exception:
                    msg_data = {"raw": msg_data}
            return msg_data if isinstance(msg_data, dict) else {"data": msg_data}

        raise SfExpressError("顺丰接口鉴权重试失败，请稍后再试。", is_auth_error=True)


# ============================================================================
# Per-User Config Persistence
# ============================================================================


async def _count_user_parcels(db: AsyncSession, user_id: str) -> tuple[int, int]:
    total_res = await db.execute(
        select(func.count(SfExpressParcel.id)).where(SfExpressParcel.user_id == user_id)
    )
    active_res = await db.execute(
        select(func.count(SfExpressParcel.id)).where(
            SfExpressParcel.user_id == user_id,
            SfExpressParcel.is_delivered.is_(False),
        )
    )
    return int(total_res.scalar() or 0), int(active_res.scalar() or 0)


def _env_profile_to_out(
    env: SFEnvironment, profile: SfExpressEnvProfile
) -> SfExpressEnvProfileOut:
    return SfExpressEnvProfileOut(
        environment=env,
        is_connected=profile.is_connected,
        has_check_word=profile.has_check_word,
        partner_id=profile.partner_id,
        default_check_phone=profile.default_check_phone,
        has_monthly_card=profile.has_monthly_card,
        monthly_card_masked=mask_monthly_card(profile.monthly_card),
        connected_at=profile.connected_at,
        last_verified_at=profile.last_verified_at,
        last_error=profile.last_error,
    )


async def stored_config_to_out(
    db: AsyncSession, user_id: str, cfg: SfExpressStoredConfig
) -> SfExpressConfigOut:
    total_count, active_count = await _count_user_parcels(db, user_id)
    active = cfg.active_profile
    return SfExpressConfigOut(
        is_connected=active.is_connected,
        is_enabled=cfg.is_enabled and active.is_connected,
        has_check_word=active.has_check_word,
        partner_id=active.partner_id,
        environment=cfg.environment,
        default_check_phone=active.default_check_phone,
        has_monthly_card=active.has_monthly_card,
        monthly_card_masked=mask_monthly_card(active.monthly_card),
        tracked_parcel_count=total_count,
        active_parcel_count=active_count,
        connected_at=active.connected_at,
        last_verified_at=active.last_verified_at,
        last_error=active.last_error,
        profiles={
            "production": _env_profile_to_out(
                "production", cfg.profile_for("production")
            ),
            "sandbox": _env_profile_to_out("sandbox", cfg.profile_for("sandbox")),
        },
        console_url=SF_CONSOLE_URL,
        doc_url=SF_DOC_URL,
    )


def _decode_env_profile(raw: Any) -> SfExpressEnvProfile:
    if not isinstance(raw, dict):
        return SfExpressEnvProfile()
    check_word = ""
    decrypt_failed = False
    cipher_cw = str(raw.get("check_word_encrypted") or "").strip()
    if cipher_cw:
        try:
            check_word = decrypt_secret(cipher_cw)
        except (InvalidToken, Exception):
            decrypt_failed = True

    monthly_card = ""
    cipher_mc = str(raw.get("monthly_card_encrypted") or "").strip()
    if cipher_mc:
        try:
            monthly_card = decrypt_secret(cipher_mc)
        except (InvalidToken, Exception):
            monthly_card = ""

    return SfExpressEnvProfile(
        partner_id=str(raw.get("partner_id") or "").strip(),
        check_word=check_word,
        default_check_phone=str(raw.get("default_check_phone") or "").strip(),
        monthly_card=monthly_card,
        connected_at=parse_iso_dt(raw.get("connected_at")),
        last_verified_at=parse_iso_dt(raw.get("last_verified_at")),
        last_error=(
            "本地密钥已失效，请重新填写校验码（CheckWord）。"
            if decrypt_failed
            else str(raw.get("last_error") or "")
        ),
    )


def _encode_env_profile(profile: SfExpressEnvProfile) -> dict[str, Any]:
    return {
        "partner_id": profile.partner_id,
        "check_word_encrypted": (
            encrypt_secret(profile.check_word) if profile.check_word else ""
        ),
        "default_check_phone": profile.default_check_phone,
        "monthly_card_encrypted": (
            encrypt_secret(profile.monthly_card) if profile.monthly_card else ""
        ),
        "connected_at": iso_dt(profile.connected_at),
        "last_verified_at": iso_dt(profile.last_verified_at),
        "last_error": profile.last_error,
    }


async def get_sf_express_stored_config(
    db: AsyncSession, user_id: str
) -> SfExpressStoredConfig:
    res = await db.execute(
        select(AppSetting).where(
            AppSetting.user_id == user_id,
            AppSetting.key == SF_EXPRESS_SETTING_KEY,
        )
    )
    row = res.scalar_one_or_none()
    if row is None or not row.value_json:
        return SfExpressStoredConfig()

    try:
        raw = json.loads(row.value_json)
        if not isinstance(raw, dict):
            return SfExpressStoredConfig()
    except Exception:
        return SfExpressStoredConfig()

    profiles = _default_profiles()
    raw_profiles = raw.get("profiles")
    if isinstance(raw_profiles, dict):
        env_raw = str(
            raw.get("active_environment") or raw.get("environment") or "production"
        ).strip().lower()
        active_env: SFEnvironment = "sandbox" if env_raw == "sandbox" else "production"
        for env_key in ("production", "sandbox"):
            profiles[env_key] = _decode_env_profile(raw_profiles.get(env_key))  # type: ignore[index]
    else:
        # Backward compatibility with legacy single-environment JSON
        env_raw = str(raw.get("environment") or "production").strip().lower()
        active_env = "sandbox" if env_raw == "sandbox" else "production"
        profiles[active_env] = _decode_env_profile(raw)

    any_conn = any(p.is_connected for p in profiles.values())
    return SfExpressStoredConfig(
        environment=active_env,
        is_enabled=bool(raw.get("is_enabled", True)) and any_conn,
        profiles=profiles,
    )


async def _save_sf_express_stored_config(
    db: AsyncSession, user_id: str, cfg: SfExpressStoredConfig
) -> None:
    payload = {
        "active_environment": cfg.environment,
        "is_enabled": cfg.is_enabled,
        "profiles": {
            "production": _encode_env_profile(cfg.profile_for("production")),
            "sandbox": _encode_env_profile(cfg.profile_for("sandbox")),
        },
    }
    encoded = json.dumps(payload, ensure_ascii=False)
    res = await db.execute(
        select(AppSetting).where(
            AppSetting.user_id == user_id,
            AppSetting.key == SF_EXPRESS_SETTING_KEY,
        )
    )
    row = res.scalar_one_or_none()
    if row is None:
        db.add(
            AppSetting(
                user_id=user_id,
                key=SF_EXPRESS_SETTING_KEY,
                value_json=encoded,
            )
        )
    else:
        row.value_json = encoded
    await db.commit()


async def get_sf_express_config(
    db: AsyncSession, user_id: str
) -> SfExpressConfigOut:
    cfg = await get_sf_express_stored_config(db, user_id)
    return await stored_config_to_out(db, user_id, cfg)


async def connect_sf_express(
    db: AsyncSession,
    user_id: str,
    *,
    partner_id: str,
    check_word: str = "",
    environment: str = "production",
    default_check_phone: str = "",
    monthly_card: str = "",
) -> SfExpressConnectResponse:
    existing = await get_sf_express_stored_config(db, user_id)
    try:
        clean_partner = sanitize_partner_id(partner_id)
        clean_env = sanitize_environment(environment)
        clean_phone = sanitize_check_phone_list(default_check_phone)
        target_existing = existing.profile_for(clean_env)
        if check_word.strip():
            clean_check_word = sanitize_check_word(check_word)
        elif target_existing.check_word:
            clean_check_word = target_existing.check_word
        else:
            raise SfExpressError("请输入顺丰开放平台的校验码（CheckWord）。")

        if monthly_card.strip():
            clean_monthly_card = sanitize_monthly_card(monthly_card)
        else:
            clean_monthly_card = (
                target_existing.monthly_card if target_existing.is_connected else ""
            )
    except SfExpressError as exc:
        out = await stored_config_to_out(db, user_id, existing)
        return SfExpressConnectResponse(ok=False, message=str(exc), config=out)

    client = SfExpressClient(
        partner_id=clean_partner,
        check_word=clean_check_word,
        environment=clean_env,
        timeout=15.0,
    )
    try:
        await client.fetch_access_token(force_refresh=True)
    except SfExpressError as exc:
        if target_existing.is_connected:
            target_existing.last_error = str(exc)
            await _save_sf_express_stored_config(db, user_id, existing)
        out = await stored_config_to_out(db, user_id, existing)
        return SfExpressConnectResponse(ok=False, message=str(exc), config=out)

    now = datetime.now(timezone.utc)
    existing.profiles[clean_env] = SfExpressEnvProfile(
        partner_id=clean_partner,
        check_word=clean_check_word,
        default_check_phone=clean_phone,
        monthly_card=clean_monthly_card,
        connected_at=target_existing.connected_at or now,
        last_verified_at=now,
        last_error="",
    )
    existing.environment = clean_env
    existing.is_enabled = True
    await _save_sf_express_stored_config(db, user_id, existing)
    env_label = "沙箱环境" if clean_env == "sandbox" else "生产环境"
    out = await stored_config_to_out(db, user_id, existing)
    return SfExpressConnectResponse(
        ok=True,
        message=f"已连接顺丰速运（{env_label}）",
        config=out,
    )


async def update_sf_express_config(
    db: AsyncSession,
    user_id: str,
    *,
    is_enabled: bool | None = None,
    environment: str | None = None,
    default_check_phone: str | None = None,
    monthly_card: str | None = None,
) -> SfExpressConfigOut:
    cfg = await get_sf_express_stored_config(db, user_id)
    if not cfg.any_connected:
        return await stored_config_to_out(db, user_id, cfg)

    changed = False
    if environment is not None:
        cfg.environment = sanitize_environment(environment)
        changed = True
    if is_enabled is not None:
        cfg.is_enabled = bool(is_enabled)
        changed = True
    if default_check_phone is not None:
        cfg.active_profile.default_check_phone = sanitize_check_phone_list(
            default_check_phone
        )
        changed = True
    if monthly_card is not None:
        cfg.active_profile.monthly_card = sanitize_monthly_card(monthly_card)
        changed = True

    if changed:
        await _save_sf_express_stored_config(db, user_id, cfg)
    return await stored_config_to_out(db, user_id, cfg)


async def delete_sf_express_config(
    db: AsyncSession, user_id: str, *, environment: str | None = None
) -> None:
    res = await db.execute(
        select(AppSetting).where(
            AppSetting.user_id == user_id,
            AppSetting.key == SF_EXPRESS_SETTING_KEY,
        )
    )
    row = res.scalar_one_or_none()
    if row is None:
        return

    if environment is None or not environment.strip():
        await db.delete(row)
        await db.commit()
        return

    target_env = sanitize_environment(environment)
    cfg = await get_sf_express_stored_config(db, user_id)
    cfg.profiles[target_env] = SfExpressEnvProfile()
    if not cfg.any_connected:
        await db.delete(row)
        await db.commit()
        return

    if cfg.environment == target_env:
        other_env: SFEnvironment = "sandbox" if target_env == "production" else "production"
        if cfg.profile_for(other_env).is_connected:
            cfg.environment = other_env
    await _save_sf_express_stored_config(db, user_id, cfg)


async def test_sf_express_connection(
    db: AsyncSession,
    user_id: str,
    *,
    partner_id: str = "",
    check_word: str = "",
    environment: str | None = None,
) -> SfExpressTestResponse:
    existing = await get_sf_express_stored_config(db, user_id)
    try:
        use_env = (
            sanitize_environment(environment)
            if environment is not None
            else existing.environment
        )
        target_profile = existing.profile_for(use_env)
        use_partner = (
            sanitize_partner_id(partner_id)
            if partner_id.strip()
            else target_profile.partner_id
        )
        use_check_word = (
            sanitize_check_word(check_word)
            if check_word.strip()
            else target_profile.check_word
        )
    except SfExpressError as exc:
        return SfExpressTestResponse(
            ok=False,
            message=str(exc),
            environment=existing.environment,
        )

    if not use_partner or not use_check_word:
        return SfExpressTestResponse(
            ok=False,
            message="请先填写顾客编码（Partner ID）和校验码（CheckWord）。",
            environment=use_env,
        )

    client = SfExpressClient(
        partner_id=use_partner,
        check_word=use_check_word,
        environment=use_env,
        timeout=15.0,
    )
    try:
        await client.fetch_access_token(force_refresh=True)
    except SfExpressError as exc:
        if target_profile.is_connected and not partner_id.strip() and not check_word.strip():
            target_profile.last_error = str(exc)
            await _save_sf_express_stored_config(db, user_id, existing)
        return SfExpressTestResponse(
            ok=False,
            message=str(exc),
            environment=use_env,
        )

    if target_profile.is_connected and not partner_id.strip() and not check_word.strip():
        target_profile.last_verified_at = datetime.now(timezone.utc)
        target_profile.last_error = ""
        await _save_sf_express_stored_config(db, user_id, existing)

    env_label = "沙箱环境" if use_env == "sandbox" else "生产环境"
    return SfExpressTestResponse(
        ok=True,
        message=f"连接正常（{env_label} OAuth2 鉴权通过）",
        environment=use_env,
        auth_mode="oauth2",
    )


# ============================================================================
# Core SF Express Query Suite + Parcel Tracking Book
# ============================================================================


async def _upsert_tracked_parcel(
    db: AsyncSession,
    *,
    user_id: str,
    waybill_no: str,
    routes: list[dict[str, Any]],
    check_phone: str = "",
    label: str = "",
    promise_time: str = "",
) -> SfExpressParcel:
    sorted_routes = _sort_routes_desc(routes)
    latest = sorted_routes[0] if sorted_routes else {}
    op_code = str(latest.get("opCode") or "").strip()
    remark = str(latest.get("remark") or "").strip()
    accept_addr = str(latest.get("acceptAddress") or "").strip()
    accept_time = str(latest.get("acceptTime") or "").strip()
    status_text, is_delivered = _classify_route_status(op_code, remark)

    res = await db.execute(
        select(SfExpressParcel).where(
            SfExpressParcel.user_id == user_id,
            SfExpressParcel.waybill_no == waybill_no,
        )
    )
    row = res.scalar_one_or_none()
    now = datetime.now(timezone.utc)
    routes_snapshot = json.dumps(sorted_routes[:30], ensure_ascii=False)

    if row is None:
        row = SfExpressParcel(
            user_id=user_id,
            waybill_no=waybill_no,
            label=(label or "").strip()[:120],
            check_phone=(check_phone or "").strip()[:64],
            status_text=status_text,
            last_opcode=op_code[:32],
            last_remark=remark,
            last_accept_address=accept_addr[:120],
            last_accept_time=accept_time[:40],
            promise_time=(promise_time or "").strip()[:40],
            is_delivered=is_delivered,
            routes_json=routes_snapshot,
            last_queried_at=now,
        )
        db.add(row)
    else:
        if label and label.strip():
            row.label = label.strip()[:120]
        if check_phone and check_phone.strip():
            row.check_phone = check_phone.strip()[:64]
        if sorted_routes:
            row.status_text = status_text
            row.last_opcode = op_code[:32]
            row.last_remark = remark
            row.last_accept_address = accept_addr[:120]
            row.last_accept_time = accept_time[:40]
            row.is_delivered = is_delivered
            row.routes_json = routes_snapshot
        if promise_time and promise_time.strip():
            row.promise_time = promise_time.strip()[:40]
        row.last_queried_at = now
        row.updated_at = now
    await db.commit()
    await db.refresh(row)
    return row


async def list_sf_parcels(
    db: AsyncSession,
    user_id: str,
    *,
    include_delivered: bool = True,
    limit: int = 30,
) -> list[SfExpressParcelOut]:
    stmt = select(SfExpressParcel).where(SfExpressParcel.user_id == user_id)
    if not include_delivered:
        stmt = stmt.where(SfExpressParcel.is_delivered.is_(False))
    stmt = stmt.order_by(
        SfExpressParcel.is_delivered.asc(),
        SfExpressParcel.updated_at.desc(),
    ).limit(max(1, min(limit, 100)))
    res = await db.execute(stmt)
    return [_parcel_to_out(row) for row in res.scalars().all()]


async def delete_sf_parcel(db: AsyncSession, user_id: str, waybill_no: str) -> bool:
    clean_no = normalize_waybill_no(waybill_no)
    res = await db.execute(
        select(SfExpressParcel).where(
            SfExpressParcel.user_id == user_id,
            SfExpressParcel.waybill_no == clean_no,
        )
    )
    row = res.scalar_one_or_none()
    if row is None:
        return False
    await db.delete(row)
    await db.commit()
    return True


async def query_sf_routes(
    db: AsyncSession,
    user_id: str,
    cfg: SfExpressStoredConfig,
    *,
    tracking_numbers: list[str],
    check_phone_no: str = "",
    labels: dict[str, str] | None = None,
) -> list[dict[str, Any]]:
    """Query `EXP_RECE_SEARCH_ROUTES` and persist tracked parcel snapshots."""
    clean_numbers: list[str] = []
    seen: set[str] = set()
    for raw_no in tracking_numbers:
        no = normalize_waybill_no(str(raw_no))
        if no not in seen:
            seen.add(no)
            clean_numbers.append(no)
    if not clean_numbers:
        raise SfExpressError("请提供至少一个顺丰运单号。")

    phone_override = sanitize_check_phone_list(check_phone_no) if check_phone_no else ""
    effective_phone = phone_override or cfg.default_check_phone

    # Also check if any requested waybill already has a stored check_phone
    if not phone_override:
        existing_rows = (
            await db.execute(
                select(SfExpressParcel).where(
                    SfExpressParcel.user_id == user_id,
                    SfExpressParcel.waybill_no.in_(clean_numbers),
                )
            )
        ).scalars().all()
        stored_phones = [r.check_phone for r in existing_rows if r.check_phone]
        if stored_phones and not effective_phone:
            effective_phone = ",".join(dict.fromkeys(stored_phones))

    client = SfExpressClient(
        partner_id=cfg.partner_id,
        check_word=cfg.check_word,
        environment=cfg.environment,
    )

    label_map = {
        normalize_waybill_no(k): str(v).strip()
        for k, v in (labels or {}).items()
        if str(k).strip() and str(v).strip()
    }

    results: list[dict[str, Any]] = []
    for idx in range(0, len(clean_numbers), MAX_WAYBILLS_PER_BATCH):
        batch = clean_numbers[idx : idx + MAX_WAYBILLS_PER_BATCH]
        msg_data: dict[str, Any] = {
            "language": "0",
            "trackingType": "1",
            "trackingNumber": batch,
            "methodType": "1",
        }
        if effective_phone:
            route_check_phone = extract_phone_last4(effective_phone)
            if route_check_phone:
                msg_data["checkPhoneNo"] = route_check_phone

        resp_data = await client.call_service(SERVICE_SEARCH_ROUTES, msg_data)
        route_resps = resp_data.get("routeResps")
        if not isinstance(route_resps, list):
            route_resps = []

        resp_by_no: dict[str, list[dict[str, Any]]] = {}
        for item in route_resps:
            if not isinstance(item, dict):
                continue
            mail_no = str(item.get("mailNo") or "").strip().upper()
            raw_routes = item.get("routes")
            routes_list = raw_routes if isinstance(raw_routes, list) else []
            if mail_no:
                resp_by_no[mail_no] = _sort_routes_desc(routes_list)

        for waybill in batch:
            routes = resp_by_no.get(waybill, [])
            parcel_row = await _upsert_tracked_parcel(
                db,
                user_id=user_id,
                waybill_no=waybill,
                routes=routes,
                check_phone=effective_phone if routes else "",
                label=label_map.get(waybill, ""),
            )
            results.append(
                {
                    "waybill_no": waybill,
                    "label": parcel_row.label,
                    "status_text": parcel_row.status_text,
                    "is_delivered": parcel_row.is_delivered,
                    "promise_time": parcel_row.promise_time,
                    "routes": routes,
                    "used_check_phone": bool(effective_phone),
                }
            )

    return results


async def query_sf_promise_time(
    db: AsyncSession,
    user_id: str,
    cfg: SfExpressStoredConfig,
    *,
    waybill_no: str,
    check_phone_no: str = "",
) -> dict[str, Any]:
    """Query `EXP_RECE_SEARCH_PROMITM` for promised/estimated delivery time.

    SF Express `EXP_RECE_SEARCH_PROMITM` requires full phone numbers when `checkType == 1`
    (4-digit suffixes fail verification) or a monthly card when `checkType == 2`.
    """
    clean_no = normalize_waybill_no(waybill_no)
    phone_override = sanitize_check_phone_list(check_phone_no) if check_phone_no else ""
    candidate_phones: list[str] = []
    if phone_override:
        candidate_phones.append(phone_override)
    res = await db.execute(
        select(SfExpressParcel).where(
            SfExpressParcel.user_id == user_id,
            SfExpressParcel.waybill_no == clean_no,
        )
    )
    parcel = res.scalar_one_or_none()
    if parcel and parcel.check_phone:
        candidate_phones.append(parcel.check_phone)
    if cfg.default_check_phone:
        candidate_phones.append(cfg.default_check_phone)

    full_phones = extract_full_phones(",".join(candidate_phones))
    has_only_suffix = bool(candidate_phones) and not full_phones

    if full_phones:
        check_type = 1
        check_nos = full_phones
    elif cfg.monthly_card:
        check_type = 2
        check_nos = [cfg.monthly_card]
    elif has_only_suffix:
        raise SfExpressError(
            "顺丰预计派送时间接口（EXP_RECE_SEARCH_PROMITM）需要收/寄件人的完整手机号（不能仅用后 4 位）或月结卡号，请提供完整手机号，或在顺丰设置中填写完整默认手机号。"
        )
    else:
        raise SfExpressError(
            "查询预计派送时间需要收/寄件人的完整手机号或月结卡号，请提供完整手机号，或在顺丰连接器设置中配置默认手机号。"
        )

    client = SfExpressClient(
        partner_id=cfg.partner_id,
        check_word=cfg.check_word,
        environment=cfg.environment,
    )
    resp_data = await client.call_service(
        SERVICE_SEARCH_PROMITM,
        {
            "searchNo": clean_no,
            "checkType": check_type,
            "checkNos": check_nos,
        },
    )
    promise_tm = str(
        resp_data.get("promiseTm")
        or resp_data.get("promise_tm")
        or resp_data.get("deliverTm")
        or ""
    ).strip()
    latest_delivery_tm = str(
        resp_data.get("latestDeliveryTm")
        or resp_data.get("latest_delivery_tm")
        or ""
    ).strip()

    if promise_tm and parcel is not None:
        parcel.promise_time = promise_tm[:40]
        if phone_override and extract_full_phones(phone_override):
            parcel.check_phone = phone_override[:64]
        parcel.updated_at = datetime.now(timezone.utc)
        await db.commit()

    return {
        "waybill_no": clean_no,
        "promise_time": promise_tm,
        "latest_delivery_time": latest_delivery_tm,
        "raw": resp_data,
    }


async def query_sf_deliver_time_and_price(
    cfg: SfExpressStoredConfig,
    *,
    src_province: str,
    src_city: str,
    dest_province: str,
    dest_city: str,
    weight: float = 1.0,
    src_district: str = "",
    dest_district: str = "",
    src_address: str = "",
    dest_address: str = "",
    business_type: str = "",
    consigned_time: str = "",
) -> dict[str, Any]:
    """Query `EXP_RECE_QUERY_DELIVERTM` for freight & transit time estimate."""
    sp = (src_province or "").strip()
    sc = (src_city or "").strip()
    dp = (dest_province or "").strip()
    dc = (dest_city or "").strip()
    if not (sp and sc and dp and dc):
        raise SfExpressError("运费时效查询需要提供寄件地和目的地的省、市信息。")

    try:
        safe_weight = max(0.1, min(float(weight), 5000.0))
    except (TypeError, ValueError):
        safe_weight = 1.0

    src_addr_obj: dict[str, str] = {
        "province": sp,
        "city": sc,
        "district": (src_district or "").strip(),
        "address": (src_address or f"{sp}{sc}{src_district}").strip(),
    }
    dest_addr_obj: dict[str, str] = {
        "province": dp,
        "city": dc,
        "district": (dest_district or "").strip(),
        "address": (dest_address or f"{dp}{dc}{dest_district}").strip(),
    }

    msg_data: dict[str, Any] = {
        "weight": round(safe_weight, 2),
        "srcAddress": src_addr_obj,
        "destAddress": dest_addr_obj,
    }
    if consigned_time and consigned_time.strip():
        msg_data["consignedTime"] = consigned_time.strip()
    if business_type and str(business_type).strip():
        msg_data["businessType"] = str(business_type).strip()

    client = SfExpressClient(
        partner_id=cfg.partner_id,
        check_word=cfg.check_word,
        environment=cfg.environment,
    )
    return await client.call_service(SERVICE_QUERY_DELIVERTM, msg_data)


async def refresh_active_sf_parcels(
    db: AsyncSession, user_id: str
) -> SfExpressParcelRefreshResponse:
    cfg = await get_sf_express_stored_config(db, user_id)
    if not cfg.is_connected:
        return SfExpressParcelRefreshResponse(
            ok=False,
            message="尚未连接顺丰速运。",
            refreshed_count=0,
            parcels=await list_sf_parcels(db, user_id),
        )

    active_rows = (
        await db.execute(
            select(SfExpressParcel)
            .where(
                SfExpressParcel.user_id == user_id,
                SfExpressParcel.is_delivered.is_(False),
            )
            .order_by(SfExpressParcel.updated_at.desc())
            .limit(20)
        )
    ).scalars().all()

    if not active_rows:
        return SfExpressParcelRefreshResponse(
            ok=True,
            message="当前没有待签收的在途包裹。",
            refreshed_count=0,
            parcels=await list_sf_parcels(db, user_id),
        )

    # Group by effective check_phone so each parcel verifies with its own saved phone if present
    grouped: dict[str, list[str]] = {}
    for row in active_rows:
        phone_key = row.check_phone or cfg.default_check_phone
        grouped.setdefault(phone_key, []).append(row.waybill_no)

    refreshed = 0
    errors: list[str] = []
    for phone_key, waybills in grouped.items():
        try:
            res = await query_sf_routes(
                db,
                user_id,
                cfg,
                tracking_numbers=waybills,
                check_phone_no=phone_key,
            )
            refreshed += len(res)
        except SfExpressError as exc:
            errors.append(str(exc))

    parcels = await list_sf_parcels(db, user_id)
    if errors and refreshed == 0:
        return SfExpressParcelRefreshResponse(
            ok=False,
            message=errors[0],
            refreshed_count=0,
            parcels=parcels,
        )
    msg = (
        f"已刷新 {refreshed} 个在途包裹"
        if not errors
        else f"已刷新 {refreshed} 个包裹，部分失败：{errors[0]}"
    )
    return SfExpressParcelRefreshResponse(
        ok=True,
        message=msg,
        refreshed_count=refreshed,
        parcels=parcels,
    )


# ============================================================================
# Formatting Helpers for Chat Prompt Context
# ============================================================================


def _format_routes_output(items: list[dict[str, Any]]) -> str:
    lines: list[str] = []
    for item in items:
        waybill = item["waybill_no"]
        label = f"（{item['label']}）" if item.get("label") else ""
        status = item.get("status_text") or "暂无轨迹"
        promise = f" | 预计派送：{item['promise_time']}" if item.get("promise_time") else ""
        lines.append(f"### 运单 {waybill}{label} — {status}{promise}")
        routes = item.get("routes") or []
        if not routes:
            hint = (
                "未查到轨迹：可能是单号尚未揽收、超过 3 个月，或校验手机尾号与收/寄件人不匹配。"
                if item.get("used_check_phone")
                else "未查到轨迹：顺丰查别人寄的快递需提供收/寄件人手机号后 4 位（checkPhoneNo）。"
            )
            lines.append(f"- {hint}")
            continue
        for node in routes[:15]:
            t = str(node.get("acceptTime") or "").strip()
            addr = str(node.get("acceptAddress") or "").strip()
            remark = str(node.get("remark") or "").strip()
            code = str(node.get("opCode") or "").strip()
            addr_part = f"[{addr}] " if addr else ""
            code_part = f" (opCode={code})" if code else ""
            lines.append(f"- {t} {addr_part}{remark}{code_part}".strip())
    return "\n".join(lines)


def _format_deliver_time_output(data: dict[str, Any]) -> str:
    deliver_list = (
        data.get("deliverTmDto")
        or data.get("deliverTimeList")
        or data.get("data")
        or []
    )
    if isinstance(deliver_list, list) and deliver_list:
        lines = ["顺丰产品时效与预估运费："]
        for entry in deliver_list[:12]:
            if not isinstance(entry, dict):
                continue
            name = (
                entry.get("businessTypeDesc")
                or entry.get("businessTypeName")
                or entry.get("expressTypeName")
                or f"产品代码 {entry.get('businessType', '-')}"
            )
            fee = entry.get("fee") or entry.get("price") or entry.get("freight")
            deliver_tm = (
                entry.get("deliverTime")
                or entry.get("promiseTm")
                or entry.get("closeTime")
                or ""
            )
            fee_str = f"约 ¥{fee}" if fee not in (None, "") else "未返回价格"
            tm_str = f"预计送达：{deliver_tm}" if deliver_tm else ""
            parts = [str(name), fee_str]
            if tm_str:
                parts.append(tm_str)
            lines.append(f"- {' | '.join(parts)}")
        if len(lines) > 1:
            return "\n".join(lines)
    return json.dumps(data, ensure_ascii=False, indent=2)


def _format_tracked_parcels_summary(parcels: list[SfExpressParcelOut]) -> str:
    if not parcels:
        return "当前本地追踪列表中没有顺丰运单记录。"
    lines = [f"共追踪 {len(parcels)} 个顺丰包裹："]
    for p in parcels:
        label = f"（{p.label}）" if p.label else ""
        promise = f" | 预计派送：{p.promise_time}" if p.promise_time else ""
        latest = (
            f"{p.last_accept_time} {p.last_remark}".strip()
            if p.last_remark
            else "暂无轨迹"
        )
        lines.append(f"- {p.waybill_no}{label} [{p.status_text}]{promise}：{latest}")
    return "\n".join(lines)


def _format_tool_results_for_prompt(trace_entries: list[dict[str, Any]]) -> str:
    parts: list[str] = []
    total_chars = 0
    for idx, entry in enumerate(trace_entries, start=1):
        status = "失败" if entry["is_error"] else "成功"
        args_str = json.dumps(entry["arguments"], ensure_ascii=False)
        body = truncate_text(str(entry["output"] or ""), MAX_SINGLE_TOOL_OUTPUT_CHARS)
        block = f"### 工具调用 #{idx}：{entry['tool']}（{status}）\n参数：{args_str}\n结果：\n{body}"
        if total_chars + len(block) > MAX_TOTAL_CONTEXT_CHARS and parts:
            break
        parts.append(block)
        total_chars += len(block)
    return "\n\n".join(parts)


# ============================================================================
# Chat Intent Detection & Multi-Round Tool Execution
# ============================================================================


def is_sf_express_related_turn(
    user_text: str,
    *,
    recent_messages: list[tuple[str, str]] | None = None,
    last_turn_used_sf: bool = False,
) -> bool:
    text = (user_text or "").strip()
    if not text:
        return False
    lower = text.lower()

    if _WAYBILL_RE.search(text):
        return True
    if any(kw in lower for kw in _SF_STRONG_KEYWORDS):
        return True
    if any(kw in lower for kw in _PARCEL_INTENT_KEYWORDS):
        return True

    recent_has_sf = bool(
        recent_messages
        and any(
            _WAYBILL_RE.search(msg)
            or any(kw in msg.lower() for kw in _SF_STRONG_KEYWORDS)
            for _, msg in recent_messages[-4:]
        )
    )
    if last_turn_used_sf or recent_has_sf:
        if len(text) <= 80 and (
            any(h in lower for h in _FOLLOWUP_HINTS)
            or bool(_INLINE_FOUR_DIGITS_RE.search(text))
            or bool(_INLINE_PHONE_RE.search(text))
        ):
            return True
        if last_turn_used_sf and recent_messages and len(text) <= 24:
            return True

    return False


async def _execute_sf_tool(
    db: AsyncSession,
    user_id: str,
    cfg: SfExpressStoredConfig,
    tool_name: str,
    args: dict[str, Any],
) -> tuple[str, bool]:
    if tool_name == "search_routes":
        raw_nums = args.get("tracking_numbers")
        if isinstance(raw_nums, str):
            raw_nums = [x.strip() for x in re.split(r"[,，\s]+", raw_nums) if x.strip()]
        if not isinstance(raw_nums, list) or not raw_nums:
            return "缺少必填参数 tracking_numbers（顺丰运单号列表）。", True
        phone = str(args.get("check_phone_no") or "").strip()
        labels = args.get("labels") if isinstance(args.get("labels"), dict) else None
        items = await query_sf_routes(
            db,
            user_id,
            cfg,
            tracking_numbers=[str(x) for x in raw_nums],
            check_phone_no=phone,
            labels=labels,
        )
        return _format_routes_output(items), False

    if tool_name == "search_promise_time":
        waybill = str(args.get("waybill_no") or "").strip()
        if not waybill:
            return "缺少必填参数 waybill_no。", True
        phone = str(args.get("check_phone_no") or "").strip()
        res = await query_sf_promise_time(
            db, user_id, cfg, waybill_no=waybill, check_phone_no=phone
        )
        if res.get("promise_time"):
            extra = (
                f"（最晚派送：{res['latest_delivery_time']}）"
                if res.get("latest_delivery_time")
                else ""
            )
            return f"运单 {res['waybill_no']} 预计派送时间：{res['promise_time']}{extra}", False
        return (
            f"顺丰暂未返回运单 {res['waybill_no']} 的预计派送时间（可能尚未揽收、已签收或校验信息不匹配）。",
            False,
        )

    if tool_name == "query_deliver_time_and_price":
        res = await query_sf_deliver_time_and_price(
            cfg,
            src_province=str(args.get("src_province") or ""),
            src_city=str(args.get("src_city") or ""),
            src_district=str(args.get("src_district") or ""),
            src_address=str(args.get("src_address") or ""),
            dest_province=str(args.get("dest_province") or ""),
            dest_city=str(args.get("dest_city") or ""),
            dest_district=str(args.get("dest_district") or ""),
            dest_address=str(args.get("dest_address") or ""),
            weight=args.get("weight", 1.0),
            business_type=str(args.get("business_type") or ""),
            consigned_time=str(args.get("consigned_time") or ""),
        )
        return _format_deliver_time_output(res), False

    if tool_name == "list_tracked_parcels":
        include_delivered = bool(args.get("include_delivered", True))
        refresh_active = bool(args.get("refresh_active", False))
        if refresh_active:
            refreshed = await refresh_active_sf_parcels(db, user_id)
            parcels = (
                refreshed.parcels
                if include_delivered
                else [p for p in refreshed.parcels if not p.is_delivered]
            )
            prefix = f"{refreshed.message}\n" if refreshed.message else ""
            return prefix + _format_tracked_parcels_summary(parcels), False
        parcels = await list_sf_parcels(
            db, user_id, include_delivered=include_delivered
        )
        return _format_tracked_parcels_summary(parcels), False

    if tool_name == "manage_tracked_parcel":
        action = str(args.get("action") or "").strip().lower()
        waybill = normalize_waybill_no(str(args.get("waybill_no") or ""))
        if action == "remove":
            deleted = await delete_sf_parcel(db, user_id, waybill)
            return (
                f"已从追踪列表移除运单 {waybill}。"
                if deleted
                else f"追踪列表中未找到运单 {waybill}。"
            ), False
        if action == "label":
            label = str(args.get("label") or "").strip()[:120]
            if not label:
                return "请提供要设置的备注名称。", True
            res = await db.execute(
                select(SfExpressParcel).where(
                    SfExpressParcel.user_id == user_id,
                    SfExpressParcel.waybill_no == waybill,
                )
            )
            row = res.scalar_one_or_none()
            if row is None:
                return f"追踪列表中未找到运单 {waybill}，请先查询该运单。", True
            row.label = label
            row.updated_at = datetime.now(timezone.utc)
            await db.commit()
            return f"已将运单 {waybill} 备注更新为「{label}」。", False
        return "不支持的 action，仅支持 'label' 或 'remove'。", True

    return f"未知工具：{tool_name}", True


async def fetch_sf_express_context_for_chat(
    db: AsyncSession,
    user_id: str,
    user_text: str,
    now_local: datetime,
    recent_messages: list[tuple[str, str]] | None = None,
    last_turn_used_sf: bool = False,
    provider: ProviderSpec | None = None,
    router: LLMRouter = llm_router,
) -> tuple[str, list[dict[str, Any]]]:
    """Run SF Express query tools when a chat turn relates to SF Express tracking or freight."""
    cfg = await get_sf_express_stored_config(db, user_id)
    if not cfg.is_connected or not cfg.is_enabled:
        return "", []

    if not is_sf_express_related_turn(
        user_text,
        recent_messages=recent_messages,
        last_turn_used_sf=last_turn_used_sf,
    ):
        return "", []

    # Direct shortcut if no LLM provider is available but user supplied explicit SF waybill(s)
    explicit_waybills = [m.group(0).upper() for m in _WAYBILL_RE.finditer(user_text)]
    if provider is None or not provider.api_key.strip():
        if not explicit_waybills:
            return "", []
        started = time.monotonic()
        try:
            output, is_err = await _execute_sf_tool(
                db,
                user_id,
                cfg,
                "search_routes",
                {"tracking_numbers": explicit_waybills[:MAX_WAYBILLS_PER_BATCH]},
            )
        except SfExpressError as exc:
            output, is_err = str(exc), True
        entry = {
            "tool": "search_routes",
            "arguments": {"tracking_numbers": explicit_waybills[:MAX_WAYBILLS_PER_BATCH]},
            "is_error": is_err,
            "elapsed_ms": int((time.monotonic() - started) * 1000),
            "output": output,
        }
        return _format_tool_results_for_prompt([entry]), [
            {
                "tool": entry["tool"],
                "is_error": entry["is_error"],
                "elapsed_ms": entry["elapsed_ms"],
            }
        ]

    recent_ctx = ""
    if recent_messages:
        recent_ctx = "\n".join(
            f"{'用户' if role == 'user' else '助理'}：{msg[:300]}"
            for role, msg in recent_messages[-6:]
        )

    existing_parcels = await list_sf_parcels(db, user_id, include_delivered=True, limit=15)
    tracked_hint = _format_tracked_parcels_summary(existing_parcels)
    tools_catalog = json.dumps(_SF_TOOL_SPECS, ensure_ascii=False, indent=2)
    valid_tool_names = {spec["name"] for spec in _SF_TOOL_SPECS}
    env_label = "沙箱环境（返回模拟数据）" if cfg.environment == "sandbox" else "生产环境"
    phone_hint = (
        f"已配置默认手机号：{cfg.default_check_phone}"
        if cfg.default_check_phone
        else "未配置默认手机号"
    )

    trace_entries: list[dict[str, Any]] = []
    seen_calls: set[str] = set()

    try:
        for round_idx in range(MAX_TOOL_ROUNDS):
            observations = (
                _format_tool_results_for_prompt(trace_entries)
                if trace_entries
                else "（尚未调用任何工具）"
            )
            planner_prompt = f"""你是 Nomi 的顺丰速运（丰桥 OpenAPI）工具调度器。请根据用户最新消息、最近对话和本地包裹追踪记录，决定是否需要调用顺丰查询工具。

当前本地时间：{now_local.strftime('%Y-%m-%d %H:%M (%A)')}
当前顺丰连接状态：{env_label} | {phone_hint} | 月结卡号：{'已配置' if cfg.has_monthly_card else '未配置'}

## 用户本地已追踪的顺丰包裹摘要
{tracked_hint}

## 可用工具
{tools_catalog}

## 调度规则（严格遵守）
1. 仅返回纯 JSON 对象，不要输出任何额外解释。
2. 如果当前用户消息不需要查询顺丰物流/派送时间/运费时效/管理追踪包裹，或已有工具结果足够回答，返回：
   {{"action": "done", "reason": "简短原因"}}
3. 如果需要调用工具（每轮最多 {MAX_CALLS_PER_ROUND} 个），返回：
   {{"action": "call_tools", "calls": [{{"name": "工具名", "arguments": {{...}}}}]}}
4. 当用户提供了顺丰运单号（如 SF...）查快递到哪了，调用 `search_routes`；如果用户同时问“大概什么时候送到 / 预计几点派送”，可以同轮或下一轮再调用 `search_promise_time`。
5. 当用户问“我最近的顺丰快递怎么样了 / 我的包裹更新了吗 / 还有几个快递没到”，调用 `list_tracked_parcels` 且设置 `refresh_active: true`。
6. 当用户询问两地寄顺丰的价格/运费/时效（如“深圳寄 2kg 到北京多少钱、几天到”），调用 `query_deliver_time_and_price`，注意直辖市省和市均填如 `北京市`、`上海市`。
7. 如果用户在上一轮查单未果后本轮补充了手机号或后 4 位，或再次询问同一运单/要求重试，**必须重新调用对应工具**，严禁因历史对话中曾失败而直接返回 done；特别注意：`search_promise_time` 必须传完整手机号，切勿截断为后 4 位。
8. 严禁编造运单号、轨迹、派送时间或运费；不要重复调用完全相同的工具和参数。

## 最近对话
{recent_ctx or "（无）"}

## 用户最新消息
{user_text}

## 本轮已执行的工具结果（第 {round_idx + 1}/{MAX_TOOL_ROUNDS} 轮）
{observations}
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
                    "SF Express planner call failed on round %d: %s",
                    round_idx + 1,
                    exc,
                )
                break

            parsed = extract_json_value(raw_plan, dict)
            if not isinstance(parsed, dict):
                break
            if str(parsed.get("action") or "").strip().lower() != "call_tools":
                break
            raw_calls = parsed.get("calls")
            if not isinstance(raw_calls, list) or not raw_calls:
                break

            pending: list[tuple[str, dict[str, Any]]] = []
            for call in raw_calls[:MAX_CALLS_PER_ROUND]:
                if not isinstance(call, dict):
                    continue
                t_name = str(call.get("name") or "").strip()
                if t_name not in valid_tool_names:
                    continue
                t_args = call.get("arguments")
                if not isinstance(t_args, dict):
                    t_args = {}
                dedup_key = f"{t_name}:{json.dumps(t_args, sort_keys=True, ensure_ascii=False)}"
                if dedup_key in seen_calls:
                    continue
                seen_calls.add(dedup_key)
                pending.append((t_name, t_args))

            if not pending:
                break

            async def _run_one(item: tuple[str, dict[str, Any]]) -> dict[str, Any]:
                t_name, t_args = item
                started = time.monotonic()
                try:
                    output_text, is_err = await _execute_sf_tool(
                        db, user_id, cfg, t_name, t_args
                    )
                except SfExpressError as exc:
                    if exc.is_auth_error:
                        raise
                    output_text = redact_secrets(str(exc), (cfg.check_word,))
                    is_err = True
                except Exception as exc:
                    output_text = f"工具调用异常：{redact_secrets(str(exc), (cfg.check_word,))}"
                    is_err = True
                elapsed_ms = int((time.monotonic() - started) * 1000)
                logger.info(
                    "SF Express tool=%s env=%s is_error=%s elapsed_ms=%d",
                    t_name,
                    cfg.environment,
                    is_err,
                    elapsed_ms,
                )
                return {
                    "tool": t_name,
                    "arguments": t_args,
                    "is_error": is_err,
                    "elapsed_ms": elapsed_ms,
                    "output": output_text,
                }

            # Keep sequential execution on shared AsyncSession to avoid concurrent session state issues
            round_results = await execute_concurrent_calls(
                pending, _run_one, max_concurrency=1
            )
            trace_entries.extend(round_results)

    except SfExpressError as exc:
        safe_err = redact_secrets(str(exc), (cfg.check_word,))
        logger.warning("SF Express error for user %s: %s", user_id, safe_err)
        if exc.is_auth_error:
            cfg.last_error = safe_err
            await _save_sf_express_stored_config(db, user_id, cfg)
            return (
                f"顺丰速运连接器鉴权失败（{safe_err}）。请礼貌告知用户前往「应用与集成 → 顺丰速运」核对顾客编码、校验码、环境设置或服务器 IP 白名单。",
                [],
            )
        if not trace_entries:
            return (
                f"本次调用顺丰速运接口失败：{safe_err}。请如实告知用户当前无法查询，切勿编造物流信息。",
                [],
            )
    except Exception as exc:
        safe_err = redact_secrets(str(exc), (cfg.check_word,))
        logger.warning("Unexpected SF Express error for user %s: %s", user_id, safe_err)
        if not trace_entries:
            return "", []

    if not trace_entries:
        return "", []

    env_banner = (
        "（提示：当前连接的是顺丰沙箱环境，返回的轨迹与时效为官方模拟数据。）\n\n"
        if cfg.environment == "sandbox"
        else ""
    )
    formatted = env_banner + _format_tool_results_for_prompt(trace_entries)
    trace_meta = [
        {
            "tool": entry["tool"],
            "is_error": entry["is_error"],
            "elapsed_ms": entry["elapsed_ms"],
        }
        for entry in trace_entries
    ]
    return formatted, trace_meta
