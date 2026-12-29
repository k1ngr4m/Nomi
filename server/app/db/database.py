from collections.abc import AsyncGenerator
from pathlib import Path
from uuid import uuid4
from sqlalchemy import event, text
from sqlalchemy.ext.asyncio import (
    AsyncConnection,
    AsyncEngine,
    AsyncSession,
    async_sessionmaker,
    create_async_engine,
)
from sqlalchemy.orm import DeclarativeBase

from app.config import get_settings


class Base(DeclarativeBase):
    pass


_engine: AsyncEngine | None = None
_session_factory: async_sessionmaker[AsyncSession] | None = None


def _ensure_sqlite_dir(database_url: str) -> None:
    if database_url.startswith("sqlite+aiosqlite:///") and ":memory:" not in database_url:
        raw_path = database_url.replace("sqlite+aiosqlite:///", "", 1)
        if not raw_path.startswith("/"):
            path = Path(raw_path).resolve()
        else:
            path = Path(raw_path)
        path.parent.mkdir(parents=True, exist_ok=True)


def _configure_sqlite_pragmas(dbapi_conn, _connection_record) -> None:
    cursor = dbapi_conn.cursor()
    try:
        cursor.execute("PRAGMA busy_timeout=10000")
        cursor.execute("PRAGMA synchronous=NORMAL")
        cursor.execute("PRAGMA temp_store=MEMORY")
        cursor.execute("PRAGMA foreign_keys=ON")
    finally:
        cursor.close()


def init_engine(database_url: str | None = None) -> AsyncEngine:
    global _engine, _session_factory
    url = database_url or get_settings().database_url
    _ensure_sqlite_dir(url)
    engine = create_async_engine(url, echo=False, future=True)
    if engine.dialect.name == "sqlite":
        event.listen(engine.sync_engine, "connect", _configure_sqlite_pragmas)
    _engine = engine
    _session_factory = async_sessionmaker(
        bind=_engine,
        class_=AsyncSession,
        expire_on_commit=False,
        autoflush=False,
    )
    return _engine


async def dispose_engine() -> None:
    global _engine, _session_factory
    if _engine is not None:
        await _engine.dispose()
    _engine = None
    _session_factory = None


def get_engine() -> AsyncEngine:
    if _engine is None:
        return init_engine()
    return _engine


def get_session_factory() -> async_sessionmaker[AsyncSession]:
    if _session_factory is None:
        init_engine()
    assert _session_factory is not None
    return _session_factory


async def _sqlite_table_columns(conn: AsyncConnection, table_name: str) -> set[str]:
    res = await conn.execute(text(f"PRAGMA table_info('{table_name}')"))
    return {row[1] for row in res.fetchall()}


