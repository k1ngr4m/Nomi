from datetime import datetime
from typing import Any, Literal
import re

from pydantic import BaseModel, Field, field_validator


class HealthResponse(BaseModel):
    status: str = "ok"
    version: str = "0.1.0"
    server_time: datetime


class StreamMessageOut(BaseModel):
    id: str
    role: Literal["user", "assistant", "system", "briefing"]
    content: str
    metadata: dict[str, Any] = Field(default_factory=dict)
    created_at: datetime


class StreamSendRequest(BaseModel):
    content: str = Field(..., min_length=1, max_length=20000)
    provider_id: str | None = None
    client_timezone: str | None = None


class MemoryItemOut(BaseModel):
    id: str
    category: Literal["preference", "fact", "person", "project"]
    content: str
    importance: int = Field(ge=1, le=5)
    source_message_id: str | None = None
    created_at: datetime
    updated_at: datetime


class MemoryCreateRequest(BaseModel):
    category: Literal["preference", "fact", "person", "project"] = "fact"
    content: str = Field(..., min_length=1, max_length=2000)
    importance: int = Field(default=3, ge=1, le=5)


class MemoryUpdateRequest(BaseModel):
    category: Literal["preference", "fact", "person", "project"] | None = None
    content: str | None = Field(default=None, min_length=1, max_length=2000)
    importance: int | None = Field(default=None, ge=1, le=5)


class BriefingOut(BaseModel):
    id: str
    briefing_date: str
    title: str
    summary_markdown: str
    highlights: list[str] = Field(default_factory=list)
    is_read: bool
    generated_at: datetime


class SyncedEventIn(BaseModel):
    external_id: str
    kind: Literal["calendar", "reminder"]
    title: str
    notes: str = ""
    location: str = ""
    start_at: datetime | None = None
    end_at: datetime | None = None
    is_all_day: bool = False
    is_completed: bool = False
    calendar_name: str = ""


class SyncedEventOut(SyncedEventIn):
    id: str
    synced_at: datetime


class CalendarSyncRequest(BaseModel):
    events: list[SyncedEventIn] = Field(default_factory=list)
    replace_missing: bool = False


class CalendarSyncResponse(BaseModel):
    synced_count: int
    total_active: int


class ModelProviderIn(BaseModel):
    name: str = Field(..., min_length=1, max_length=80)
    provider_type: Literal["openai_compatible", "anthropic", "gemini"] = "openai_compatible"
    base_url: str = "https://api.openai.com/v1"
    api_key: str = ""
    chat_model: str = "gpt-4o-mini"
    embedding_model: str = ""
    is_default: bool = True


class ModelProviderOut(BaseModel):
    id: str
    name: str
    provider_type: Literal["openai_compatible", "anthropic", "gemini"]
    base_url: str
    api_key_masked: str
    has_api_key: bool
    chat_model: str
    embedding_model: str
    is_default: bool


class FetchModelsRequest(BaseModel):
    provider_id: str | None = None
    provider_type: Literal["openai_compatible", "anthropic", "gemini"] = "openai_compatible"
    base_url: str = ""
    api_key: str = ""


class FetchModelsResponse(BaseModel):
    models: list[str] = Field(default_factory=list)
    source: Literal["live", "preset"] = "preset"
    error: str | None = None


class UserPreferencesIn(BaseModel):
    user_name: str | None = None
    timezone: str | None = None
    briefing_hour: int | None = Field(default=None, ge=0, le=23)
    briefing_minute: int | None = Field(default=None, ge=0, le=59)
    push_webhook_url: str | None = None


class UserPreferencesOut(BaseModel):
    user_name: str = "朋友"
    timezone: str = "Asia/Shanghai"
    briefing_hour: int = 8
    briefing_minute: int = 0
    push_webhook_url: str = ""


class EmailAccountIn(BaseModel):
    name: str = Field(..., min_length=1, max_length=80)
    email_address: str = Field(..., min_length=3, max_length=160)
    imap_host: str = Field(..., min_length=3, max_length=160)
    imap_port: int = Field(default=993, ge=1, le=65535)
    username: str = ""
    password: str = ""
    use_ssl: bool = True
    folder: str = "INBOX"
    is_enabled: bool = True


class EmailAccountOut(BaseModel):
    id: str
    name: str
    email_address: str
    imap_host: str
    imap_port: int
    username: str
    has_password: bool
    use_ssl: bool
    folder: str
    is_enabled: bool
    last_synced_at: datetime | None = None
    last_error: str = ""


