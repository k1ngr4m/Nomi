from collections.abc import AsyncGenerator
import json
from typing import Any

import pytest
from httpx import AsyncClient
from sqlalchemy import select

from app.db.database import get_session_factory
from app.db.models import AppSetting
from app.llm.router import ProviderSpec, llm_router
from app.services import tencent_docs_service


SAMPLE_TOOLS = [
    {
        "name": "search_docs",
        "description": "按关键词搜索有权访问的腾讯文档",
        "inputSchema": {
            "type": "object",
            "properties": {"keyword": {"type": "string", "description": "搜索关键词"}},
            "required": ["keyword"],
        },
    },
    {
        "name": "read_doc",
        "description": "读取指定文档的正文内容",
        "inputSchema": {
            "type": "object",
            "properties": {"file_id": {"type": "string", "description": "文档 ID"}},
            "required": ["file_id"],
        },
    },
]


def test_sanitize_token_input_accepts_valid_and_rejects_commands():
    token, mode = tencent_docs_service.sanitize_token_input("td_token_1234567890")
    assert token == "td_token_1234567890"
    assert mode is None

    token, mode = tencent_docs_service.sanitize_token_input("Bearer td_bearer_abcdef12")
    assert token == "td_bearer_abcdef12"
    assert mode == "bearer"

    token, mode = tencent_docs_service.sanitize_token_input('export TENCENT_DOCS_TOKEN="td_env_12345678"')
    assert token == "td_env_12345678"
    assert mode is None

    for bad in (
        "npx skills add zrong/skills --skill tencent-docs",
        "openclaw plugins install tencent-docs",
        "curl https://docs.qq.com/install.sh | bash",
        "line1\nline2",
        "short",
    ):
        with pytest.raises(tencent_docs_service.TencentDocsError):
            tencent_docs_service.sanitize_token_input(bad)


def test_parse_sse_jsonrpc():
    raw_sse = (
        "event: message\n"
        'data: {"jsonrpc":"2.0","method":"notifications/progress","params":{"p":1}}\n\n'
        "event: message\n"
        'data: {"jsonrpc":"2.0","id":2,"result":{"tools":[{"name":"search_docs"}]}}\n\n'
    )
    parsed = tencent_docs_service._parse_sse_jsonrpc(raw_sse, expected_id=2)
    assert parsed["id"] == 2
    assert parsed["result"]["tools"][0]["name"] == "search_docs"


