from datetime import datetime, timezone
import secrets
from uuid import uuid4
from sqlalchemy import Boolean, DateTime, Float, Integer, String, Text, UniqueConstraint
from sqlalchemy.orm import Mapped, mapped_column

from app.db.database import Base


def utcnow() -> datetime:
    return datetime.now(timezone.utc)


def new_uuid() -> str:
    return str(uuid4())


def new_shortcut_token() -> str:
    return f"nomi_sc_{secrets.token_urlsafe(24)}"


class User(Base):
    __tablename__ = "users"

    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_uuid)
    email: Mapped[str | None] = mapped_column(String(160), unique=True, nullable=True, index=True)
    username: Mapped[str | None] = mapped_column(String(64), unique=True, nullable=True, index=True)
    password_hash: Mapped[str] = mapped_column(Text, default="")
    apple_sub: Mapped[str | None] = mapped_column(String(128), unique=True, nullable=True, index=True)
    display_name: Mapped[str] = mapped_column(String(80), default="朋友")
    is_admin: Mapped[bool] = mapped_column(Boolean, default=False, index=True)
    shortcut_token: Mapped[str] = mapped_column(
        String(96), unique=True, index=True, default=new_shortcut_token
    )
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
    updated_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), default=utcnow, onupdate=utcnow
    )


class UserSession(Base):
    __tablename__ = "user_sessions"

    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_uuid)
    user_id: Mapped[str] = mapped_column(String(36), index=True)
    token_hash: Mapped[str] = mapped_column(String(64), unique=True, index=True)
    device_id: Mapped[str] = mapped_column(String(80), default="", index=True)
    device_name: Mapped[str] = mapped_column(String(120), default="")
    expires_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), index=True)
    revoked_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), nullable=True)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
    last_used_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)


class UserDevice(Base):
    __tablename__ = "user_devices"
    __table_args__ = (
        UniqueConstraint("user_id", "device_id", name="uq_user_devices_user_device"),
    )

    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_uuid)
    user_id: Mapped[str] = mapped_column(String(36), index=True)
    device_id: Mapped[str] = mapped_column(String(80), index=True)
    device_name: Mapped[str] = mapped_column(String(120), default="")
    device_type: Mapped[str] = mapped_column(String(24), default="iphone", index=True)  # iphone, mac
    model_name: Mapped[str] = mapped_column(String(120), default="")
    os_name: Mapped[str] = mapped_column(String(32), default="")
    os_version: Mapped[str] = mapped_column(String(32), default="")
    is_logged_in: Mapped[bool] = mapped_column(Boolean, default=True)
    last_seen_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), nullable=True, index=True)
    permissions_json: Mapped[str] = mapped_column(Text, default="{}")
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
    updated_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), default=utcnow, onupdate=utcnow
    )


class StreamMessage(Base):
    __tablename__ = "stream_messages"

    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_uuid)
    user_id: Mapped[str | None] = mapped_column(String(36), nullable=True, index=True)
    role: Mapped[str] = mapped_column(String(24), index=True)  # user, assistant, system, briefing
    content: Mapped[str] = mapped_column(Text, default="")
    metadata_json: Mapped[str] = mapped_column(Text, default="{}")
    created_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), default=utcnow, index=True
    )


class MemoryFolder(Base):
    __tablename__ = "memory_folders"
    __table_args__ = (
        UniqueConstraint("user_id", "name", name="uq_memory_folders_user_name"),
    )

    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_uuid)
    user_id: Mapped[str] = mapped_column(String(36), index=True)
    name: Mapped[str] = mapped_column(String(80))
    icon: Mapped[str] = mapped_column(String(40), default="folder")
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
    updated_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), default=utcnow, onupdate=utcnow
    )


class MemoryItem(Base):
    __tablename__ = "memory_items"

    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_uuid)
    user_id: Mapped[str | None] = mapped_column(String(36), nullable=True, index=True)
    category: Mapped[str] = mapped_column(
        String(32), index=True, default="fact"
    )  # work, life, preference, interest, health, person, project, fact
    folder_id: Mapped[str | None] = mapped_column(String(36), nullable=True, index=True)
    title: Mapped[str] = mapped_column(String(160), default="")
    content: Mapped[str] = mapped_column(Text)
    importance: Mapped[int] = mapped_column(Integer, default=3)  # 1..5
    embedding_json: Mapped[str | None] = mapped_column(Text, nullable=True)
    source_message_id: Mapped[str | None] = mapped_column(String(36), nullable=True)
    memory_kind: Mapped[str] = mapped_column(
        String(24), default="note", index=True
    )  # profile, source_doc, note
    doc_slug: Mapped[str | None] = mapped_column(String(80), nullable=True, index=True)
    source_tags_json: Mapped[str] = mapped_column(Text, default="[]")
    data_fingerprint: Mapped[str] = mapped_column(String(64), default="")
    last_synthesized_at: Mapped[datetime | None] = mapped_column(
        DateTime(timezone=True), nullable=True
    )
    is_active: Mapped[bool] = mapped_column(Boolean, default=True, index=True)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
    updated_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), default=utcnow, onupdate=utcnow, index=True
    )


class Briefing(Base):
    __tablename__ = "briefings"
    __table_args__ = (
        UniqueConstraint(
            "user_id",
            "briefing_date",
            "period",
            name="uq_briefings_user_date_period",
        ),
    )

    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_uuid)
    user_id: Mapped[str | None] = mapped_column(String(36), nullable=True, index=True)
    briefing_date: Mapped[str] = mapped_column(String(10), index=True)  # YYYY-MM-DD
    period: Mapped[str] = mapped_column(String(16), default="morning", index=True)  # morning, evening
    title: Mapped[str] = mapped_column(String(120), default="今日简报")
    summary_markdown: Mapped[str] = mapped_column(Text)
    highlights_json: Mapped[str] = mapped_column(Text, default="[]")
    cards_json: Mapped[str] = mapped_column(Text, default="[]")
    is_read: Mapped[bool] = mapped_column(Boolean, default=False)
    generated_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)


class SyncedEvent(Base):
    __tablename__ = "synced_events"
    __table_args__ = (
        UniqueConstraint("user_id", "external_id", name="uq_synced_events_user_ext"),
    )

    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_uuid)
    user_id: Mapped[str | None] = mapped_column(String(36), nullable=True, index=True)
    external_id: Mapped[str] = mapped_column(String(128), index=True)
    kind: Mapped[str] = mapped_column(String(24), index=True)  # calendar, reminder
    title: Mapped[str] = mapped_column(String(256))
    notes: Mapped[str] = mapped_column(Text, default="")
    location: Mapped[str] = mapped_column(String(256), default="")
    start_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), nullable=True, index=True)
    end_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), nullable=True)
    is_all_day: Mapped[bool] = mapped_column(Boolean, default=False)
    is_completed: Mapped[bool] = mapped_column(Boolean, default=False)
    calendar_name: Mapped[str] = mapped_column(String(120), default="")
    synced_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)


class ModelProvider(Base):
    __tablename__ = "model_providers"

    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_uuid)
    user_id: Mapped[str | None] = mapped_column(String(36), nullable=True, index=True)
    name: Mapped[str] = mapped_column(String(80))
    provider_type: Mapped[str] = mapped_column(
        String(32), default="openai_compatible"
    )  # openai_compatible, anthropic, gemini
    base_url: Mapped[str] = mapped_column(String(256), default="https://api.openai.com/v1")
    api_key: Mapped[str] = mapped_column(Text, default="")
    chat_model: Mapped[str] = mapped_column(String(120), default="gpt-4o-mini")
    embedding_model: Mapped[str] = mapped_column(String(120), default="")
    is_default: Mapped[bool] = mapped_column(Boolean, default=False, index=True)
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
    updated_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), default=utcnow, onupdate=utcnow
    )


