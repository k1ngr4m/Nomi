from __future__ import annotations

import pytest
from httpx import AsyncClient

from app.services import auth_service, vod_service, weather_service
from app.services.connector_common import (
    classify_high_risk_tool,
    extract_json_value,
    is_high_risk_action_confirmed,
)
from app.services.crypto import decrypt_secret, encrypt_secret
from app.services.http_client import redact_secrets


@pytest.mark.asyncio
async def test_apple_signin_blocks_payload_email_takeover_and_unverified_merge(
    anon_client: AsyncClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    reg = await anon_client.post(
        "/api/auth/register",
        json={
            "email": "victim@example.com",
            "password": "password123",
            "display_name": "Victim",
        },
    )
    assert reg.status_code == 201
    victim_id = reg.json()["user"]["id"]

    # Case 1: Apple JWT omits email, attacker supplies victim's email in HTTP body -> must NOT merge
    async def fake_verify_no_email(token: str) -> dict:
        return {"sub": "attacker-sub-001"}

    monkeypatch.setattr(auth_service, "verify_apple_identity_token", fake_verify_no_email)
    resp1 = await anon_client.post(
        "/api/auth/apple",
        json={"identity_token": "apple-identity-token-001", "email": "victim@example.com"},
    )
    assert resp1.status_code == 200
    assert resp1.json()["user"]["id"] != victim_id

    # Case 2: Apple JWT explicitly has email_verified=False -> must NOT merge
    async def fake_verify_unverified(token: str) -> dict:
        return {"sub": "attacker-sub-002", "email": "victim@example.com", "email_verified": "false"}

    monkeypatch.setattr(auth_service, "verify_apple_identity_token", fake_verify_unverified)
    resp2 = await anon_client.post(
        "/api/auth/apple",
        json={"identity_token": "apple-identity-token-002"},
    )
    assert resp2.status_code == 200
    assert resp2.json()["user"]["id"] != victim_id


@pytest.mark.asyncio
async def test_vod_ssrf_blocked_on_sources_and_m3u8_proxy(client: AsyncClient) -> None:
    for bad_url in (
        "http://127.0.0.1:8000/api/health",
        "http://localhost:8000/api",
        "http://host.docker.internal/secret",
        "http://169.254.169.254/latest/meta-data/",
        "file:///etc/passwd",
    ):
        r1 = await client.post("/api/vod/sources", json={"name": "Bad", "base_url": bad_url})
        assert r1.status_code == 400

        r2 = await client.get("/api/vod/proxy/m3u8", params={"url": bad_url})
        assert r2.status_code == 400


def test_vod_m3u8_master_playlist_reproxied_and_implicit_iv_protected() -> None:
    master = (
        "#EXTM3U\n"
        "#EXT-X-STREAM-INF:BANDWIDTH=1200000\n"
        "1080p/index.m3u8\n"
    )
    rewritten_master = vod_service.rewrite_m3u8_content(
        master,
        base_url="https://cdn.example.com/v1/master.m3u8",
        strip_ads=True,
        proxy_prefix="/api/vod/proxy/m3u8",
    )
    assert "/api/vod/proxy/m3u8?url=https%3A%2F%2Fcdn.example.com%2Fv1%2F1080p%2Findex.m3u8&strip_ads=true" in rewritten_master

    # AES-128 without explicit IV= should not strip segments (prevents CBC IV desync)
    segs = "\n".join(f"#EXTINF:5.0,\nseg{i}.ts" for i in range(25))
    implicit_iv_playlist = (
        "#EXTM3U\n"
        "#EXT-X-VERSION:3\n"
        '#EXT-X-KEY:METHOD=AES-128,URI="key.bin"\n'
        f"{segs}\n"
        "#EXT-X-DISCONTINUITY\n"
        "#EXTINF:3.0,\n/adjump/ad1.ts\n"
        "#EXT-X-DISCONTINUITY\n"
        "#EXTINF:5.0,\nseg25.ts\n"
        "#EXT-X-ENDLIST\n"
    )
    out = vod_service.rewrite_m3u8_content(
        implicit_iv_playlist,
        base_url="https://cdn.example.com/v1/index.m3u8",
        strip_ads=True,
    )
    assert "ad1.ts" in out
    assert 'URI="https://cdn.example.com/v1/key.bin"' in out


def test_vod_trigger_excludes_non_media_queries() -> None:
    assert vod_service.extract_vod_search_query("帮我查一下明天的天气") is None
    assert vod_service.extract_vod_search_query("帮我找一下昨天的邮件") is None
    assert vod_service.extract_vod_search_query("搜索我的百度网盘文档") is None
    assert vod_service.extract_vod_search_query("帮我找一下庆余年") == "庆余年"


@pytest.mark.asyncio
async def test_qweather_test_does_not_leak_stored_key_to_other_host_and_bypasses_cache(
    client: AsyncClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    weather_service.clear_qweather_cache()
    captured_keys: list[str] = []

    async def fake_fetch(cfg: weather_service.QWeatherStoredConfig, path: str, timeout: float = 10.0):
        captured_keys.append(cfg.api_key)
        if cfg.api_key == "good-key-123456":
            return {"code": "200", "location": [{"name": "北京", "id": "101010100"}]}
        raise weather_service.QWeatherError("Invalid Key", 401, "401")

    monkeypatch.setattr(weather_service, "_qw_fetch_json", fake_fetch)

    save_res = await client.put(
        "/api/weather/config",
        json={"is_enabled": True, "api_host": "demo.re.qweatherapi.com", "api_key": "good-key-123456"},
    )
    assert save_res.status_code == 200

    # Test 1: valid key succeeds and populates cache
    t1 = await client.post("/api/weather/test", json={"api_host": "", "api_key": ""})
    assert t1.status_code == 200 and t1.json()["ok"] is True

    # Test 2: wrong key on same host must bypass cache and fail (not return cached ok=True!)
    t2 = await client.post(
        "/api/weather/test",
        json={"api_host": "demo.re.qweatherapi.com", "api_key": "wrong-key-999"},
    )
    assert t2.status_code == 200 and t2.json()["ok"] is False

    # Test 3: different host with blank api_key must NOT fall back to stored key
    t3 = await client.post(
        "/api/weather/test",
        json={"api_host": "evil.example.com", "api_key": ""},
    )
    assert t3.status_code == 200 and t3.json()["ok"] is False
    assert len(captured_keys) == 2


@pytest.mark.asyncio
async def test_cjk_memory_search_matches_natural_chinese_query(client: AsyncClient) -> None:
    c = await client.post(
        "/api/memories",
        json={
            "category": "preference",
            "title": "饮品偏好",
            "content": "每天早上习惯喝一杯冰美式咖啡，不加糖不加奶",
            "importance": 4,
        },
    )
    assert c.status_code == 201

    from app.db.database import get_session_factory
    from app.db.models import User
    from app.services.memory_service import search_memories
    from sqlalchemy import select

    async with get_session_factory()() as db:
        uid = (await db.execute(select(User.id).limit(1))).scalar_one()
        hits = await search_memories(db, user_id=uid, query="我平时喜欢喝什么咖啡", limit=5)
        assert any("美式咖啡" in h.content for h in hits)


def test_secret_crypto_redaction_json_extract_and_write_guards() -> None:
    # Transparent encryption + legacy plaintext compatibility
    enc = encrypt_secret("sk-live-secret-999")
    assert enc.startswith("enc:v1:")
    assert decrypt_secret(enc) == "sk-live-secret-999"
    assert decrypt_secret("legacy-plaintext-key") == "legacy-plaintext-key"

    # Secret redaction
    raw_err = "GET https://apis.map.qq.com/ws/geocoder/v1/?location=39,116&key=SECRETKEY123 failed"
    redacted = redact_secrets(raw_err, ("SECRETKEY123",))
    assert "SECRETKEY123" not in redacted

    # Non-greedy JSON extraction even with surrounding markdown brackets
    noisy = '参考 [链接](https://a.b) 结果如下：\n```json\n{"action": "call_tools", "calls": []}\n```\n附注 [1]'
    parsed = extract_json_value(noisy, dict)
    assert parsed == {"action": "call_tools", "calls": []}

    # High-risk write guards
    assert classify_high_risk_tool("message.send") == "send"
    assert classify_high_risk_tool("doc.delete") == "delete"
    assert classify_high_risk_tool("create-order") == "order"
    assert is_high_risk_action_confirmed("order", "看看今天麦当劳有什么优惠") is False
    assert is_high_risk_action_confirmed("order", "确认下单这个双层吉士汉堡套餐") is True
    assert is_high_risk_action_confirmed("send", "帮我查一下未读消息") is False
    assert is_high_risk_action_confirmed("send", "确认发送给张三") is True
