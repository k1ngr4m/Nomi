from fastapi import APIRouter, Depends, Query
from sqlalchemy.ext.asyncio import AsyncSession

from app.auth import get_current_user
from app.db.database import get_db
from app.db.models import User
from app.schemas import (
    MusicConnectorsStateOut,
    MusicLyricResponse,
    MusicPlatformConfigOut,
    MusicPlatformConfigUpdateIn,
    MusicPlatformConnectRequest,
    MusicPlatformConnectResponse,
    MusicPlatformLiteral,
    MusicPlatformTestRequest,
    MusicPlatformTestResponse,
    MusicPlaybackResolveRequest,
    MusicPlaybackResolveResponse,
)
from app.services.music_service import (
    connect_music_platform,
    delete_music_platform_config,
    fetch_music_lyric,
    get_all_music_configs,
    get_music_platform_config,
    resolve_music_playback,
    test_music_platform_connection,
    update_music_platform_config,
)

router = APIRouter(
    prefix="/api/music",
    tags=["music"],
)


@router.get("/configs", response_model=MusicConnectorsStateOut)
async def read_all_music_configs(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> MusicConnectorsStateOut:
    return await get_all_music_configs(db, user_id=current_user.id)


@router.post("/resolve", response_model=MusicPlaybackResolveResponse)
async def resolve_track_playback(
    payload: MusicPlaybackResolveRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> MusicPlaybackResolveResponse:
    return await resolve_music_playback(db, user_id=current_user.id, req=payload)


@router.get("/{platform}/lyric", response_model=MusicLyricResponse)
async def read_track_lyric(
    platform: MusicPlatformLiteral,
    lyric_id: str = Query(..., min_length=1, max_length=128),
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> MusicLyricResponse:
    return await fetch_music_lyric(
        db,
        user_id=current_user.id,
        platform=platform,
        lyric_id=lyric_id,
    )


@router.get("/{platform}/config", response_model=MusicPlatformConfigOut)
async def read_music_platform_config(
    platform: MusicPlatformLiteral,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> MusicPlatformConfigOut:
    return await get_music_platform_config(
        db,
        user_id=current_user.id,
        platform=platform,
    )


@router.post("/{platform}/connect", response_model=MusicPlatformConnectResponse)
async def connect_music_platform_account(
    platform: MusicPlatformLiteral,
    payload: MusicPlatformConnectRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> MusicPlatformConnectResponse:
    return await connect_music_platform(
        db,
        user_id=current_user.id,
        platform=platform,
        raw_cookie=payload.cookie,
    )


@router.put("/{platform}/config", response_model=MusicPlatformConfigOut)
async def write_music_platform_config(
    platform: MusicPlatformLiteral,
    payload: MusicPlatformConfigUpdateIn,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> MusicPlatformConfigOut:
    return await update_music_platform_config(
        db,
        user_id=current_user.id,
        platform=platform,
        is_enabled=payload.is_enabled,
        clear_cookie=payload.clear_cookie,
    )


@router.delete("/{platform}/config", status_code=204)
async def remove_music_platform_config(
    platform: MusicPlatformLiteral,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> None:
    await delete_music_platform_config(
        db,
        user_id=current_user.id,
        platform=platform,
    )


@router.post("/{platform}/test", response_model=MusicPlatformTestResponse)
async def test_music_platform_config(
    platform: MusicPlatformLiteral,
    payload: MusicPlatformTestRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> MusicPlatformTestResponse:
    return await test_music_platform_connection(
        db,
        user_id=current_user.id,
        platform=platform,
        raw_cookie=payload.cookie,
    )
