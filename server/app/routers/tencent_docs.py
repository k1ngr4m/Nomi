from fastapi import APIRouter, Depends
from sqlalchemy.ext.asyncio import AsyncSession

from app.auth import get_current_user
from app.db.database import get_db
from app.db.models import User
from app.schemas import (
    TencentDocsConfigOut,
    TencentDocsConfigUpdateIn,
    TencentDocsConnectRequest,
    TencentDocsConnectResponse,
    TencentDocsTestRequest,
    TencentDocsTestResponse,
)
from app.services.tencent_docs_service import (
    connect_tencent_docs,
    delete_tencent_docs_config,
    get_tencent_docs_config,
    test_tencent_docs_connection,
    update_tencent_docs_enabled,
)

router = APIRouter(
    prefix="/api/tencent-docs",
    tags=["tencent-docs"],
)


@router.get("/config", response_model=TencentDocsConfigOut)
async def read_tencent_docs_config(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> TencentDocsConfigOut:
    return await get_tencent_docs_config(db, user_id=current_user.id)


@router.post("/connect", response_model=TencentDocsConnectResponse)
async def connect_tencent_docs_account(
    payload: TencentDocsConnectRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> TencentDocsConnectResponse:
    return await connect_tencent_docs(db, user_id=current_user.id, raw_token=payload.token)


@router.put("/config", response_model=TencentDocsConfigOut)
async def write_tencent_docs_config(
    payload: TencentDocsConfigUpdateIn,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> TencentDocsConfigOut:
    if payload.is_enabled is None:
        return await get_tencent_docs_config(db, user_id=current_user.id)
    return await update_tencent_docs_enabled(
        db, user_id=current_user.id, is_enabled=payload.is_enabled
    )


@router.delete("/config", status_code=204)
async def remove_tencent_docs_config(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> None:
    await delete_tencent_docs_config(db, user_id=current_user.id)


@router.post("/test", response_model=TencentDocsTestResponse)
async def test_tencent_docs_config(
    payload: TencentDocsTestRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> TencentDocsTestResponse:
    return await test_tencent_docs_connection(
        db, user_id=current_user.id, raw_token=payload.token
    )
