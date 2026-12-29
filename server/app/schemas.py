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
    explicit_skill_slugs: list[str] = Field(default_factory=list, max_length=2)
    reply_to_message_id: str | None = Field(default=None, max_length=64)

    @model_validator(mode="after")
    def _validate_content_or_attachments(self) -> "StreamSendRequest":
        if not self.content.strip() and not self.attachments:
            raise ValueError("content or attachments must be provided")
        return self


class StreamMessageDeleteResponse(BaseModel):
    deleted: bool = True
    id: str


MemoryCategoryLiteral = Literal[
    "work",
    "life",
    "preference",
    "interest",
    "health",
    "person",
    "project",
    "fact",
]


class MemoryFolderOut(BaseModel):
    id: str
    name: str
    icon: str = "folder"
    item_count: int = 0
    created_at: datetime
    updated_at: datetime


class MemoryFolderCreateRequest(BaseModel):
    name: str = Field(..., min_length=1, max_length=60)
    icon: str = Field(default="folder", max_length=40)


class MemoryFolderUpdateRequest(BaseModel):
    name: str | None = Field(default=None, min_length=1, max_length=60)
    icon: str | None = Field(default=None, max_length=40)


MemoryKindLiteral = Literal["profile", "source_doc", "note"]


class MemoryItemOut(BaseModel):
    id: str
    category: MemoryCategoryLiteral
    folder_id: str | None = None
    folder_name: str | None = None
    title: str = ""
    content: str
    importance: int = Field(ge=1, le=5)
    source_message_id: str | None = None
    memory_kind: MemoryKindLiteral = "note"
    doc_slug: str | None = None
    source_tags: list[str] = Field(default_factory=list)
    last_synthesized_at: datetime | None = None
    created_at: datetime
    updated_at: datetime


class MemorySynthesisRequest(BaseModel):
    scope: str = Field(default="all", max_length=80)  # "all" | "profile" | "<doc_slug>"
    force: bool = True


class MemorySynthesisSourceStatus(BaseModel):
    doc_slug: str
    title: str
    has_data: bool = False
    exists: bool = False
    last_synthesized_at: datetime | None = None


class MemorySynthesisStatusOut(BaseModel):
    is_running: bool = False
    last_run_at: datetime | None = None
    sources: list[MemorySynthesisSourceStatus] = Field(default_factory=list)


class MemorySynthesisResponse(BaseModel):
    updated_count: int = 0
    skipped_count: int = 0
    generated_slugs: list[str] = Field(default_factory=list)
    memories: list[MemoryItemOut] = Field(default_factory=list)
    synthesized_at: datetime


class MemoryCreateRequest(BaseModel):
    category: MemoryCategoryLiteral = "fact"
    folder_id: str | None = None
    title: str = Field(default="", max_length=160)
    content: str = Field(..., min_length=1, max_length=20000)
    importance: int = Field(default=3, ge=1, le=5)


class MemoryUpdateRequest(BaseModel):
    category: MemoryCategoryLiteral | None = None
    folder_id: str | None = None
    clear_folder: bool = False
    title: str | None = Field(default=None, max_length=160)
    content: str | None = Field(default=None, min_length=1, max_length=20000)
    importance: int | None = Field(default=None, ge=1, le=5)


BriefingPeriodLiteral = Literal["morning", "evening"]
BriefingCardBlockTone = Literal["warning", "neutral", "action", "highlight", "info"]
BriefingCardAccent = Literal["teal", "blue", "amber", "coral", "indigo", "green"]
BriefingCardActionType = Literal[
    "none",
    "ask_nomi",
    "sync_calendar",
    "open_memories",
    "open_health",
    "open_settings",
]


class BriefingCardBlock(BaseModel):
    tone: BriefingCardBlockTone = "neutral"
    icon: str = "info.circle"
    label: str = ""
    content: str = ""


class BriefingCard(BaseModel):
    id: str
    category: str = ""
    badge: str = ""
    icon: str = "sparkles"
    accent: BriefingCardAccent = "teal"
    title: str
    summary: str = ""
    blocks: list[BriefingCardBlock] = Field(default_factory=list)
    primary_action_label: str = ""
    primary_action_type: BriefingCardActionType = "none"
    primary_action_prompt: str = ""
    ask_prompt: str = ""


class BriefingOut(BaseModel):
    id: str
    briefing_date: str
    period: BriefingPeriodLiteral = "morning"
    title: str
    summary_markdown: str
    highlights: list[str] = Field(default_factory=list)
    cards: list[BriefingCard] = Field(default_factory=list)
    is_read: bool
    generated_at: datetime


class DayBriefingsOut(BaseModel):
    date: str
    morning: BriefingOut | None = None
    evening: BriefingOut | None = None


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


class CalendarListMetaIn(BaseModel):
    title: str = Field(default="", max_length=120)
    is_writable: bool = True
    source_title: str = Field(default="", max_length=120)
    calendar_type: str = Field(default="", max_length=40)


class ReminderListMetaIn(BaseModel):
    title: str = Field(default="", max_length=120)
    incomplete_count: int = 0
    completed_count: int = 0


class CompletedReminderSampleIn(BaseModel):
    title: str = Field(default="", max_length=256)
    list_name: str = Field(default="", max_length=120)
    completed_at: datetime | None = None
    created_at: datetime | None = None
    notes: str = Field(default="", max_length=300)


