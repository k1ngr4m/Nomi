from fastapi import APIRouter, Depends
from sqlalchemy.ext.asyncio import AsyncSession

from app.auth import get_current_user
from app.db.database import get_db
from app.db.models import User
from app.schemas import (
    AppleHealthConfigIn,
    AppleHealthStateOut,
    AppleHealthSyncRequest,
)
from app.services.apple_health_service import (
    clear_apple_health_data,
    get_apple_health_state,
    set_apple_health_enabled,
    sync_apple_health_snapshot,
)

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
