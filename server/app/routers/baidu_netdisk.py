from fastapi import APIRouter, Depends
from sqlalchemy.ext.asyncio import AsyncSession

from app.auth import get_current_user
from app.db.database import get_db
from app.db.models import User
from app.schemas import (
    BaiduNetdiskConfigOut,
    BaiduNetdiskConfigUpdateIn,
    BaiduNetdiskConnectRequest,
    BaiduNetdiskConnectResponse,
    BaiduNetdiskTestRequest,
    BaiduNetdiskTestResponse,
)
from app.services.baidu_netdisk_service import (
    connect_baidu_netdisk,
    delete_baidu_netdisk_config,
    get_baidu_netdisk_config,
    test_baidu_netdisk_connection,
    update_baidu_netdisk_enabled,
)

router = APIRouter(
    prefix="/api/baidu-netdisk",
    tags=["baidu-netdisk"],
)


@router.get("/config", response_model=BaiduNetdiskConfigOut)
async def read_baidu_netdisk_config(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> BaiduNetdiskConfigOut:
    return await get_baidu_netdisk_config(db, user_id=current_user.id)


@router.post("/connect", response_model=BaiduNetdiskConnectResponse)
async def connect_baidu_netdisk_account(
    payload: BaiduNetdiskConnectRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> BaiduNetdiskConnectResponse:
    return await connect_baidu_netdisk(db, user_id=current_user.id, raw_token=payload.token)


@router.put("/config", response_model=BaiduNetdiskConfigOut)
async def write_baidu_netdisk_config(
    payload: BaiduNetdiskConfigUpdateIn,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> BaiduNetdiskConfigOut:
    if payload.is_enabled is None:
        return await get_baidu_netdisk_config(db, user_id=current_user.id)
    return await update_baidu_netdisk_enabled(
        db, user_id=current_user.id, is_enabled=payload.is_enabled
    )


@router.delete("/config", status_code=204)
async def remove_baidu_netdisk_config(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> None:
    await delete_baidu_netdisk_config(db, user_id=current_user.id)


@router.post("/test", response_model=BaiduNetdiskTestResponse)
async def test_baidu_netdisk_config(
    payload: BaiduNetdiskTestRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> BaiduNetdiskTestResponse:
    return await test_baidu_netdisk_connection(
        db, user_id=current_user.id, raw_token=payload.token
    )