class CalendarStructureMetaIn(BaseModel):
    device_name: str = Field(default="", max_length=120)
    window_start: str = Field(default="", max_length=32)
    window_end: str = Field(default="", max_length=32)
    total_events_in_window: int = 0
    events_with_attendees: int = 0
    calendar_lists: list[CalendarListMetaIn] = Field(default_factory=list)
    reminder_lists: list[ReminderListMetaIn] = Field(default_factory=list)
    completed_reminders: list[CompletedReminderSampleIn] = Field(default_factory=list)


class CalendarSyncRequest(BaseModel):
    events: list[SyncedEventIn] = Field(default_factory=list)
    replace_missing: bool = False
    metadata: CalendarStructureMetaIn | None = None


class CalendarSyncResponse(BaseModel):
    synced_count: int
    total_active: int
    created_count: int = 0
    updated_count: int = 0
    deleted_count: int = 0
    changed_count: int = 0
    calendar_changed_count: int = 0
    reminder_changed_count: int = 0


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
    evening_briefing_hour: int | None = Field(default=None, ge=0, le=23)
    evening_briefing_minute: int | None = Field(default=None, ge=0, le=59)
    morning_briefing_enabled: bool | None = None
    evening_briefing_enabled: bool | None = None
    briefing_preferences_prompt: str | None = Field(default=None, max_length=600)
    push_webhook_url: str | None = None


class UserPreferencesOut(BaseModel):
    user_name: str = "朋友"
    timezone: str = "Asia/Shanghai"
    briefing_hour: int = 8
    briefing_minute: int = 0
    evening_briefing_hour: int = 21
    evening_briefing_minute: int = 0
    morning_briefing_enabled: bool = True
    evening_briefing_enabled: bool = True
    briefing_preferences_prompt: str = ""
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
    device_id: str = Field(default="", max_length=80)
    device_type: str = Field(default="", max_length=24)
    model_name: str = Field(default="", max_length=120)
    os_name: str = Field(default="", max_length=32)
    os_version: str = Field(default="", max_length=32)


class LoginRequest(BaseModel):
    identifier: str = Field(..., min_length=1, max_length=160)
    password: str = Field(..., min_length=1, max_length=128)
    device_name: str = Field(default="", max_length=120)
    device_id: str = Field(default="", max_length=80)
    device_type: str = Field(default="", max_length=24)
    model_name: str = Field(default="", max_length=120)
    os_name: str = Field(default="", max_length=32)
    os_version: str = Field(default="", max_length=32)


class AppleAuthRequest(BaseModel):
    identity_token: str = Field(..., min_length=10)
    full_name: str = Field(default="", max_length=80)
    email: str | None = Field(default=None, max_length=160)
    device_name: str = Field(default="", max_length=120)
    device_id: str = Field(default="", max_length=80)
    device_type: str = Field(default="", max_length=24)
    model_name: str = Field(default="", max_length=120)
    os_name: str = Field(default="", max_length=32)
    os_version: str = Field(default="", max_length=32)


class ChangePasswordRequest(BaseModel):
    current_password: str = Field(default="", max_length=128)
    new_password: str = Field(..., min_length=6, max_length=128)


class ShortcutTokenResponse(BaseModel):
    shortcut_token: str


class QWeatherConfigIn(BaseModel):
    is_enabled: bool | None = None
    api_host: str | None = Field(default=None, max_length=200)
    api_key: str | None = Field(default=None, max_length=2000)
    default_city: str | None = Field(default=None, max_length=120)


class QWeatherConfigOut(BaseModel):
    is_enabled: bool = False
    api_host: str = ""
    api_key_masked: str = ""
    has_api_key: bool = False
    auth_mode: Literal["none", "api_key", "jwt"] = "none"
    default_city: str = ""
    is_configured: bool = False


class QWeatherTestRequest(BaseModel):
    api_host: str = Field(default="", max_length=200)
    api_key: str = Field(default="", max_length=2000)


class QWeatherTestResponse(BaseModel):
    ok: bool
    message: str
    sample_city: str = ""
    auth_mode: Literal["none", "api_key", "jwt"] = "none"


class TencentDocsConfigOut(BaseModel):
    is_connected: bool = False
    is_enabled: bool = False
    has_token: bool = False
    server_name: str = ""
    tool_count: int = 0
    tool_names: list[str] = Field(default_factory=list)
    connected_at: datetime | None = None
    last_verified_at: datetime | None = None
    last_error: str = ""
    auth_url: str = "https://docs.qq.com/scenario/open-claw.html?nlc=1"


class TencentDocsConnectRequest(BaseModel):
    token: str = Field(..., min_length=1, max_length=4000)


class TencentDocsConnectResponse(BaseModel):
    ok: bool
    message: str
    config: TencentDocsConfigOut


class TencentDocsConfigUpdateIn(BaseModel):
    is_enabled: bool | None = None


class TencentDocsTestRequest(BaseModel):
    token: str = Field(default="", max_length=4000)


class TencentDocsTestResponse(BaseModel):
    ok: bool
    message: str
    server_name: str = ""
    tool_count: int = 0
    tool_names: list[str] = Field(default_factory=list)