async def _run_sqlite_migrations(conn: AsyncConnection) -> None:
    """Idempotently migrate pre-multi-user SQLite tables to include user_id and composite constraints."""
    simple_tables = [
        "stream_messages",
        "memory_items",
        "model_providers",
        "email_accounts",
        "synced_emails",
        "location_snapshots",
    ]
    for tbl in simple_tables:
        cols = await _sqlite_table_columns(conn, tbl)
        if cols and "user_id" not in cols:
            await conn.execute(text(f"ALTER TABLE {tbl} ADD COLUMN user_id VARCHAR(36)"))
            await conn.execute(
                text(f"CREATE INDEX IF NOT EXISTS ix_{tbl}_user_id ON {tbl} (user_id)")
            )

    # Rebuild briefings if missing user_id, period, or cards_json (to upgrade UNIQUE constraint to user_id + date + period)
    briefing_cols = await _sqlite_table_columns(conn, "briefings")
    if briefing_cols and (
        "user_id" not in briefing_cols
        or "period" not in briefing_cols
        or "cards_json" not in briefing_cols
    ):
        user_id_expr = "user_id" if "user_id" in briefing_cols else "NULL"
        period_expr = "COALESCE(NULLIF(period, ''), 'morning')" if "period" in briefing_cols else "'morning'"
        cards_expr = "COALESCE(cards_json, '[]')" if "cards_json" in briefing_cols else "'[]'"
        await conn.execute(
            text(
                """
                CREATE TABLE briefings_new (
                    id VARCHAR(36) NOT NULL PRIMARY KEY,
                    user_id VARCHAR(36),
                    briefing_date VARCHAR(10) NOT NULL,
                    period VARCHAR(16) NOT NULL DEFAULT 'morning',
                    title VARCHAR(120) NOT NULL,
                    summary_markdown TEXT NOT NULL,
                    highlights_json TEXT NOT NULL,
                    cards_json TEXT NOT NULL DEFAULT '[]',
                    is_read BOOLEAN NOT NULL,
                    generated_at DATETIME NOT NULL,
                    CONSTRAINT uq_briefings_user_date_period UNIQUE (user_id, briefing_date, period)
                )
                """
            )
        )
        await conn.execute(
            text(
                f"""
                INSERT INTO briefings_new (
                    id, user_id, briefing_date, period, title, summary_markdown, highlights_json, cards_json, is_read, generated_at
                )
                SELECT id, {user_id_expr}, briefing_date, {period_expr}, title, summary_markdown, highlights_json, {cards_expr}, is_read, generated_at
                FROM briefings
                """
            )
        )
        await conn.execute(text("DROP TABLE briefings"))
        await conn.execute(text("ALTER TABLE briefings_new RENAME TO briefings"))
        await conn.execute(
            text("CREATE INDEX IF NOT EXISTS ix_briefings_user_id ON briefings (user_id)")
        )
        await conn.execute(
            text("CREATE INDEX IF NOT EXISTS ix_briefings_briefing_date ON briefings (briefing_date)")
        )
        await conn.execute(
            text("CREATE INDEX IF NOT EXISTS ix_briefings_period ON briefings (period)")
        )

    # Rebuild synced_events if missing user_id (to replace single-column UNIQUE on external_id)
    event_cols = await _sqlite_table_columns(conn, "synced_events")
    if event_cols and "user_id" not in event_cols:
        await conn.execute(
            text(
                """
                CREATE TABLE synced_events_new (
                    id VARCHAR(36) NOT NULL PRIMARY KEY,
                    user_id VARCHAR(36),
                    external_id VARCHAR(128) NOT NULL,
                    kind VARCHAR(24) NOT NULL,
                    title VARCHAR(256) NOT NULL,
                    notes TEXT NOT NULL,
                    location VARCHAR(256) NOT NULL,
                    start_at DATETIME,
                    end_at DATETIME,
                    is_all_day BOOLEAN NOT NULL,
                    is_completed BOOLEAN NOT NULL,
                    calendar_name VARCHAR(120) NOT NULL,
                    synced_at DATETIME NOT NULL,
                    CONSTRAINT uq_synced_events_user_ext UNIQUE (user_id, external_id)
                )
                """
            )
        )
        await conn.execute(
            text(
                """
                INSERT INTO synced_events_new (
                    id, user_id, external_id, kind, title, notes, location,
                    start_at, end_at, is_all_day, is_completed, calendar_name, synced_at
                )
                SELECT id, NULL, external_id, kind, title, notes, location,
                    start_at, end_at, is_all_day, is_completed, calendar_name, synced_at
                FROM synced_events
                """
            )
        )
        await conn.execute(text("DROP TABLE synced_events"))
        await conn.execute(text("ALTER TABLE synced_events_new RENAME TO synced_events"))
        await conn.execute(
            text("CREATE INDEX IF NOT EXISTS ix_synced_events_user_id ON synced_events (user_id)")
        )
        await conn.execute(
            text("CREATE INDEX IF NOT EXISTS ix_synced_events_external_id ON synced_events (external_id)")
        )
        await conn.execute(
            text("CREATE INDEX IF NOT EXISTS ix_synced_events_kind ON synced_events (kind)")
        )
        await conn.execute(
            text("CREATE INDEX IF NOT EXISTS ix_synced_events_start_at ON synced_events (start_at)")
        )

    # Rebuild app_settings if missing user_id or id
    setting_cols = await _sqlite_table_columns(conn, "app_settings")
    if setting_cols and ("user_id" not in setting_cols or "id" not in setting_cols):
        old_rows_res = await conn.execute(
            text("SELECT key, value_json, updated_at FROM app_settings")
        )
        old_rows = old_rows_res.fetchall()
        await conn.execute(text("DROP TABLE app_settings"))
        await conn.execute(
            text(
                """
                CREATE TABLE app_settings (
                    id VARCHAR(36) NOT NULL PRIMARY KEY,
                    user_id VARCHAR(36),
                    key VARCHAR(80) NOT NULL,
                    value_json TEXT NOT NULL,
                    updated_at DATETIME NOT NULL,
                    CONSTRAINT uq_app_settings_user_key UNIQUE (user_id, key)
                )
                """
            )
        )
        for row in old_rows:
            await conn.execute(
                text(
                    "INSERT INTO app_settings (id, user_id, key, value_json, updated_at) "
                    "VALUES (:id, NULL, :key, :val, :upd)"
                ),
                {"id": str(uuid4()), "key": row[0], "val": row[1], "upd": row[2]},
            )
        await conn.execute(
            text("CREATE INDEX IF NOT EXISTS ix_app_settings_user_id ON app_settings (user_id)")
        )
        await conn.execute(
            text("CREATE INDEX IF NOT EXISTS ix_app_settings_key ON app_settings (key)")
        )

    # Add device_id column to user_sessions if missing
    session_cols = await _sqlite_table_columns(conn, "user_sessions")
    if session_cols and "device_id" not in session_cols:
        await conn.execute(
            text("ALTER TABLE user_sessions ADD COLUMN device_id VARCHAR(80) NOT NULL DEFAULT ''")
        )
        await conn.execute(
            text("CREATE INDEX IF NOT EXISTS ix_user_sessions_device_id ON user_sessions (device_id)")
        )

    # Add title, folder_id, and living memory columns to memory_items if missing
    mem_cols = await _sqlite_table_columns(conn, "memory_items")
    if mem_cols:
        if "title" not in mem_cols:
            await conn.execute(
                text("ALTER TABLE memory_items ADD COLUMN title VARCHAR(160) NOT NULL DEFAULT ''")
            )
        if "folder_id" not in mem_cols:
            await conn.execute(
                text("ALTER TABLE memory_items ADD COLUMN folder_id VARCHAR(36)")
            )
            await conn.execute(
                text("CREATE INDEX IF NOT EXISTS ix_memory_items_folder_id ON memory_items (folder_id)")
            )
        if "memory_kind" not in mem_cols:
            await conn.execute(
                text("ALTER TABLE memory_items ADD COLUMN memory_kind VARCHAR(24) NOT NULL DEFAULT 'note'")
            )
            await conn.execute(
                text("CREATE INDEX IF NOT EXISTS ix_memory_items_memory_kind ON memory_items (memory_kind)")
            )
        if "doc_slug" not in mem_cols:
            await conn.execute(
                text("ALTER TABLE memory_items ADD COLUMN doc_slug VARCHAR(80)")
            )
            await conn.execute(
                text("CREATE INDEX IF NOT EXISTS ix_memory_items_doc_slug ON memory_items (doc_slug)")
            )
        if "source_tags_json" not in mem_cols:
            await conn.execute(
                text("ALTER TABLE memory_items ADD COLUMN source_tags_json TEXT NOT NULL DEFAULT '[]'")
            )
        if "data_fingerprint" not in mem_cols:
            await conn.execute(
                text("ALTER TABLE memory_items ADD COLUMN data_fingerprint VARCHAR(64) NOT NULL DEFAULT ''")
            )
        if "last_synthesized_at" not in mem_cols:
            await conn.execute(
                text("ALTER TABLE memory_items ADD COLUMN last_synthesized_at DATETIME")
            )


