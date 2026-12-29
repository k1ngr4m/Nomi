"""QWeather (和风天气) integration service for Nomi.

Ports the full free-tier QWeather API suite from Aether:
1. GeoAPI (city lookup, scenic POI lookup, reverse geocode)
2. Weather Now / Hourly (24h/48h) / Daily (7d) with Weather v1 primary & v7 fallback
3. Minutely Precipitation (5-minute intervals for next 2 hours)
4. Weather Alerts v1
5. Life Indices (1d/3d, 16 categories)
6. Air Quality v1 (current + optional daily)
7. Astronomy (sunrise/sunset, moonrise/moonset/moon phase)
8. Time Machine (historical weather for past 1..10 days)

Per-user credentials (API Host + API Key / JWT + enabled toggle + optional default city)
are stored isolated per user in `AppSetting` (key="qweather_config") with no global fallback.
"""

from __future__ import annotations

import asyncio
import json
import logging
import re
import time
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from typing import Any, Literal
from urllib.parse import quote, urlencode, urlparse

import httpx
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.db.models import AppSetting
from app.llm.router import LLMRouter, ProviderSpec, llm_router
from app.services.crypto import decrypt_secret, encrypt_secret
from app.services.http_client import (
    get_http_client,
    validate_public_url,
    validate_public_url_static,
)
from app.schemas import (
    LocationSnapshotOut,
    QWeatherConfigIn,
    QWeatherConfigOut,
    QWeatherTestRequest,
    QWeatherTestResponse,
)
from app.services.settings_service import mask_api_key

logger = logging.getLogger(__name__)

QWEATHER_SETTING_KEY = "qweather_config"
CACHE_TTL_SECONDS = 10 * 60  # 10 min cache to preserve free-tier quota
MAX_CACHE_ENTRIES = 512

DEPRECATED_QWEATHER_PUBLIC_HOSTS: frozenset[str] = frozenset(
    {
        "api.qweather.com",
        "devapi.qweather.com",
        "geoapi.qweather.com",
    }
)

HISTORICAL_UNAVAILABLE_REASON = (
    "和风天气已于 2026 年 12 月 20 日起停止向新用户开放时光机 v7 接口（将于 2027 年 6 月 30 日停服），"
    "当前账号暂无历史天气访问权限，需等待和风天气发布新版历史天气接口后支持。"
)

QWEATHER_ERROR_CODES: dict[str, str] = {
    "204": "当前位置暂无该类气象数据",
    "400": "请求参数错误（请检查坐标格式或日期范围）",
    "401": "身份认证失败（API Key / JWT 无效或已过期）",
    "402": "免费或订阅请求次数已达上限",
    "403": "无访问权限（请检查控制台项目订阅权限或专属 API Host）",
    "404": "查询的数据或地区不存在",
    "429": "请求过于频繁，超过 QPM 限制",
    "500": "和风气象服务端临时异常",
}

COMPASS_ZH_MAP: dict[str, str] = {
    "n": "北风",
    "nne": "北偏东风",
    "ne": "东北风",
    "ene": "东偏北风",
    "e": "东风",
    "ese": "东偏南风",
    "se": "东南风",
    "sse": "南偏东风",
    "s": "南风",
    "ssw": "南偏西风",
    "sw": "西南风",
    "wsw": "西偏南风",
    "w": "西风",
    "wnw": "西偏北风",
    "nw": "西北风",
    "nnw": "北偏西风",
}

MOON_PHASE_ZH: dict[str, str] = {
    "new-moon": "新月",
    "waxing-crescent": "峨眉月",
    "first-quarter": "上弦月",
    "waxing-gibbous": "盈凸月",
    "full-moon": "满月",
    "waning-gibbous": "亏凸月",
    "last-quarter": "下弦月",
    "waning-crescent": "残月",
}

VALID_MODULES = frozenset(
    {
        "now",
        "hourly",
        "daily",
        "minutely",
        "alerts",
        "indices",
        "air_quality",
        "astronomy",
        "historical",
    }
)

_JWT_PATTERN = re.compile(r"^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$")
_SLOW_REASONING_MODEL_RE = re.compile(r"(deepseek-reasoner|^o1($|[-.])|^o3($|[-.])|^o4($|[-.]))")

_WEATHER_KEYWORDS = (
    "天气",
    "气温",
    "温度",
    "下雨",
    "降雨",
    "有雨",
    "下雪",
    "降雪",
    "有雪",
    "台风",
    "刮风",
    "大风",
    "风力",
    "风速",
    "湿度",
    "雾霾",
    "空气质量",
    "空气怎么样",
    "空气好不好",
    "aqi",
    "pm2.5",
    "pm10",
    "紫外线",
    "防晒",
    "穿什么",
    "穿衣",
    "加衣",
    "冷不冷",
    "热不热",
    "凉不凉",
    "暖和",
    "带伞",
    "雨伞",
    "打伞",
    "降温",
    "升温",
    "寒潮",
    "高温",
    "天气预警",
    "灾害预警",
    "暴雨",
    "雷阵雨",
    "阵雨",
    "小雨",
    "中雨",
    "大雨",
    "冰雹",
    "沙尘",
    "霜冻",
    "结冰",
    "能见度",
    "气压",
    "体感温度",
    "露点",
    "日出",
    "日落",
    "月相",
    "月出",
    "月落",
    "洗车指数",
    "运动指数",
    "生活指数",
    "天气预报",
    "气象",
    "weather",
    "forecast",
    "temperature",
    "raining",
    "umbrella",
    "humidity",
    "uv index",
    "sunrise",
    "sunset",
)

_FOLLOWUP_PATTERNS = (
    "那",
    "呢",
    "明天",
    "后天",
    "大后天",
    "周末",
    "这周",
    "下周",
    "昨天",
    "前天",
    "空气",
    "预警",
    "穿",
    "带伞",
    "下雨",
    "温度",
    "紫外线",
    "日出",
    "日落",
    "怎么样",
    "如何",
)

_WEATHER_CONTEXT_PLANNING_KEYWORDS = (
    "规划",
    "安排",
    "接下来",
    "出门",
    "外出",
    "散步",
    "遛狗",
    "出行",
    "出发",
    "行程",
    "去哪",
    "现在的位置",
    "当前位置",
    "我的位置",
    "附近",
    "周边",
    "plan the next",
    "next two hours",
    "go out",
)

# In-memory TTL cache: key -> (timestamp, value)
_response_cache: dict[str, tuple[float, Any]] = {}


def clear_qweather_cache() -> None:
    _response_cache.clear()


def _get_cached(key: str) -> tuple[bool, Any]:
    hit = _response_cache.get(key)
    if hit is None:
        return False, None
    ts, val = hit
    if time.monotonic() - ts > CACHE_TTL_SECONDS:
        _response_cache.pop(key, None)
        return False, None
    return True, val


def _set_cached(key: str, val: Any) -> None:
    now = time.monotonic()
    if len(_response_cache) >= MAX_CACHE_ENTRIES:
        expired = [k for k, (t, _) in _response_cache.items() if now - t > CACHE_TTL_SECONDS]
        for k in expired:
            _response_cache.pop(k, None)
        if len(_response_cache) >= MAX_CACHE_ENTRIES:
            oldest_key = min(_response_cache.items(), key=lambda item: item[1][0])[0]
            _response_cache.pop(oldest_key, None)
    _response_cache[key] = (now, val)


class QWeatherError(Exception):
    def __init__(self, message: str, status: int = 0, code: str | None = None) -> None:
        super().__init__(message)
        self.status = status
        self.code = code


@dataclass
class QWeatherStoredConfig:
    is_enabled: bool = False
    api_host: str = ""
    api_key: str = ""
    default_city: str = ""

    @property
    def is_configured(self) -> bool:
        return bool(self.api_key.strip() and normalize_qweather_host(self.api_host))


@dataclass
class WeatherQueryPlan:
    needs_weather: bool
    locations: list[str]
    modules: set[str]
    historical_dates: list[str]


def normalize_qweather_host(raw_host: str) -> str:
    trimmed = raw_host.strip().rstrip("/")
    if not trimmed:
        return ""
    if re.match(r"^https?://", trimmed, re.IGNORECASE):
        candidate = trimmed
    else:
        candidate = f"https://{trimmed}"
    try:
        validate_public_url_static(candidate, allow_http=False)
    except ValueError:
        return ""
    return candidate


def clean_host_for_storage(raw_host: str) -> str:
    return raw_host.strip().rstrip("/")