class TencentMapConfigOut(BaseModel):
    is_connected: bool = False
    is_enabled: bool = False
    has_key: bool = False
    server_name: str = ""
    tool_count: int = 0
    tool_names: list[str] = Field(default_factory=list)
    connected_at: datetime | None = None
    last_verified_at: datetime | None = None
    last_error: str = ""
    guide_url: str = "https://lbs.qq.com/service/webService/webServiceGuide/webServiceOverview"
    quick_key_url: str = "https://lbs.qq.com/dev/console/key/add"
    faq_url: str = "https://lbs.qq.com/faq/accountQuota/faqKey"
    console_url: str = "https://lbs.qq.com/dev/console/application/mine"


class TencentMapConnectRequest(BaseModel):
    api_key: str = Field(..., min_length=1, max_length=500)


class TencentMapConnectResponse(BaseModel):
    ok: bool
    message: str
    config: TencentMapConfigOut


class TencentMapConfigUpdateIn(BaseModel):
    is_enabled: bool | None = None


class TencentMapTestRequest(BaseModel):
    api_key: str = Field(default="", max_length=500)


class TencentMapTestResponse(BaseModel):
    ok: bool
    message: str
    server_name: str = ""
    tool_count: int = 0
    tool_names: list[str] = Field(default_factory=list)


class McDonaldsConfigOut(BaseModel):
    is_connected: bool = False
    is_enabled: bool = False
    has_token: bool = False
    server_name: str = ""
    tool_count: int = 0
    tool_names: list[str] = Field(default_factory=list)
    connected_at: datetime | None = None
    last_verified_at: datetime | None = None
    last_error: str = ""
    auth_url: str = "https://open.mcd.cn/mcp"
    doc_url: str = "https://open.mcd.cn/mcp/doc"


class McDonaldsConnectRequest(BaseModel):
    token: str = Field(..., min_length=1, max_length=4000)


class McDonaldsConnectResponse(BaseModel):
    ok: bool
    message: str
    config: McDonaldsConfigOut


class McDonaldsConfigUpdateIn(BaseModel):
    is_enabled: bool | None = None


class McDonaldsTestRequest(BaseModel):
    token: str = Field(default="", max_length=4000)


class McDonaldsTestResponse(BaseModel):
    ok: bool
    message: str
    server_name: str = ""
    tool_count: int = 0
    tool_names: list[str] = Field(default_factory=list)


class SfExpressParcelOut(BaseModel):
    waybill_no: str
    label: str = ""
    status_text: str = "暂无轨迹"
    last_opcode: str = ""
    last_remark: str = ""
    last_accept_address: str = ""
    last_accept_time: str = ""
    promise_time: str = ""
    is_delivered: bool = False
    last_queried_at: datetime | None = None
    updated_at: datetime | None = None


class SfExpressEnvProfileOut(BaseModel):
    environment: Literal["production", "sandbox"]
    is_connected: bool = False
    has_check_word: bool = False
    partner_id: str = ""
    default_check_phone: str = ""
    has_monthly_card: bool = False
    monthly_card_masked: str = ""
    connected_at: datetime | None = None
    last_verified_at: datetime | None = None
    last_error: str = ""


class SfExpressConfigOut(BaseModel):
    is_connected: bool = False
    is_enabled: bool = False
    has_check_word: bool = False
    partner_id: str = ""
    environment: Literal["production", "sandbox"] = "production"
    default_check_phone: str = ""
    has_monthly_card: bool = False
    monthly_card_masked: str = ""
    tracked_parcel_count: int = 0
    active_parcel_count: int = 0
    connected_at: datetime | None = None
    last_verified_at: datetime | None = None
    last_error: str = ""
    profiles: dict[Literal["production", "sandbox"], SfExpressEnvProfileOut] = Field(
        default_factory=dict
    )
    console_url: str = "https://open.sf-express.com/"
    doc_url: str = "https://open.sf-express.com/developSupport/734349"


class SfExpressConnectRequest(BaseModel):
    partner_id: str = Field(..., min_length=1, max_length=120)
    check_word: str = Field(default="", max_length=256)
    environment: Literal["production", "sandbox"] = "production"
    default_check_phone: str = Field(default="", max_length=120)
    monthly_card: str = Field(default="", max_length=64)


class SfExpressConnectResponse(BaseModel):
    ok: bool
    message: str
    config: SfExpressConfigOut


class SfExpressConfigUpdateIn(BaseModel):
    is_enabled: bool | None = None
    environment: Literal["production", "sandbox"] | None = None
    default_check_phone: str | None = Field(default=None, max_length=120)
    monthly_card: str | None = Field(default=None, max_length=64)


class SfExpressTestRequest(BaseModel):
    partner_id: str = Field(default="", max_length=120)
    check_word: str = Field(default="", max_length=256)
    environment: Literal["production", "sandbox"] | None = None


class SfExpressTestResponse(BaseModel):
    ok: bool
    message: str
    environment: Literal["production", "sandbox"] = "production"
    auth_mode: str = "oauth2"


class SfExpressParcelListResponse(BaseModel):
    parcels: list[SfExpressParcelOut] = Field(default_factory=list)


