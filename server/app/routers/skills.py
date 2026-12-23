"""FastAPI router for Nomi Skills management, creator, importer, and marketplace."""

from __future__ import annotations

from fastapi import APIRouter, Depends, File, HTTPException, Query, UploadFile
from sqlalchemy.ext.asyncio import AsyncSession

from app.auth import get_current_user
from app.db.database import get_db
from app.db.models import User
from app.schemas import (
    MarketplaceSkillOut,
    SkillCreateRequest,
    SkillGenerateRequest,
    SkillGenerateResponse,
    SkillImportConfirmRequest,
    SkillImportPreview,
    SkillImportUrlRequest,
    SkillUpdateRequest,
    UserSkillOut,
)
from app.services.skill_importer_service import (
    MAX_ZIP_UPLOAD_BYTES,
    install_imported_skill,
    parse_skill_from_url,
    parse_uploaded_skill_file,
)
from app.services.skill_service import (
    create_custom_skill,
    delete_user_skill,
    duplicate_skill_as_custom,
    generate_skill_draft,
    get_user_skill,
    install_marketplace_skill,
    list_marketplace_skills,
    list_user_skills,
    update_user_skill,
)

router = APIRouter(
    prefix="/api/skills",
    tags=["skills"],
)


@router.get("", response_model=list[UserSkillOut])
async def get_skills(
    only_enabled: bool = Query(default=False),
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> list[UserSkillOut]:
    return await list_user_skills(db, user_id=current_user.id, only_enabled=only_enabled)


@router.get("/marketplace", response_model=list[MarketplaceSkillOut])
async def get_marketplace_skills(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> list[MarketplaceSkillOut]:
    return await list_marketplace_skills(db, user_id=current_user.id)


@router.post("/marketplace/{slug}/install", response_model=UserSkillOut)
async def install_from_marketplace(
    slug: str,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> UserSkillOut:
    try:
        return await install_marketplace_skill(db, user_id=current_user.id, slug=slug)
    except ValueError as exc:
        raise HTTPException(status_code=404, detail=str(exc)) from exc


@router.post("/generate", response_model=SkillGenerateResponse)
async def conversational_generate_skill(
    payload: SkillGenerateRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> SkillGenerateResponse:
    return await generate_skill_draft(
        db,
        user_id=current_user.id,
        messages=payload.messages,
        existing_skill_id=payload.existing_skill_id,
        provider_id=payload.provider_id,
    )


@router.post("/import/file", response_model=SkillImportPreview)
async def import_skill_file_preview(
    file: UploadFile = File(...),
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> SkillImportPreview:
    raw_bytes = await file.read(MAX_ZIP_UPLOAD_BYTES + 1)
    if len(raw_bytes) > MAX_ZIP_UPLOAD_BYTES:
        raise HTTPException(status_code=400, detail="上传文件超过 5 MB 限制")
    try:
        return await parse_uploaded_skill_file(
            db,
            user_id=current_user.id,
            filename=file.filename or "SKILL.md",
            raw_bytes=raw_bytes,
            source_type="custom",
        )
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc


@router.post("/import/url", response_model=SkillImportPreview)
async def import_skill_url_preview(
    payload: SkillImportUrlRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> SkillImportPreview:
    try:
        return await parse_skill_from_url(
            db, user_id=current_user.id, raw_url=payload.url
        )
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc


@router.post("/import/confirm", response_model=UserSkillOut)
async def confirm_import_skill(
    payload: SkillImportConfirmRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> UserSkillOut:
    try:
        return await install_imported_skill(
            db,
            user_id=current_user.id,
            preview=payload.preview,
            overwrite=payload.overwrite,
        )
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc


@router.post("", response_model=UserSkillOut)
async def create_skill(
    payload: SkillCreateRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> UserSkillOut:
    try:
        return await create_custom_skill(db, user_id=current_user.id, payload=payload)
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc


@router.get("/{skill_id}", response_model=UserSkillOut)
async def get_skill_detail(
    skill_id: str,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> UserSkillOut:
    skill = await get_user_skill(db, user_id=current_user.id, skill_id=skill_id)
    if skill is None:
        raise HTTPException(status_code=404, detail="技能不存在")
    return skill


@router.patch("/{skill_id}", response_model=UserSkillOut)
async def patch_skill(
    skill_id: str,
    payload: SkillUpdateRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> UserSkillOut:
    try:
        updated = await update_user_skill(
            db, user_id=current_user.id, skill_id=skill_id, payload=payload
        )
    except PermissionError as exc:
        raise HTTPException(status_code=403, detail=str(exc)) from exc
    if updated is None:
        raise HTTPException(status_code=404, detail="技能不存在")
    return updated


@router.delete("/{skill_id}")
async def remove_skill(
    skill_id: str,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> dict[str, bool]:
    try:
        deleted = await delete_user_skill(db, user_id=current_user.id, skill_id=skill_id)
    except PermissionError as exc:
        raise HTTPException(status_code=400, detail=str(exc)) from exc
    if not deleted:
        raise HTTPException(status_code=404, detail="技能不存在")
    return {"deleted": True}


@router.post("/{skill_id}/duplicate", response_model=UserSkillOut)
async def duplicate_skill(
    skill_id: str,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> UserSkillOut:
    duplicated = await duplicate_skill_as_custom(
        db, user_id=current_user.id, skill_id=skill_id
    )
    if duplicated is None:
        raise HTTPException(status_code=404, detail="技能不存在")
    return duplicated
