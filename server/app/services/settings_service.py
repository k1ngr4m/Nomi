from __future__ import annotations

import json
from fastapi import HTTPException
from sqlalchemy import select, update
from sqlalchemy.ext.asyncio import AsyncSession

from app.config import get_settings
from app.db.models import AppSetting, ModelProvider
from app.llm.router import LLMRouter, ProviderSpec, llm_router
from app.services.crypto import decrypt_secret, encrypt_secret
from app.services.http_client import validate_public_url_static
from app.schemas import (
    FetchModelsRequest,
    FetchModelsResponse,
    ModelProviderIn,
    ModelProviderOut,
    UserPreferencesIn,
    UserPreferencesOut,
)

PREFERENCES_KEY = "user_preferences"

PRESET_MODELS: dict[str, list[str]] = {
    "openai_compatible": [
        "gpt-4o",
        "gpt-4o-mini",
        "gpt-4.1",
        "gpt-4.1-mini",
        "o3-mini",
        "deepseek-chat",
        "deepseek-reasoner",
        "qwen-max",
        "qwen-plus",
    ],
    "anthropic": [
        "claude-sonnet-4-20250514",
        "claude-3-7-sonnet-latest",
        "claude-3-5-sonnet-latest",
        "claude-3-5-haiku-latest",
    ],
    "gemini": [
        "gemini-2.5-pro",
        "gemini-2.5-flash",
        "gemini-2.0-flash",
    ],
}


def mask_api_key(key: str) -> str:
    if not key:
        return ""
    if len(key) <= 8:
        return "*" * len(key)
    return f"{key[:4]}...{key[-4:]}"


def provider_to_out(p: ModelProvider) -> ModelProviderOut:
    plain_key = decrypt_secret(p.api_key)
    return ModelProviderOut(
        id=p.id,
        name=p.name,
        provider_type=p.provider_type,  # type: ignore[arg-type]
        base_url=p.base_url,
        api_key_masked=mask_api_key(plain_key),
        has_api_key=bool(plain_key.strip()),
        chat_model=p.chat_model,
        embedding_model=p.embedding_model,
        is_default=p.is_default,
    )


async def list_providers(db: AsyncSession, user_id: str) -> list[ModelProviderOut]:
    result = await db.execute(
        select(ModelProvider)
        .where(ModelProvider.user_id == user_id)
        .order_by(ModelProvider.is_default.desc(), ModelProvider.created_at.asc())
    )
    return [provider_to_out(p) for p in result.scalars().all()]


async def upsert_provider(
    db: AsyncSession,
    user_id: str,
    payload: ModelProviderIn,
    provider_id: str | None = None,
) -> ModelProviderOut:
    provider: ModelProvider | None = None
    if provider_id:
        result = await db.execute(
            select(ModelProvider).where(
                ModelProvider.id == provider_id,
                ModelProvider.user_id == user_id,
            )
        )
        provider = result.scalar_one_or_none()
        if provider is None:
            raise HTTPException(status_code=404, detail="模型提供商不存在")

    if payload.is_default:
        await db.execute(
            update(ModelProvider)
            .where(ModelProvider.user_id == user_id)
            .values(is_default=False)
        )

    if provider is None:
        provider = ModelProvider(
            user_id=user_id,
            name=payload.name,
            provider_type=payload.provider_type,
            base_url=payload.base_url,
            api_key=encrypt_secret(payload.api_key),
            chat_model=payload.chat_model,
            embedding_model=payload.embedding_model,
            is_default=payload.is_default,
        )
        db.add(provider)
    else:
        provider.name = payload.name
        provider.provider_type = payload.provider_type
        provider.base_url = payload.base_url
        if payload.api_key:
            provider.api_key = encrypt_secret(payload.api_key)
        provider.chat_model = payload.chat_model
        provider.embedding_model = payload.embedding_model
        provider.is_default = payload.is_default

    await db.commit()
    await db.refresh(provider)
    return provider_to_out(provider)


async def delete_provider(db: AsyncSession, user_id: str, provider_id: str) -> bool:
    result = await db.execute(
        select(ModelProvider).where(
            ModelProvider.id == provider_id,
            ModelProvider.user_id == user_id,
        )
    )
    provider = result.scalar_one_or_none()
    if provider is None:
        return False
    await db.delete(provider)
    await db.commit()
    return True