class SfExpressParcelRefreshResponse(BaseModel):
    ok: bool
    message: str
    refreshed_count: int = 0
    parcels: list[SfExpressParcelOut] = Field(default_factory=list)


class BaiduNetdiskConfigOut(BaseModel):
    is_connected: bool = False
    is_enabled: bool = False
    has_token: bool = False
    server_name: str = ""
    tool_count: int = 0
    tool_names: list[str] = Field(default_factory=list)
    connected_at: datetime | None = None
    last_verified_at: datetime | None = None
    last_error: str = ""
    auth_url: str = (
        "https://openapi.baidu.com/oauth/2.0/authorize"
        "?response_type=token&client_id=QHOuRXiepJBMjtk0esLhrPoNlQyYd0mF"
        "&redirect_uri=oob&scope=basic,netdisk"
    )
    revoke_url: str = "https://passport.baidu.com/v6/appAuthority"


class BaiduNetdiskConnectRequest(BaseModel):
    token: str = Field(..., min_length=1, max_length=4000)


class BaiduNetdiskConnectResponse(BaseModel):
    ok: bool
    message: str
    config: BaiduNetdiskConfigOut


class BaiduNetdiskConfigUpdateIn(BaseModel):
    is_enabled: bool | None = None


class BaiduNetdiskTestRequest(BaseModel):
    token: str = Field(default="", max_length=4000)


class BaiduNetdiskTestResponse(BaseModel):
    ok: bool
    message: str
    server_name: str = ""
    tool_count: int = 0
    tool_names: list[str] = Field(default_factory=list)


MusicPlatformLiteral = Literal["netease", "tencent", "kugou", "kuwo"]


class MusicPlatformConfigOut(BaseModel):
    platform: MusicPlatformLiteral
    display_name: str
    is_connected: bool = False
    is_enabled: bool = False
    has_cookie: bool = False
    tool_count: int = 8
    tool_names: list[str] = Field(default_factory=list)
    connected_at: datetime | None = None
    last_verified_at: datetime | None = None
    last_error: str = ""
    web_url: str = ""


class MusicConnectorsStateOut(BaseModel):
    platforms: dict[str, MusicPlatformConfigOut] = Field(default_factory=dict)


class MusicPlatformConnectRequest(BaseModel):
    cookie: str = Field(default="", max_length=16000)


class MusicPlatformConnectResponse(BaseModel):
    ok: bool
    message: str
    config: MusicPlatformConfigOut


class MusicPlatformConfigUpdateIn(BaseModel):
    is_enabled: bool | None = None
    clear_cookie: bool = False


class MusicPlatformTestRequest(BaseModel):
    cookie: str = Field(default="", max_length=16000)


class MusicPlatformTestResponse(BaseModel):
    ok: bool
    message: str
    has_cookie: bool = False
    sample_count: int = 0


class MusicTrackCardOut(BaseModel):
    id: str
    platform: MusicPlatformLiteral
    platform_name: str
    song_id: str
    name: str
    artist: str = ""
    album: str = ""
    pic_id: str = ""
    url_id: str = ""
    lyric_id: str = ""
    cover_url: str = ""


class MusicPlaybackResolveRequest(BaseModel):
    platform: MusicPlatformLiteral
    song_id: str = Field(..., min_length=1, max_length=128)
    url_id: str = Field(default="", max_length=128)
    pic_id: str = Field(default="", max_length=256)
    lyric_id: str = Field(default="", max_length=128)
    br: int = Field(default=320, ge=24, le=999)
    include_lyric: bool = True


class MusicPlaybackResolveResponse(BaseModel):
    ok: bool
    platform: MusicPlatformLiteral
    song_id: str
    play_url: str = ""
    br: int = -1
    size: int = 0
    headers: dict[str, str] = Field(default_factory=dict)
    cover_url: str = ""
    lyric: str = ""
    tlyric: str = ""
    message: str = ""


class MusicLyricResponse(BaseModel):
    ok: bool
    platform: MusicPlatformLiteral
    lyric_id: str
    lyric: str = ""
    tlyric: str = ""
    message: str = ""


class WeComConfigOut(BaseModel):
    is_connected: bool = False
    is_enabled: bool = False
    has_credentials: bool = False
    bot_id_masked: str = ""
    bind_source: Literal["none", "qrcode", "manual"] = "none"
    service_count: int = 0
    service_names: list[str] = Field(default_factory=list)
    connected_at: datetime | None = None
    last_verified_at: datetime | None = None
    last_error: str = ""


class WeComQrStartResponse(BaseModel):
    ok: bool
    scode: str = ""
    auth_url: str = ""
    page_url: str = ""
    expires_in_seconds: int = 300
    message: str = ""


class WeComQrPollResponse(BaseModel):
    status: Literal["pending", "success", "expired", "error"]
    message: str = ""
    config: WeComConfigOut | None = None


class WeComManualConnectRequest(BaseModel):
    bot_id: str = Field(..., min_length=1, max_length=256)
    secret: str = Field(..., min_length=1, max_length=512)


class WeComConnectResponse(BaseModel):
    ok: bool
    message: str
    config: WeComConfigOut


class WeComConfigUpdateIn(BaseModel):
    is_enabled: bool | None = None


class WeComTestResponse(BaseModel):
    ok: bool
    message: str
    service_count: int = 0
    service_names: list[str] = Field(default_factory=list)


