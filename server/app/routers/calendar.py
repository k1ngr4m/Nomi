from fastapi import APIRouter, Depends, Query
from sqlalchemy.ext.asyncio import AsyncSession

from app.auth import get_current_user
from app.db.database import get_db
from app.db.models import User
from app.schemas import CalendarSyncRequest, CalendarSyncResponse, SyncedEventOut
from app.services.calendar_service import list_upcoming_events, sync_events

router = APIRouter(
    prefix="/api/calendar",
    tags=["calendar"],
)


@router.post("/sync", response_model=CalendarSyncResponse)
async def sync_calendar_events(
    payload: CalendarSyncRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> CalendarSyncResponse:
    return await sync_events(db, user_id=current_user.id, payload=payload)


@router.get("/upcoming", response_model=list[SyncedEventOut])
async def get_upcoming_events(
    days_ahead: int = Query(default=7, ge=1, le=30),
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> list[SyncedEventOut]:
    return await list_upcoming_events(db, user_id=current_user.id, days_ahead=days_ahead)
