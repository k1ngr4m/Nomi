from fastapi import APIRouter, Depends, Query
from sqlalchemy.ext.asyncio import AsyncSession

from app.auth import get_current_user, get_current_user_or_shortcut
from app.db.database import get_db
from app.db.models import User
from app.schemas import (
    ICostConfigIn,
    ICostStateOut,
    ICostSyncNoopRequest,
    ICostSyncRequest,
    ICostSyncSignalOut,
)
from app.services.icost_service import (
    clear_icost_data,
    get_icost_state,
    record_icost_sync_noop,
    set_icost_enabled,
    sync_broker,
    sync_icost_snapshot,
)
from app.services.settings_service import get_preferences

router = APIRouter(
    prefix="/api/icost",
    tags=["icost"],
)


@router.get("/summary", response_model=ICostStateOut)
async def read_icost_summary(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> ICostStateOut:
    prefs = await get_preferences(db, user_id=current_user.id)
    return await get_icost_state(
        db,
        user_id=current_user.id,
        tz_name=prefs.timezone or "Asia/Shanghai",
        include_sync_token=True,
    )


@router.put("/config", response_model=ICostStateOut)
async def update_icost_config(
    payload: ICostConfigIn,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> ICostStateOut:
    prefs = await get_preferences(db, user_id=current_user.id)
    return await set_icost_enabled(
        db,
        user_id=current_user.id,
        is_enabled=payload.is_enabled,
        tz_name=prefs.timezone or "Asia/Shanghai",
    )


@router.post("/request-sync", response_model=ICostStateOut)
async def request_icost_sync(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> ICostStateOut:
    prefs = await get_preferences(db, user_id=current_user.id)
    await sync_broker.request_and_wait(
        user_id=current_user.id,
        reason="manual",
        wait_seconds=4.5,
        force=True,
    )
    return await get_icost_state(
        db,
        user_id=current_user.id,
        tz_name=prefs.timezone or "Asia/Shanghai",
        include_sync_token=True,
    )


@router.delete("/data", response_model=ICostStateOut)
async def delete_icost_data(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> ICostStateOut:
    prefs = await get_preferences(db, user_id=current_user.id)
    return await clear_icost_data(
        db,
        user_id=current_user.id,
        tz_name=prefs.timezone or "Asia/Shanghai",
    )


@router.get("/sync-signal", response_model=ICostSyncSignalOut)
async def poll_icost_sync_signal(
    timeout: float = Query(default=25.0, ge=1.0, le=25.0),
    current_user: User = Depends(get_current_user_or_shortcut),
) -> ICostSyncSignalOut:
    return await sync_broker.wait_for_signal(
        user_id=current_user.id,
        timeout_seconds=timeout,
    )


@router.post("/sync", response_model=ICostStateOut)
async def sync_icost(
    payload: ICostSyncRequest,
    current_user: User = Depends(get_current_user_or_shortcut),
    db: AsyncSession = Depends(get_db),
) -> ICostStateOut:
    return await sync_icost_snapshot(db, user_id=current_user.id, payload=payload)


@router.post("/sync-noop")
async def sync_icost_noop(
    payload: ICostSyncNoopRequest,
    current_user: User = Depends(get_current_user_or_shortcut),
    db: AsyncSession = Depends(get_db),
) -> dict:
    return await record_icost_sync_noop(db, user_id=current_user.id, payload=payload)
