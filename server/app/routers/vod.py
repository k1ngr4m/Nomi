from fastapi import APIRouter, Depends, Query
from fastapi.responses import PlainTextResponse
from sqlalchemy.ext.asyncio import AsyncSession

from app.auth import get_current_user
from app.db.database import get_db
from app.db.models import User
from app.schemas import (
    VodDetailResponse,
    VodSearchResponse,
    VodSourceCreateIn,
    VodSourceOut,
    VodSourcesStateOut,
    VodSourceTestIn,
    VodSourceTestResponse,
    VodSourceUpdateIn,
    VodWatchHistoryOut,
    VodWatchHistoryUpsertIn,
)
from app.services.vod_service import (
    create_vod_source,
    delete_vod_source,
    delete_watch_history,
    fetch_vod_detail,
    list_vod_sources,
    list_watch_history,
    proxy_m3u8_playlist,
    search_vod_across_sources,
    test_vod_source,
    update_vod_source,
    upsert_watch_history,
)

router = APIRouter(
    prefix="/api/vod",
    tags=["vod"],
)


@router.get("/sources", response_model=VodSourcesStateOut)
async def read_vod_sources(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> VodSourcesStateOut:
    return await list_vod_sources(db, user_id=current_user.id)


@router.post("/sources", response_model=VodSourceOut, status_code=201)
async def add_vod_source(
    payload: VodSourceCreateIn,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> VodSourceOut:
    return await create_vod_source(db, user_id=current_user.id, payload=payload)


@router.put("/sources/{source_id}", response_model=VodSourceOut)
async def edit_vod_source(
    source_id: str,
    payload: VodSourceUpdateIn,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> VodSourceOut:
    return await update_vod_source(
        db, user_id=current_user.id, source_id=source_id, payload=payload
    )


@router.delete("/sources/{source_id}", status_code=204)
async def remove_vod_source(
    source_id: str,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> None:
    await delete_vod_source(db, user_id=current_user.id, source_id=source_id)


@router.post("/sources/test", response_model=VodSourceTestResponse)
async def check_vod_source(
    payload: VodSourceTestIn,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> VodSourceTestResponse:
    return await test_vod_source(
        db,
        user_id=current_user.id,
        base_url=payload.base_url,
        source_id=payload.source_id,
        custom_headers=payload.custom_headers,
    )


@router.get("/search", response_model=VodSearchResponse)
async def search_vod(
    q: str = Query(..., min_length=1, max_length=120),
    source_id: str | None = Query(default=None),
    limit: int = Query(default=20, ge=1, le=50),
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> VodSearchResponse:
    return await search_vod_across_sources(
        db, user_id=current_user.id, query=q, source_id=source_id, limit=limit
    )


@router.get("/detail", response_model=VodDetailResponse)
async def read_vod_detail(
    source_id: str = Query(..., min_length=1),
    vod_id: str = Query(..., min_length=1),
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> VodDetailResponse:
    return await fetch_vod_detail(
        db, user_id=current_user.id, source_id=source_id, vod_id=vod_id
    )


@router.get("/history", response_model=list[VodWatchHistoryOut])
async def read_vod_history(
    limit: int = Query(default=30, ge=1, le=100),
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> list[VodWatchHistoryOut]:
    return await list_watch_history(db, user_id=current_user.id, limit=limit)


@router.put("/history", response_model=VodWatchHistoryOut)
async def save_vod_history(
    payload: VodWatchHistoryUpsertIn,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> VodWatchHistoryOut:
    return await upsert_watch_history(db, user_id=current_user.id, payload=payload)


@router.delete("/history/{history_id}", status_code=204)
async def remove_vod_history(
    history_id: str,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> None:
    await delete_watch_history(db, user_id=current_user.id, history_id=history_id)


@router.get("/proxy/m3u8")
async def proxy_m3u8(
    url: str = Query(..., min_length=8, max_length=2000),
    strip_ads: bool = Query(default=True),
    current_user: User = Depends(get_current_user),
) -> PlainTextResponse:
    del current_user
    rewritten = await proxy_m3u8_playlist(url=url, strip_ads=strip_ads)
    return PlainTextResponse(
        content=rewritten,
        media_type="application/vnd.apple.mpegurl",
        headers={"Cache-Control": "no-store"},
    )
