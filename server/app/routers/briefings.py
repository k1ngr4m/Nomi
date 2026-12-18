from fastapi import APIRouter, Depends, HTTPException, Query
from sqlalchemy.ext.asyncio import AsyncSession

from app.auth import verify_token
from app.db.database import get_db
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
    dependencies=[Depends(verify_token)],
)


@router.get("/today", response_model=BriefingOut | None)
async def fetch_today_briefing(
    db: AsyncSession = Depends(get_db),
) -> BriefingOut | None:
    return await get_today_briefing(db)


@router.get("", response_model=list[BriefingOut])
async def fetch_briefing_history(
    limit: int = Query(default=14, ge=1, le=60),
    db: AsyncSession = Depends(get_db),
) -> list[BriefingOut]:
    return await list_briefings(db, limit=limit)


@router.post("/generate", response_model=BriefingOut)
async def trigger_generate_briefing(
    force: bool = Query(default=True),
    provider_id: str | None = Query(default=None),
    db: AsyncSession = Depends(get_db),
) -> BriefingOut:
    return await generate_today_briefing(db, force=force, provider_id=provider_id)


@router.post("/{briefing_id}/read", response_model=BriefingOut)
async def set_briefing_read(
    briefing_id: str,
    db: AsyncSession = Depends(get_db),
) -> BriefingOut:
    updated = await mark_briefing_read(db, briefing_id)
    if updated is None:
        raise HTTPException(status_code=404, detail="Briefing not found")
    return updated
