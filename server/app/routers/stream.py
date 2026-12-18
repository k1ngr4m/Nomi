from fastapi import APIRouter, Depends, Query
from fastapi.responses import StreamingResponse
from sqlalchemy.ext.asyncio import AsyncSession

from app.auth import verify_token
from app.db.database import get_db
from app.schemas import StreamMessageOut, StreamSendRequest
from app.services.stream_service import list_stream_messages, stream_user_turn

router = APIRouter(
    prefix="/api/stream",
    tags=["stream"],
    dependencies=[Depends(verify_token)],
)


@router.get("/messages", response_model=list[StreamMessageOut])
async def get_messages(
    limit: int = Query(default=50, ge=1, le=200),
    before_id: str | None = Query(default=None),
    db: AsyncSession = Depends(get_db),
) -> list[StreamMessageOut]:
    return await list_stream_messages(db, limit=limit, before_id=before_id)


@router.post("/send")
async def send_message(
    payload: StreamSendRequest,
    db: AsyncSession = Depends(get_db),
) -> StreamingResponse:
    generator = stream_user_turn(
        db=db,
        content=payload.content,
        provider_id=payload.provider_id,
        client_timezone=payload.client_timezone,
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