class AppleHealthProfile(BaseModel):
    biological_sex: str = ""
    age: int | None = None
    blood_type: str = ""
    height_cm: float | None = None
    latest_weight_kg: float | None = None
    latest_bmi: float | None = None
    latest_body_fat_pct: float | None = None


class AppleHealthDailySummary(BaseModel):
    date: str = Field(..., min_length=8, max_length=10)  # YYYY-MM-DD
    steps: int | None = None
    active_energy_kcal: float | None = None
    basal_energy_kcal: float | None = None
    exercise_minutes: float | None = None
    stand_minutes: float | None = None
    stand_hours: int | None = None
    move_goal_kcal: float | None = None
    exercise_goal_min: float | None = None
    stand_goal_hours: int | None = None
    distance_km: float | None = None
    cycling_km: float | None = None
    swimming_km: float | None = None
    flights_climbed: int | None = None
    sleep_hours: float | None = None
    sleep_deep_hours: float | None = None
    sleep_core_hours: float | None = None
    sleep_rem_hours: float | None = None
    sleep_awake_hours: float | None = None
    sleep_in_bed_hours: float | None = None
    mindful_minutes: float | None = None
    heart_rate_avg: float | None = None
    heart_rate_min: float | None = None
    heart_rate_max: float | None = None
    resting_heart_rate: float | None = None
    walking_heart_rate_avg: float | None = None
    hrv_ms: float | None = None
    spo2_pct: float | None = None
    respiratory_rate: float | None = None
    body_temp_c: float | None = None
    wrist_temp_c: float | None = None
    blood_pressure_systolic: float | None = None
    blood_pressure_diastolic: float | None = None
    blood_glucose_mmol: float | None = None
    water_ml: float | None = None
    dietary_energy_kcal: float | None = None
    protein_g: float | None = None
    carbs_g: float | None = None
    fat_g: float | None = None
    caffeine_mg: float | None = None
    daylight_minutes: float | None = None
    headphone_audio_db: float | None = None
    env_audio_db: float | None = None
    vo2_max: float | None = None
    extra_metrics: dict[str, str] = Field(default_factory=dict)


class AppleHealthMetricItem(BaseModel):
    key: str = Field(..., min_length=1, max_length=64)
    label: str = Field(..., min_length=1, max_length=80)
    category: str = Field(default="other", max_length=40)
    value_text: str = Field(..., min_length=1, max_length=80)
    recorded_at: datetime | None = None


class AppleHealthWorkout(BaseModel):
    activity_type: str = Field(..., min_length=1, max_length=80)
    start_at: datetime
    end_at: datetime
    duration_minutes: float = Field(ge=0)
    energy_kcal: float | None = None
    distance_km: float | None = None
    source_name: str = ""


class AppleHealthConfigIn(BaseModel):
    is_enabled: bool


class AppleHealthSyncRequest(BaseModel):
    device_name: str = Field(default="", max_length=120)
    timezone: str = Field(default="Asia/Shanghai", max_length=64)
    synced_at: datetime | None = None
    profile: AppleHealthProfile = Field(default_factory=AppleHealthProfile)
    daily_summaries: list[AppleHealthDailySummary] = Field(default_factory=list, max_length=31)
    latest_metrics: list[AppleHealthMetricItem] = Field(default_factory=list, max_length=80)
    recent_workouts: list[AppleHealthWorkout] = Field(default_factory=list, max_length=60)


class AppleHealthStateOut(BaseModel):
    is_enabled: bool = False
    has_data: bool = False
    synced_at: datetime | None = None
    device_name: str = ""
    days_covered: int = 0
    profile: AppleHealthProfile = Field(default_factory=AppleHealthProfile)
    today: AppleHealthDailySummary | None = None
    daily_summaries: list[AppleHealthDailySummary] = Field(default_factory=list)
    latest_metrics: list[AppleHealthMetricItem] = Field(default_factory=list)
    recent_workouts: list[AppleHealthWorkout] = Field(default_factory=list)


class AppleHealthWeeklyReportOut(BaseModel):
    week_key: str
    start_date: str
    end_date: str
    title: str
    preview: str
    summary_markdown: str
    highlights: list[str] = Field(default_factory=list)
    is_ai_generated: bool = False
    generated_at: datetime


class PhotoAlbumSummary(BaseModel):
    id: str = ""
    title: str
    asset_count: int = 0
    album_type: str = "user"


class PhotosSyncRequest(BaseModel):
    device_id: str = Field(default="", max_length=80)
    device_name: str = Field(default="", max_length=120)
    os_version: str = Field(default="", max_length=32)
    authorization_scope: Literal["full", "limited"] = "full"
    total_photos: int = Field(default=0, ge=0)
    total_videos: int = Field(default=0, ge=0)
    favorites_count: int = Field(default=0, ge=0)
    screenshots_count: int = Field(default=0, ge=0)
    albums: list[PhotoAlbumSummary] = Field(default_factory=list)
    earliest_date: datetime | None = None
    latest_date: datetime | None = None
    synced_at: datetime | None = None


class PhotosConfigIn(BaseModel):
    is_enabled: bool


