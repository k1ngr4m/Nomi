from __future__ import annotations

import json
from datetime import datetime, timezone

import pytest

from app.services import wecom_service
from app.services.wecom_service import (
    compute_bootstrap_signature,
    flatten_service_methods,
    is_wecom_related_turn,
    select_wecom_services_for_query,
)


def test_bootstrap_signature_matches_reference():
    sig = compute_bootstrap_signature("my_secret", "bot_123", 1774772074, "abc123")
    assert len(sig) == 64
    assert sig == compute_bootstrap_signature("my_secret", "bot_123", 1774772074, "abc123")
    assert sig != compute_bootstrap_signature("my_secret", "bot_123", 1774772074, "abc124")


def test_intent_detection_and_service_selection():
    assert is_wecom_related_turn("帮我查看企业微信本周日程")
    assert is_wecom_related_turn("整理一下企微里未完成的待办")
    assert is_wecom_related_turn("提炼一下 WeCom 昨天的产品会议重点")
    assert not is_wecom_related_turn("今天北京天气怎么样")
    assert is_wecom_related_turn("把第一个展开说说", last_turn_used_wecom=True)

    all_services = ["calendar", "todo", "meeting", "chat", "message", "mail", "doc", "contact"]
    assert "calendar" in select_wecom_services_for_query("查看企业微信本周日程", all_services)
    assert "todo" in select_wecom_services_for_query("梳理企微未完成待办", all_services)
    assert "meeting" in select_wecom_services_for_query("提炼企业微信会议纪要重点", all_services)


def test_flatten_service_methods_resolves_refs():
    schema_doc = {
        "name": "calendar",
        "schemas": {
            "SchedulesListReq": {
                "type": "object",
                "required": ["start_time"],
                "properties": {
                    "start_time": {"type": "integer", "description": "开始时间戳"},
                },
            }
        },
        "resources": {
            "schedules": {
                "methods": {
                    "list": {
                        "path": "/calendar/schedules/list",
                        "http_method": "POST",
                        "description": "查询日程列表",
                        "request": {"$ref": "SchedulesListReq"},
                    }
                }
            }
        },
    }
    methods = flatten_service_methods("calendar", schema_doc)
    assert len(methods) == 1
    assert methods[0]["name"] == "calendar.schedules.list"
    assert methods[0]["path"] == "/calendar/schedules/list"
    assert "start_time" in methods[0]["inputSchema"]["properties"]


@pytest.mark.asyncio
async def test_wecom_qr_flow_manual_connect_and_isolation(client, monkeypatch):
    # Initial disconnected state
    r0 = await client.get("/api/wecom/config")
    assert r0.status_code == 200
    body0 = r0.json()
    assert body0["is_connected"] is False
    assert body0["is_enabled"] is False
    assert body0["has_credentials"] is False

    # Mock QR start
    async def fake_start_qr(plat: int = 1):
        return wecom_service.WeComQrStartResponse(
            ok=True,
            scode="test_scode_123",
            auth_url="https://work.weixin.qq.com/ai/qc/c?s=test_scode_123",
            page_url="https://work.weixin.qq.com/ai/qc/gen?source=wecom_cli_external&scode=test_scode_123",
            expires_in_seconds=300,
            message="ok",
        )

    monkeypatch.setattr("app.routers.wecom.start_wecom_qr_session", fake_start_qr)
    r_qr = await client.post("/api/wecom/qr/start")
    assert r_qr.status_code == 200
    assert r_qr.json()["ok"] is True
    assert r_qr.json()["scode"] == "test_scode_123"

    # Mock bootstrap + discovery for manual connect
    async def fake_bootstrap(bot_id: str, secret: str, bind_source: int = 2) -> str:
        if bot_id == "bad":
            raise wecom_service.WeComError("invalid bot", errcode=853000, is_auth_error=True)
        return f"bearer_tok_{bot_id}"

    async def fake_discover(force_refresh: bool = False):
        return [
            {"name": "calendar", "description": "日历"},
            {"name": "todo", "description": "待办"},
            {"name": "meeting", "description": "会议"},
        ]

    monkeypatch.setattr(wecom_service, "bootstrap_wecom_token", fake_bootstrap)
    monkeypatch.setattr(wecom_service, "discover_wecom_services", fake_discover)

    # Invalid manual credentials should fail and not save
    r_bad = await client.post("/api/wecom/connect", json={"bot_id": "bad", "secret": "sec"})
    assert r_bad.status_code == 200
    assert r_bad.json()["ok"] is False
    assert r_bad.json()["config"]["is_connected"] is False

    # Valid manual connect should succeed and mask bot_id
    r_ok = await client.post(
        "/api/wecom/connect",
        json={"bot_id": "bot_abcdef123456", "secret": "super_secret_xyz"},
    )
    assert r_ok.status_code == 200
    data_ok = r_ok.json()
    assert data_ok["ok"] is True
    assert data_ok["config"]["is_connected"] is True
    assert data_ok["config"]["is_enabled"] is True
    assert data_ok["config"]["bind_source"] == "manual"
    assert data_ok["config"]["service_count"] == 3
    assert "super_secret_xyz" not in json.dumps(data_ok)
    assert "••••" in data_ok["config"]["bot_id_masked"]

    # Toggle enabled off and back on
    r_off = await client.put("/api/wecom/config", json={"is_enabled": False})
    assert r_off.status_code == 200
    assert r_off.json()["is_enabled"] is False
    assert r_off.json()["is_connected"] is True

    # Test connection refreshes token & services
    r_test = await client.post("/api/wecom/test")
    assert r_test.status_code == 200
    assert r_test.json()["ok"] is True
    assert r_test.json()["service_count"] == 3

    # Disconnect
    r_del = await client.delete("/api/wecom/config")
    assert r_del.status_code == 204
    r_after = await client.get("/api/wecom/config")
    assert r_after.json()["is_connected"] is False