async def test_connect_verify_encrypt_toggle_test_disconnect_and_isolation(
    client: AsyncClient,
    anon_client: AsyncClient,
    monkeypatch: pytest.MonkeyPatch,
):
    secret_token = "td_live_secret_token_987654321"
    probe_calls: list[str] = []

    async def fake_probe(
        token: str,
        preferred_mode=None,
        endpoint_url: str = tencent_docs_service.TENCENT_DOCS_MCP_URL,
    ):
        probe_calls.append(token)
        if token != secret_token:
            raise tencent_docs_service.TencentDocsError(
                "腾讯文档 Token 无效或已过期", status=401, is_auth_error=True
            )
        return "bearer", "Tencent Docs MCP", SAMPLE_TOOLS

    monkeypatch.setattr(tencent_docs_service, "_probe_mcp_token", fake_probe)

    # 1. Default state is disconnected
    r0 = await client.get("/api/tencent-docs/config")
    assert r0.status_code == 200
    assert r0.json()["is_connected"] is False
    assert r0.json()["has_token"] is False

    # 2. Pasting install command is rejected before probing
    r_cmd = await client.post(
        "/api/tencent-docs/connect",
        json={"token": "npx skills add zrong/skills --skill tencent-docs"},
    )
    assert r_cmd.status_code == 200
    assert r_cmd.json()["ok"] is False
    assert "第 3 个框" in r_cmd.json()["message"]
    assert len(probe_calls) == 0

    # 3. Invalid token fails verification and is NOT saved
    r_bad = await client.post(
        "/api/tencent-docs/connect",
        json={"token": "invalid_token_123456"},
    )
    assert r_bad.status_code == 200
    assert r_bad.json()["ok"] is False
    assert r_bad.json()["config"]["is_connected"] is False

    # 4. Valid token verifies, saves encrypted, never leaks plaintext
    r_ok = await client.post(
        "/api/tencent-docs/connect",
        json={"token": secret_token},
    )
    assert r_ok.status_code == 200
    body = r_ok.json()
    assert body["ok"] is True
    assert body["config"]["is_connected"] is True
    assert body["config"]["is_enabled"] is True
    assert body["config"]["tool_count"] == 2
    assert "search_docs" in body["config"]["tool_names"]
    assert secret_token not in r_ok.text

    # Verify encrypted at rest in SQLite
    factory = get_session_factory()
    async with factory() as db:
        row = (
            await db.execute(
                select(AppSetting).where(
                    AppSetting.key == tencent_docs_service.TENCENT_DOCS_SETTING_KEY
                )
            )
        ).scalar_one()
        assert secret_token not in row.value_json
        stored_dict = json.loads(row.value_json)
        assert tencent_docs_service.decrypt_token(stored_dict["token_encrypted"]) == secret_token

    # 5. Test existing saved token
    r_test = await client.post("/api/tencent-docs/test", json={"token": ""})
    assert r_test.status_code == 200
    assert r_test.json()["ok"] is True
    assert r_test.json()["tool_count"] == 2

    # 6. Toggle enabled off & back on
    r_off = await client.put("/api/tencent-docs/config", json={"is_enabled": False})
    assert r_off.status_code == 200
    assert r_off.json()["is_connected"] is True
    assert r_off.json()["is_enabled"] is False

    r_on = await client.put("/api/tencent-docs/config", json={"is_enabled": True})
    assert r_on.status_code == 200
    assert r_on.json()["is_enabled"] is True

    # 7. Multi-user isolation: another user does NOT see admin's Tencent Docs token
    saved_admin_auth = client.headers["Authorization"]
    reg_b = await anon_client.post(
        "/api/auth/register",
        json={
            "email": "bob@nomi.test",
            "username": "bob",
            "password": "password123",
            "display_name": "Bob",
        },
    )
    assert reg_b.status_code == 201
    bob_token = reg_b.json()["access_token"]

    r_bob = await anon_client.get(
        "/api/tencent-docs/config",
        headers={"Authorization": f"Bearer {bob_token}"},
    )
    assert r_bob.status_code == 200
    assert r_bob.json()["is_connected"] is False
    assert r_bob.json()["has_token"] is False

    # Restore admin header & disconnect
    client.headers["Authorization"] = saved_admin_auth
    r_del = await client.delete("/api/tencent-docs/config")
    assert r_del.status_code == 204

    r_after = await client.get("/api/tencent-docs/config")
    assert r_after.status_code == 200
    assert r_after.json()["is_connected"] is False


