from fastapi import APIRouter, Depends, status
from sqlalchemy.ext.asyncio import AsyncSession

from app.auth import get_current_session
from app.db.database import get_db
from app.db.models import User, UserSession
from app.schemas import (
    DeviceHeartbeatRequest,
    DeviceOut,
    DevicePermissionsUpdateRequest,
)
from app.services.device_service import (
    get_user_device,
    list_user_devices,
    logout_device,
    record_heartbeat,
    remove_device,
    update_device_permissions,
)

router = APIRouter(prefix="/api/devices", tags=["devices"])


@router.get("", response_model=list[DeviceOut])
async def get_devices(
    session_pair: tuple[User, UserSession] = Depends(get_current_session),
    db: AsyncSession = Depends(get_db),
) -> list[DeviceOut]:
    user, session = session_pair
    return await list_user_devices(db, user.id, session)


@router.post("/heartbeat", response_model=DeviceOut)
async def heartbeat_device(
    payload: DeviceHeartbeatRequest,
    session_pair: tuple[User, UserSession] = Depends(get_current_session),
    db: AsyncSession = Depends(get_db),
) -> DeviceOut:
    user, session = session_pair
    return await record_heartbeat(db, user.id, session, payload)


@router.get("/{device_id}", response_model=DeviceOut)
async def get_device_detail(
    device_id: str,
    session_pair: tuple[User, UserSession] = Depends(get_current_session),
    db: AsyncSession = Depends(get_db),
) -> DeviceOut:
    user, session = session_pair
    return await get_user_device(db, user.id, device_id, session)


@router.patch("/{device_id}/permissions", response_model=DeviceOut)
async def patch_device_permissions(
    device_id: str,
    payload: DevicePermissionsUpdateRequest,
    session_pair: tuple[User, UserSession] = Depends(get_current_session),
    db: AsyncSession = Depends(get_db),
) -> DeviceOut:
    user, session = session_pair
    return await update_device_permissions(db, user.id, device_id, session, payload)


@router.post("/{device_id}/logout", response_model=DeviceOut)
async def remote_logout_device(
    device_id: str,
    session_pair: tuple[User, UserSession] = Depends(get_current_session),
    db: AsyncSession = Depends(get_db),
) -> DeviceOut:
    user, session = session_pair
    return await logout_device(db, user.id, device_id, session)


@router.delete("/{device_id}", status_code=status.HTTP_204_NO_CONTENT)
async def delete_device(
    device_id: str,
    session_pair: tuple[User, UserSession] = Depends(get_current_session),
    db: AsyncSession = Depends(get_db),
) -> None:
    user, session = session_pair
    await remove_device(db, user.id, device_id, session)
