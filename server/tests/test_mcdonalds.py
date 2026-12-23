from collections.abc import AsyncGenerator
import json
from typing import Any

import pytest
from httpx import AsyncClient
from sqlalchemy import select

from app.db.database import get_session_factory
from app.db.models import AppSetting
from app.llm.router import ProviderSpec, llm_router
from app.services import mcdonalds_service


SAMPLE_TOOLS = [
    {
        "name": "query-my-coupons",
        "description": "查询当前麦当劳会员卡包中已有优惠券",
        "inputSchema": {"type": "object", "properties": {}},
    },
    {
        "name": "query-meals",
        "description": "查询指定门店可售卖的餐品列表",
        "inputSchema": {
            "type": "object",
            "properties": {
                "storeCode": {"type": "string", "description": "门店编码"},
                "beCode": {"type": "string", "description": "业务类型"},
            },
            "required": ["storeCode", "beCode"],
        },
    },
    {
        "name": "calculate-price",
        "description": "试算餐品与优惠券组合后的价格",
        "inputSchema": {
            "type": "object",
            "properties": {
                "storeCode": {"type": "string"},
                "beCode": {"type": "string"},
                "items": {"type": "array"},
            },
            "required": ["storeCode", "beCode", "items"],
        },
    },
    {
        "name": "create-order",
        "description": "创建麦当劳待支付订单",
        "inputSchema": {
            "type": "object",
            "properties": {
                "storeCode": {"type": "string"},
                "beCode": {"type": "string"},
                "items": {"type": "array"},
            },
            "required": ["storeCode", "beCode", "items"],
        },
    },
]


def test_sanitize_token_input_accepts_raw_bearer_json_and_rejects_bad():
    token, mode = mcdonalds_service.sanitize_token_input("mcd_token_1234567890")
    assert token == "mcd_token_1234567890"
    assert mode is None

    token, mode = mcdonalds_service.sanitize_token_input("Bearer mcd_bearer_abcdef12")
    assert token == "mcd_bearer_abcdef12"
    assert mode == "bearer"

    token, mode = mcdonalds_service.sanitize_token_input('export MCD_MCP_TOKEN="mcd_env_12345678"')
    assert token == "mcd_env_12345678"
    assert mode is None

    mcp_json = json.dumps(
        {
            "mcpServers": {
                "mcd-mcp": {
                    "type": "streamablehttp",
                    "url": "https://mcp.mcd.cn",
                    "headers": {"Authorization": "Bearer mcd_json_token_9988"},
                }
            }
        }
    )
    token, mode = mcdonalds_service.sanitize_token_input(mcp_json)
    assert token == "mcd_json_token_9988"
    assert mode == "bearer"

    for bad in (
        "curl https://mcp.mcd.cn",
        "npx something",
        "line1\nline2",
        "short",
        "has space token",
    ):
        with pytest.raises(mcdonalds_service.McDonaldsError):
            mcdonalds_service.sanitize_token_input(bad)


def test_parse_sse_jsonrpc():
    raw_sse = (
        "event: message\n"
        'data: {"jsonrpc":"2.0","method":"notifications/progress","params":{"p":1}}\n\n'
        "event: message\n"
        'data: {"jsonrpc":"2.0","id":2,"result":{"tools":[{"name":"query-my-coupons"}]}}\n\n'
    )
    parsed = mcdonalds_service._parse_sse_jsonrpc(raw_sse, expected_id=2)
    assert parsed["id"] == 2
    assert parsed["result"]["tools"][0]["name"] == "query-my-coupons"