def extract_qweather_hostname(raw_host: str) -> str:
    trimmed = raw_host.strip().rstrip("/")
    if not trimmed:
        return ""
    candidate = trimmed if re.match(r"^https?://", trimmed, re.IGNORECASE) else f"https://{trimmed}"
    parsed = urlparse(candidate)
    return (parsed.hostname or "").strip().lower()


def is_deprecated_qweather_public_host(raw_host: str) -> bool:
    return extract_qweather_hostname(raw_host) in DEPRECATED_QWEATHER_PUBLIC_HOSTS


def deprecated_public_host_message(raw_host: str) -> str:
    host = extract_qweather_hostname(raw_host) or raw_host.strip()
    return (
        f"和风天气旧公共域名（{host}）将于 2027 年 3 月 31 日停服，"
        "请改用控制台「设置」中分配的专属 API Host（如 xxx.re.qweatherapi.com）"
    )


def is_jwt_credential(credential: str) -> bool:
    c = credential.strip()
    if not c:
        return False
    if re.match(r"^Bearer\s+", c, re.IGNORECASE):
        return True
    return bool(_JWT_PATTERN.match(c))


def detect_auth_mode(api_key: str) -> Literal["none", "api_key", "jwt"]:
    trimmed = api_key.strip()
    if not trimmed:
        return "none"
    return "jwt" if is_jwt_credential(trimmed) else "api_key"


def build_auth_headers(api_key: str) -> dict[str, str]:
    trimmed = api_key.strip()
    if is_jwt_credential(trimmed):
        token = re.sub(r"^Bearer\s+", "", trimmed, flags=re.IGNORECASE).strip()
        return {"Authorization": f"Bearer {token}"}
    return {"X-QW-Api-Key": trimmed}


def fmt_qw_coord(val: float) -> str:
    """QWeather enforces at most 2 decimal places for lat/lon coordinates."""
    rounded = round(float(val), 2)
    text = f"{rounded:.2f}".rstrip("0").rstrip(".")
    return "0" if text in ("", "-0") else text


def fmt_qw_lon_lat(lon: float, lat: float) -> str:
    return f"{fmt_qw_coord(lon)},{fmt_qw_coord(lat)}"


def _compass_to_zh(compass: str | None = None, degree: float | None = None) -> str:
    if compass:
        mapped = COMPASS_ZH_MAP.get(compass.strip().lower())
        if mapped:
            return mapped
    if degree is not None:
        dirs = ["北风", "东北风", "东风", "东南风", "南风", "西南风", "西风", "西北风"]
        idx = int(round((((degree % 360) + 360) % 360) / 45)) % 8
        return dirs[idx]
    return "微风"


def _speed_to_kmh(value: float | None, unit: str | None) -> float:
    if value is None:
        return 0.0
    if (unit or "").lower() == "m/s":
        return round(float(value) * 3.6, 1)
    return round(float(value), 1)


def _ratio_to_percent(val: float | int | None) -> int | None:
    if val is None:
        return None
    f = float(val)
    return round(f * 100) if f <= 1 else round(f)


def _safe_float(val: Any, default: float | None = 0.0) -> float | None:
    if val is None or val == "":
        return default
    try:
        return float(val)
    except (TypeError, ValueError):
        return default


# ============================================================================
# Per-User Config Persistence
# ============================================================================


def stored_config_to_out(cfg: QWeatherStoredConfig) -> QWeatherConfigOut:
    return QWeatherConfigOut(
        is_enabled=cfg.is_enabled,
        api_host=cfg.api_host,
        api_key_masked=mask_api_key(cfg.api_key),
        has_api_key=bool(cfg.api_key.strip()),
        auth_mode=detect_auth_mode(cfg.api_key),
        default_city=cfg.default_city,
        is_configured=cfg.is_configured,
    )


async def get_qweather_stored_config(
    db: AsyncSession, user_id: str
) -> QWeatherStoredConfig:
    res = await db.execute(
        select(AppSetting).where(
            AppSetting.user_id == user_id,
            AppSetting.key == QWEATHER_SETTING_KEY,
        )
    )
    row = res.scalar_one_or_none()
    if row is None:
        return QWeatherStoredConfig()
    try:
        raw = json.loads(row.value_json)
        if not isinstance(raw, dict):
            return QWeatherStoredConfig()
        return QWeatherStoredConfig(
            is_enabled=bool(raw.get("is_enabled", False)),
            api_host=clean_host_for_storage(str(raw.get("api_host") or "")),
            api_key=decrypt_secret(str(raw.get("api_key") or "").strip()),
            default_city=str(raw.get("default_city") or "").strip(),
        )
    except Exception:
        return QWeatherStoredConfig()


async def get_qweather_config(db: AsyncSession, user_id: str) -> QWeatherConfigOut:
    cfg = await get_qweather_stored_config(db, user_id)
    return stored_config_to_out(cfg)


async def update_qweather_config(
    db: AsyncSession, user_id: str, patch: QWeatherConfigIn
) -> QWeatherConfigOut:
    current = await get_qweather_stored_config(db, user_id)
    if patch.is_enabled is not None:
        current.is_enabled = patch.is_enabled
    if patch.api_host is not None:
        cleaned_host = clean_host_for_storage(patch.api_host)
        if cleaned_host and is_deprecated_qweather_public_host(cleaned_host):
            raise QWeatherError(
                deprecated_public_host_message(cleaned_host),
                400,
                "DEPRECATED_HOST",
            )
        current.api_host = cleaned_host
    if current.is_enabled and is_deprecated_qweather_public_host(current.api_host):
        raise QWeatherError(
            deprecated_public_host_message(current.api_host),
            400,
            "DEPRECATED_HOST",
        )
    if patch.api_key is not None and patch.api_key.strip():
        current.api_key = patch.api_key.strip()
    if patch.default_city is not None:
        current.default_city = patch.default_city.strip()

    payload_json = json.dumps(
        {
            "is_enabled": current.is_enabled,
            "api_host": current.api_host,
            "api_key": encrypt_secret(current.api_key),
            "default_city": current.default_city,
        },
        ensure_ascii=False,
    )

    res = await db.execute(
        select(AppSetting).where(
            AppSetting.user_id == user_id,
            AppSetting.key == QWEATHER_SETTING_KEY,
        )
    )
    row = res.scalar_one_or_none()
    if row is None:
        row = AppSetting(
            user_id=user_id,
            key=QWEATHER_SETTING_KEY,
            value_json=payload_json,
        )
        db.add(row)
    else:
        row.value_json = payload_json

    await db.commit()
    return stored_config_to_out(current)


async def delete_qweather_config(db: AsyncSession, user_id: str) -> None:
    res = await db.execute(
        select(AppSetting).where(
            AppSetting.user_id == user_id,
            AppSetting.key == QWEATHER_SETTING_KEY,
        )
    )
    row = res.scalar_one_or_none()
    if row is not None:
        await db.delete(row)
        await db.commit()


# ============================================================================
# Low-level QWeather HTTP Client
# ============================================================================


async def _qw_fetch_json(
    config: QWeatherStoredConfig,
    path_with_query: str,
    timeout: float = 10.0,
) -> dict[str, Any]:
    base = normalize_qweather_host(config.api_host)
    if not base or not config.api_key.strip():
        raise QWeatherError("请先配置和风天气专属 API Host 与 API Key / JWT", 401, "401")

    suffix = path_with_query if path_with_query.startswith("/") else f"/{path_with_query}"
    url = f"{base}{suffix}"
    try:
        await validate_public_url(url, allow_http=False)
    except ValueError as exc:
        raise QWeatherError(f"和风天气 API Host 不安全或无效：{exc}", 400, "INVALID_HOST") from exc
    headers = build_auth_headers(config.api_key)

    try:
        res = await get_http_client().get(url, headers=headers, timeout=timeout)
    except httpx.TimeoutException as exc:
        raise QWeatherError("和风天气请求超时，请检查网络或 API Host", 0, "TIMEOUT") from exc
    except Exception as exc:
        raise QWeatherError(
            "网络请求失败，请确认 API Host 域名正确且网络可访问", 0, "NETWORK"
        ) from exc

    parsed: dict[str, Any] | None = None
    try:
        raw_json = res.json()
        if isinstance(raw_json, dict):
            parsed = raw_json
    except Exception:
        parsed = None

    if res.is_error:
        err_obj = parsed.get("error") if isinstance(parsed, dict) else None
        status_str = str(res.status_code)
        msg = None
        if isinstance(err_obj, dict):
            msg = err_obj.get("detail") or err_obj.get("title")
        if not msg:
            msg = QWEATHER_ERROR_CODES.get(status_str) or f"HTTP {res.status_code} 请求失败"
        raise QWeatherError(str(msg), res.status_code, status_str)

    if parsed and isinstance(parsed.get("code"), str) and parsed["code"] != "200":
        code = parsed["code"]
        if code == "204":
            return parsed
        msg = QWEATHER_ERROR_CODES.get(code) or f"和风接口返回状态码 {code}"
        try:
            status_num = int(code)
        except ValueError:
            status_num = 400
        raise QWeatherError(msg, status_num, code)

    return parsed or {}


