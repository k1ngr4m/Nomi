from datetime import datetime, timezone
import pytest
from httpx import AsyncClient

from app.services import email_service


@pytest.mark.asyncio
async def test_email_account_crud_and_sync(
    client: AsyncClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    # Create email account
    create_res = await client.post(
        "/api/emails/accounts",
        json={
            "name": "QQ 邮箱",
            "email_address": "user@qq.com",
            "imap_host": "imap.qq.com",
            "imap_port": 993,
            "username": "user@qq.com",
            "password": "auth-code-secret",
            "use_ssl": True,
            "folder": "INBOX",
            "is_enabled": True,
        },
    )
    assert create_res.status_code == 201
    acc = create_res.json()
    assert acc["has_password"] is True

    # Edit without password should preserve stored password
    edit_res = await client.put(
        f"/api/emails/accounts/{acc['id']}",
        json={
            "name": "个人 QQ 邮箱",
            "email_address": "user@qq.com",
            "imap_host": "imap.qq.com",
            "imap_port": 993,
            "username": "user@qq.com",
            "password": "",
            "use_ssl": True,
            "folder": "INBOX",
            "is_enabled": True,
        },
    )
    assert edit_res.status_code == 200
    assert edit_res.json()["name"] == "个人 QQ 邮箱"
    assert edit_res.json()["has_password"] is True

    # Mock IMAP sync fetch
    def fake_fetch(host, port, username, password, use_ssl, folder, limit=20):
        assert password == "auth-code-secret"
        return [
            {
                "message_uid": "uid-101",
                "subject": "下周项目里程碑确认",
                "sender": "Alice <alice@example.com>",
                "received_at": datetime.now(timezone.utc),
                "snippet": "请确认周一下午 2 点的评审材料是否就绪。",
                "is_unread": True,
            },
            {
                "message_uid": "uid-102",
                "subject": "账单通知",
                "sender": "Billing <noreply@example.com>",
                "received_at": datetime.now(timezone.utc),
                "snippet": "本月云服务账单已出。",
                "is_unread": False,
            },
        ]

    monkeypatch.setattr(email_service, "_fetch_recent_imap_sync", fake_fetch)

    sync_res = await client.post("/api/emails/sync")
    assert sync_res.status_code == 200
    assert sync_res.json()["synced_accounts"] == 1
    assert sync_res.json()["fetched_emails"] == 2

    recent_res = await client.get("/api/emails/recent")
    assert recent_res.status_code == 200
    assert len(recent_res.json()) == 2

    unread_res = await client.get("/api/emails/recent", params={"unread_only": "true"})
    assert unread_res.status_code == 200
    assert len(unread_res.json()) == 1
    assert unread_res.json()[0]["subject"] == "下周项目里程碑确认"

    # Deleting account also removes its synced emails
    del_res = await client.delete(f"/api/emails/accounts/{acc['id']}")
    assert del_res.status_code == 204
    after_del = await client.get("/api/emails/recent")
    assert after_del.json() == []