class AppSetting(Base):
    __tablename__ = "app_settings"
    __table_args__ = (
        UniqueConstraint("user_id", "key", name="uq_app_settings_user_key"),
    )

    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_uuid)
    user_id: Mapped[str | None] = mapped_column(String(36), nullable=True, index=True)
    key: Mapped[str] = mapped_column(String(80), index=True)
    value_json: Mapped[str] = mapped_column(Text, default="{}")
    updated_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), default=utcnow, onupdate=utcnow
    )


class EmailAccount(Base):
    __tablename__ = "email_accounts"

    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_uuid)
    user_id: Mapped[str | None] = mapped_column(String(36), nullable=True, index=True)
    name: Mapped[str] = mapped_column(String(80))
    email_address: Mapped[str] = mapped_column(String(160), index=True)
    imap_host: Mapped[str] = mapped_column(String(160))
    imap_port: Mapped[int] = mapped_column(Integer, default=993)
    username: Mapped[str] = mapped_column(String(160))
    password: Mapped[str] = mapped_column(Text, default="")
    use_ssl: Mapped[bool] = mapped_column(Boolean, default=True)
    folder: Mapped[str] = mapped_column(String(80), default="INBOX")
    is_enabled: Mapped[bool] = mapped_column(Boolean, default=True, index=True)
    last_synced_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), nullable=True)
    last_error: Mapped[str] = mapped_column(Text, default="")
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
    updated_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), default=utcnow, onupdate=utcnow
    )


class SyncedEmail(Base):
    __tablename__ = "synced_emails"

    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_uuid)
    user_id: Mapped[str | None] = mapped_column(String(36), nullable=True, index=True)
    account_id: Mapped[str] = mapped_column(String(36), index=True)
    message_uid: Mapped[str] = mapped_column(String(160), index=True)
    subject: Mapped[str] = mapped_column(String(300), default="")
    sender: Mapped[str] = mapped_column(String(240), default="")
    received_at: Mapped[datetime | None] = mapped_column(DateTime(timezone=True), nullable=True, index=True)
    snippet: Mapped[str] = mapped_column(Text, default="")
    is_unread: Mapped[bool] = mapped_column(Boolean, default=False, index=True)
    synced_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)


class LocationSnapshot(Base):
    """A point-in-time user location reported from Apple App (CoreLocation) or iOS Shortcuts."""

    __tablename__ = "location_snapshots"

    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_uuid)
    user_id: Mapped[str | None] = mapped_column(String(36), nullable=True, index=True)
    latitude: Mapped[float] = mapped_column(Float)
    longitude: Mapped[float] = mapped_column(Float)
    horizontal_accuracy: Mapped[float | None] = mapped_column(Float, nullable=True)
    altitude: Mapped[float | None] = mapped_column(Float, nullable=True)
    place_name: Mapped[str] = mapped_column(String(160), default="")
    locality: Mapped[str] = mapped_column(String(120), default="")
    administrative_area: Mapped[str] = mapped_column(String(120), default="")
    country: Mapped[str] = mapped_column(String(120), default="")
    formatted_address: Mapped[str] = mapped_column(String(320), default="")
    device_name: Mapped[str] = mapped_column(String(120), default="")
    source: Mapped[str] = mapped_column(String(40), default="apple_app")
    recorded_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), default=utcnow, index=True
    )
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)


