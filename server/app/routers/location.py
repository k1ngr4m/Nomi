from fastapi import APIRouter, Depends, HTTPException, Query
from sqlalchemy.ext.asyncio import AsyncSession

from app.auth import verify_token, verify_token_or_query
from app.db.database import get_db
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
    _token: str = Depends(verify_token_or_query),
    db: AsyncSession = Depends(get_db),
) -> LocationSnapshotOut:
    return await ingest_location(db, payload)


@router.get("/latest", response_model=LocationSnapshotOut)
async def read_latest_location(
    _token: str = Depends(verify_token),
    db: AsyncSession = Depends(get_db),
) -> LocationSnapshotOut:
    latest = await get_latest_location(db)
    if latest is None:
        raise HTTPException(status_code=404, detail="No location reported yet")
    return latest


@router.get("/history", response_model=list[LocationSnapshotOut])
async def read_location_history(
    limit: int = Query(default=30, ge=1, le=200),
    _token: str = Depends(verify_token),
    db: AsyncSession = Depends(get_db),
) -> list[LocationSnapshotOut]:
    return await list_location_history(db, limit=limit)


@router.delete("/{snapshot_id}", status_code=204)
async def remove_location_snapshot(
    snapshot_id: str,
    _token: str = Depends(verify_token),
    db: AsyncSession = Depends(get_db),
) -> None:
    ok = await delete_location_snapshot(db, snapshot_id)
    if not ok:
        raise HTTPException(status_code=404, detail="Location snapshot not found")
