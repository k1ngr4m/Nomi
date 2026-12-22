from fastapi import APIRouter, Depends
from sqlalchemy.ext.asyncio import AsyncSession

from app.auth import get_current_user
from app.db.database import get_db
from app.db.models import User
from app.schemas import (
    TencentMapConfigOut,
    TencentMapConfigUpdateIn,
    TencentMapConnectRequest,
    TencentMapConnectResponse,
    TencentMapTestRequest,
    TencentMapTestResponse,
)
from app.services.tencent_map_service import (
    connect_tencent_map,
    delete_tencent_map_config,
    get_tencent_map_config,
    test_tencent_map_connection,
    update_tencent_map_enabled,
)

router = APIRouter(
    prefix="/api/tencent-map",
    tags=["tencent-map"],
)


@router.get("/config", response_model=TencentMapConfigOut)
async def read_tencent_map_config(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> TencentMapConfigOut:
    return await get_tencent_map_config(db, user_id=current_user.id)


@router.post("/connect", response_model=TencentMapConnectResponse)
async def connect_tencent_map_account(
    payload: TencentMapConnectRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> TencentMapConnectResponse:
    return await connect_tencent_map(
        db, user_id=current_user.id, raw_key=payload.api_key
    )


@router.put("/config", response_model=TencentMapConfigOut)
async def write_tencent_map_config(
    payload: TencentMapConfigUpdateIn,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> TencentMapConfigOut:
    if payload.is_enabled is None:
        return await get_tencent_map_config(db, user_id=current_user.id)
    return await update_tencent_map_enabled(
        db, user_id=current_user.id, is_enabled=payload.is_enabled
    )


@router.delete("/config", status_code=204)
async def remove_tencent_map_config(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> None:
    await delete_tencent_map_config(db, user_id=current_user.id)


@router.post("/test", response_model=TencentMapTestResponse)
async def test_tencent_map_config(
    payload: TencentMapTestRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> TencentMapTestResponse:
    return await test_tencent_map_connection(
        db, user_id=current_user.id, raw_key=payload.api_key
    )
