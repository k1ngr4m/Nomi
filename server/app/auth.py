from fastapi import Depends, HTTPException, Query, status
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from sqlalchemy.ext.asyncio import AsyncSession

from app.db.database import get_db, get_session_factory
from app.db.models import User, UserSession
from app.services.auth_service import resolve_session_user, resolve_shortcut_user

security = HTTPBearer(auto_error=False)


async def get_current_session(
    credentials: HTTPAuthorizationCredentials | None = Depends(security),
    db: AsyncSession = Depends(get_db),
) -> tuple[User, UserSession]:
    if credentials is None or not credentials.credentials:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="未登录或登录凭证缺失",
            headers={"WWW-Authenticate": "Bearer"},
        )
    resolved = await resolve_session_user(db, credentials.credentials)
    if resolved is None:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="登录已失效，请重新登录",
            headers={"WWW-Authenticate": "Bearer"},
        )
    return resolved


async def get_current_user(
    session_pair: tuple[User, UserSession] = Depends(get_current_session),
) -> User:
    return session_pair[0]


async def get_current_user_detached(
    credentials: HTTPAuthorizationCredentials | None = Depends(security),
) -> User:
    """Authenticate using a short-lived DB session that is immediately closed before returning.

    Use this on long-lived StreamingResponse/SSE routes so database pool connections
    are never pinned for the duration of an open SSE stream.
    """
    if credentials is None or not credentials.credentials:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="未登录或登录凭证缺失",
            headers={"WWW-Authenticate": "Bearer"},
        )
    factory = get_session_factory()
    async with factory() as db:
        resolved = await resolve_session_user(db, credentials.credentials)
        if resolved is None:
            raise HTTPException(
                status_code=status.HTTP_401_UNAUTHORIZED,
                detail="登录已失效，请重新登录",
                headers={"WWW-Authenticate": "Bearer"},
            )
        user = resolved[0]
        db.expunge(user)
        return user


async def get_current_user_or_shortcut(
    credentials: HTTPAuthorizationCredentials | None = Depends(security),
    token: str | None = Query(default=None),
    db: AsyncSession = Depends(get_db),
) -> User:
    """Allows a user session token, a per-user shortcut token (header or ?token=),
    or legacy NOMI_ACCESS_TOKEN mapped to the first admin user."""
    candidate = credentials.credentials if credentials is not None else (token or "")
    if not candidate:
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid or missing access token",
            headers={"WWW-Authenticate": "Bearer"},
        )

    # Try normal session token first
    session_pair = await resolve_session_user(db, candidate)
    if session_pair is not None:
        return session_pair[0]

    # Try per-user shortcut token or legacy global token
    shortcut_user = await resolve_shortcut_user(db, candidate)
    if shortcut_user is not None:
        return shortcut_user

    raise HTTPException(
        status_code=status.HTTP_401_UNAUTHORIZED,
        detail="Invalid or missing access token",
        headers={"WWW-Authenticate": "Bearer"},
    )
