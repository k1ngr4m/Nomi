from fastapi import APIRouter, Depends
from sqlalchemy.ext.asyncio import AsyncSession

from app.auth import get_current_user
from app.db.database import get_db
from app.db.models import User
from app.schemas import (
    McDonaldsConfigOut,
    McDonaldsConfigUpdateIn,
    McDonaldsConnectRequest,
    McDonaldsConnectResponse,
    McDonaldsTestRequest,
    McDonaldsTestResponse,
)
from app.services.mcdonalds_service import (
    connect_mcdonalds,
    delete_mcdonalds_config,
    get_mcdonalds_config,
    test_mcdonalds_connection,
    update_mcdonalds_enabled,
)

router = APIRouter(
    prefix="/api/mcdonalds",
    tags=["mcdonalds"],
)


@router.get("/config", response_model=McDonaldsConfigOut)
async def read_mcdonalds_config(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> McDonaldsConfigOut:
    return await get_mcdonalds_config(db, user_id=current_user.id)


@router.post("/connect", response_model=McDonaldsConnectResponse)
async def connect_mcdonalds_account(
    payload: McDonaldsConnectRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> McDonaldsConnectResponse:
    return await connect_mcdonalds(db, user_id=current_user.id, raw_token=payload.token)


@router.put("/config", response_model=McDonaldsConfigOut)
async def write_mcdonalds_config(
    payload: McDonaldsConfigUpdateIn,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> McDonaldsConfigOut:
    if payload.is_enabled is None:
        return await get_mcdonalds_config(db, user_id=current_user.id)
    return await update_mcdonalds_enabled(
        db, user_id=current_user.id, is_enabled=payload.is_enabled
    )


@router.delete("/config", status_code=204)
async def remove_mcdonalds_config(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> None:
    await delete_mcdonalds_config(db, user_id=current_user.id)


@router.post("/test", response_model=McDonaldsTestResponse)
async def test_mcdonalds_config(
    payload: McDonaldsTestRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> McDonaldsTestResponse:
    return await test_mcdonalds_connection(
        db, user_id=current_user.id, raw_token=payload.token
    )