async def init_db(database_url: str | None = None) -> None:
    engine = init_engine(database_url)
    # Import models so metadata is populated
    from app.db import models  # noqa: F401

    async with engine.begin() as conn:
        if engine.dialect.name == "sqlite":
            await _run_sqlite_migrations(conn)
        await conn.run_sync(Base.metadata.create_all)
        if engine.dialect.name == "sqlite":
            # Enable WAL for concurrent reads/writes and create FTS5 table for memory search
            await conn.execute(text("PRAGMA journal_mode=WAL"))
            for idx_sql in (
                "CREATE INDEX IF NOT EXISTS ix_stream_messages_user_created ON stream_messages (user_id, created_at)",
                "CREATE INDEX IF NOT EXISTS ix_memory_items_user_active_kind ON memory_items (user_id, is_active, memory_kind)",
                "CREATE INDEX IF NOT EXISTS ix_synced_emails_user_received ON synced_emails (user_id, received_at)",
                "CREATE INDEX IF NOT EXISTS ix_location_snapshots_user_recorded ON location_snapshots (user_id, recorded_at)",
                "CREATE INDEX IF NOT EXISTS ix_icost_records_user_ts ON icost_records (user_id, timestamp_ms)",
            ):
                await conn.execute(text(idx_sql))
            await conn.execute(
                text(
                    """
                    CREATE VIRTUAL TABLE IF NOT EXISTS memory_items_fts
                    USING fts5(
                        memory_id UNINDEXED,
                        category,
                        content,
                        tokenize='unicode61'
                    )
                    """
                )
            )


async def get_db() -> AsyncGenerator[AsyncSession, None]:
    factory = get_session_factory()
    async with factory() as session:
        yield session
