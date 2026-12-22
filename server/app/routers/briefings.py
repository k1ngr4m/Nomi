from fastapi import APIRouter, Depends, HTTPException, Query
from sqlalchemy.ext.asyncio import AsyncSession

from app.auth import get_current_user
from app.db.database import get_db
from app.db.models import User
from app.schemas import BriefingOut
from app.services.briefing_service import (
    generate_today_briefing,
    get_today_briefing,
    list_briefings,
    mark_briefing_read,
)

router = APIRouter(
    prefix="/api/briefings",
    tags=["briefings"],
)


@router.get("/today", response_model=BriefingOut | None)
async def fetch_today_briefing(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> BriefingOut | None:
    return await get_today_briefing(db, user_id=current_user.id)


@router.get("", response_model=list[BriefingOut])
async def fetch_briefing_history(
    limit: int = Query(default=14, ge=1, le=60),
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> list[BriefingOut]:
    return await list_briefings(db, user_id=current_user.id, limit=limit)


@router.post("/generate", response_model=BriefingOut)
async def trigger_generate_briefing(
    force: bool = Query(default=True),
    provider_id: str | None = Query(default=None),
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> BriefingOut:
    return await generate_today_briefing(
        db, user_id=current_user.id, force=force, provider_id=provider_id
    )


@router.post("/{briefing_id}/read", response_model=BriefingOut)
async def set_briefing_read(
    briefing_id: str,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> BriefingOut:
    updated = await mark_briefing_read(db, user_id=current_user.id, briefing_id=briefing_id)
    if updated is None:
        raise HTTPException(status_code=404, detail="Briefing not found")
    return updated