# ============================================================================
# 1. GeoAPI: City Lookup, Scenic POI Lookup, Reverse Geocode
# ============================================================================


async def qweather_city_lookup(
    config: QWeatherStoredConfig,
    location_query: str,
    number: int = 5,
    bypass_cache: bool = False,
) -> list[dict[str, Any]]:
    cache_key = f"{config.api_host}:geo:city:{location_query}:{number}"
    if not bypass_cache:
        hit, cached = _get_cached(cache_key)
        if hit:
            return cached

    qs = urlencode({"location": location_query, "lang": "zh", "number": str(number)})
    res = await _qw_fetch_json(config, f"/geo/v2/city/lookup?{qs}")
    items = res.get("location") or []
    if not isinstance(items, list):
        items = []
    _set_cached(cache_key, items)
    return items


async def qweather_poi_lookup(
    config: QWeatherStoredConfig,
    keyword: str,
    number: int = 5,
) -> list[dict[str, Any]]:
    cache_key = f"{config.api_host}:geo:poi:{keyword}:{number}"
    hit, cached = _get_cached(cache_key)
    if hit:
        return cached

    qs = urlencode(
        {
            "location": keyword,
            "type": "scenic",
            "number": str(number),
            "lang": "zh",
        }
    )
    res = await _qw_fetch_json(config, f"/geo/v2/poi/lookup?{qs}")
    items = res.get("poi") or []
    if not isinstance(items, list):
        items = []
    _set_cached(cache_key, items)
    return items


def _normalize_geo_item(item: dict[str, Any], is_poi: bool = False) -> dict[str, Any]:
    name = str(item.get("name") or "")
    adm1 = str(item.get("adm1") or "")
    adm2 = str(item.get("adm2") or "")
    country = str(item.get("country") or "")
    parts: list[str] = []
    for p in (country, adm1, adm2, name):
        if p and p not in parts:
            parts.append(p)
    display_name = " · ".join(parts) if parts else name
    if is_poi and display_name:
        display_name += "（景区）"
    return {
        "id": str(item.get("id") or ""),
        "name": name,
        "display_name": display_name,
        "adm1": adm1,
        "adm2": adm2,
        "country": country,
        "lat": float(item["lat"]),
        "lon": float(item["lon"]),
        "tz": str(item.get("tz") or "Asia/Shanghai"),
        "is_poi": is_poi,
    }


async def resolve_qweather_location(
    config: QWeatherStoredConfig, query: str
) -> dict[str, Any] | None:
    cleaned = query.strip()
    if not cleaned:
        return None
    try:
        cities = await qweather_city_lookup(config, cleaned, number=3)
        if cities:
            return _normalize_geo_item(cities[0], is_poi=False)
    except QWeatherError as exc:
        if exc.status in (401, 402):
            raise
    except Exception:
        pass

    try:
        pois = await qweather_poi_lookup(config, cleaned, number=3)
        if pois:
            return _normalize_geo_item(pois[0], is_poi=True)
    except QWeatherError as exc:
        if exc.status in (401, 402):
            raise
    except Exception:
        pass
    return None


async def qweather_reverse_geocode(
    config: QWeatherStoredConfig,
    lat: float,
    lon: float,
    fallback_name: str = "",
) -> dict[str, Any]:
    try:
        cities = await qweather_city_lookup(config, fmt_qw_lon_lat(lon, lat), number=1)
        if cities:
            info = _normalize_geo_item(cities[0], is_poi=False)
            info["lat"] = lat
            info["lon"] = lon
            return info
    except QWeatherError as exc:
        if exc.status in (401, 402):
            raise
    except Exception:
        pass
    label = fallback_name.strip() or f"坐标 {lat:.2f}°, {lon:.2f}°"
    return {
        "id": "",
        "name": label,
        "display_name": label,
        "adm1": "",
        "adm2": "",
        "country": "",
        "lat": lat,
        "lon": lon,
        "tz": "Asia/Shanghai",
        "is_poi": False,
    }


async def test_qweather_connection(
    db: AsyncSession, user_id: str, payload: QWeatherTestRequest
) -> QWeatherTestResponse:
    stored = await get_qweather_stored_config(db, user_id)
    req_host = clean_host_for_storage(payload.api_host)
    api_host = req_host or stored.api_host
    same_host = (
        not req_host
        or (
            bool(stored.api_host)
            and normalize_qweather_host(req_host) == normalize_qweather_host(stored.api_host)
        )
    )
    api_key = payload.api_key.strip() or (stored.api_key if same_host else "")
    auth_mode = detect_auth_mode(api_key)

    if is_deprecated_qweather_public_host(api_host):
        return QWeatherTestResponse(
            ok=False,
            message=deprecated_public_host_message(api_host),
            auth_mode=auth_mode,
        )
    if not normalize_qweather_host(api_host):
        return QWeatherTestResponse(
            ok=False,
            message="请填写和风控制台分配的专属 API Host（如 xxx.re.qweatherapi.com）",
            auth_mode=auth_mode,
        )
    if not api_key:
        return QWeatherTestResponse(
            ok=False,
            message="请填写 API Key 或 Ed25519 JWT 凭据",
            auth_mode=auth_mode,
        )

    probe_cfg = QWeatherStoredConfig(is_enabled=True, api_host=api_host, api_key=api_key)
    auth_label = "JWT" if auth_mode == "jwt" else "API Key"
    try:
        cities = await qweather_city_lookup(
            probe_cfg, "116.41,39.92", number=1, bypass_cache=True
        )
        if cities:
            first = cities[0]
            sample = f"{first.get('name', '')} ({first.get('id', '')})"
            return QWeatherTestResponse(
                ok=True,
                auth_mode=auth_mode,
                sample_city=sample,
                message=(
                    f"连接成功（{auth_label} 鉴权）· 已验证 GeoAPI 返回："
                    f"{first.get('country', '')} {first.get('adm1', '')} {first.get('name', '')}"
                ).strip(),
            )
        return QWeatherTestResponse(
            ok=True,
            auth_mode=auth_mode,
            message=f"连接成功（{auth_label} 鉴权）",
        )
    except QWeatherError as exc:
        return QWeatherTestResponse(
            ok=False,
            auth_mode=auth_mode,
            message=str(exc),
        )
    except Exception as exc:
        return QWeatherTestResponse(
            ok=False,
            auth_mode=auth_mode,
            message=f"连接验证失败：{exc}",
        )


# ============================================================================
# 2. Weather: Current / Hourly / Daily (Weather v1 primary, v7 fallback)
# ============================================================================


