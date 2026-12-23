from fastapi import APIRouter, Depends, HTTPException, Query
from sqlalchemy.ext.asyncio import AsyncSession

from app.auth import get_current_user
from app.db.database import get_db
from app.db.models import User
from app.schemas import (
    AppleHealthConfigIn,
    AppleHealthStateOut,
    AppleHealthSyncRequest,
    AppleHealthWeeklyReportOut,
    MemoryItemOut,
)
from app.services.apple_health_service import (
    clear_apple_health_data,
    generate_apple_health_weekly_report,
    get_apple_health_state,
    get_apple_health_weekly_report,
    set_apple_health_enabled,
    summarize_apple_health_records,
    sync_apple_health_snapshot,
)
from app.services.memory_service import format_memories_for_prompt, list_memories
from app.services.settings_service import get_preferences, resolve_provider_spec

router = APIRouter(
    prefix="/api/apple-health",
    tags=["apple-health"],
)


@router.get("/summary", response_model=AppleHealthStateOut)
async def read_apple_health_summary(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> AppleHealthStateOut:
    return await get_apple_health_state(db, user_id=current_user.id)


@router.put("/config", response_model=AppleHealthStateOut)
async def update_apple_health_config(
    payload: AppleHealthConfigIn,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> AppleHealthStateOut:
    return await set_apple_health_enabled(
        db, user_id=current_user.id, is_enabled=payload.is_enabled
    )


@router.post("/sync", response_model=AppleHealthStateOut)
async def sync_apple_health(
    payload: AppleHealthSyncRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> AppleHealthStateOut:
    return await sync_apple_health_snapshot(db, user_id=current_user.id, payload=payload)


@router.delete("/data", response_model=AppleHealthStateOut)
async def delete_apple_health_data(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> AppleHealthStateOut:
    return await clear_apple_health_data(db, user_id=current_user.id)


@router.get("/weekly-report", response_model=AppleHealthWeeklyReportOut | None)
async def read_apple_health_weekly_report(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> AppleHealthWeeklyReportOut | None:
    return await get_apple_health_weekly_report(db, user_id=current_user.id)


@router.post("/weekly-report/generate", response_model=AppleHealthWeeklyReportOut)
async def create_apple_health_weekly_report(
    force: bool = Query(default=True),
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> AppleHealthWeeklyReportOut:
    prefs = await get_preferences(db, user_id=current_user.id)
    provider = await resolve_provider_spec(db, user_id=current_user.id)
    health_memories = await list_memories(
        db, user_id=current_user.id, category="health", limit=20
    )
    report = await generate_apple_health_weekly_report(
        db,
        user_id=current_user.id,
        user_name=prefs.user_name or current_user.display_name or "朋友",
        tz_name=prefs.timezone or "Asia/Shanghai",
        health_memories_text=format_memories_for_prompt(health_memories),
        provider=provider,
        force=force,
    )
    if report is None:
        raise HTTPException(
            status_code=400, detail="暂无足够的 Apple 健康数据生成周报，请先同步健康数据"
        )
    return report


@router.post("/summarize-records", response_model=list[MemoryItemOut])
async def summarize_health_records(
    use_ai: bool = Query(default=True),
    force: bool = Query(default=True),
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> list[MemoryItemOut]:
    prefs = await get_preferences(db, user_id=current_user.id)
    provider = await resolve_provider_spec(db, user_id=current_user.id) if use_ai else None
    return await summarize_apple_health_records(
        db,
        user_id=current_user.id,
        user_name=prefs.user_name or current_user.display_name or "朋友",
        tz_name=prefs.timezone or "Asia/Shanghai",
        use_ai=use_ai,
        force_recreate=force,
        provider=provider,
    )
