import os
import sqlite3
from pathlib import Path

import pytest
from httpx import ASGITransport, AsyncClient

from app.config import get_settings
from app.db.database import init_db
from app.main import create_app
from app.services import auth_service


@pytest.mark.asyncio
async def test_register_login_change_password_and_logout(anon_client: AsyncClient) -> None:
    # Register first user (becomes admin)
    r = await anon_client.post(
        "/api/auth/register",
        json={
            "email": "Alice@Example.com",
            "username": "Alice_01",
            "password": "secret123",
            "display_name": "Alice",
            "device_name": "MacBook",
        },
    )
    assert r.status_code == 201, r.text
    data = r.json()
    assert data["user"]["email"] == "alice@example.com"
    assert data["user"]["username"] == "alice_01"
    assert data["user"]["is_admin"] is True
    assert data["user"]["has_password"] is True
    assert data["user"]["shortcut_token"].startswith("nomi_sc_")
    token1 = data["access_token"]

    # Duplicate email rejected
    dup = await anon_client.post(
        "/api/auth/register",
        json={"email": "alice@example.com", "password": "secret123"},
    )
    assert dup.status_code == 409

    # Login by username (case-insensitive)
    login_res = await anon_client.post(
        "/api/auth/login",
        json={"identifier": "ALICE_01", "password": "secret123", "device_name": "iPhone"},
    )
    assert login_res.status_code == 200
    token2 = login_res.json()["access_token"]
    assert token2 != token1

    # /me works with token2
    me = await anon_client.get("/api/auth/me", headers={"Authorization": f"Bearer {token2}"})
    assert me.status_code == 200
    assert me.json()["display_name"] == "Alice"

    # Change password
    cp = await anon_client.post(
        "/api/auth/change-password",
        headers={"Authorization": f"Bearer {token2}"},
        json={"current_password": "secret123", "new_password": "newpassword456"},
    )
    assert cp.status_code == 200

    # Old password fails, new password succeeds
    bad_login = await anon_client.post(
        "/api/auth/login",
        json={"identifier": "alice@example.com", "password": "secret123"},
    )
    assert bad_login.status_code == 401
    good_login = await anon_client.post(
        "/api/auth/login",
        json={"identifier": "alice@example.com", "password": "newpassword456"},
    )
    assert good_login.status_code == 200

    # Logout revokes token2, but token1 remains valid
    out = await anon_client.post(
        "/api/auth/logout", headers={"Authorization": f"Bearer {token2}"}
    )
    assert out.status_code == 204
    me_revoked = await anon_client.get(
        "/api/auth/me", headers={"Authorization": f"Bearer {token2}"}
    )
    assert me_revoked.status_code == 401
    me_other_device = await anon_client.get(
        "/api/auth/me", headers={"Authorization": f"Bearer {token1}"}
    )
    assert me_other_device.status_code == 200