class ICostRecord(Base):
    """Read-only bookkeeping record synced from the user's macOS iCost Realm DB."""

    __tablename__ = "icost_records"
    __table_args__ = (
        UniqueConstraint("user_id", "p_key", name="uq_icost_records_user_pkey"),
    )

    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_uuid)
    user_id: Mapped[str] = mapped_column(String(36), index=True)
    p_key: Mapped[str] = mapped_column(String(128), index=True)
    record_type: Mapped[str] = mapped_column(
        String(24), index=True, default="expense"
    )  # expense, income, transfer, expense_claim
    price_str: Mapped[str] = mapped_column(String(40), default="0")
    amount: Mapped[float] = mapped_column(Float, default=0.0)
    currency: Mapped[str] = mapped_column(String(16), default="CNY")
    category_pkey: Mapped[str] = mapped_column(String(128), default="")
    category_title: Mapped[str] = mapped_column(String(120), default="", index=True)
    parent_category_title: Mapped[str] = mapped_column(String(120), default="")
    remark: Mapped[str] = mapped_column(Text, default="")
    account_id: Mapped[str] = mapped_column(String(128), default="")
    account_name: Mapped[str] = mapped_column(String(120), default="", index=True)
    from_account_name: Mapped[str] = mapped_column(String(120), default="")
    to_account_name: Mapped[str] = mapped_column(String(120), default="")
    book_pkey: Mapped[str] = mapped_column(String(128), default="")
    book_title: Mapped[str] = mapped_column(String(120), default="默认账本", index=True)
    tags_json: Mapped[str] = mapped_column(Text, default="[]")
    timestamp_ms: Mapped[int] = mapped_column(Integer, default=0, index=True)
    occurred_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), default=utcnow, index=True
    )
    year_month: Mapped[str] = mapped_column(String(7), default="", index=True)  # YYYY-MM
    claim_status: Mapped[int] = mapped_column(Integer, default=0)
    no_count: Mapped[bool] = mapped_column(Boolean, default=False)
    no_budget: Mapped[bool] = mapped_column(Boolean, default=False)
    discount_price: Mapped[str] = mapped_column(String(40), default="0")
    refund_price: Mapped[str] = mapped_column(String(40), default="0")
    fee_price: Mapped[str] = mapped_column(String(40), default="0")
    synced_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)


class UserSkill(Base):
    """Per-user skill record (official synced, community installed, or custom created)."""

    __tablename__ = "user_skills"
    __table_args__ = (
        UniqueConstraint("user_id", "slug", name="uq_user_skills_user_slug"),
    )

    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_uuid)
    user_id: Mapped[str] = mapped_column(String(36), index=True)
    slug: Mapped[str] = mapped_column(String(64), index=True)
    display_name: Mapped[str] = mapped_column(String(100), default="")
    description: Mapped[str] = mapped_column(Text, default="")
    icon: Mapped[str] = mapped_column(String(48), default="wand.and.stars")
    category: Mapped[str] = mapped_column(
        String(32), default="custom", index=True
    )  # document, writing, productivity, research, custom
    source_type: Mapped[str] = mapped_column(
        String(24), default="custom", index=True
    )  # official, community, custom
    source_url: Mapped[str] = mapped_column(Text, default="")
    source_meta_json: Mapped[str] = mapped_column(Text, default="{}")
    instructions_md: Mapped[str] = mapped_column(Text, default="")
    references_json: Mapped[str] = mapped_column(Text, default="[]")
    tools_json: Mapped[str] = mapped_column(Text, default="[]")
    has_unsupported_scripts: Mapped[bool] = mapped_column(Boolean, default=False)
    unsupported_scripts_json: Mapped[str] = mapped_column(Text, default="[]")
    is_enabled: Mapped[bool] = mapped_column(Boolean, default=True, index=True)
    usage_count: Mapped[int] = mapped_column(Integer, default=0)
    last_used_at: Mapped[datetime | None] = mapped_column(
        DateTime(timezone=True), nullable=True
    )
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
    updated_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), default=utcnow, onupdate=utcnow
    )


class GeneratedArtifact(Base):
    """Downloadable file artifact produced by a Nomi builtin skill tool."""

    __tablename__ = "generated_artifacts"

    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_uuid)
    user_id: Mapped[str] = mapped_column(String(36), index=True)
    message_id: Mapped[str | None] = mapped_column(String(36), nullable=True, index=True)
    skill_slug: Mapped[str] = mapped_column(String(64), default="")
    filename: Mapped[str] = mapped_column(String(200))
    mime_type: Mapped[str] = mapped_column(String(120), default="application/octet-stream")
    size_bytes: Mapped[int] = mapped_column(Integer, default=0)
    storage_path: Mapped[str] = mapped_column(String(320))
    created_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), default=utcnow, index=True
    )