async def qweather_fetch_now(
    config: QWeatherStoredConfig, lat: float, lon: float
) -> dict[str, Any]:
    lat2, lon2 = fmt_qw_coord(lat), fmt_qw_coord(lon)
    cache_key = f"{config.api_host}:weather:now:{lat2},{lon2}"
    hit, cached = _get_cached(cache_key)
    if hit:
        return cached

    try:
        v1 = await _qw_fetch_json(
            config, f"/weather/v1/current/{lat2}/{lon2}?localTime=true&lang=zh"
        )
        temp_obj = v1.get("temperature")
        if isinstance(temp_obj, dict) and temp_obj.get("value") is not None:
            vis = v1.get("visibility") or {}
            vis_val = _safe_float(vis.get("value"), None)
            vis_km = (
                vis_val
                if vis_val is None or vis.get("unit") == "km"
                else round(vis_val / 1000, 1)
            )
            wind = v1.get("wind") or {}
            wind_dir = wind.get("direction") or {}
            wind_speed = wind.get("speed") or {}
            wind_gust = v1.get("windGust") or {}
            precip = (v1.get("precipitation") or {}).get("amount") or {}
            normalized = {
                "source_version": "v1",
                "obs_time": str(v1.get("validTime") or ""),
                "temp": round(float(temp_obj["value"]), 1),
                "feels_like": round(
                    float((v1.get("feelsLike") or {}).get("value", temp_obj["value"])), 1
                ),
                "condition_text": str((v1.get("condition") or {}).get("text") or "--"),
                "humidity": _ratio_to_percent(v1.get("humidity")) or 0,
                "wind_dir": _compass_to_zh(
                    wind_dir.get("compass"), _safe_float(wind_dir.get("degree"), None)
                ),
                "wind_speed_kmh": _speed_to_kmh(
                    _safe_float(wind_speed.get("value"), None), wind_speed.get("unit")
                ),
                "wind_scale": f"{wind['scale']}级" if wind.get("scale") is not None else "--",
                "wind_gust_kmh": (
                    _speed_to_kmh(
                        _safe_float(wind_gust.get("value"), None), wind_gust.get("unit")
                    )
                    if wind_gust.get("value") is not None
                    else None
                ),
                "precip_mm": _safe_float(precip.get("value"), 0.0) or 0.0,
                "pressure_hpa": _safe_float((v1.get("pressure") or {}).get("value"), 1013.0),
                "visibility_km": vis_km,
                "cloud_cover": _ratio_to_percent(v1.get("cloudCover")),
                "dew_point": (
                    round(float((v1.get("dewPoint") or {})["value"]), 1)
                    if isinstance(v1.get("dewPoint"), dict)
                    and (v1.get("dewPoint") or {}).get("value") is not None
                    else None
                ),
                "uv_index": v1.get("uvIndex"),
            }
            _set_cached(cache_key, normalized)
            return normalized
    except QWeatherError as exc:
        if exc.status in (401, 402):
            raise

    v7 = await _qw_fetch_json(
        config, f"/v7/weather/now?location={quote(f'{lon2},{lat2}')}&lang=zh"
    )
    now_obj = v7.get("now")
    if not isinstance(now_obj, dict):
        raise QWeatherError("和风实时天气返回为空", 204, "204")
    normalized = {
        "source_version": "v7",
        "obs_time": str(now_obj.get("obsTime") or ""),
        "temp": _safe_float(now_obj.get("temp"), 0.0),
        "feels_like": _safe_float(now_obj.get("feelsLike"), 0.0),
        "condition_text": str(now_obj.get("text") or "--"),
        "humidity": int(_safe_float(now_obj.get("humidity"), 0.0) or 0),
        "wind_dir": str(now_obj.get("windDir") or "微风"),
        "wind_speed_kmh": _safe_float(now_obj.get("windSpeed"), 0.0),
        "wind_scale": f"{now_obj['windScale']}级" if now_obj.get("windScale") else "--",
        "wind_gust_kmh": None,
        "precip_mm": _safe_float(now_obj.get("precip"), 0.0) or 0.0,
        "pressure_hpa": _safe_float(now_obj.get("pressure"), 1013.0),
        "visibility_km": _safe_float(now_obj.get("vis"), None),
        "cloud_cover": _safe_float(now_obj.get("cloud"), None),
        "dew_point": _safe_float(now_obj.get("dew"), None),
        "uv_index": None,
    }
    _set_cached(cache_key, normalized)
    return normalized


async def qweather_fetch_hourly(
    config: QWeatherStoredConfig, lat: float, lon: float, hours: int = 24
) -> list[dict[str, Any]]:
    lat2, lon2 = fmt_qw_coord(lat), fmt_qw_coord(lon)
    cache_key = f"{config.api_host}:weather:hourly:{lat2},{lon2}:{hours}"
    hit, cached = _get_cached(cache_key)
    if hit:
        return cached

    try:
        v1 = await _qw_fetch_json(
            config, f"/weather/v1/hourly/{lat2}/{lon2}?hours={hours}&localTime=true&lang=zh"
        )
        raw_hours = v1.get("hours")
        if isinstance(raw_hours, list) and raw_hours:
            items: list[dict[str, Any]] = []
            for h in raw_hours:
                wind = h.get("wind") or {}
                wdir = wind.get("direction") or {}
                precip = h.get("precipitation") or {}
                items.append(
                    {
                        "fx_time": str(h.get("forecastTime") or ""),
                        "temp": round(float((h.get("temperature") or {}).get("value", 0)), 1),
                        "condition_text": str((h.get("condition") or {}).get("text") or "--"),
                        "wind_dir": _compass_to_zh(
                            wdir.get("compass"), _safe_float(wdir.get("degree"), None)
                        ),
                        "wind_scale": f"{wind['scale']}级" if wind.get("scale") is not None else "--",
                        "humidity": _ratio_to_percent(h.get("humidity")) or 0,
                        "pop": _ratio_to_percent(precip.get("probability")),
                        "precip_mm": _safe_float((precip.get("amount") or {}).get("value"), 0.0)
                        or 0.0,
                    }
                )
            _set_cached(cache_key, items)
            return items
    except QWeatherError as exc:
        if exc.status in (401, 402):
            raise

    v7 = await _qw_fetch_json(
        config, f"/v7/weather/24h?location={quote(f'{lon2},{lat2}')}&lang=zh"
    )
    items = []
    for h in v7.get("hourly") or []:
        items.append(
            {
                "fx_time": str(h.get("fxTime") or ""),
                "temp": _safe_float(h.get("temp"), 0.0),
                "condition_text": str(h.get("text") or "--"),
                "wind_dir": str(h.get("windDir") or "微风"),
                "wind_scale": f"{h['windScale']}级" if h.get("windScale") else "--",
                "humidity": int(_safe_float(h.get("humidity"), 0.0) or 0),
                "pop": int(_safe_float(h.get("pop"), 0.0)) if h.get("pop") not in (None, "") else None,
                "precip_mm": _safe_float(h.get("precip"), 0.0) or 0.0,
            }
        )
    _set_cached(cache_key, items)
    return items


async def qweather_fetch_daily(
    config: QWeatherStoredConfig, lat: float, lon: float, days: int = 7
) -> list[dict[str, Any]]:
    lat2, lon2 = fmt_qw_coord(lat), fmt_qw_coord(lon)
    cache_key = f"{config.api_host}:weather:daily:{lat2},{lon2}:{days}"
    hit, cached = _get_cached(cache_key)
    if hit:
        return cached

    try:
        v1 = await _qw_fetch_json(
            config, f"/weather/v1/daily/{lat2}/{lon2}?days={days}&localTime=true&lang=zh"
        )
        raw_days = v1.get("days")
        if isinstance(raw_days, list) and raw_days:
            items: list[dict[str, Any]] = []
            for d in raw_days:
                daytime = d.get("daytime") or {}
                nighttime = d.get("nighttime") or {}
                astro = d.get("astro") or {}
                wind = daytime.get("wind") or {}
                wdir = wind.get("direction") or {}
                precip = daytime.get("precipitation") or {}
                moon_phase_raw = astro.get("moonPhase")
                moon_phase = (
                    MOON_PHASE_ZH.get(str(moon_phase_raw).lower(), str(moon_phase_raw))
                    if moon_phase_raw
                    else ""
                )
                items.append(
                    {
                        "fx_date": str(d.get("forecastStartTime") or "")[:10],
                        "temp_max": round(float((d.get("temperatureMax") or {}).get("value", 0)), 1),
                        "temp_min": round(float((d.get("temperatureMin") or {}).get("value", 0)), 1),
                        "text_day": str((daytime.get("condition") or {}).get("text") or "--"),
                        "text_night": str(
                            (nighttime.get("condition") or {}).get("text")
                            or (daytime.get("condition") or {}).get("text")
                            or "--"
                        ),
                        "wind_dir_day": _compass_to_zh(
                            wdir.get("compass"), _safe_float(wdir.get("degree"), None)
                        ),
                        "wind_scale_day": f"{wind['scale']}级" if wind.get("scale") is not None else "--",
                        "humidity": _ratio_to_percent(daytime.get("humidity")),
                        "precip_mm": _safe_float((precip.get("amount") or {}).get("value"), None),
                        "pop": _ratio_to_percent(precip.get("probability")),
                        "uv_index": d.get("uvIndexMax"),
                        "sunrise": str(astro.get("sunrise") or "")[11:16],
                        "sunset": str(astro.get("sunset") or "")[11:16],
                        "moon_phase": moon_phase,
                    }
                )
            _set_cached(cache_key, items)
            return items
    except QWeatherError as exc:
        if exc.status in (401, 402):
            raise

    v7 = await _qw_fetch_json(
        config, f"/v7/weather/7d?location={quote(f'{lon2},{lat2}')}&lang=zh"
    )
    items = []
    for d in v7.get("daily") or []:
        items.append(
            {
                "fx_date": str(d.get("fxDate") or ""),
                "temp_max": _safe_float(d.get("tempMax"), 0.0),
                "temp_min": _safe_float(d.get("tempMin"), 0.0),
                "text_day": str(d.get("textDay") or "--"),
                "text_night": str(d.get("textNight") or "--"),
                "wind_dir_day": str(d.get("windDirDay") or "微风"),
                "wind_scale_day": f"{d['windScaleDay']}级" if d.get("windScaleDay") else "--",
                "humidity": int(_safe_float(d.get("humidity"), 0.0)) if d.get("humidity") else None,
                "precip_mm": _safe_float(d.get("precip"), 0.0),
                "pop": None,
                "uv_index": _safe_float(d.get("uvIndex"), None),
                "sunrise": str(d.get("sunrise") or ""),
                "sunset": str(d.get("sunset") or ""),
                "moon_phase": str(d.get("moonPhase") or ""),
            }
        )
    _set_cached(cache_key, items)
    return items


