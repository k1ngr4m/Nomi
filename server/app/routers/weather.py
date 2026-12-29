from fastapi import APIRouter, Depends, HTTPException
from sqlalchemy.ext.asyncio import AsyncSession

from app.auth import get_current_user
from app.db.database import get_db
from app.db.models import User
from app.schemas import (
    QWeatherConfigIn,
    QWeatherConfigOut,
    QWeatherTestRequest,
    QWeatherTestResponse,
)
from app.services.weather_service import (
    QWeatherError,
    delete_qweather_config,
    get_qweather_config,
    test_qweather_connection,
    update_qweather_config,
)

router = APIRouter(
    prefix="/api/weather",
    tags=["weather"],
)


@router.get("/config", response_model=QWeatherConfigOut)
async def read_weather_config(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> QWeatherConfigOut:
    return await get_qweather_config(db, user_id=current_user.id)


@router.put("/config", response_model=QWeatherConfigOut)
async def write_weather_config(
    payload: QWeatherConfigIn,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> QWeatherConfigOut:
    try:
        return await update_qweather_config(db, user_id=current_user.id, patch=payload)
    except QWeatherError as exc:
        raise HTTPException(status_code=exc.status or 400, detail=str(exc)) from exc


@router.delete("/config", status_code=204)
async def remove_weather_config(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> None:
    await delete_qweather_config(db, user_id=current_user.id)


@router.post("/test", response_model=QWeatherTestResponse)
async def test_weather_config(
    payload: QWeatherTestRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> QWeatherTestResponse:
    return await test_qweather_connection(db, user_id=current_user.id, payload=payload)