class VodSource(Base):
    """User-configured VOD API source (e.g. MacCMS v10 JSON endpoint)."""

    __tablename__ = "vod_sources"
    __table_args__ = (
        UniqueConstraint("user_id", "base_url", name="uq_vod_source_user_url"),
    )

    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_uuid)
    user_id: Mapped[str] = mapped_column(String(36), index=True)
    name: Mapped[str] = mapped_column(String(80))
    base_url: Mapped[str] = mapped_column(String(500))
    protocol: Mapped[str] = mapped_column(String(32), default="maccms_json")
    is_enabled: Mapped[bool] = mapped_column(Boolean, default=True, index=True)
    sort_order: Mapped[int] = mapped_column(Integer, default=0)
    custom_headers_json: Mapped[str] = mapped_column(Text, default="{}")
    last_tested_at: Mapped[datetime | None] = mapped_column(
        DateTime(timezone=True), nullable=True
    )
    last_test_ok: Mapped[bool | None] = mapped_column(Boolean, nullable=True)
    last_test_message: Mapped[str] = mapped_column(String(240), default="")
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
    updated_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), default=utcnow, onupdate=utcnow
    )


class VodWatchHistory(Base):
    """Per-user VOD playback progress and recent watch history."""

    __tablename__ = "vod_watch_history"
    __table_args__ = (
        UniqueConstraint("user_id", "source_id", "vod_id", name="uq_vod_history_user_item"),
    )

    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_uuid)
    user_id: Mapped[str] = mapped_column(String(36), index=True)
    source_id: Mapped[str] = mapped_column(String(36), index=True)
    source_name: Mapped[str] = mapped_column(String(80), default="")
    vod_id: Mapped[str] = mapped_column(String(80))
    vod_name: Mapped[str] = mapped_column(String(200))
    vod_pic: Mapped[str] = mapped_column(Text, default="")
    line_name: Mapped[str] = mapped_column(String(80), default="")
    episode_name: Mapped[str] = mapped_column(String(120), default="")
    episode_index: Mapped[int] = mapped_column(Integer, default=0)
    episode_url: Mapped[str] = mapped_column(Text, default="")
    position_seconds: Mapped[float] = mapped_column(Float, default=0.0)
    duration_seconds: Mapped[float] = mapped_column(Float, default=0.0)
    updated_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), default=utcnow, onupdate=utcnow, index=True
    )


class SfExpressParcel(Base):
    """Per-user tracked SF Express waybill snapshot."""

    __tablename__ = "sf_express_parcels"
    __table_args__ = (
        UniqueConstraint("user_id", "waybill_no", name="uq_sf_parcel_user_waybill"),
    )

    id: Mapped[str] = mapped_column(String(36), primary_key=True, default=new_uuid)
    user_id: Mapped[str] = mapped_column(String(36), index=True)
    waybill_no: Mapped[str] = mapped_column(String(64), index=True)
    label: Mapped[str] = mapped_column(String(120), default="")
    check_phone: Mapped[str] = mapped_column(String(64), default="")
    status_text: Mapped[str] = mapped_column(String(32), default="暂无轨迹")
    last_opcode: Mapped[str] = mapped_column(String(32), default="")
    last_remark: Mapped[str] = mapped_column(Text, default="")
    last_accept_address: Mapped[str] = mapped_column(String(120), default="")
    last_accept_time: Mapped[str] = mapped_column(String(40), default="")
    promise_time: Mapped[str] = mapped_column(String(40), default="")
    is_delivered: Mapped[bool] = mapped_column(Boolean, default=False, index=True)
    routes_json: Mapped[str] = mapped_column(Text, default="[]")
    last_queried_at: Mapped[datetime | None] = mapped_column(
        DateTime(timezone=True), nullable=True
    )
    created_at: Mapped[datetime] = mapped_column(DateTime(timezone=True), default=utcnow)
    updated_at: Mapped[datetime] = mapped_column(
        DateTime(timezone=True), default=utcnow, onupdate=utcnow, index=True
    )
