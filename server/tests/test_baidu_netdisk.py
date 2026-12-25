import json
from datetime import datetime, timezone
from typing import Any

import pytest
from httpx import AsyncClient
from sqlalchemy import select

from app.db.database import get_session_factory
from app.db.models import AppSetting
from app.llm.router import ProviderSpec, llm_router
from app.services import baidu_netdisk_service


SAMPLE_TOOLS = [
    {
        "name": "file_list",
        "description": "获取用户网盘指定目录下的文件列表",
        "inputSchema": {
            "type": "object",
            "properties": {"dir": {"type": "string", "description": "目录绝对路径"}},
        },
    },
    {
        "name": "file_semantics_search",
        "description": "自然语言语义检索网盘文件",
        "inputSchema": {
            "type": "object",
            "properties": {"query": {"type": "string"}},
            "required": ["query"],
        },
    },
    {
        "name": "make_dir",
        "description": "创建文件夹",
        "inputSchema": {
            "type": "object",
            "properties": {"path": {"type": "string"}},
            "required": ["path"],
        },
    },
    {
        "name": "file_del",
        "description": "删除网盘文件",
        "inputSchema": {
            "type": "object",
            "properties": {"filelist": {"type": "array"}},
            "required": ["filelist"],
        },
    },
    {
        "name": "file_sharelink_set",
        "description": "创建文件分享链接",
        "inputSchema": {
            "type": "object",
            "properties": {"fsid_list": {"type": "array"}},
            "required": ["fsid_list"],
        },
    },
    {
        "name": "get_quota",
        "description": "获取网盘容量信息",
        "inputSchema": {"type": "object", "properties": {}},
    },
]


def test_sanitize_token_input_variants():
    assert (
        baidu_netdisk_service.sanitize_token_input("121.abcdef1234567890.xyz")
        == "121.abcdef1234567890.xyz"
    )
    # Full OAuth implicit redirect URL with fragment
    redirect_url = (
        "https://openapi.baidu.com/oauth/2.0/login_success"
        "#expires_in=2592000&access_token=121.oauth_token_99887766&session_secret=abc"
    )
    assert (
        baidu_netdisk_service.sanitize_token_input(redirect_url)
        == "121.oauth_token_99887766"
    )
    # SSE URL with query param
    assert (
        baidu_netdisk_service.sanitize_token_input(
            "https://mcp-pan.baidu.com/sse?access_token=121.sse_token_11223344"
        )
        == "121.sse_token_11223344"
    )
    # JSON mcp.json snippet
    mcp_json = json.dumps(
        {
            "mcpServers": {
                "baidu-netdisk": {
                    "url": "https://mcp-pan.baidu.com/sse?access_token=121.json_token_55667788"
                }
            }
        }
    )
    assert (
        baidu_netdisk_service.sanitize_token_input(mcp_json)
        == "121.json_token_55667788"
    )
    # Env export
    assert (
        baidu_netdisk_service.sanitize_token_input(
            'export BAIDU_NETDISK_ACCESS_TOKEN="121.env_token_44332211"'
        )
        == "121.env_token_44332211"
    )
    # Authorize URL without access_token rejected
    with pytest.raises(baidu_netdisk_service.BaiduNetdiskError):
        baidu_netdisk_service.sanitize_token_input(
            baidu_netdisk_service.BAIDU_NETDISK_AUTH_URL
        )
    # Shell command rejected
    with pytest.raises(baidu_netdisk_service.BaiduNetdiskError):
        baidu_netdisk_service.sanitize_token_input("curl https://mcp-pan.baidu.com/sse")


def test_intent_detection_and_redaction():
    assert baidu_netdisk_service.is_baidu_netdisk_related_turn("帮我在百度网盘找一下报销单")
    assert baidu_netdisk_service.is_baidu_netdisk_related_turn("查一下网盘容量")
    assert not baidu_netdisk_service.is_baidu_netdisk_related_turn("今天天气怎么样")
    assert baidu_netdisk_service.is_baidu_netdisk_related_turn(
        "确认删除第一个", last_turn_used_netdisk=True
    )

    secret = "121.super_secret_token_999"
    redacted = baidu_netdisk_service._redact_token(
        f"GET https://mcp-pan.baidu.com/sse?access_token={secret} failed", secret
    )
    assert secret not in redacted
    assert "access_token=***" in redacted


def test_high_risk_confirmation_guard():
    assert baidu_netdisk_service._high_risk_category("file_del") == "delete"
    assert baidu_netdisk_service._high_risk_category("file_sharelink_set") == "share"
    assert baidu_netdisk_service._high_risk_category("make_dir") is None
    assert baidu_netdisk_service._high_risk_category("file_list") is None

    # Unconfirmed delete -> blocked
    assert not baidu_netdisk_service._is_high_risk_confirmed("delete", "帮我清理百度网盘里的旧文件")
    # Explicit forbid -> blocked
    assert not baidu_netdisk_service._is_high_risk_confirmed(
        "delete", "帮我整理网盘，不要删除任何文件"
    )
    # Explicit confirm in current turn -> allowed
    assert baidu_netdisk_service._is_high_risk_confirmed(
        "delete", "确认删除 /工作/旧草稿.pdf"
    )
    # Short confirm after assistant asked for confirmation -> allowed
    assert baidu_netdisk_service._is_high_risk_confirmed(
        "delete",
        "确认",
        recent_messages=[("assistant", "将删除 `/工作/旧草稿.pdf`，此操作不可逆，请确认是否继续？")],
    )
    # Short confirm WITHOUT prior confirmation prompt -> blocked
    assert not baidu_netdisk_service._is_high_risk_confirmed(
        "delete",
        "好的",
        recent_messages=[("assistant", "已帮你列出根目录的 5 个文件。")],
    )


