from fastapi import APIRouter, Depends, Query
from sqlalchemy.ext.asyncio import AsyncSession

from app.auth import get_current_user
from app.db.database import get_db
from app.db.models import User
from app.schemas import (
    WeComConfigOut,
    WeComConfigUpdateIn,
    WeComConnectResponse,
    WeComManualConnectRequest,
    WeComQrPollResponse,
    WeComQrStartResponse,
    WeComTestResponse,
)
from app.services.wecom_service import (
    connect_wecom_manual,
    delete_wecom_config,
    get_wecom_config,
    poll_wecom_qr_session,
    start_wecom_qr_session,
    test_wecom_connection,
    update_wecom_enabled,
)

router = APIRouter(
    prefix="/api/wecom",
    tags=["wecom"],
)


@router.get("/config", response_model=WeComConfigOut)
async def read_wecom_config(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> WeComConfigOut:
    return await get_wecom_config(db, user_id=current_user.id)


@router.post("/qr/start", response_model=WeComQrStartResponse)
async def create_wecom_qr_session(
    plat: int = Query(default=1, ge=0, le=3),
    current_user: User = Depends(get_current_user),
) -> WeComQrStartResponse:
    _ = current_user
    return await start_wecom_qr_session(plat=plat)


@router.get("/qr/poll", response_model=WeComQrPollResponse)
async def check_wecom_qr_session(
    scode: str = Query(..., min_length=1, max_length=128),
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> WeComQrPollResponse:
    return await poll_wecom_qr_session(db, user_id=current_user.id, scode=scode)


@router.post("/connect", response_model=WeComConnectResponse)
async def connect_wecom_account_manual(
    payload: WeComManualConnectRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> WeComConnectResponse:
    return await connect_wecom_manual(
        db,
        user_id=current_user.id,
        bot_id=payload.bot_id,
        secret=payload.secret,
    )


@router.put("/config", response_model=WeComConfigOut)
async def write_wecom_config(
    payload: WeComConfigUpdateIn,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> WeComConfigOut:
    if payload.is_enabled is None:
        return await get_wecom_config(db, user_id=current_user.id)
    return await update_wecom_enabled(
        db, user_id=current_user.id, is_enabled=payload.is_enabled
    )


@router.delete("/config", status_code=204)
async def remove_wecom_config(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> None:
    await delete_wecom_config(db, user_id=current_user.id)


@router.post("/test", response_model=WeComTestResponse)
async def test_wecom_config(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> WeComTestResponse:
    return await test_wecom_connection(db, user_id=current_user.id)
