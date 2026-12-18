from fastapi import APIRouter, Depends, HTTPException, Query
from sqlalchemy.ext.asyncio import AsyncSession

from app.auth import verify_token, verify_token_or_query
from app.db.database import get_db
from app.schemas import VehicleSnapshotOut, VehicleStatusIngestRequest
from app.services.vehicle_service import (
    delete_vehicle_snapshot,
    get_latest_vehicle_status,
    ingest_vehicle_status,
    list_vehicle_history,
)

router = APIRouter(prefix="/api/vehicle", tags=["vehicle"])


@router.post("/status", response_model=VehicleSnapshotOut, status_code=201)
async def receive_vehicle_status(
    payload: VehicleStatusIngestRequest,
    _token: str = Depends(verify_token_or_query),
    db: AsyncSession = Depends(get_db),
) -> VehicleSnapshotOut:
    return await ingest_vehicle_status(db, payload)


@router.get("/status/latest", response_model=VehicleSnapshotOut)
async def get_latest_status(
    vehicle_name: str | None = Query(default=None),
    _token: str = Depends(verify_token),
    db: AsyncSession = Depends(get_db),
) -> VehicleSnapshotOut:
    latest = await get_latest_vehicle_status(db, vehicle_name)
    if latest is None:
        raise HTTPException(status_code=404, detail="No vehicle status reported yet")
    return latest


@router.get("/status/history", response_model=list[VehicleSnapshotOut])
async def get_status_history(
    limit: int = Query(default=30, ge=1, le=200),
    vehicle_name: str | None = Query(default=None),
    _token: str = Depends(verify_token),
    db: AsyncSession = Depends(get_db),
) -> list[VehicleSnapshotOut]:
    return await list_vehicle_history(db, limit=limit, vehicle_name=vehicle_name)


@router.delete("/status/{snapshot_id}", status_code=204)
async def remove_snapshot(
    snapshot_id: str,
    _token: str = Depends(verify_token),
    db: AsyncSession = Depends(get_db),
) -> None:
    ok = await delete_vehicle_snapshot(db, snapshot_id)
    if not ok:
        raise HTTPException(status_code=404, detail="Vehicle snapshot not found")
