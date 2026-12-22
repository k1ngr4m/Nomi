from fastapi import APIRouter, Depends, HTTPException
from sqlalchemy.ext.asyncio import AsyncSession

from app.auth import get_current_user
from app.db.database import get_db
from app.db.models import User
from app.schemas import (
    FetchModelsRequest,
    FetchModelsResponse,
    ModelProviderIn,
    ModelProviderOut,
    UserPreferencesIn,
    UserPreferencesOut,
)
from app.services.settings_service import (
    delete_provider,
    fetch_provider_models,
    get_preferences,
    list_providers,
    update_preferences,
    upsert_provider,
)

router = APIRouter(
    prefix="/api/settings",
    tags=["settings"],
)


@router.get("/providers", response_model=list[ModelProviderOut])
async def get_providers(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> list[ModelProviderOut]:
    return await list_providers(db, user_id=current_user.id)


@router.post("/providers", response_model=ModelProviderOut, status_code=201)
async def create_provider(
    payload: ModelProviderIn,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> ModelProviderOut:
    return await upsert_provider(db, user_id=current_user.id, payload=payload)


@router.put("/providers/{provider_id}", response_model=ModelProviderOut)
async def edit_provider(
    provider_id: str,
    payload: ModelProviderIn,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> ModelProviderOut:
    return await upsert_provider(
        db, user_id=current_user.id, payload=payload, provider_id=provider_id
    )


@router.delete("/providers/{provider_id}", status_code=204)
async def remove_provider(
    provider_id: str,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> None:
    ok = await delete_provider(db, user_id=current_user.id, provider_id=provider_id)
    if not ok:
        raise HTTPException(status_code=404, detail="Provider not found")


@router.post("/providers/models", response_model=FetchModelsResponse)
async def list_provider_models(
    payload: FetchModelsRequest,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> FetchModelsResponse:
    return await fetch_provider_models(db, user_id=current_user.id, payload=payload)


@router.get("/preferences", response_model=UserPreferencesOut)
async def read_preferences(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> UserPreferencesOut:
    return await get_preferences(db, user_id=current_user.id)


@router.put("/preferences", response_model=UserPreferencesOut)
async def write_preferences(
    payload: UserPreferencesIn,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> UserPreferencesOut:
    return await update_preferences(db, user_id=current_user.id, patch=payload)