class PhotosStateOut(BaseModel):
    is_enabled: bool = False
    has_data: bool = False
    authorization_scope: Literal["none", "full", "limited"] = "none"
    device_id: str = ""
    device_name: str = ""
    os_version: str = ""
    total_photos: int = 0
    total_videos: int = 0
    favorites_count: int = 0
    screenshots_count: int = 0
    albums: list[PhotoAlbumSummary] = Field(default_factory=list)
    earliest_date: datetime | None = None
    latest_date: datetime | None = None
    synced_at: datetime | None = None


DevicePermissionKey = Literal["location", "apple_health", "photos", "calendar", "reminders"]
DeviceSystemAuthStatus = Literal[
    "authorized", "denied", "not_determined", "restricted", "unsupported"
]
DeviceTypeLiteral = Literal["iphone", "mac"]


class DevicePermissionReportIn(BaseModel):
    key: DevicePermissionKey
    system_status: DeviceSystemAuthStatus = "not_determined"
    last_uploaded_at: datetime | None = None


class DevicePermissionPatchIn(BaseModel):
    key: DevicePermissionKey
    sharing_enabled: bool | None = None
    system_status: DeviceSystemAuthStatus | None = None
    last_uploaded_at: datetime | None = None


class DevicePermissionOut(BaseModel):
    key: DevicePermissionKey
    system_status: DeviceSystemAuthStatus = "not_determined"
    sharing_enabled: bool = False
    last_uploaded_at: datetime | None = None


class DeviceHeartbeatRequest(BaseModel):
    device_id: str = Field(..., min_length=1, max_length=80)
    device_name: str = Field(default="", max_length=120)
    device_type: DeviceTypeLiteral
    model_name: str = Field(default="", max_length=120)
    os_name: str = Field(default="", max_length=32)
    os_version: str = Field(default="", max_length=32)
    permissions: list[DevicePermissionReportIn] = Field(default_factory=list)


class DevicePermissionsUpdateRequest(BaseModel):
    permissions: list[DevicePermissionPatchIn] = Field(default_factory=list)


class DeviceOut(BaseModel):
    device_id: str
    device_name: str
    device_type: DeviceTypeLiteral
    model_name: str = ""
    os_name: str = ""
    os_version: str = ""
    is_current: bool = False
    is_online: bool = False
    is_logged_in: bool = True
    last_seen_at: datetime | None = None
    permissions: list[DevicePermissionOut] = Field(default_factory=list)
    created_at: datetime
    updated_at: datetime


class ICostBookItem(BaseModel):
    p_key: str = ""
    title: str = "默认账本"
    currency: str = "CNY"
    is_archived: bool = False
    record_count: int = 0


class ICostAccountItem(BaseModel):
    p_key: str = ""
    account_name: str = ""
    classify_name: str = ""
    price: str = "0"
    currency: str = "CNY"
    is_hidden: bool = False
    is_archived: bool = False
    is_no_count: bool = False
    record_count: int = 0


class ICostCategoryItem(BaseModel):
    p_key: str = ""
    title: str = ""
    record_type: str = "expense"
    parent_title: str = ""
    book_id: str = ""


class ICostBudgetItem(BaseModel):
    p_key: str = ""
    title: str = ""
    amount: str = "0"
    period: str = "month"
    book_pkey: str = ""
    category_pkey: str = ""


class ICostRecordIn(BaseModel):
    p_key: str = Field(..., min_length=1, max_length=128)
    record_type: str = Field(default="expense", max_length=24)
    price: str = Field(default="0", max_length=40)
    currency: str = Field(default="CNY", max_length=16)
    category_pkey: str = Field(default="", max_length=128)
    category_title: str = Field(default="", max_length=120)
    parent_category_title: str = Field(default="", max_length=120)
    remark: str = ""
    account_id: str = Field(default="", max_length=128)
    account_name: str = Field(default="", max_length=120)
    from_account_name: str = Field(default="", max_length=120)
    to_account_name: str = Field(default="", max_length=120)
    book_pkey: str = Field(default="", max_length=128)
    book_title: str = Field(default="默认账本", max_length=120)
    tags: list[str] = Field(default_factory=list)
    timestamp_ms: int = 0
    claim_status: int = 0
    no_count: bool = False
    no_budget: bool = False
    discount_price: str = Field(default="0", max_length=40)
    refund_price: str = Field(default="0", max_length=40)
    fee_price: str = Field(default="0", max_length=40)


class ICostRecordOut(BaseModel):
    p_key: str
    record_type: str
    price: str
    currency: str = "CNY"
    category_title: str = ""
    remark: str = ""
    account_name: str = ""
    book_title: str = "默认账本"
    tags: list[str] = Field(default_factory=list)
    occurred_at: datetime


class ICostCategorySummary(BaseModel):
    category_title: str
    total_amount: str
    record_count: int = 0
    share_pct: float = 0.0


class ICostConfigIn(BaseModel):
    is_enabled: bool


class ICostSyncRequest(BaseModel):
    device_name: str = Field(default="", max_length=120)
    icost_version: str = Field(default="", max_length=64)
    db_mtime_ms: int = 0
    db_size_bytes: int = 0
    timezone: str = Field(default="Asia/Shanghai", max_length=64)
    synced_at: datetime | None = None
    books: list[ICostBookItem] = Field(default_factory=list)
    accounts: list[ICostAccountItem] = Field(default_factory=list)
    categories: list[ICostCategoryItem] = Field(default_factory=list)
    budgets: list[ICostBudgetItem] = Field(default_factory=list)
    records: list[ICostRecordIn] = Field(default_factory=list)