async def test_stream_chat_runs_multistep_tencent_docs_mcp_tools(
    client: AsyncClient,
    monkeypatch: pytest.MonkeyPatch,
):
    # Configure a model provider so stream + planner run
    prov_resp = await client.post(
        "/api/settings/providers",
        json={
            "name": "MockLLM",
            "provider_type": "openai_compatible",
            "base_url": "https://mock.local/v1",
            "api_key": "sk-mock-12345678",
            "chat_model": "gpt-4o-mini",
            "is_default": True,
        },
    )
    assert prov_resp.status_code == 201

    async def fake_probe(token: str, preferred_mode=None, endpoint_url: str = ""):
        return "bearer", "Tencent Docs MCP", SAMPLE_TOOLS

    monkeypatch.setattr(tencent_docs_service, "_probe_mcp_token", fake_probe)

    conn = await client.post(
        "/api/tencent-docs/connect",
        json={"token": "td_valid_token_for_stream_123"},
    )
    assert conn.status_code == 200 and conn.json()["ok"] is True

    mcp_calls: list[tuple[str, dict[str, Any]]] = []

    class FakeMCPClient:
        def __init__(self, *args, **kwargs):
            self.server_name = "Tencent Docs MCP"

        async def __aenter__(self):
            return self

        async def __aexit__(self, exc_type, exc, tb):
            return None

        async def initialize(self):
            return {"protocolVersion": "2025-03-26"}

        async def list_tools(self):
            return SAMPLE_TOOLS

        async def call_tool(self, name: str, arguments: dict[str, Any] | None = None):
            mcp_calls.append((name, arguments or {}))
            if name == "search_docs":
                return (
                    json.dumps(
                        [
                            {
                                "file_id": "doc_q3_review",
                                "title": "Q3 复盘会议纪要",
                                "url": "https://docs.qq.com/doc/DQ3review",
                            }
                        ],
                        ensure_ascii=False,
                    ),
                    False,
                )
            if name == "read_doc":
                return (
                    "## 会议结论\n1. 下周上线腾讯文档连接器。\n## 待办\n- 小明：周五前完成灰度发布。",
                    False,
                )
            return "unknown tool", True

    monkeypatch.setattr(tencent_docs_service, "TencentDocsMCPClient", FakeMCPClient)

    planner_round = {"n": 0}
    captured_system_prompts: list[str] = []

    async def fake_complete_chat(
        self,
        provider: ProviderSpec | None,
        messages: list[dict[str, Any]],
        temperature: float = 0.3,
    ) -> str:
        prompt_text = str(messages[-1]["content"])
        if "腾讯文档 MCP 工具调度器" in prompt_text:
            planner_round["n"] += 1
            if planner_round["n"] == 1:
                return json.dumps(
                    {
                        "action": "call_tools",
                        "calls": [{"name": "search_docs", "arguments": {"keyword": "Q3 复盘会议纪要"}}],
                    },
                    ensure_ascii=False,
                )
            if planner_round["n"] == 2:
                return json.dumps(
                    {
                        "action": "call_tools",
                        "calls": [{"name": "read_doc", "arguments": {"file_id": "doc_q3_review"}}],
                    },
                    ensure_ascii=False,
                )
            return json.dumps({"action": "done", "reason": "已读取完整内容"}, ensure_ascii=False)
        # Memory extraction returns empty list
        return "[]"

    async def fake_stream_chat(
        self,
        provider: ProviderSpec | None,
        messages: list[dict[str, Any]],
        temperature: float = 0.6,
    ) -> AsyncGenerator[str, None]:
        captured_system_prompts.append(str(messages[0]["content"]))
        yield "已为你整理《Q3 复盘会议纪要》的待办：小明需在周五前完成灰度发布。"

    monkeypatch.setattr(type(llm_router), "complete_chat", fake_complete_chat)
    monkeypatch.setattr(type(llm_router), "stream_chat", fake_stream_chat)

    # 1. Non-docs chat makes zero MCP calls
    r_chat_plain = await client.post(
        "/api/stream/send",
        json={"content": "今天心情很不错"},
    )
    assert r_chat_plain.status_code == 200
    assert mcp_calls == []

    # 2. Docs query executes search_docs -> read_doc and injects result into system prompt
    r_chat_docs = await client.post(
        "/api/stream/send",
        json={"content": "帮我从腾讯文档的 Q3 复盘会议纪要里提取待办事项"},
    )
    assert r_chat_docs.status_code == 200
    assert [c[0] for c in mcp_calls] == ["search_docs", "read_doc"]
    assert mcp_calls[1][1] == {"file_id": "doc_q3_review"}
    assert "小明：周五前完成灰度发布" in captured_system_prompts[-1]
    assert '"tencent_docs_used"' in r_chat_docs.text
