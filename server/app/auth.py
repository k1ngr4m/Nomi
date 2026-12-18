import secrets
from fastapi import Depends, HTTPException, Query, status
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer

from app.config import Settings, get_settings

security = HTTPBearer(auto_error=False)


async def verify_token(
    credentials: HTTPAuthorizationCredentials | None = Depends(security),
    settings: Settings = Depends(get_settings),
) -> str:
    if not settings.access_token:
        return "anonymous"
    if credentials is None or not secrets.compare_digest(
        credentials.credentials, settings.access_token
    ):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid or missing access token",
            headers={"WWW-Authenticate": "Bearer"},
        )
    return credentials.credentials


async def verify_token_or_query(
    credentials: HTTPAuthorizationCredentials | None = Depends(security),
    token: str | None = Query(default=None),
    settings: Settings = Depends(get_settings),
) -> str:
    """Allows either Authorization: Bearer <token> or ?token=<token> (convenient for iOS Shortcuts)."""
    if not settings.access_token:
        return "anonymous"
    candidate = credentials.credentials if credentials is not None else (token or "")
    if not candidate or not secrets.compare_digest(candidate, settings.access_token):
        raise HTTPException(
            status_code=status.HTTP_401_UNAUTHORIZED,
            detail="Invalid or missing access token",
            headers={"WWW-Authenticate": "Bearer"},
        )
    return candidate
