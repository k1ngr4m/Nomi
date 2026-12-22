from datetime import datetime
from typing import Any, Literal
import re

from pydantic import BaseModel, Field, field_validator, model_validator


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


class StreamAttachmentIn(BaseModel):
    kind: Literal["image", "file"] = "file"
    filename: str = Field(..., min_length=1, max_length=255)
    mime_type: str = Field(default="application/octet-stream", max_length=120)
    data_base64: str = Field(default="", max_length=15_000_000)
    text_content: str | None = Field(default=None, max_length=100_000)
    size_bytes: int = Field(default=0, ge=0)


class StreamSendRequest(BaseModel):
    content: str = Field(default="", max_length=20000)
    attachments: list[StreamAttachmentIn] = Field(default_factory=list, max_length=5)
    provider_id: str | None = None
    client_timezone: str | None = None

    @model_validator(mode="after")
    def _validate_content_or_attachments(self) -> "StreamSendRequest":
        if not self.content.strip() and not self.attachments:
            raise ValueError("content or attachments must be provided")
        return self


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


def _lenient_float(value: Any) -> Any:
    """Accept numeric strings with units or empty strings from iOS Shortcuts."""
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


class LocationUpdateRequest(BaseModel):
    latitude: float = Field(..., ge=-90, le=90)
    longitude: float = Field(..., ge=-180, le=180)
    horizontal_accuracy: float | None = Field(default=None, ge=0)
    altitude: float | None = None
    place_name: str = Field(default="", max_length=160)
    locality: str = Field(default="", max_length=120)
    administrative_area: str = Field(default="", max_length=120)
    country: str = Field(default="", max_length=120)
    formatted_address: str = Field(default="", max_length=320)
    device_name: str = Field(default="", max_length=120)
    source: str = Field(default="apple_app", max_length=40)
    recorded_at: datetime | None = None

    @field_validator("latitude", "longitude", "horizontal_accuracy", "altitude", mode="before")
    @classmethod
    def _parse_location_float(cls, v: Any) -> Any:
        return _lenient_float(v)


class LocationSnapshotOut(BaseModel):
    id: str
    latitude: float
    longitude: float
    horizontal_accuracy: float | None
    altitude: float | None
    place_name: str
    locality: str
    administrative_area: str
    country: str
    formatted_address: str
    device_name: str
    source: str
    recorded_at: datetime
    created_at: datetime


class UserOut(BaseModel):
    id: str
    email: str | None = None
    username: str | None = None
    display_name: str
    is_admin: bool
    has_password: bool
    has_apple_linked: bool
    shortcut_token: str
    created_at: datetime


class AuthResponse(BaseModel):
    access_token: str
    token_type: str = "bearer"
    expires_at: datetime
    user: UserOut


class RegisterRequest(BaseModel):
    email: str | None = Field(default=None, max_length=160)
    username: str | None = Field(default=None, max_length=64)
    password: str = Field(..., min_length=6, max_length=128)
    display_name: str = Field(default="", max_length=80)
    device_name: str = Field(default="", max_length=120)


class LoginRequest(BaseModel):
    identifier: str = Field(..., min_length=1, max_length=160)
    password: str = Field(..., min_length=1, max_length=128)
    device_name: str = Field(default="", max_length=120)


class AppleAuthRequest(BaseModel):
    identity_token: str = Field(..., min_length=10)
    full_name: str = Field(default="", max_length=80)
    email: str | None = Field(default=None, max_length=160)
    device_name: str = Field(default="", max_length=120)


class ChangePasswordRequest(BaseModel):
    current_password: str = Field(default="", max_length=128)
    new_password: str = Field(..., min_length=6, max_length=128)


class ShortcutTokenResponse(BaseModel):
    shortcut_token: str