def test_intent_detection_and_write_guards():
    assert mcdonalds_service.is_mcdonalds_related_turn("帮我查一下麦当劳附近可以自取的门店")
    assert mcdonalds_service.is_mcdonalds_related_turn("看看我有哪些麦当劳优惠券")
    assert mcdonalds_service.is_mcdonalds_related_turn("巨无霸套餐30元内怎么吃")
    assert not mcdonalds_service.is_mcdonalds_related_turn("明天上海天气怎么样")
    assert mcdonalds_service.is_mcdonalds_related_turn(
        "选第一个门店，30元内怎么吃",
        last_turn_used_mcdonalds=True,
    )

    assert mcdonalds_service._is_strict_write_tool("create-order")
    assert mcdonalds_service._is_strict_write_tool("cancel-order")
    assert mcdonalds_service._is_strict_write_tool("mall-redeem-coupon")
    assert not mcdonalds_service._is_strict_write_tool("calculate-price")
    assert not mcdonalds_service._is_strict_write_tool("query-my-coupons")

    assert mcdonalds_service._user_forbids_direct_order("30元内怎么吃，试算价格，不直接下单")
    assert not mcdonalds_service._user_forbids_direct_order("确认下单巨无霸套餐")

    from datetime import datetime, timezone
    from app.schemas import LocationSnapshotOut

    loc = LocationSnapshotOut(
        id="loc-1",
        latitude=30.2741,
        longitude=120.1551,
        horizontal_accuracy=10.0,
        altitude=None,
        place_name="西湖文化广场",
        locality="杭州市",
        administrative_area="浙江省",
        country="中国",
        formatted_address="浙江省杭州市拱墅区西湖文化广场",
        device_name="MacBook Pro",
        source="mac",
        recorded_at=datetime.now(timezone.utc),
        created_at=datetime.now(timezone.utc),
    )
    hint = mcdonalds_service._format_location_hint(loc)
    assert "浙江省杭州市拱墅区西湖文化广场" in hint
    assert "30.274100" in hint


async def test_connect_verify_encrypt_toggle_test_disconnect(
    client: AsyncClient,
    monkeypatch: pytest.MonkeyPatch,
):
    secret_token = "mcd_live_secret_token_987654321"
    probe_calls: list[str] = []

    async def fake_probe(
        token: str,
        preferred_mode=None,
        endpoint_url: str | None = None,
    ):
        probe_calls.append(token)
        if token != secret_token:
            raise mcdonalds_service.McDonaldsError(
                "麦当劳 MCP Token 无效或已过期", status=401, is_auth_error=True
            )
        return mcdonalds_service.MCDONALDS_MCP_URL, "bearer", "麦当劳中国 MCP", SAMPLE_TOOLS

    monkeypatch.setattr(mcdonalds_service, "_probe_mcp_token", fake_probe)

    # 1. Default state is disconnected
    r0 = await client.get("/api/mcdonalds/config")
    assert r0.status_code == 200
    assert r0.json()["is_connected"] is False
    assert r0.json()["has_token"] is False

    # 2. Invalid token fails verification and is NOT saved
    r_bad = await client.post(
        "/api/mcdonalds/connect",
        json={"token": "invalid_mcd_token_123"},
    )
    assert r_bad.status_code == 200
    assert r_bad.json()["ok"] is False
    assert r_bad.json()["config"]["is_connected"] is False

    # 3. Valid token verifies, saves encrypted, never leaks plaintext
    r_ok = await client.post(
        "/api/mcdonalds/connect",
        json={"token": secret_token},
    )
    assert r_ok.status_code == 200
    body = r_ok.json()
    assert body["ok"] is True
    assert body["config"]["is_connected"] is True
    assert body["config"]["is_enabled"] is True
    assert body["config"]["tool_count"] == 4
    assert "query-my-coupons" in body["config"]["tool_names"]
    assert secret_token not in r_ok.text

    # Verify encrypted at rest in SQLite
    factory = get_session_factory()
    async with factory() as db:
        row = (
            await db.execute(
                select(AppSetting).where(
                    AppSetting.key == mcdonalds_service.MCDONALDS_SETTING_KEY
                )
            )
        ).scalar_one()
        assert secret_token not in row.value_json
        stored_dict = json.loads(row.value_json)
        assert mcdonalds_service.decrypt_token(stored_dict["token_encrypted"]) == secret_token

    # 4. Test saved token
    r_test = await client.post("/api/mcdonalds/test", json={"token": ""})
    assert r_test.status_code == 200
    assert r_test.json()["ok"] is True
    assert r_test.json()["tool_count"] == 4

    # 5. Toggle enabled
    r_off = await client.put("/api/mcdonalds/config", json={"is_enabled": False})
    assert r_off.status_code == 200
    assert r_off.json()["is_connected"] is True
    assert r_off.json()["is_enabled"] is False

    r_on = await client.put("/api/mcdonalds/config", json={"is_enabled": True})
    assert r_on.status_code == 200
    assert r_on.json()["is_enabled"] is True

    # 6. Disconnect
    r_del = await client.delete("/api/mcdonalds/config")
    assert r_del.status_code == 204
    r_after = await client.get("/api/mcdonalds/config")
    assert r_after.json()["is_connected"] is False


