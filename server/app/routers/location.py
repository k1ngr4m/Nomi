from fastapi import APIRouter, Depends, HTTPException, Query
from sqlalchemy.ext.asyncio import AsyncSession

from app.auth import get_current_user, get_current_user_or_shortcut
from app.db.database import get_db
from app.db.models import User
from app.schemas import LocationSnapshotOut, LocationUpdateRequest
from app.services.location_service import (
    delete_location_snapshot,
    get_latest_location,
    ingest_location,
    list_location_history,
)

router = APIRouter(prefix="/api/location", tags=["location"])


@router.post("/update", response_model=LocationSnapshotOut, status_code=201)
async def update_location(
    payload: LocationUpdateRequest,
    current_user: User = Depends(get_current_user_or_shortcut),
    db: AsyncSession = Depends(get_db),
) -> LocationSnapshotOut:
    return await ingest_location(db, user_id=current_user.id, payload=payload)


@router.get("/latest", response_model=LocationSnapshotOut)
async def read_latest_location(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> LocationSnapshotOut:
    latest = await get_latest_location(db, user_id=current_user.id)
    if latest is None:
        raise HTTPException(status_code=404, detail="No location reported yet")
    return latest


@router.get("/history", response_model=list[LocationSnapshotOut])
async def read_location_history(
    limit: int = Query(default=30, ge=1, le=200),
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> list[LocationSnapshotOut]:
    return await list_location_history(db, user_id=current_user.id, limit=limit)


@router.delete("/{snapshot_id}", status_code=204)
async def remove_location_snapshot(
    snapshot_id: str,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> None:
    ok = await delete_location_snapshot(db, user_id=current_user.id, snapshot_id=snapshot_id)
    if not ok:
        raise HTTPException(status_code=404, detail="Location snapshot not found")
