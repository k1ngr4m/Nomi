from fastapi import APIRouter, Depends, HTTPException, Query
from sqlalchemy.ext.asyncio import AsyncSession

from app.auth import get_current_user
from app.db.database import get_db
from app.db.models import User
from app.schemas import (
    MemoryCreateRequest,
    MemoryFolderCreateRequest,
    MemoryFolderOut,
    MemoryFolderUpdateRequest,
    MemoryItemOut,
    MemorySynthesisRequest,
    MemorySynthesisResponse,
    MemorySynthesisStatusOut,
    MemoryUpdateRequest,
)
from app.services.memory_service import (
    create_memory,
    create_memory_folder,
    delete_memory,
    delete_memory_folder,
    list_memories,
    list_memory_folders,
    update_memory,
    update_memory_folder,
)
from app.services.memory_synthesis_service import (
    get_memory_synthesis_status,
    synthesize_user_memories,
)
from app.services.settings_service import resolve_provider_spec

router = APIRouter(
    prefix="/api/memories",
    tags=["memories"],
)


# ============================================================================
# Custom Folders
# ============================================================================


@router.get("/folders", response_model=list[MemoryFolderOut])
async def get_memory_folders(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> list[MemoryFolderOut]:
    return await list_memory_folders(db, user_id=current_user.id)


@router.post("/folders", response_model=MemoryFolderOut, status_code=201)
async def post_memory_folder(
    payload: MemoryFolderCreateRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> MemoryFolderOut:
    try:
        return await create_memory_folder(db, user_id=current_user.id, payload=payload)
    except FileExistsError as exc:
        raise HTTPException(status_code=409, detail=str(exc)) from exc
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc


@router.patch("/folders/{folder_id}", response_model=MemoryFolderOut)
async def patch_memory_folder(
    folder_id: str,
    payload: MemoryFolderUpdateRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> MemoryFolderOut:
    try:
        updated = await update_memory_folder(
            db, user_id=current_user.id, folder_id=folder_id, patch=payload
        )
    except FileExistsError as exc:
        raise HTTPException(status_code=409, detail=str(exc)) from exc
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc
    if updated is None:
        raise HTTPException(status_code=404, detail="Folder not found")
    return updated


@router.delete("/folders/{folder_id}", status_code=204)
async def remove_memory_folder(
    folder_id: str,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> None:
    deleted = await delete_memory_folder(db, user_id=current_user.id, folder_id=folder_id)
    if not deleted:
        raise HTTPException(status_code=404, detail="Folder not found")


# ============================================================================
# Memory Items
# ============================================================================


@router.get("/synthesis-status", response_model=MemorySynthesisStatusOut)
async def read_memory_synthesis_status(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> MemorySynthesisStatusOut:
    return await get_memory_synthesis_status(db, user_id=current_user.id)


@router.post("/synthesize", response_model=MemorySynthesisResponse)
async def trigger_memory_synthesis(
    payload: MemorySynthesisRequest | None = None,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> MemorySynthesisResponse:
    req = payload or MemorySynthesisRequest()
    provider = await resolve_provider_spec(db, user_id=current_user.id)
    return await synthesize_user_memories(
        db=db,
        user_id=current_user.id,
        scope=req.scope,
        force=req.force,
        provider=provider,
    )


@router.get("", response_model=list[MemoryItemOut])
async def get_memories(
    category: str | None = Query(default=None),
    folder_id: str | None = Query(default=None),
    q: str | None = Query(default=None),
    limit: int = Query(default=200, ge=1, le=500),
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> list[MemoryItemOut]:
    return await list_memories(
        db,
        user_id=current_user.id,
        category=category,
        folder_id=folder_id,
        query=q,
        limit=limit,
    )


@router.post("", response_model=MemoryItemOut, status_code=201)
async def post_memory(
    payload: MemoryCreateRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> MemoryItemOut:
    provider = await resolve_provider_spec(db, user_id=current_user.id)
    try:
        return await create_memory(db, user_id=current_user.id, payload=payload, provider=provider)
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc


@router.patch("/{memory_id}", response_model=MemoryItemOut)
async def patch_memory(
    memory_id: str,
    payload: MemoryUpdateRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> MemoryItemOut:
    provider = await resolve_provider_spec(db, user_id=current_user.id)
    try:
        updated = await update_memory(
            db,
            user_id=current_user.id,
            memory_id=memory_id,
            patch=payload,
            provider=provider,
        )
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc
    if updated is None:
        raise HTTPException(status_code=404, detail="Memory not found")
    return updated


@router.delete("/{memory_id}", status_code=204)
async def remove_memory(
    memory_id: str,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> None:
    deleted = await delete_memory(db, user_id=current_user.id, memory_id=memory_id)
    if not deleted:
        raise HTTPException(status_code=404, detail="Memory not found")