# ============================================================================
# 3. Minutely Precipitation (GET /v7/minutely/5m)
# ============================================================================


async def qweather_fetch_minutely(
    config: QWeatherStoredConfig, lat: float, lon: float
) -> dict[str, Any] | None:
    loc_param = fmt_qw_lon_lat(lon, lat)
    cache_key = f"{config.api_host}:minutely:{loc_param}"
    hit, cached = _get_cached(cache_key)
    if hit:
        return cached

    res = await _qw_fetch_json(
        config, f"/v7/minutely/5m?location={quote(loc_param)}&lang=zh"
    )
    raw_list = res.get("minutely")
    if res.get("code") == "204" or not isinstance(raw_list, list) or not raw_list:
        _set_cached(cache_key, None)
        return None

    data = {
        "update_time": str(res.get("updateTime") or ""),
        "summary": str(res.get("summary") or ""),
        "minutely": [
            {
                "fx_time": str(m.get("fxTime") or ""),
                "precip": _safe_float(m.get("precip"), 0.0) or 0.0,
                "type": str(m.get("type") or "rain"),
            }
            for m in raw_list
        ],
    }
    _set_cached(cache_key, data)
    return data


# ============================================================================
# 4. Weather Alerts v1 (GET /weatheralert/v1/current/{lat}/{lon})
# ============================================================================


async def qweather_fetch_alerts(
    config: QWeatherStoredConfig, lat: float, lon: float
) -> dict[str, Any]:
    lat2, lon2 = fmt_qw_coord(lat), fmt_qw_coord(lon)
    cache_key = f"{config.api_host}:alerts:{lat2},{lon2}"
    hit, cached = _get_cached(cache_key)
    if hit:
        return cached

    res = await _qw_fetch_json(
        config, f"/weatheralert/v1/current/{lat2}/{lon2}?localTime=true&lang=zh"
    )
    alerts = res.get("alerts") or []
    if not isinstance(alerts, list):
        alerts = []
    meta = res.get("metadata") or {}
    data = {
        "zero_result": bool(meta.get("zeroResult") or not alerts),
        "alerts": alerts,
    }
    _set_cached(cache_key, data)
    return data


# ============================================================================
# 5. Weather Life Indices (GET /v7/indices/{1d|3d}?type=0)
# ============================================================================


async def qweather_fetch_indices(
    config: QWeatherStoredConfig,
    lat: float,
    lon: float,
    days: Literal["1d", "3d"] = "1d",
) -> dict[str, Any]:
    loc_param = fmt_qw_lon_lat(lon, lat)
    cache_key = f"{config.api_host}:indices:{days}:{loc_param}"
    hit, cached = _get_cached(cache_key)
    if hit:
        return cached

    res = await _qw_fetch_json(
        config, f"/v7/indices/{days}?type=0&location={quote(loc_param)}&lang=zh"
    )
    daily = res.get("daily") or []
    if not isinstance(daily, list):
        daily = []
    data = {
        "update_time": str(res.get("updateTime") or ""),
        "days": days,
        "daily": daily,
    }
    _set_cached(cache_key, data)
    return data


# ============================================================================
# 6. Air Quality v1 (current + optional daily)
# ============================================================================


async def qweather_fetch_air_quality(
    config: QWeatherStoredConfig,
    lat: float,
    lon: float,
    include_daily: bool = False,
) -> dict[str, Any]:
    lat2, lon2 = fmt_qw_coord(lat), fmt_qw_coord(lon)
    cache_key = f"{config.api_host}:airquality:{lat2},{lon2}:{include_daily}"
    hit, cached = _get_cached(cache_key)
    if hit:
        return cached

    tasks = [
        _qw_fetch_json(config, f"/airquality/v1/current/{lat2}/{lon2}?lang=zh"),
    ]
    if include_daily:
        tasks.append(
            _qw_fetch_json(
                config, f"/airquality/v1/daily/{lat2}/{lon2}?localTime=true&lang=zh"
            )
        )
    results = await asyncio.gather(*tasks, return_exceptions=True)
    cur_res = results[0] if not isinstance(results[0], Exception) else None
    day_res = (
        results[1]
        if include_daily and len(results) > 1 and not isinstance(results[1], Exception)
        else None
    )

    data = {
        "current": (
            {
                "indexes": cur_res.get("indexes") or [],
                "pollutants": cur_res.get("pollutants") or [],
            }
            if isinstance(cur_res, dict)
            else None
        ),
        "daily": (day_res.get("days") or []) if isinstance(day_res, dict) else [],
    }
    if cur_res is not None or day_res is not None:
        _set_cached(cache_key, data)
    return data


# ============================================================================
# 7. Astronomy (sun & moon)
# ============================================================================


async def qweather_fetch_astronomy(
    config: QWeatherStoredConfig,
    lat: float,
    lon: float,
    date_ymd: str,
) -> dict[str, Any]:
    loc_param = fmt_qw_lon_lat(lon, lat)
    cache_key = f"{config.api_host}:astro:{loc_param}:{date_ymd}"
    hit, cached = _get_cached(cache_key)
    if hit:
        return cached

    sun_res, moon_res = await asyncio.gather(
        _qw_fetch_json(
            config, f"/v7/astronomy/sun?location={quote(loc_param)}&date={date_ymd}"
        ),
        _qw_fetch_json(
            config,
            f"/v7/astronomy/moon?location={quote(loc_param)}&date={date_ymd}&lang=zh",
        ),
        return_exceptions=True,
    )
    sun = sun_res if isinstance(sun_res, dict) else {}
    moon = moon_res if isinstance(moon_res, dict) else {}
    moon_phases = moon.get("moonPhase") or []
    data = {
        "date": f"{date_ymd[:4]}-{date_ymd[4:6]}-{date_ymd[6:8]}",
        "sunrise": sun.get("sunrise") or "",
        "sunset": sun.get("sunset") or "",
        "moonrise": moon.get("moonrise") or "",
        "moonset": moon.get("moonset") or "",
        "moon_phase": moon_phases[0].get("name", "") if moon_phases else "",
    }
    if sun or moon:
        _set_cached(cache_key, data)
    return data


# ============================================================================
# 8. Time Machine (GET /v7/historical/weather — past 1..10 days, needs LocationID)
# ============================================================================


async def qweather_fetch_historical(
    config: QWeatherStoredConfig,
    location_id: str,
    date_ymd: str,
) -> dict[str, Any] | None:
    if not location_id:
        return None
    cache_key = f"{config.api_host}:historical:{location_id}:{date_ymd}"
    hit, cached = _get_cached(cache_key)
    if hit:
        return cached

    formatted_date = f"{date_ymd[:4]}-{date_ymd[4:6]}-{date_ymd[6:8]}"
    try:
        res = await _qw_fetch_json(
            config,
            f"/v7/historical/weather?location={quote(location_id)}&date={quote(date_ymd)}&lang=zh",
        )
    except QWeatherError as exc:
        if exc.status in (403, 404) or exc.code in ("403", "404"):
            logger.info(
                "QWeather historical v7 unavailable (status=%s, code=%s) for %s %s",
                exc.status,
                exc.code,
                location_id,
                date_ymd,
            )
            fallback_data = {
                "date": formatted_date,
                "daily": None,
                "hourly": [],
                "unavailable_reason": HISTORICAL_UNAVAILABLE_REASON,
                "error_code": exc.code or str(exc.status),
            }
            _set_cached(cache_key, fallback_data)
            return fallback_data
        raise

    daily = res.get("weatherDaily")
    hourly = res.get("weatherHourly") or []
    if not daily and not hourly:
        return None
    data = {
        "date": formatted_date,
        "daily": daily,
        "hourly": hourly,
    }
    _set_cached(cache_key, data)
    return data