class ICostSyncNoopRequest(BaseModel):
    device_name: str = Field(default="", max_length=120)
    icost_version: str = Field(default="", max_length=64)
    db_mtime_ms: int = 0
    db_size_bytes: int = 0


class ICostSyncSignalOut(BaseModel):
    sync_requested: bool = False
    reason: str = ""
    requested_at: datetime | None = None
    server_time: datetime


class ICostStateOut(BaseModel):
    is_enabled: bool = False
    has_data: bool = False
    agent_online: bool = False
    synced_at: datetime | None = None
    last_checked_at: datetime | None = None
    device_name: str = ""
    icost_version: str = ""
    record_count: int = 0
    book_count: int = 0
    account_count: int = 0
    category_count: int = 0
    date_range_start: str = ""
    date_range_end: str = ""
    current_month_label: str = ""
    current_month_expense: str = "0.00"
    current_month_income: str = "0.00"
    last_month_expense: str = "0.00"
    last_month_income: str = "0.00"
    net_assets: str = "0.00"
    books: list[ICostBookItem] = Field(default_factory=list)
    top_categories_current_month: list[ICostCategorySummary] = Field(default_factory=list)
    recent_records: list[ICostRecordOut] = Field(default_factory=list)
    sync_token: str = ""


# ---------------------------------------------------------------------------
# Skills & Generated Artifacts
# ---------------------------------------------------------------------------

SkillSourceLiteral = Literal["official", "community", "custom"]
SkillCategoryLiteral = Literal["document", "writing", "productivity", "research", "custom"]
SkillTriggerModeLiteral = Literal["auto", "explicit"]


class SkillReferenceFile(BaseModel):
    name: str = Field(..., min_length=1, max_length=160)
    content: str = Field(default="", max_length=32000)


class UsedSkillSummary(BaseModel):
    slug: str
    display_name: str
    description: str = ""
    trigger_mode: SkillTriggerModeLiteral = "auto"


class GeneratedArtifactOut(BaseModel):
    id: str
    skill_slug: str = ""
    filename: str
    mime_type: str
    size_bytes: int = 0
    created_at: datetime


class UserSkillOut(BaseModel):
    id: str
    slug: str
    display_name: str
    description: str = ""
    icon: str = "wand.and.stars"
    category: SkillCategoryLiteral = "custom"
    source_type: SkillSourceLiteral = "custom"
    source_url: str = ""
    author: str = ""
    version: str = "1.0.0"
    instructions_md: str = ""
    references: list[SkillReferenceFile] = Field(default_factory=list)
    tools: list[str] = Field(default_factory=list)
    tool_labels: list[str] = Field(default_factory=list)
    has_unsupported_scripts: bool = False
    unsupported_scripts: list[str] = Field(default_factory=list)
    is_enabled: bool = True
    usage_count: int = 0
    last_used_at: datetime | None = None
    created_at: datetime
    updated_at: datetime


class SkillCreateRequest(BaseModel):
    slug: str = Field(..., min_length=1, max_length=64)
    display_name: str = Field(..., min_length=1, max_length=100)
    description: str = Field(..., min_length=1, max_length=2000)
    icon: str = Field(default="wand.and.stars", max_length=48)
    category: SkillCategoryLiteral = "custom"
    instructions_md: str = Field(..., min_length=1, max_length=32000)
    references: list[SkillReferenceFile] = Field(default_factory=list, max_length=10)
    tools: list[str] = Field(default_factory=list, max_length=8)
    is_enabled: bool = True


class SkillUpdateRequest(BaseModel):
    display_name: str | None = Field(default=None, min_length=1, max_length=100)
    description: str | None = Field(default=None, min_length=1, max_length=2000)
    icon: str | None = Field(default=None, max_length=48)
    category: SkillCategoryLiteral | None = None
    instructions_md: str | None = Field(default=None, min_length=1, max_length=32000)
    references: list[SkillReferenceFile] | None = Field(default=None, max_length=10)
    tools: list[str] | None = Field(default=None, max_length=8)
    is_enabled: bool | None = None


class SkillGenerateMessage(BaseModel):
    role: Literal["user", "assistant"]
    content: str = Field(..., min_length=1, max_length=8000)


class SkillDraft(BaseModel):
    slug: str
    display_name: str
    description: str
    icon: str = "wand.and.stars"
    category: SkillCategoryLiteral = "custom"
    instructions_md: str
    tools: list[str] = Field(default_factory=list)


class SkillGenerateRequest(BaseModel):
    messages: list[SkillGenerateMessage] = Field(..., min_length=1, max_length=20)
    existing_skill_id: str | None = None
    provider_id: str | None = None


class SkillGenerateResponse(BaseModel):
    reply: str
    draft: SkillDraft


