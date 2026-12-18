from fastapi import APIRouter, Depends, HTTPException, Query
from sqlalchemy.ext.asyncio import AsyncSession

from app.auth import verify_token, verify_token_or_query
from app.db.database import get_db
from app.schemas import SMSIngestRequest, SyncedSMSOut
from app.services.sms_service import delete_sms, ingest_sms, list_recent_sms

router = APIRouter(prefix="/api/sms", tags=["sms"])


@router.post("/ingest", response_model=SyncedSMSOut, status_code=201)
async def receive_sms(
    payload: SMSIngestRequest,
    _token: str = Depends(verify_token_or_query),
    db: AsyncSession = Depends(get_db),
) -> SyncedSMSOut:
    return await ingest_sms(db, payload)


@router.get("/recent", response_model=list[SyncedSMSOut])
async def get_recent_sms(
    limit: int = Query(default=30, ge=1, le=100),
    _token: str = Depends(verify_token),
    db: AsyncSession = Depends(get_db),
) -> list[SyncedSMSOut]:
    return await list_recent_sms(db, limit=limit)


@router.delete("/{sms_id}", status_code=204)
async def remove_sms(
    sms_id: str,
    _token: str = Depends(verify_token),
    db: AsyncSession = Depends(get_db),
) -> None:
    ok = await delete_sms(db, sms_id)
    if not ok:
        raise HTTPException(status_code=404, detail="SMS not found")
