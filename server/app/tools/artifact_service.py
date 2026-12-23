"""Artifact persistence and authenticated download helper for Nomi skill outputs."""

from __future__ import annotations

import re
from pathlib import Path
from uuid import uuid4

from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.config import get_settings
from app.db.models import GeneratedArtifact
from app.schemas import GeneratedArtifactOut

MAX_ARTIFACT_BYTES = 15 * 1024 * 1024  # 15 MB


def get_artifacts_root() -> Path:
    """Resolve the persistent artifacts root next to the SQLite database file (or ./data/artifacts)."""
    db_url = get_settings().database_url
    if db_url.startswith("sqlite+aiosqlite:///") and ":memory:" not in db_url:
        raw_path = db_url.replace("sqlite+aiosqlite:///", "", 1)
        db_path = Path(raw_path) if raw_path.startswith("/") else Path(raw_path).resolve()
        root = db_path.parent / "artifacts"
    else:
        root = Path("./data/artifacts").resolve()
    root.mkdir(parents=True, exist_ok=True)
    return root


def sanitize_filename(filename: str, default_ext: str = ".txt") -> str:
    base = Path(filename or "").name.strip()
    base = re.sub(r"[\x00-\x1f<>:\"/\\|?*]+", "_", base)
    base = re.sub(r"\s+", " ", base).strip(" .")
    if not base:
        base = f"nomi-output{default_ext}"
    if "." not in base and default_ext:
        base = f"{base}{default_ext}"
    if len(base) > 160:
        stem = Path(base).stem[:140]
        suffix = Path(base).suffix[:16]
        base = f"{stem}{suffix}"
    return base


def artifact_to_out(row: GeneratedArtifact) -> GeneratedArtifactOut:
    return GeneratedArtifactOut(
        id=row.id,
        skill_slug=row.skill_slug,
        filename=row.filename,
        mime_type=row.mime_type,
        size_bytes=row.size_bytes,
        created_at=row.created_at,
    )


async def save_artifact(
    db: AsyncSession,
    *,
    user_id: str,
    skill_slug: str,
    filename: str,
    mime_type: str,
    content_bytes: bytes,
    message_id: str | None = None,
) -> GeneratedArtifact:
    if len(content_bytes) > MAX_ARTIFACT_BYTES:
        raise ValueError("生成的文件超过 15 MB 限制")

    safe_name = sanitize_filename(filename)
    ext = Path(safe_name).suffix.lower() or ".bin"
    artifact_id = str(uuid4())
    user_dir = get_artifacts_root() / user_id
    user_dir.mkdir(parents=True, exist_ok=True)
    rel_path = f"{user_id}/{artifact_id}{ext}"
    full_path = get_artifacts_root() / rel_path
    full_path.write_bytes(content_bytes)

    row = GeneratedArtifact(
        id=artifact_id,
        user_id=user_id,
        message_id=message_id,
        skill_slug=skill_slug,
        filename=safe_name,
        mime_type=mime_type,
        size_bytes=len(content_bytes),
        storage_path=rel_path,
    )
    db.add(row)
    await db.commit()
    await db.refresh(row)
    return row


async def attach_artifacts_to_message(
    db: AsyncSession,
    *,
    user_id: str,
    artifact_ids: list[str],
    message_id: str,
) -> None:
    if not artifact_ids:
        return
    res = await db.execute(
        select(GeneratedArtifact).where(
            GeneratedArtifact.user_id == user_id,
            GeneratedArtifact.id.in_(artifact_ids),
        )
    )
    rows = list(res.scalars().all())
    for row in rows:
        row.message_id = message_id
    if rows:
        await db.commit()


async def get_user_artifact(
    db: AsyncSession,
    *,
    user_id: str,
    artifact_id: str,
) -> tuple[GeneratedArtifact, Path] | None:
    res = await db.execute(
        select(GeneratedArtifact).where(
            GeneratedArtifact.id == artifact_id,
            GeneratedArtifact.user_id == user_id,
        )
    )
    row = res.scalar_one_or_none()
    if row is None:
        return None

    root = get_artifacts_root().resolve()
    full_path = (root / row.storage_path).resolve()
    try:
        full_path.relative_to(root)
    except ValueError:
        return None
    if not full_path.is_file():
        return None
    return row, full_path
