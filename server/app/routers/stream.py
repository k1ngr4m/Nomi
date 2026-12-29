import asyncio
from collections.abc import AsyncGenerator

from fastapi import APIRouter, Depends, Header, HTTPException, Query, Request
from fastapi.responses import FileResponse, StreamingResponse
from sqlalchemy.ext.asyncio import AsyncSession

from app.auth import get_current_user, get_current_user_detached
from app.db.database import get_db
from app.db.models import User
from app.schemas import StreamMessageDeleteResponse, StreamMessageOut, StreamSendRequest
from app.services.stream_events import format_sse_event, stream_event_bus
from app.services.stream_service import (
    delete_stream_message,
    get_user_attachment_file,
    list_stream_messages,
    stream_user_turn,
)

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


@router.get("/events")
async def stream_events(
    request: Request,
    client_id: str | None = Query(default=None, max_length=64),
    current_user: User = Depends(get_current_user_detached),
) -> StreamingResponse:
    async def event_generator() -> AsyncGenerator[str, None]:
        queue = stream_event_bus.subscribe(current_user.id, client_id=client_id)
        try:
            yield ": connected\n\n"
            for snap in stream_event_bus.active_turns_for(
                current_user.id, exclude_client_id=client_id
            ):
                yield format_sse_event("turn_snapshot", snap.to_payload())

            while True:
                if await request.is_disconnected():
                    break
                try:
                    frame = await asyncio.wait_for(queue.get(), timeout=25.0)
                    yield frame
                except asyncio.TimeoutError:
                    yield ": ping\n\n"
        finally:
            stream_event_bus.unsubscribe(current_user.id, queue)

    return StreamingResponse(
        event_generator(),
        media_type="text/event-stream",
        headers={
            "Cache-Control": "no-cache",
            "Connection": "keep-alive",
            "X-Accel-Buffering": "no",
        },
    )


@router.delete("/messages/{message_id}", response_model=StreamMessageDeleteResponse)
async def remove_message(
    message_id: str,
    x_nomi_client_id: str | None = Header(default=None, alias="X-Nomi-Client-Id"),
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> StreamMessageDeleteResponse:
    deleted = await delete_stream_message(
        db,
        user_id=current_user.id,
        message_id=message_id,
        origin_client_id=x_nomi_client_id,
    )
    if not deleted:
        raise HTTPException(status_code=404, detail="Message not found")
    return StreamMessageDeleteResponse(deleted=True, id=message_id)


@router.get("/attachments/{attachment_id}")
async def get_attachment_file(
    attachment_id: str,
    current_user: User = Depends(get_current_user),
) -> FileResponse:
    found = get_user_attachment_file(
        user_id=current_user.id,
        attachment_id=attachment_id,
    )
    if found is None:
        raise HTTPException(status_code=404, detail="附件不存在或无权访问")
    full_path, media_type = found
    return FileResponse(
        path=str(full_path),
        media_type=media_type,
        headers={"Cache-Control": "private, max-age=86400"},
    )


@router.post("/send")
async def send_message(
    payload: StreamSendRequest,
    x_nomi_client_id: str | None = Header(default=None, alias="X-Nomi-Client-Id"),
    current_user: User = Depends(get_current_user_detached),
) -> StreamingResponse:
    generator = stream_user_turn(
        db=None,
        user_id=current_user.id,
        content=payload.content,
        attachments=payload.attachments,
        provider_id=payload.provider_id,
        client_timezone=payload.client_timezone,
        explicit_skill_slugs=payload.explicit_skill_slugs,
        reply_to_message_id=payload.reply_to_message_id,
        origin_client_id=x_nomi_client_id,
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
