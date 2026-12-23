from fastapi import APIRouter, Depends, Query
from fastapi.responses import StreamingResponse
from sqlalchemy.ext.asyncio import AsyncSession

from app.auth import get_current_user
from app.db.database import get_db
from app.db.models import User
from app.schemas import StreamMessageOut, StreamSendRequest
from app.services.stream_service import list_stream_messages, stream_user_turn

router = APIRouter(
    prefix="/api/stream",
    tags=["stream"],
)


@router.get("/messages", response_model=list[StreamMessageOut])
async def get_messages(
    limit: int = Query(default=50, ge=1, le=200),
    before_id: str | None = Query(default=None),
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> list[StreamMessageOut]:
    return await list_stream_messages(
        db, user_id=current_user.id, limit=limit, before_id=before_id
    )


@router.post("/send")
async def send_message(
    payload: StreamSendRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> StreamingResponse:
    generator = stream_user_turn(
        db=db,
        user_id=current_user.id,
        content=payload.content,
        attachments=payload.attachments,
        provider_id=payload.provider_id,
        client_timezone=payload.client_timezone,
        explicit_skill_slugs=payload.explicit_skill_slugs,
    )
    return StreamingResponse(
        generator,
        media_type="text/event-stream",
        headers={
            "Cache-Control": "no-cache",
            "Connection": "keep-alive",
            "X-Accel-Buffering": "no",
        },
    )