@pytest.mark.asyncio
async def test_multi_user_data_isolation_and_shortcut_token_rotation(
    anon_client: AsyncClient,
) -> None:
    u1 = (
        await anon_client.post(
            "/api/auth/register",
            json={"email": "u1@test.com", "password": "password123", "display_name": "U1"},
        )
    ).json()
    u2 = (
        await anon_client.post(
            "/api/auth/register",
            json={"email": "u2@test.com", "password": "password123", "display_name": "U2"},
        )
    ).json()
    assert u1["user"]["is_admin"] is True
    assert u2["user"]["is_admin"] is False

    h1 = {"Authorization": f"Bearer {u1['access_token']}"}
    h2 = {"Authorization": f"Bearer {u2['access_token']}"}

    # Memories isolation
    m1 = (
        await anon_client.post(
            "/api/memories",
            headers=h1,
            json={"category": "fact", "content": "U1 专属秘密记忆", "importance": 5},
        )
    ).json()
    assert len((await anon_client.get("/api/memories", headers=h1)).json()) == 1
    assert len((await anon_client.get("/api/memories", headers=h2)).json()) == 0
    # U2 cannot delete U1's memory
    assert (await anon_client.delete(f"/api/memories/{m1['id']}", headers=h2)).status_code == 404

    # Preferences isolation
    await anon_client.put("/api/settings/preferences", headers=h1, json={"user_name": "一号"})
    await anon_client.put("/api/settings/preferences", headers=h2, json={"user_name": "二号"})
    assert (await anon_client.get("/api/settings/preferences", headers=h1)).json()["user_name"] == "一号"
    assert (await anon_client.get("/api/settings/preferences", headers=h2)).json()["user_name"] == "二号"

    # Briefings isolation (same briefing_date allowed for different users)
    b1 = await anon_client.post("/api/briefings/generate?force=true", headers=h1)
    b2 = await anon_client.post("/api/briefings/generate?force=true", headers=h2)
    assert b1.status_code == 200
    assert b2.status_code == 200
    assert b1.json()["id"] != b2.json()["id"]

    # Calendar external_id isolation
    cal_payload = {
        "events": [{"external_id": "shared-ext-1", "kind": "calendar", "title": "周会"}],
        "replace_missing": True,
    }
    assert (await anon_client.post("/api/calendar/sync", headers=h1, json=cal_payload)).status_code == 200
    assert (await anon_client.post("/api/calendar/sync", headers=h2, json=cal_payload)).status_code == 200

    # Per-user shortcut token routes location updates to the right user
    sc2 = u2["user"]["shortcut_token"]
    loc_res = await anon_client.post(
        f"/api/location/update?token={sc2}",
        json={"latitude": 31.2304, "longitude": 121.4737, "locality": "上海市"},
    )
    assert loc_res.status_code == 201
    assert len((await anon_client.get("/api/location/history", headers=h2)).json()) == 1
    assert len((await anon_client.get("/api/location/history", headers=h1)).json()) == 0

    # Rotate shortcut token: old fails, new works
    rot = await anon_client.post("/api/auth/shortcut-token/rotate", headers=h2)
    assert rot.status_code == 200
    new_sc2 = rot.json()["shortcut_token"]
    assert new_sc2 != sc2
    assert (
        await anon_client.post(
            f"/api/location/update?token={sc2}",
            json={"latitude": 31.2304, "longitude": 121.4737, "locality": "上海市"},
        )
    ).status_code == 401
    assert (
        await anon_client.post(
            f"/api/location/update?token={new_sc2}",
            json={"latitude": 39.9042, "longitude": 116.4074, "locality": "北京市"},
        )
    ).status_code == 201