async def test_stream_chat_calls_mcdonalds_and_blocks_order_when_forbidden(
    client: AsyncClient,
    monkeypatch: pytest.MonkeyPatch,
):
    secret_token = "mcd_chat_secret_token_2026"

    async def fake_probe(token: str, preferred_mode=None, endpoint_url=None):
        return mcdonalds_service.MCDONALDS_MCP_URL, "bearer", "麦当劳中国 MCP", SAMPLE_TOOLS

    monkeypatch.setattr(mcdonalds_service, "_probe_mcp_token", fake_probe)

    # Connect McDonald's
    r_conn = await client.post("/api/mcdonalds/connect", json={"token": secret_token})
    assert r_conn.json()["ok"] is True

    called_tools: list[str] = []

    class FakeMCPClient:
        def __init__(self, *args, **kwargs):
            self.server_name = "麦当劳中国 MCP"

        async def __aenter__(self):
            return self

        async def __aexit__(self, exc_type, exc, tb):
            return None

        async def initialize(self):
            return {}

        async def list_tools(self):
            return SAMPLE_TOOLS

        async def call_tool(self, name: str, arguments: dict[str, Any] | None = None):
            called_tools.append(name)
            if name == "query-my-coupons":
                return json.dumps([{"title": "板烧鸡腿堡 19.9 元券", "expire": "2026-12-31"}], ensure_ascii=False), False
            return "{}", False

    monkeypatch.setattr(mcdonalds_service, "McDonaldsMCPClient", FakeMCPClient)

    # Planner tries both query-my-coupons AND create-order; create-order MUST be blocked
    plan_round = {"count": 0}

    async def fake_complete_chat(self, provider: ProviderSpec, messages: list[dict[str, Any]], **kwargs):
        prompt_text = str(messages[-1]["content"])
        if "麦当劳中国 MCP 工具调度器" in prompt_text:
            plan_round["count"] += 1
            if plan_round["count"] == 1:
                return json.dumps(
                    {
                        "action": "call_tools",
                        "calls": [
                            {"name": "query-my-coupons", "arguments": {}},
                            {"name": "create-order", "arguments": {"storeCode": "1001", "beCode": "1", "items": []}},
                        ],
                    }
                )
            return json.dumps({"action": "done", "reason": "已查到优惠券"})
        return "[]"

    captured_system_prompts: list[str] = []

    async def fake_stream_chat(self, provider: ProviderSpec, messages: list[dict[str, Any]], **kwargs) -> AsyncGenerator[str, None]:
        if messages and messages[0]["role"] == "system":
            captured_system_prompts.append(str(messages[0]["content"]))
        yield "你卡包里有一张板烧鸡腿堡 19.9 元券，有效期至 2026-12-31。"

    monkeypatch.setattr(type(llm_router), "complete_chat", fake_complete_chat)
    monkeypatch.setattr(type(llm_router), "stream_chat", fake_stream_chat)

    # Configure a dummy LLM provider key so planner runs
    r_prov = await client.post(
        "/api/settings/providers",
        json={
            "name": "MockLLM",
            "provider_type": "openai_compatible",
            "base_url": "https://mock.local/v1",
            "api_key": "sk-test-key-123456",
            "chat_model": "gpt-4o-mini",
            "is_default": True,
        },
    )
    assert r_prov.status_code == 201

    r_stream = await client.post(
        "/api/stream/send",
        json={"content": "看看我有哪些麦当劳优惠券，30元内怎么吃，不直接下单"},
    )
    assert r_stream.status_code == 200
    assert "query-my-coupons" in called_tools
    assert "create-order" not in called_tools
    assert any("麦当劳中国实时调用结果" in sp for sp in captured_system_prompts)
    assert '"mcdonalds_used"' in r_stream.text
