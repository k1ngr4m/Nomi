from fastapi import APIRouter, Depends, HTTPException, Query
from sqlalchemy.ext.asyncio import AsyncSession

from app.auth import verify_token
from app.db.database import get_db
from app.schemas import MemoryCreateRequest, MemoryItemOut, MemoryUpdateRequest
from app.services.memory_service import (
    create_memory,
    delete_memory,
    list_memories,
    update_memory,
)
from app.services.settings_service import resolve_provider_spec

router = APIRouter(
    prefix="/api/memories",
    tags=["memories"],
    dependencies=[Depends(verify_token)],
)


@router.get("", response_model=list[MemoryItemOut])
async def get_memories(
    category: str | None = Query(default=None),
    q: str | None = Query(default=None),
    limit: int = Query(default=50, ge=1, le=200),
    db: AsyncSession = Depends(get_db),
) -> list[MemoryItemOut]:
    return await list_memories(db, category=category, query=q, limit=limit)


@router.post("", response_model=MemoryItemOut, status_code=201)
async def post_memory(
    payload: MemoryCreateRequest,
    db: AsyncSession = Depends(get_db),
) -> MemoryItemOut:
    provider = await resolve_provider_spec(db)
    return await create_memory(db, payload, provider=provider)


@router.patch("/{memory_id}", response_model=MemoryItemOut)
async def patch_memory(
    memory_id: str,
    payload: MemoryUpdateRequest,
    db: AsyncSession = Depends(get_db),
) -> MemoryItemOut:
    updated = await update_memory(db, memory_id, payload)
    if updated is None:
        raise HTTPException(status_code=404, detail="Memory not found")
    return updated


@router.delete("/{memory_id}", status_code=204)
async def remove_memory(
    memory_id: str,
    db: AsyncSession = Depends(get_db),
) -> None:
    deleted = await delete_memory(db, memory_id)
    if not deleted:
        raise HTTPException(status_code=404, detail="Memory not found")