class SyncedEmailOut(BaseModel):
    id: str
    account_id: str
    subject: str
    sender: str
    received_at: datetime | None = None
    snippet: str
    is_unread: bool
    synced_at: datetime


class EmailTestResponse(BaseModel):
    ok: bool
    message: str
    total_messages: int = 0


class EmailSyncResponse(BaseModel):
    synced_accounts: int
    fetched_emails: int
    errors: list[str] = Field(default_factory=list)


class SMSIngestRequest(BaseModel):
    sender: str = ""
    body: str = Field(..., min_length=1, max_length=5000)
    received_at: datetime | None = None
    source: str = "ios_shortcut"


class SyncedSMSOut(BaseModel):
    id: str
    sender: str
    body: str
    received_at: datetime
    source: str
    created_at: datetime


_TRUE_STRINGS = {"true", "1", "yes", "y", "on", "是", "开", "已开", "打开", "开启", "充电中", "已锁", "已上锁"}
_FALSE_STRINGS = {"false", "0", "no", "n", "off", "否", "关", "已关", "关闭", "未充电", "未锁", "未上锁"}


def _lenient_float(value: Any) -> Any:
    """Accept values like "78%", "312 km", "2.4bar", "" from iOS Shortcuts."""
    if value is None or isinstance(value, (int, float)) and not isinstance(value, bool):
        return value
    if isinstance(value, str):
        cleaned = value.strip().replace(",", "")
        if not cleaned:
            return None
        match = re.search(r"-?\d+(?:\.\d+)?", cleaned)
        if match is None:
            raise ValueError(f"无法解析数值：{value!r}")
        return float(match.group(0))
    return value


def _lenient_bool(value: Any) -> Any:
    if value is None or isinstance(value, bool):
        return value
    if isinstance(value, (int, float)):
        return bool(value)
    if isinstance(value, str):
        cleaned = value.strip().lower()
        if not cleaned:
            return None
        if cleaned in _TRUE_STRINGS:
            return True
        if cleaned in _FALSE_STRINGS:
            return False
        raise ValueError(f"无法解析布尔值：{value!r}")
    return value


class VehicleStatusIngestRequest(BaseModel):
    vehicle_name: str = Field(default="我的车", max_length=80)
    battery_percent: float | None = Field(default=None, ge=0, le=100)
    range_km: float | None = Field(default=None, ge=0, le=5000)
    is_charging: bool | None = None
    is_locked: bool | None = None
    doors_open: bool | None = None
    windows_open: bool | None = None
    cabin_temp_c: float | None = Field(default=None, ge=-60, le=90)
    odometer_km: float | None = Field(default=None, ge=0)
    tire_pressure_bar: dict[str, float] = Field(
        default_factory=dict,
        description="各轮胎压（bar），键建议使用 fl/fr/rl/rr",
    )
    latitude: float | None = Field(default=None, ge=-90, le=90)
    longitude: float | None = Field(default=None, ge=-180, le=180)
    location_text: str = Field(default="", max_length=256)
    extra: dict[str, Any] = Field(default_factory=dict)
    reported_at: datetime | None = None
    source: str = Field(default="ios_shortcut", max_length=40)

    @field_validator(
        "battery_percent",
        "range_km",
        "cabin_temp_c",
        "odometer_km",
        "latitude",
        "longitude",
        mode="before",
    )
    @classmethod
    def _parse_float(cls, v: Any) -> Any:
        return _lenient_float(v)

    @field_validator("is_charging", "is_locked", "doors_open", "windows_open", mode="before")
    @classmethod
    def _parse_bool(cls, v: Any) -> Any:
        return _lenient_bool(v)

    @field_validator("tire_pressure_bar", mode="before")
    @classmethod
    def _parse_tires(cls, v: Any) -> Any:
        if v is None or v == "":
            return {}
        if isinstance(v, dict):
            parsed: dict[str, float] = {}
            for key, raw in v.items():
                num = _lenient_float(raw)
                if num is not None:
                    parsed[str(key).strip().lower()[:8]] = float(num)
            return parsed
        return v


class VehicleSnapshotOut(BaseModel):
    id: str
    vehicle_name: str
    battery_percent: float | None
    range_km: float | None
    is_charging: bool | None
    is_locked: bool | None
    doors_open: bool | None
    windows_open: bool | None
    cabin_temp_c: float | None
    odometer_km: float | None
    tire_pressure_bar: dict[str, float]
    latitude: float | None
    longitude: float | None
    location_text: str
    extra: dict[str, Any]
    alerts: list[str]
    source: str
    reported_at: datetime
    created_at: datetime