async def fetch_provider_models(
    db: AsyncSession,
    user_id: str,
    payload: FetchModelsRequest,
    router: LLMRouter = llm_router,
) -> FetchModelsResponse:
    provider_type = payload.provider_type
    base_url = payload.base_url.strip()
    api_key = payload.api_key.strip()

    if payload.provider_id:
        res = await db.execute(
            select(ModelProvider).where(
                ModelProvider.id == payload.provider_id,
                ModelProvider.user_id == user_id,
            )
        )
        saved = res.scalar_one_or_none()
        if saved is not None:
            provider_type = saved.provider_type  # type: ignore[assignment]
            saved_base = saved.base_url.strip().rstrip("/")
            req_base = base_url.rstrip("/")
            if not base_url:
                base_url = saved.base_url
            # Only fall back to stored API key when targeting the same saved base_url
            if not api_key and (not req_base or req_base == saved_base):
                api_key = decrypt_secret(saved.api_key)

    fetch_error: str | None = None
    if api_key:
        spec = ProviderSpec(
            provider_type=provider_type,
            base_url=base_url,
            api_key=api_key,
            chat_model="",
        )
        try:
            live = await router.list_models(spec)
            if live:
                return FetchModelsResponse(models=live, source="live")
            fetch_error = "供应商返回了空模型列表"
        except Exception as exc:
            fetch_error = str(exc)

    presets = list(PRESET_MODELS.get(provider_type, PRESET_MODELS["openai_compatible"]))
    if "deepseek" in base_url.lower():
        presets = ["deepseek-chat", "deepseek-reasoner"] + [
            m for m in presets if not m.startswith("deepseek")
        ]
    return FetchModelsResponse(models=presets, source="preset", error=fetch_error)


async def resolve_provider_spec(
    db: AsyncSession, user_id: str, provider_id: str | None = None
) -> ProviderSpec | None:
    provider: ModelProvider | None = None
    if provider_id:
        res = await db.execute(
            select(ModelProvider).where(
                ModelProvider.id == provider_id,
                ModelProvider.user_id == user_id,
            )
        )
        provider = res.scalar_one_or_none()
    if provider is None:
        res = await db.execute(
            select(ModelProvider)
            .where(ModelProvider.user_id == user_id)
            .order_by(ModelProvider.is_default.desc(), ModelProvider.updated_at.desc())
            .limit(1)
        )
        provider = res.scalar_one_or_none()

    if provider is not None:
        plain_key = decrypt_secret(provider.api_key)
        if plain_key.strip():
            return ProviderSpec(
                provider_type=provider.provider_type,
                base_url=provider.base_url,
                api_key=plain_key,
                chat_model=provider.chat_model,
                embedding_model=provider.embedding_model,
            )

    cfg = get_settings()
    if cfg.default_api_key.strip():
        return ProviderSpec(
            provider_type=cfg.default_provider_type,
            base_url=cfg.default_base_url,
            api_key=cfg.default_api_key,
            chat_model=cfg.default_chat_model,
            embedding_model=cfg.default_embedding_model,
        )
    return None


async def get_preferences(db: AsyncSession, user_id: str) -> UserPreferencesOut:
    cfg = get_settings()
    defaults = UserPreferencesOut(
        user_name="朋友",
        timezone=cfg.timezone,
        briefing_hour=cfg.briefing_hour,
        briefing_minute=cfg.briefing_minute,
        evening_briefing_hour=cfg.evening_briefing_hour,
        evening_briefing_minute=cfg.evening_briefing_minute,
        morning_briefing_enabled=True,
        evening_briefing_enabled=True,
        briefing_preferences_prompt="",
        push_webhook_url=cfg.push_webhook_url,
    )
    res = await db.execute(
        select(AppSetting).where(
            AppSetting.user_id == user_id,
            AppSetting.key == PREFERENCES_KEY,
        )
    )
    row = res.scalar_one_or_none()
    if row is None:
        return defaults
    try:
        stored = json.loads(row.value_json)
        return UserPreferencesOut(**{**defaults.model_dump(), **stored})
    except Exception:
        return defaults


async def update_preferences(
    db: AsyncSession, user_id: str, patch: UserPreferencesIn
) -> UserPreferencesOut:
    current = await get_preferences(db, user_id)
    updated_data = current.model_dump()
    for field, value in patch.model_dump(exclude_none=True).items():
        if field == "push_webhook_url" and isinstance(value, str) and value.strip():
            try:
                validate_public_url_static(value.strip())
            except ValueError as exc:
                raise HTTPException(status_code=400, detail=f"推送 Webhook 地址无效：{exc}") from exc
        updated_data[field] = value
    result_model = UserPreferencesOut(**updated_data)

    res = await db.execute(
        select(AppSetting).where(
            AppSetting.user_id == user_id,
            AppSetting.key == PREFERENCES_KEY,
        )
    )
    row = res.scalar_one_or_none()
    if row is None:
        row = AppSetting(
            user_id=user_id,
            key=PREFERENCES_KEY,
            value_json=result_model.model_dump_json(),
        )
        db.add(row)
    else:
        row.value_json = result_model.model_dump_json()
    await db.commit()
    return result_model