# ============================================================================
# On-Demand Intent Detection & Query Planning
# ============================================================================


def _has_weather_keyword(text: str) -> bool:
    lower = text.lower()
    return any(kw in lower for kw in _WEATHER_KEYWORDS)


def is_weather_helpful_planning_turn(user_text: str) -> bool:
    cleaned = user_text.strip().lower()
    if not cleaned:
        return False
    return any(kw in cleaned for kw in _WEATHER_CONTEXT_PLANNING_KEYWORDS)


def is_weather_related_turn(
    user_text: str,
    recent_messages: list[tuple[str, str]] | None = None,
    last_turn_used_weather: bool = False,
) -> bool:
    cleaned = user_text.strip()
    if not cleaned:
        return False
    if _has_weather_keyword(cleaned):
        return True

    # Support natural short follow-ups after a weather turn (e.g., "那上海呢？", "后天呢？", "周末呢")
    if len(cleaned) <= 28:
        prev_was_weather = last_turn_used_weather
        if not prev_was_weather and recent_messages:
            tail = recent_messages[-4:]
            prev_was_weather = any(_has_weather_keyword(content) for _, content in tail)
        if prev_was_weather and any(p in cleaned for p in _FOLLOWUP_PATTERNS):
            return True
    return False


def _extract_historical_dates_from_text(text: str, now_local: datetime) -> list[str]:
    dates: list[str] = []
    if any(k in text for k in ("昨天", "昨日", "yesterday")):
        dates.append((now_local - timedelta(days=1)).strftime("%Y%m%d"))
    if any(k in text for k in ("前天", "前日")):
        dates.append((now_local - timedelta(days=2)).strftime("%Y%m%d"))
    if "大前天" in text:
        dates.append((now_local - timedelta(days=3)).strftime("%Y%m%d"))

    # Match "N天前"
    for m in re.finditer(r"([1-9]|10)\s*天前", text):
        n = int(m.group(1))
        if 1 <= n <= 10:
            dates.append((now_local - timedelta(days=n)).strftime("%Y%m%d"))

    # Deduplicate preserving order
    return list(dict.fromkeys(dates))[:3]


def _clamp_historical_dates(raw_dates: list[str], now_local: datetime) -> list[str]:
    valid_set = {
        (now_local - timedelta(days=i)).strftime("%Y%m%d") for i in range(1, 11)
    }
    cleaned: list[str] = []
    for item in raw_dates:
        digits = re.sub(r"\D", "", str(item))
        if len(digits) == 8 and digits in valid_set and digits not in cleaned:
            cleaned.append(digits)
    return cleaned[:3]


def _rule_based_modules(text: str, historical_dates: list[str]) -> set[str]:
    lower = text.lower()
    modules: set[str] = {"now", "daily", "alerts"}

    if any(
        k in lower
        for k in (
            "小时",
            "逐时",
            "几点",
            "今天",
            "今晚",
            "明天",
            "早晚",
            "下午",
            "晚上",
            "上午",
            "中午",
            "什么时候",
            "hourly",
            "tonight",
            "today",
            "tomorrow",
        )
    ):
        modules.add("hourly")

    if any(
        k in lower
        for k in (
            "下雨",
            "降雨",
            "有雨",
            "下雪",
            "带伞",
            "雨伞",
            "打伞",
            "分钟",
            "待会",
            "一会儿",
            "马上",
            "两小时",
            "暴雨",
            "阵雨",
            "rain",
            "umbrella",
        )
    ):
        modules.add("minutely")

    if any(
        k in lower
        for k in ("空气", "雾霾", "污染", "口罩", "沙尘", "aqi", "pm2.5", "pm10", "air quality")
    ):
        modules.add("air_quality")

    if any(
        k in lower
        for k in (
            "穿",
            "衣",
            "外套",
            "短袖",
            "防晒",
            "紫外线",
            "洗车",
            "运动",
            "跑步",
            "爬山",
            "露营",
            "钓鱼",
            "旅游",
            "出行",
            "舒适",
            "感冒",
            "指数",
            "带什么",
            "uv",
            "wear",
        )
    ):
        modules.add("indices")

    if any(
        k in lower
        for k in ("日出", "日落", "月出", "月落", "月相", "月亮", "天黑", "天亮", "天文", "sunrise", "sunset", "moon")
    ):
        modules.add("astronomy")

    if historical_dates or any(k in lower for k in ("历史天气", "过去几天", "前几天")):
        modules.add("historical")
        if not historical_dates:
            # Default to yesterday if user says "历史天气" without exact date
            pass

    return modules


_CITY_FALLBACK_PATTERNS = [
    re.compile(
        r"(?:去|在|到|查(?:一下|查)?|看看|问(?:一下)?|那)?([\u4e00-\u9fa5]{2,6}?)(?:市|区|县)?(?:的)?(?:今天|明天|后天|大后天|周末|这周|下周|昨天|前天|现在|目前|近期|未来|天气|气温|温度|空气|下雨|下雪|日出|日落|呢)"
    ),
]

_NON_CITY_WORDS = frozenset(
    {
        "今天",
        "明天",
        "后天",
        "大后天",
        "昨天",
        "前天",
        "现在",
        "目前",
        "近期",
        "未来",
        "周末",
        "这周",
        "下周",
        "这边",
        "这里",
        "本地",
        "当地",
        "附近",
        "外面",
        "室外",
        "家里",
        "公司",
        "当前",
        "实时",
        "一下",
        "帮我",
        "请问",
        "看看",
        "查查",
        "适合",
        "需要",
        "会不会",
        "怎么样",
        "如何",
        "什么",
        "哪里",
        "哪个",
        "天气",
        "气温",
        "温度",
        "空气",
        "下雨",
        "下雪",
        "穿衣",
        "防晒",
        "早上",
        "上午",
        "中午",
        "下午",
        "晚上",
        "今晚",
        "明天早",
    }
)


def _rule_extract_locations(text: str) -> list[str]:
    found: list[str] = []
    for pat in _CITY_FALLBACK_PATTERNS:
        for match in pat.finditer(text):
            cand = match.group(1).strip()
            if not cand or cand in _NON_CITY_WORDS:
                continue
            if any(bad in cand for bad in ("天气", "温度", "下雨", "下雪", "今天", "明天", "后天", "昨天", "前天", "现在", "帮我", "请问", "是否", "需要", "会不")):
                continue
            if cand not in found:
                found.append(cand)
    return found[:3]


def _rule_based_weather_plan(user_text: str, now_local: datetime) -> WeatherQueryPlan:
    historical_dates = _extract_historical_dates_from_text(user_text, now_local)
    modules = _rule_based_modules(user_text, historical_dates)
    if "historical" in modules and not historical_dates:
        historical_dates = [(now_local - timedelta(days=1)).strftime("%Y%m%d")]
    locations = _rule_extract_locations(user_text)
    return WeatherQueryPlan(
        needs_weather=True,
        locations=locations,
        modules=modules,
        historical_dates=historical_dates,
    )


