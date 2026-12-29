from fastapi import APIRouter, Depends, HTTPException
from sqlalchemy.ext.asyncio import AsyncSession

from app.auth import get_current_user
from app.db.database import get_db
from app.db.models import User
from app.schemas import (
    SfExpressConfigOut,
    SfExpressConfigUpdateIn,
    SfExpressConnectRequest,
    SfExpressConnectResponse,
    SfExpressParcelListResponse,
    SfExpressParcelRefreshResponse,
    SfExpressTestRequest,
    SfExpressTestResponse,
)
from app.services.sf_express_service import (
    SfExpressError,
    connect_sf_express,
    delete_sf_express_config,
    delete_sf_parcel,
    get_sf_express_config,
    list_sf_parcels,
    refresh_active_sf_parcels,
    test_sf_express_connection,
    update_sf_express_config,
)

router = APIRouter(
    prefix="/api/sf-express",
    tags=["sf-express"],
)


@router.get("/config", response_model=SfExpressConfigOut)
async def read_sf_express_config(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> SfExpressConfigOut:
    return await get_sf_express_config(db, user_id=current_user.id)


@router.post("/connect", response_model=SfExpressConnectResponse)
async def connect_sf_express_account(
    payload: SfExpressConnectRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> SfExpressConnectResponse:
    return await connect_sf_express(
        db,
        user_id=current_user.id,
        partner_id=payload.partner_id,
        check_word=payload.check_word,
        environment=payload.environment,
        default_check_phone=payload.default_check_phone,
        monthly_card=payload.monthly_card,
    )


@router.put("/config", response_model=SfExpressConfigOut)
async def write_sf_express_config(
    payload: SfExpressConfigUpdateIn,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> SfExpressConfigOut:
    try:
        return await update_sf_express_config(
            db,
            user_id=current_user.id,
            is_enabled=payload.is_enabled,
            environment=payload.environment,
            default_check_phone=payload.default_check_phone,
            monthly_card=payload.monthly_card,
        )
    except SfExpressError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc


@router.delete("/config", status_code=204)
async def remove_sf_express_config(
    environment: str | None = None,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> None:
    try:
        await delete_sf_express_config(
            db, user_id=current_user.id, environment=environment
        )
    except SfExpressError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc


@router.post("/test", response_model=SfExpressTestResponse)
async def test_sf_express_config(
    payload: SfExpressTestRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> SfExpressTestResponse:
    return await test_sf_express_connection(
        db,
        user_id=current_user.id,
        partner_id=payload.partner_id,
        check_word=payload.check_word,
        environment=payload.environment,
    )


@router.get("/parcels", response_model=SfExpressParcelListResponse)
async def read_sf_express_parcels(
    include_delivered: bool = True,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> SfExpressParcelListResponse:
    parcels = await list_sf_parcels(
        db, user_id=current_user.id, include_delivered=include_delivered
    )
    return SfExpressParcelListResponse(parcels=parcels)


@router.post("/parcels/refresh", response_model=SfExpressParcelRefreshResponse)
async def refresh_sf_express_parcels(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> SfExpressParcelRefreshResponse:
    return await refresh_active_sf_parcels(db, user_id=current_user.id)


@router.delete("/parcels/{waybill_no}", status_code=204)
async def remove_sf_express_parcel(
    waybill_no: str,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> None:
    try:
        await delete_sf_parcel(db, user_id=current_user.id, waybill_no=waybill_no)
    except SfExpressError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc
