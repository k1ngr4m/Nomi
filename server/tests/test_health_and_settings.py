import pytest
from httpx import AsyncClient

from app.version import __version__


@pytest.mark.asyncio
async def test_health_and_auth_enforcement(client: AsyncClient) -> None:
    res = await client.get("/api/health")
    assert res.status_code == 200
    payload = res.json()
    assert payload["status"] == "ok"
    assert payload["version"] == __version__

    # Unauthenticated request to protected route must fail
    unauth = await client.get("/api/memories", headers={"Authorization": ""})
    assert unauth.status_code == 401


@pytest.mark.asyncio
async def test_providers_and_preferences_crud(client: AsyncClient) -> None:
    # Add provider
    create_res = await client.post(
        "/api/settings/providers",
        json={
            "name": "DeepSeek",
            "provider_type": "openai_compatible",
            "base_url": "https://api.deepseek.com/v1",
            "api_key": "sk-test-1234567890",
            "chat_model": "deepseek-chat",
            "is_default": True,
        },
    )
    assert create_res.status_code == 201
    created = create_res.json()
    assert created["has_api_key"] is True
    assert created["api_key_masked"].startswith("sk-t")

    list_res = await client.get("/api/settings/providers")
    assert list_res.status_code == 200
    assert len(list_res.json()) == 1

    # Edit provider without re-sending api_key (should preserve stored key)
    edit_res = await client.put(
        f"/api/settings/providers/{created['id']}",
        json={
            "name": "DeepSeek Pro",
            "provider_type": "openai_compatible",
            "base_url": "https://api.deepseek.com/v1",
            "api_key": "",
            "chat_model": "deepseek-reasoner",
            "is_default": True,
        },
    )
    assert edit_res.status_code == 200
    edited = edit_res.json()
    assert edited["name"] == "DeepSeek Pro"
    assert edited["chat_model"] == "deepseek-reasoner"
    assert edited["has_api_key"] is True

    # Fetch models (falls back to curated preset when mock key fails upstream)
    models_res = await client.post(
        "/api/settings/providers/models",
        json={
            "provider_id": created["id"],
            "provider_type": "openai_compatible",
            "base_url": "https://api.deepseek.com/v1",
            "api_key": "",
        },
    )
    assert models_res.status_code == 200
    assert "deepseek-chat" in models_res.json()["models"]

    # Preferences update
    pref_res = await client.put(
        "/api/settings/preferences",
        json={"user_name": "Yiming", "briefing_hour": 7, "briefing_minute": 30},
    )
    assert pref_res.status_code == 200
    assert pref_res.json()["user_name"] == "Yiming"
    assert pref_res.json()["briefing_hour"] == 7

    # Delete provider
    del_res = await client.delete(f"/api/settings/providers/{created['id']}")
    assert del_res.status_code == 204
