from datetime import datetime, timezone
from fastapi import APIRouter

from app.schemas import HealthResponse
from app.version import __version__

router = APIRouter(prefix="/api", tags=["health"])


@router.get("/health", response_model=HealthResponse)
async def health_check() -> HealthResponse:
    return HealthResponse(status="ok", version=__version__, server_time=datetime.now(timezone.utc))