async def plan_weather_query(
    user_text: str,
    now_local: datetime,
    recent_messages: list[tuple[str, str]] | None = None,
    provider: ProviderSpec | None = None,
    router: LLMRouter = llm_router,
) -> WeatherQueryPlan:
    fallback = _rule_based_weather_plan(user_text, now_local)

    if provider is None or not provider.api_key.strip():
        return fallback
    model_norm = provider.chat_model.strip().lower().rsplit("/", 1)[-1]
    if _SLOW_REASONING_MODEL_RE.search(model_norm):
        return fallback

    recent_ctx = ""
    if recent_messages:
        snippet_lines = [
            f"{'用户' if role == 'user' else '助理'}：{msg[:120]}"
            for role, msg in recent_messages[-4:]
        ]
        recent_ctx = "\n".join(snippet_lines)

    planner_prompt = f"""判断用户的最新消息是否需要查询真实天气数据，并提取查询参数。仅返回 JSON，不要输出任何额外文字。

当前本地日期：{now_local.strftime('%Y-%m-%d (%A)')}

规则：
1. 仅当用户询问真实天气/气温/降雨/空气质量/预警/穿衣带伞/日出日落/历史天气等，或承接上轮天气问题追问其他城市/日期时，needs_weather 为 true；如果是写诗、写小说、纯知识科普等不需要实时气象数据，needs_weather 为 false。
2. locations：用户明确提到的城市、区县或景点名称数组（最多 3 个）；若询问“这里/本地/今天要带伞吗”等未指定具体地名，返回 []。
3. modules：从 ["now","hourly","daily","minutely","alerts","indices","air_quality","astronomy","historical"] 中按需选择（通常包含 now/daily/alerts，再按问题补充 hourly/minutely/air_quality/indices/astronomy/historical）。
4. historical_dates：若用户询问过去 1~10 天内的历史天气，填入 YYYYMMDD 数组，否则 []。

最近对话：
{recent_ctx or "（无）"}

用户最新消息：
{user_text}

返回格式：
{{"needs_weather": true, "locations": [], "modules": ["now", "daily", "alerts"], "historical_dates": []}}"""

    try:
        raw = await asyncio.wait_for(
            router.complete_chat(
                provider,
                [{"role": "user", "content": planner_prompt}],
                temperature=0.0,
            ),
            timeout=8.0,
        )
        match = re.search(r"\{[\s\S]*\}", raw)
        if not match:
            return fallback
        parsed = json.loads(match.group(0))
        if not isinstance(parsed, dict) or "needs_weather" not in parsed:
            return fallback

        needs = bool(parsed.get("needs_weather"))
        if not needs:
            return WeatherQueryPlan(False, [], set(), [])

        raw_locs = parsed.get("locations") or []
        locations = [
            str(x).strip()
            for x in raw_locs
            if isinstance(x, str) and x.strip() and str(x).strip() not in _NON_CITY_WORDS
        ][:3]

        raw_mods = parsed.get("modules") or []
        modules = {str(m) for m in raw_mods if str(m) in VALID_MODULES}
        if not modules:
            modules = set(fallback.modules)
        else:
            # Always keep alerts for safety when querying current/forecast weather
            modules.add("alerts")

        raw_hist = parsed.get("historical_dates") or []
        hist_dates = _clamp_historical_dates(
            [str(d) for d in raw_hist] if isinstance(raw_hist, list) else [],
            now_local,
        )
        if "historical" in modules and not hist_dates:
            hist_dates = fallback.historical_dates or [
                (now_local - timedelta(days=1)).strftime("%Y%m%d")
            ]

        return WeatherQueryPlan(
            needs_weather=True,
            locations=locations,
            modules=modules,
            historical_dates=hist_dates,
        )
    except Exception as exc:
        logger.debug("LLM weather planner skipped/failed, using rule fallback: %s", exc)
        return fallback


# ============================================================================
# Fetching & Prompt Formatting
# ============================================================================


async def _fetch_weather_bundle_for_location(
    config: QWeatherStoredConfig,
    loc: dict[str, Any],
    modules: set[str],
    now_local: datetime,
    historical_dates: list[str] | None = None,
) -> dict[str, Any]:
    lat = float(loc["lat"])
    lon = float(loc["lon"])
    loc_id = str(loc.get("id") or "")

    task_map: dict[str, Any] = {}
    if "now" in modules:
        task_map["now"] = qweather_fetch_now(config, lat, lon)
    if "hourly" in modules:
        task_map["hourly"] = qweather_fetch_hourly(config, lat, lon, hours=24)
    if "daily" in modules:
        task_map["daily"] = qweather_fetch_daily(config, lat, lon, days=7)
    if "minutely" in modules:
        task_map["minutely"] = qweather_fetch_minutely(config, lat, lon)
    if "alerts" in modules:
        task_map["alerts"] = qweather_fetch_alerts(config, lat, lon)
    if "indices" in modules:
        task_map["indices"] = qweather_fetch_indices(config, lat, lon, days="1d")
    if "air_quality" in modules:
        task_map["air_quality"] = qweather_fetch_air_quality(
            config, lat, lon, include_daily=False
        )
    if "astronomy" in modules:
        task_map["astronomy"] = qweather_fetch_astronomy(
            config, lat, lon, now_local.strftime("%Y%m%d")
        )
    if "historical" in modules and historical_dates and loc_id:
        for ymd in historical_dates[:2]:
            task_map[f"historical:{ymd}"] = qweather_fetch_historical(config, loc_id, ymd)

    keys = list(task_map.keys())
    results = await asyncio.gather(*task_map.values(), return_exceptions=True)

    bundle: dict[str, Any] = {
        "location": loc,
        "errors": [],
        "historical": [],
    }
    for k, res in zip(keys, results):
        if isinstance(res, Exception):
            logger.warning("QWeather module %s failed for %s: %s", k, loc.get("name"), res)
            bundle["errors"].append(f"{k}: {res}")
            continue
        if k.startswith("historical:"):
            if res:
                bundle["historical"].append(res)
        else:
            bundle[k] = res
    return bundle


def _format_single_bundle(bundle: dict[str, Any]) -> str:
    loc = bundle["location"]
    lines: list[str] = [f"### {loc['display_name']}"]

    now_data = bundle.get("now")
    if isinstance(now_data, dict):
        parts = [
            f"{now_data['condition_text']}",
            f"气温 {now_data['temp']}°C（体感 {now_data['feels_like']}°C）",
            f"湿度 {now_data['humidity']}%",
            f"{now_data['wind_dir']} {now_data['wind_scale']}",
        ]
        if now_data.get("precip_mm"):
            parts.append(f"降水量 {now_data['precip_mm']}mm")
        if now_data.get("visibility_km") is not None:
            parts.append(f"能见度 {now_data['visibility_km']}km")
        if now_data.get("uv_index") is not None:
            parts.append(f"紫外线指数 {now_data['uv_index']}")
        lines.append("- **实时实况**：" + "，".join(parts))

    alerts_data = bundle.get("alerts")
    if isinstance(alerts_data, dict) and not alerts_data.get("zero_result"):
        alert_items = alerts_data.get("alerts") or []
        for a in alert_items[:3]:
            headline = a.get("headline") or (a.get("eventType") or {}).get("name") or "气象预警"
            desc = str(a.get("description") or "").strip()[:180]
            lines.append(f"- **灾害预警**：{headline}" + (f"（{desc}）" if desc else ""))

    minutely = bundle.get("minutely")
    if isinstance(minutely, dict) and minutely.get("summary"):
        lines.append(f"- **未来 2 小时降水**：{minutely['summary']}")

    air = bundle.get("air_quality")
    if isinstance(air, dict) and isinstance(air.get("current"), dict):
        cur = air["current"]
        indexes = cur.get("indexes") or []
        preferred = next(
            (i for i in indexes if i.get("code") in ("cn-mee", "qaqi")),
            indexes[0] if indexes else None,
        )
        if preferred:
            aqi_parts = [
                f"{preferred.get('name', 'AQI')} {preferred.get('aqiDisplay') or preferred.get('aqi')}（{preferred.get('category', '')}）"
            ]
            primary = preferred.get("primaryPollutant")
            if isinstance(primary, dict) and primary.get("name"):
                aqi_parts.append(f"首要污染物 {primary['name']}")
            pollutants = cur.get("pollutants") or []
            pm25 = next((p for p in pollutants if str(p.get("code", "")).lower() == "pm2p5"), None)
            if pm25 and isinstance(pm25.get("concentration"), dict):
                c = pm25["concentration"]
                aqi_parts.append(f"PM2.5 {c.get('value')}{c.get('unit', '')}")
            advice = ((preferred.get("health") or {}).get("advice") or {}).get("generalPopulation")
            if advice:
                aqi_parts.append(f"建议：{advice}")
            lines.append("- **空气质量**：" + "，".join(aqi_parts))

    hourly = bundle.get("hourly")
    if isinstance(hourly, list) and hourly:
        sample_hours = hourly[:12]
        hour_chunks = []
        for h in sample_hours:
            t_str = str(h.get("fx_time") or "")
            hhmm = t_str[11:16] if len(t_str) >= 16 else t_str
            pop_str = f" 降水概率{h['pop']}%" if h.get("pop") is not None and h["pop"] > 0 else ""
            hour_chunks.append(f"{hhmm} {h['condition_text']} {h['temp']}°C{pop_str}")
        lines.append("- **未来逐小时**：" + "；".join(hour_chunks))

    daily = bundle.get("daily")
    if isinstance(daily, list) and daily:
        lines.append("- **未来 7 日预报**：")
        for d in daily[:7]:
            day_str = f"  - {d['fx_date']}：白天{d['text_day']} / 夜间{d['text_night']}，{d['temp_min']}~{d['temp_max']}°C，{d['wind_dir_day']} {d['wind_scale_day']}"
            if d.get("pop") is not None:
                day_str += f"，降水概率 {d['pop']}%"
            elif d.get("precip_mm"):
                day_str += f"，降水 {d['precip_mm']}mm"
            if d.get("uv_index") is not None:
                day_str += f"，紫外线 {d['uv_index']}"
            lines.append(day_str)

    indices = bundle.get("indices")
    if isinstance(indices, dict) and indices.get("daily"):
        # Keep the most actionable indices concise
        priority_types = {"3", "5", "1", "2", "8", "9", "6", "15"}  # 穿衣/紫外线/运动/洗车/舒适度/感冒/旅游/交通
        all_idx = indices["daily"]
        selected = [i for i in all_idx if str(i.get("type")) in priority_types]
        if not selected:
            selected = all_idx[:6]
        idx_lines = [
            f"{i.get('name', '')}（{i.get('category', '')}）：{i.get('text', '')}"
            for i in selected[:8]
        ]
        lines.append("- **生活指数**：" + " | ".join(idx_lines))

    astro = bundle.get("astronomy")
    if isinstance(astro, dict) and (astro.get("sunrise") or astro.get("moon_phase")):
        astro_parts = []
        if astro.get("sunrise"):
            astro_parts.append(f"日出 {str(astro['sunrise'])[11:16] or astro['sunrise']}")
        if astro.get("sunset"):
            astro_parts.append(f"日落 {str(astro['sunset'])[11:16] or astro['sunset']}")
        if astro.get("moonrise"):
            astro_parts.append(f"月出 {str(astro['moonrise'])[11:16] or astro['moonrise']}")
        if astro.get("moonset"):
            astro_parts.append(f"月落 {str(astro['moonset'])[11:16] or astro['moonset']}")
        if astro.get("moon_phase"):
            astro_parts.append(f"月相 {astro['moon_phase']}")
        if astro_parts:
            lines.append(f"- **天文信息（{astro.get('date', '')}）**：" + "，".join(astro_parts))

    hist_list = bundle.get("historical") or []
    unavailable_dates: list[str] = []
    unavailable_reason = ""
    for h in hist_list:
        if h.get("unavailable_reason"):
            date_str = str(h.get("date") or "")
            if date_str and date_str not in unavailable_dates:
                unavailable_dates.append(date_str)
            unavailable_reason = str(h["unavailable_reason"])
            continue
        d = h.get("daily")
        if isinstance(d, dict):
            lines.append(
                f"- **历史天气（{h.get('date', '')}）**：最高 {d.get('tempMax')}°C / 最低 {d.get('tempMin')}°C，"
                f"湿度 {d.get('humidity')}%，降水 {d.get('precip')}mm"
            )
    if unavailable_reason:
        dates_label = "、".join(unavailable_dates)
        prefix = f"历史天气（{dates_label}）" if dates_label else "历史天气"
        lines.append(f"- **{prefix}**：暂不可用（{unavailable_reason}）")

    if len(lines) == 1:
        err_msg = "；".join(bundle.get("errors") or ["暂未获取到有效气象数据"])
        lines.append(f"- 气象接口返回异常：{err_msg}")

    return "\n".join(lines)