@pytest.mark.asyncio
async def test_baidu_netdisk_connect_test_toggle_and_isolation(
    client: AsyncClient, monkeypatch: pytest.MonkeyPatch
):
    async def fake_probe(token: str, endpoint_url: str = baidu_netdisk_service.BAIDU_NETDISK_MCP_URL):
        if token == "121.valid_baidu_token_123456":
            return "百度网盘 MCP", SAMPLE_TOOLS
        raise baidu_netdisk_service.BaiduNetdiskError(
            "百度网盘 Access Token 无效或已过期", status=400, is_auth_error=True
        )

    monkeypatch.setattr(baidu_netdisk_service, "_probe_mcp_token", fake_probe)

    # Initially disconnected
    r0 = await client.get("/api/baidu-netdisk/config")
    assert r0.status_code == 200
    assert r0.json()["is_connected"] is False

    # Invalid token fails and does not save
    r_bad = await client.post(
        "/api/baidu-netdisk/connect",
        json={"token": "121.invalid_token_000000"},
    )
    assert r_bad.status_code == 200
    assert r_bad.json()["ok"] is False
    assert r_bad.json()["config"]["is_connected"] is False

    # Connect via full OAuth redirect URL succeeds
    r_ok = await client.post(
        "/api/baidu-netdisk/connect",
        json={
            "token": "https://openapi.baidu.com/oauth/2.0/login_success#access_token=121.valid_baidu_token_123456&expires_in=2592000"
        },
    )
    assert r_ok.status_code == 200
    body = r_ok.json()
    assert body["ok"] is True
    assert body["config"]["is_connected"] is True
    assert body["config"]["is_enabled"] is True
    assert body["config"]["tool_count"] == len(SAMPLE_TOOLS)
    assert "121.valid_baidu_token_123456" not in json.dumps(body)

    # Verify token is encrypted at rest in DB
    async with get_session_factory()() as db:
        res = await db.execute(
            select(AppSetting).where(
                AppSetting.key == baidu_netdisk_service.BAIDU_NETDISK_SETTING_KEY
            )
        )
        row = res.scalar_one()
        assert "121.valid_baidu_token_123456" not in row.value_json

    # Test saved connection
    r_test = await client.post("/api/baidu-netdisk/test", json={})
    assert r_test.status_code == 200
    assert r_test.json()["ok"] is True
    assert r_test.json()["tool_count"] == len(SAMPLE_TOOLS)

    # Pause & resume
    r_pause = await client.put(
        "/api/baidu-netdisk/config", json={"is_enabled": False}
    )
    assert r_pause.status_code == 200
    assert r_pause.json()["is_enabled"] is False

    # Delete config
    r_del = await client.delete("/api/baidu-netdisk/config")
    assert r_del.status_code == 204
    r_after = await client.get("/api/baidu-netdisk/config")
    assert r_after.json()["is_connected"] is False


@pytest.mark.asyncio
async def test_baidu_netdisk_chat_agent_blocks_unconfirmed_delete(
    client: AsyncClient, monkeypatch: pytest.MonkeyPatch
):
    called_tools: list[tuple[str, dict[str, Any]]] = []

    class FakeSSEClient:
        def __init__(self, token: str, endpoint_url: str = "", timeout: float = 25.0):
            self.token = token
            self.server_name = "百度网盘 MCP"

        async def __aenter__(self):
            return self

        async def __aexit__(self, exc_type, exc, tb):
            return None

        async def initialize(self):
            return {"serverInfo": {"name": self.server_name}}

        async def list_tools(self):
            return SAMPLE_TOOLS

        async def call_tool(self, name: str, arguments: dict[str, Any] | None = None):
            called_tools.append((name, arguments or {}))
            if name == "file_list":
                return json.dumps([{"path": "/工作/旧草稿.pdf", "size": 1024}], ensure_ascii=False), False
            return json.dumps({"ok": True}), False

    monkeypatch.setattr(baidu_netdisk_service, "BaiduNetdiskMCPClient", FakeSSEClient)

    # Connect first
    r_ok = await client.post(
        "/api/baidu-netdisk/connect",
        json={"token": "121.valid_baidu_token_123456"},
    )
    assert r_ok.json()["ok"] is True

    # Simulate planner trying to call file_list and file_del without confirmation
    plan_responses = iter(
        [
            json.dumps(
                {
                    "action": "call_tools",
                    "calls": [
                        {"name": "file_list", "arguments": {"dir": "/工作"}},
                        {"name": "file_del", "arguments": {"filelist": ["/工作/旧草稿.pdf"]}},
                    ],
                }
            ),
            json.dumps({"action": "done", "reason": "ok"}),
        ]
    )

    async def fake_complete_chat(provider, messages, temperature=0.0):
        return next(plan_responses, json.dumps({"action": "done"}))

    monkeypatch.setattr(llm_router, "complete_chat", fake_complete_chat)

    async with get_session_factory()() as db:
        me = await client.get("/api/auth/me")
        user_id = me.json()["id"]
        provider = ProviderSpec(
            provider_type="openai_compatible",
            api_key="sk-test",
            base_url="https://example.com/v1",
            chat_model="gpt-4o-mini",
        )
        ctx, trace = await baidu_netdisk_service.fetch_baidu_netdisk_context_for_chat(
            db=db,
            user_id=user_id,
            user_text="帮我把百度网盘 /工作 里的旧草稿删掉",
            now_local=datetime.now(timezone.utc),
            provider=provider,
        )

    # file_list ran, file_del was blocked at code level
    assert [name for name, _ in called_tools] == ["file_list"]
    assert "安全护栏已拦截" in ctx
    assert any(item["tool"] == "file_del" and item["is_error"] for item in trace)
