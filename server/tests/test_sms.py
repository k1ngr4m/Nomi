import pytest
from httpx import AsyncClient


@pytest.mark.asyncio
async def test_sms_ingest_query_token_dedup_and_delete(client: AsyncClient) -> None:
    # Ingest via ?token= query param (iOS Shortcuts mode without Authorization header)
    r1 = await client.post(
        "/api/sms/ingest?token=test-secret-token",
        headers={"Authorization": ""},
        json={
            "sender": "顺丰速运",
            "body": "您的快件已放至丰巢快递柜，取件码 829104。",
        },
    )
    assert r1.status_code == 201
    sms1 = r1.json()
    assert sms1["sender"] == "顺丰速运"

    # Duplicate within 5 minutes should return the same record without creating a second one
    r_dup = await client.post(
        "/api/sms/ingest?token=test-secret-token",
        headers={"Authorization": ""},
        json={
            "sender": "顺丰速运",
            "body": "您的快件已放至丰巢快递柜，取件码 829104。",
        },
    )
    assert r_dup.status_code == 201
    assert r_dup.json()["id"] == sms1["id"]

    # Wrong token must be rejected
    r_bad = await client.post(
        "/api/sms/ingest?token=wrong",
        headers={"Authorization": ""},
        json={"sender": "test", "body": "should fail"},
    )
    assert r_bad.status_code == 401

    # Recent list should have 1 item
    recent = await client.get("/api/sms/recent")
    assert recent.status_code == 200
    assert len(recent.json()) == 1

    # Delete SMS
    del_res = await client.delete(f"/api/sms/{sms1['id']}")
    assert del_res.status_code == 204
    after = await client.get("/api/sms/recent")
    assert after.json() == []