class SkillImportPreview(BaseModel):
    slug: str
    display_name: str
    description: str
    icon: str = "wand.and.stars"
    category: SkillCategoryLiteral = "custom"
    instructions_md: str
    references: list[SkillReferenceFile] = Field(default_factory=list)
    tools: list[str] = Field(default_factory=list)
    source_type: SkillSourceLiteral = "custom"
    source_url: str = ""
    author: str = ""
    version: str = "1.0.0"
    has_unsupported_scripts: bool = False
    unsupported_scripts: list[str] = Field(default_factory=list)
    warnings: list[str] = Field(default_factory=list)
    already_exists: bool = False


class SkillImportUrlRequest(BaseModel):
    url: str = Field(..., min_length=3, max_length=1000)


class SkillImportConfirmRequest(BaseModel):
    preview: SkillImportPreview
    overwrite: bool = False


class MarketplaceSkillOut(BaseModel):
    slug: str
    display_name: str
    description: str
    icon: str = "wand.and.stars"
    category: SkillCategoryLiteral = "custom"
    author: str = "Nomi Community"
    version: str = "1.0.0"
    tags: list[str] = Field(default_factory=list)
    tools: list[str] = Field(default_factory=list)
    tool_labels: list[str] = Field(default_factory=list)
    source_url: str = ""
    instructions_preview: str = ""
    installed: bool = False
    installed_skill_id: str | None = None


# ---------------------------------------------------------------------------
# VOD Media Sources & Playback
# ---------------------------------------------------------------------------


class VodSourceCreateIn(BaseModel):
    name: str = Field(..., min_length=1, max_length=80)
    base_url: str = Field(..., min_length=8, max_length=500)
    protocol: str = Field(default="maccms_json", max_length=32)
    is_enabled: bool = True
    custom_headers: dict[str, str] = Field(default_factory=dict)


class VodSourceUpdateIn(BaseModel):
    name: str | None = Field(default=None, min_length=1, max_length=80)
    base_url: str | None = Field(default=None, min_length=8, max_length=500)
    is_enabled: bool | None = None
    sort_order: int | None = None
    custom_headers: dict[str, str] | None = None


class VodSourceOut(BaseModel):
    id: str
    name: str
    base_url: str
    protocol: str = "maccms_json"
    is_enabled: bool = True
    sort_order: int = 0
    custom_headers: dict[str, str] = Field(default_factory=dict)
    last_tested_at: datetime | None = None
    last_test_ok: bool | None = None
    last_test_message: str = ""
    created_at: datetime
    updated_at: datetime


class VodSourcesStateOut(BaseModel):
    sources: list[VodSourceOut] = Field(default_factory=list)
    enabled_count: int = 0


class VodSourceTestIn(BaseModel):
    base_url: str = Field(..., min_length=8, max_length=500)
    source_id: str | None = None
    custom_headers: dict[str, str] = Field(default_factory=dict)


class VodSourceTestResponse(BaseModel):
    ok: bool
    message: str
    total_items: int = 0
    sample_title: str = ""
    latency_ms: int = 0
    has_direct_m3u8: bool = False


class VodEpisodeOut(BaseModel):
    index: int
    name: str
    url: str


class VodPlayLineOut(BaseModel):
    name: str
    is_direct_stream: bool = True
    episodes: list[VodEpisodeOut] = Field(default_factory=list)


class VodAlternateSourceOut(BaseModel):
    source_id: str
    source_name: str
    vod_id: str
    remarks: str = ""
    playable_line_name: str = ""
    episode_count: int = 0
    play_lines: list[VodPlayLineOut] = Field(default_factory=list)


class VodMediaCard(BaseModel):
    id: str
    source_id: str
    source_name: str
    vod_id: str
    title: str
    cover_url: str = ""
    type_name: str = ""
    year: str = ""
    area: str = ""
    remarks: str = ""
    actor: str = ""
    director: str = ""
    blurb: str = ""
    playable_line_name: str = ""
    episode_count: int = 0
    first_episode_name: str = ""
    first_episode_url: str = ""
    play_lines: list[VodPlayLineOut] = Field(default_factory=list)
    alternate_sources: list[VodAlternateSourceOut] = Field(default_factory=list)


class VodSearchResponse(BaseModel):
    query: str
    items: list[VodMediaCard] = Field(default_factory=list)
    source_errors: dict[str, str] = Field(default_factory=dict)


class VodDetailResponse(BaseModel):
    item: VodMediaCard


class VodWatchHistoryUpsertIn(BaseModel):
    source_id: str = Field(..., min_length=1, max_length=64)
    source_name: str = Field(default="", max_length=80)
    vod_id: str = Field(..., min_length=1, max_length=80)
    vod_name: str = Field(..., min_length=1, max_length=200)
    vod_pic: str = Field(default="", max_length=1000)
    line_name: str = Field(default="", max_length=80)
    episode_name: str = Field(default="", max_length=120)
    episode_index: int = Field(default=0, ge=0)
    episode_url: str = Field(default="", max_length=2000)
    position_seconds: float = Field(default=0.0, ge=0.0)
    duration_seconds: float = Field(default=0.0, ge=0.0)


class VodWatchHistoryOut(BaseModel):
    id: str
    source_id: str
    source_name: str
    vod_id: str
    vod_name: str
    vod_pic: str = ""
    line_name: str = ""
    episode_name: str = ""
    episode_index: int = 0
    episode_url: str = ""
    position_seconds: float = 0.0
    duration_seconds: float = 0.0
    updated_at: datetime