@pytest.mark.asyncio
async def test_apple_signin_create_and_auto_merge(
    anon_client: AsyncClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    # Pre-register email/password account
    reg = await anon_client.post(
        "/api/auth/register",
        json={"email": "merge@example.com", "password": "password123", "display_name": "Original"},
    )
    assert reg.status_code == 201
    orig_id = reg.json()["user"]["id"]

    async def fake_verify(token: str) -> dict:
        if token == "apple-token-merge":
            return {"sub": "apple-sub-001", "email": "merge@example.com"}
        return {"sub": "apple-sub-new", "email": "newapple@example.com"}

    monkeypatch.setattr(auth_service, "verify_apple_identity_token", fake_verify)

    # Apple Sign In with same email merges into existing account
    merged = await anon_client.post(
        "/api/auth/apple",
        json={"identity_token": "apple-token-merge", "full_name": "Apple Name"},
    )
    assert merged.status_code == 200
    assert merged.json()["user"]["id"] == orig_id
    assert merged.json()["user"]["has_apple_linked"] is True
    assert merged.json()["user"]["has_password"] is True

    # Apple Sign In with brand new account
    fresh = await anon_client.post(
        "/api/auth/apple",
        json={"identity_token": "apple-token-new", "full_name": "New Apple User"},
    )
    assert fresh.status_code == 200
    fresh_data = fresh.json()
    assert fresh_data["user"]["id"] != orig_id
    assert fresh_data["user"]["has_apple_linked"] is True
    assert fresh_data["user"]["has_password"] is False

    # Apple-only user can set an initial password without current_password
    set_pw = await anon_client.post(
        "/api/auth/change-password",
        headers={"Authorization": f"Bearer {fresh_data['access_token']}"},
        json={"current_password": "", "new_password": "applepassword1"},
    )
    assert set_pw.status_code == 200
    assert set_pw.json()["has_password"] is True


@pytest.mark.asyncio
async def test_legacy_sqlite_migration_claims_existing_data(tmp_path: Path) -> None:
    db_file = tmp_path / "legacy_nomi.db"
    # Build a legacy single-user database without user_id columns
    conn = sqlite3.connect(db_file)
    conn.executescript(
        """
        CREATE TABLE stream_messages (
            id VARCHAR(36) PRIMARY KEY,
            role VARCHAR(24),
            content TEXT,
            metadata_json TEXT,
            created_at DATETIME
        );
        CREATE TABLE memory_items (
            id VARCHAR(36) PRIMARY KEY,
            category VARCHAR(32),
            content TEXT,
            importance INTEGER,
            embedding_json TEXT,
            source_message_id VARCHAR(36),
            is_active BOOLEAN,
            created_at DATETIME,
            updated_at DATETIME
        );
        CREATE TABLE briefings (
            id VARCHAR(36) PRIMARY KEY,
            briefing_date VARCHAR(10) UNIQUE,
            title VARCHAR(120),
            summary_markdown TEXT,
            highlights_json TEXT,
            is_read BOOLEAN,
            generated_at DATETIME
        );
        CREATE TABLE synced_events (
            id VARCHAR(36) PRIMARY KEY,
            external_id VARCHAR(128) UNIQUE,
            kind VARCHAR(24),
            title VARCHAR(256),
            notes TEXT,
            location TEXT,
            start_at DATETIME,
            end_at DATETIME,
            is_all_day BOOLEAN,
            is_completed BOOLEAN,
            calendar_name VARCHAR(120),
            synced_at DATETIME
        );
        CREATE TABLE app_settings (
            key VARCHAR(80) PRIMARY KEY,
            value_json TEXT,
            updated_at DATETIME
        );
        INSERT INTO stream_messages VALUES ('msg-1', 'user', '历史对话内容', '{}', '2026-12-01 08:00:00');
        INSERT INTO memory_items VALUES ('mem-1', 'fact', '历史记忆内容', 5, NULL, NULL, 1, '2026-12-01 08:00:00', '2026-12-01 08:00:00');
        INSERT INTO briefings VALUES ('br-1', '2026-12-01', '历史简报', '内容', '[]', 0, '2026-12-01 08:00:00');
        INSERT INTO app_settings VALUES ('user_preferences', '{"user_name": "老用户"}', '2026-12-01 08:00:00');
        """
    )
    conn.commit()
    conn.close()

    os.environ["NOMI_DATABASE_URL"] = f"sqlite+aiosqlite:///{db_file}"
    get_settings.cache_clear()
    await init_db(os.environ["NOMI_DATABASE_URL"])

    app = create_app()
    async with AsyncClient(transport=ASGITransport(app=app), base_url="http://testserver") as ac:
        # First registered user claims all legacy data
        r1 = await ac.post(
            "/api/auth/register",
            json={"email": "owner@nomi.test", "password": "password123", "display_name": "Owner"},
        )
        assert r1.status_code == 201
        h1 = {"Authorization": f"Bearer {r1.json()['access_token']}"}

        msgs = (await ac.get("/api/stream/messages", headers=h1)).json()
        assert len(msgs) == 1 and msgs[0]["content"] == "历史对话内容"
        mems = (await ac.get("/api/memories", headers=h1)).json()
        assert len(mems) == 1 and mems[0]["content"] == "历史记忆内容"
        prefs = (await ac.get("/api/settings/preferences", headers=h1)).json()
        assert prefs["user_name"] == "老用户"
        brs = (await ac.get("/api/briefings", headers=h1)).json()
        assert len(brs) == 1 and brs[0]["title"] == "历史简报"

        # Second registered user starts clean
        r2 = await ac.post(
            "/api/auth/register",
            json={"email": "second@nomi.test", "password": "password123", "display_name": "Second"},
        )
        assert r2.status_code == 201
        h2 = {"Authorization": f"Bearer {r2.json()['access_token']}"}
        assert (await ac.get("/api/stream/messages", headers=h2)).json() == []
        assert (await ac.get("/api/memories", headers=h2)).json() == []
