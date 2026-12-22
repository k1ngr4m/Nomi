from fastapi import APIRouter, Depends, status
from sqlalchemy.ext.asyncio import AsyncSession

from app.auth import get_current_session, get_current_user
from app.db.database import get_db
from app.db.models import User, UserSession
from app.schemas import (
    AppleAuthRequest,
    AuthResponse,
    ChangePasswordRequest,
    LoginRequest,
    RegisterRequest,
    ShortcutTokenResponse,
    UserOut,
)
from app.services.auth_service import (
    change_password,
    login_user,
    login_with_apple,
    register_user,
    revoke_session,
    rotate_shortcut_token,
    user_to_out,
)

router = APIRouter(prefix="/api/auth", tags=["auth"])


@router.post("/register", response_model=AuthResponse, status_code=status.HTTP_201_CREATED)
async def register(
    payload: RegisterRequest,
    db: AsyncSession = Depends(get_db),
) -> AuthResponse:
    return await register_user(db, payload)


@router.post("/login", response_model=AuthResponse)
async def login(
    payload: LoginRequest,
    db: AsyncSession = Depends(get_db),
) -> AuthResponse:
    return await login_user(db, payload)


@router.post("/apple", response_model=AuthResponse)
async def apple_login(
    payload: AppleAuthRequest,
    db: AsyncSession = Depends(get_db),
) -> AuthResponse:
    return await login_with_apple(db, payload)


@router.get("/me", response_model=UserOut)
async def read_me(
    current_user: User = Depends(get_current_user),
) -> UserOut:
    return user_to_out(current_user)


@router.post("/logout", status_code=status.HTTP_204_NO_CONTENT)
async def logout(
    session_pair: tuple[User, UserSession] = Depends(get_current_session),
    db: AsyncSession = Depends(get_db),
) -> None:
    await revoke_session(db, session_pair[1])


@router.post("/change-password", response_model=UserOut)
async def update_password(
    payload: ChangePasswordRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> UserOut:
    return await change_password(db, current_user, payload)


@router.post("/shortcut-token/rotate", response_model=ShortcutTokenResponse)
async def reset_shortcut_token(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> ShortcutTokenResponse:
    new_token = await rotate_shortcut_token(db, current_user)
    return ShortcutTokenResponse(shortcut_token=new_token)
