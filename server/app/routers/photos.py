from fastapi import APIRouter, Depends
from sqlalchemy.ext.asyncio import AsyncSession

from app.auth import get_current_user
from app.db.database import get_db
from app.db.models import User
from app.schemas import PhotosConfigIn, PhotosStateOut, PhotosSyncRequest
from app.services.photos_service import (
    clear_photos_data,
    get_photos_state,
    set_photos_enabled,
    sync_photos_snapshot,
)

router = APIRouter(
    prefix="/api/photos",
    tags=["photos"],
)


@router.get("/summary", response_model=PhotosStateOut)
async def read_photos_summary(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> PhotosStateOut:
    return await get_photos_state(db, user_id=current_user.id)


@router.put("/config", response_model=PhotosStateOut)
async def update_photos_config(
    payload: PhotosConfigIn,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> PhotosStateOut:
    return await set_photos_enabled(
        db, user_id=current_user.id, is_enabled=payload.is_enabled
    )


@router.post("/sync", response_model=PhotosStateOut)
async def sync_photos(
    payload: PhotosSyncRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> PhotosStateOut:
    return await sync_photos_snapshot(db, user_id=current_user.id, payload=payload)


@router.delete("/data", response_model=PhotosStateOut)
async def delete_photos_data(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> PhotosStateOut:
    return await clear_photos_data(db, user_id=current_user.id)