async def _resolve_default_target(
    config: QWeatherStoredConfig,
    latest_location: LocationSnapshotOut | None,
) -> dict[str, Any] | None:
    if latest_location is not None:
        fallback_name = (
            latest_location.locality
            or latest_location.place_name
            or latest_location.administrative_area
            or ""
        )
        return await qweather_reverse_geocode(
            config,
            latest_location.latitude,
            latest_location.longitude,
            fallback_name=fallback_name,
        )
    if config.default_city:
        return await resolve_qweather_location(config, config.default_city)
    return None


async def fetch_weather_context_for_chat(
    db: AsyncSession,
    user_id: str,
    user_text: str,
    now_local: datetime,
    latest_location: LocationSnapshotOut | None = None,
    recent_messages: list[tuple[str, str]] | None = None,
    last_turn_used_weather: bool = False,
    provider: ProviderSpec | None = None,
    router: LLMRouter = llm_router,
) -> tuple[str, list[dict[str, Any]]]:
    cfg = await get_qweather_stored_config(db, user_id)
    if not cfg.is_enabled or not cfg.is_configured:
        return "", []

    if not is_weather_related_turn(
        user_text,
        recent_messages=recent_messages,
        last_turn_used_weather=last_turn_used_weather,
    ):
        if not is_weather_helpful_planning_turn(user_text):
            return "", []
        try:
            default_loc = await _resolve_default_target(cfg, latest_location)
            if default_loc is None:
                return "", []
            light_modules = {"now", "minutely", "alerts"}
            bundle = await _fetch_weather_bundle_for_location(
                cfg,
                default_loc,
                light_modules,
                now_local=now_local,
            )
            if not any(bundle.get(k) for k in light_modules):
                return "", []
            return _format_single_bundle(bundle), [
                {
                    "location": bundle["location"]["display_name"],
                    "modules": sorted(light_modules),
                }
            ]
        except Exception as exc:
            logger.debug("Lightweight planning weather fetch skipped: %s", exc)
            return "", []

    plan = await plan_weather_query(
        user_text=user_text,
        now_local=now_local,
        recent_messages=recent_messages,
        provider=provider,
        router=router,
    )
    if not plan.needs_weather:
        return "", []

    targets: list[dict[str, Any]] = []
    unresolved_names: list[str] = []

    try:
        if plan.locations:
            resolved_list = await asyncio.gather(
                *(resolve_qweather_location(cfg, name) for name in plan.locations),
                return_exceptions=True,
            )
            for name, res in zip(plan.locations, resolved_list):
                if isinstance(res, QWeatherError) and res.status in (401, 402):
                    raise res
                if isinstance(res, dict):
                    targets.append(res)
                else:
                    unresolved_names.append(name)
        else:
            default_loc = await _resolve_default_target(cfg, latest_location)
            if default_loc is not None:
                targets.append(default_loc)
            else:
                return (
                    "用户已开启和风天气，但本次未指明具体城市，且当前没有上报设备位置或配置默认城市。"
                    "请礼貌询问用户想查哪个城市的天气，或提醒其在「设置 → 应用与集成中心」中开启定位服务或填写默认城市。",
                    [],
                )
    except QWeatherError as exc:
        logger.warning("QWeather auth/quota error for user %s: %s", user_id, exc)
        return (
            f"和风天气查询失败：{exc}。请告知用户检查「应用与集成中心 → 和风天气」中的 API Host 与 API Key / JWT 配置。",
            [],
        )

    if not targets:
        names_str = "、".join(unresolved_names) if unresolved_names else "该地点"
        return f"未能通过和风天气 GeoAPI 找到「{names_str}」对应的城市或景区，请让用户确认地名后重试。", []

    bundles = await asyncio.gather(
        *(
            _fetch_weather_bundle_for_location(
                cfg,
                loc,
                plan.modules,
                now_local=now_local,
                historical_dates=plan.historical_dates,
            )
            for loc in targets
        )
    )

    sections = [_format_single_bundle(b) for b in bundles]
    if unresolved_names:
        sections.append(f"注：未能解析以下地名：{'、'.join(unresolved_names)}。")

    queried_meta = [
        {
            "location": b["location"]["display_name"],
            "modules": sorted(plan.modules),
        }
        for b in bundles
    ]
    return "\n\n".join(sections), queried_meta


async def fetch_weather_context_for_briefing(
    db: AsyncSession,
    user_id: str,
    now_local: datetime,
    latest_location: LocationSnapshotOut | None = None,
) -> str:
    cfg = await get_qweather_stored_config(db, user_id)
    if not cfg.is_enabled or not cfg.is_configured:
        return ""

    try:
        target = await _resolve_default_target(cfg, latest_location)
        if target is None:
            return ""
        bundle = await _fetch_weather_bundle_for_location(
            cfg,
            target,
            modules={"now", "daily", "alerts", "air_quality", "indices", "minutely"},
            now_local=now_local,
        )
        return _format_single_bundle(bundle)
    except Exception as exc:
        logger.warning("Briefing weather fetch failed for user %s: %s", user_id, exc)
        return ""
