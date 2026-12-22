from __future__ import annotations

import json
from typing import Any

import pytest
from httpx import AsyncClient

from app.services import tencent_map_service as tms


FAKE_VALID_KEY = "AB12C-34DE5-FG67H-89IJ0-KL12M-34NO5"
FAKE_TOOLS = [
    {
        "name": "placeSearchNearby",
        "description": "附近周边搜索",
        "inputSchema": {
            "type": "object",
            "properties": {
                "keyword": {"type": "string", "description": "关键词"},
                "location": {"type": "string", "description": "中心点经纬度 lat,lng"},
            },
            "required": ["location", "keyword"],
        },
    },
    {
        "name": "directionDriving",
        "description": "驾车路线规划",
        "inputSchema": {
            "type": "object",
            "properties": {
                "from": {"type": "string"},
                "to": {"type": "string"},
            },
            "required": ["from", "to"],
        },
    },
    {
        "name": "weather",
        "description": "天气查询",
        "inputSchema": {
            "type": "object",
            "properties": {"adcode": {"type": "string"}},
            "required": ["adcode"],
        },
    },
]


def test_sanitize_api_key_input() -> None:
    assert tms.sanitize_api_key_input(f"  {FAKE_VALID_KEY}  ") == FAKE_VALID_KEY
    assert tms.sanitize_api_key_input(f'"{FAKE_VALID_KEY}"') == FAKE_VALID_KEY

    with pytest.raises(tms.TencentMapError, match="Bearer"):
        tms.sanitize_api_key_input(f"Bearer {FAKE_VALID_KEY}")

    with pytest.raises(tms.TencentMapError, match="查询参数"):
        tms.sanitize_api_key_input(f"key={FAKE_VALID_KEY}")

    with pytest.raises(tms.TencentMapError, match="URL"):
        tms.sanitize_api_key_input(f"https://mcp.map.qq.com/mcp?key={FAKE_VALID_KEY}")

    with pytest.raises(tms.TencentMapError, match="空格"):
        tms.sanitize_api_key_input("ABCDE 12345 FGHIJ")

    with pytest.raises(tms.TencentMapError):
        tms.sanitize_api_key_input("short")


def test_translate_ws_errors() -> None:
    err_190 = tms._translate_ws_error(190, "无效的key")
    assert err_190.is_auth_error is True
    assert "无效" in str(err_190)

    err_199 = tms._translate_ws_error(199, "此key未开启webservice功能")
    assert err_199.is_auth_error is True
    assert "WebServiceAPI" in str(err_199)

    err_112 = tms._translate_ws_error(112, "IP未被授权")
    assert err_112.is_auth_error is True
    assert "IP" in str(err_112)

    err_121 = tms._translate_ws_error(121, "此key每日调用量已达到上限")
    assert err_121.is_auth_error is False
    assert "额度" in str(err_121)

    err_196 = tms._translate_ws_error(196, "签名验证失败")
    assert err_196.is_auth_error is True
    assert "签名" in str(err_196)


def test_intent_detection() -> None:
    assert tms.is_tencent_map_related_turn("附近有什么好吃的咖啡馆？") is True
    assert tms.is_tencent_map_related_turn("从虹桥机场开车到静安寺要多久？") is True
    assert tms.is_tencent_map_related_turn("帮我查一下天安门的经纬度") is True
    assert tms.is_tencent_map_related_turn("今天写一段 Python 排序代码") is False

    # Weather fallback only triggers when allow_weather_fallback=True
    assert tms.is_tencent_map_related_turn("上海明天天气怎么样", allow_weather_fallback=False) is False
    assert tms.is_tencent_map_related_turn("上海明天天气怎么样", allow_weather_fallback=True) is True

    # Follow-up triggers when last turn used map
    assert tms.is_tencent_map_related_turn("换成地铁呢？", last_turn_used_map=True) is True


@pytest.mark.asyncio
async def test_tencent_map_connect_lifecycle_and_isolation(
    client: AsyncClient,
    anon_client: AsyncClient,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    # Default config is disconnected
    res = await client.get("/api/tencent-map/config")
    assert res.status_code == 200
    data = res.json()
    assert data["is_connected"] is False
    assert data["is_enabled"] is False
    assert data["has_key"] is False
    assert "lbs.qq.com" in data["guide_url"]

    # Mock dual probe failure first -> must NOT persist key
    async def fail_probe(api_key: str, endpoint_url: str = tms.TENCENT_MAP_MCP_BASE_URL):
        raise tms.TencentMapError("此 Key 未开启 WebServiceAPI 功能", status=199, is_auth_error=True)

    monkeypatch.setattr(tms, "_probe_tencent_map_key", fail_probe)
    bad = await client.post("/api/tencent-map/connect", json={"api_key": FAKE_VALID_KEY})
    assert bad.status_code == 200
    bad_body = bad.json()
    assert bad_body["ok"] is False
    assert "WebServiceAPI" in bad_body["message"]
    assert bad_body["config"]["is_connected"] is False

    # Mock dual probe success
    async def ok_probe(api_key: str, endpoint_url: str = tms.TENCENT_MAP_MCP_BASE_URL):
        assert api_key == FAKE_VALID_KEY
        return "Tencent Map LBS MCP Service", FAKE_TOOLS

    monkeypatch.setattr(tms, "_probe_tencent_map_key", ok_probe)
    ok = await client.post("/api/tencent-map/connect", json={"api_key": FAKE_VALID_KEY})
    assert ok.status_code == 200
    body = ok.json()
    assert body["ok"] is True
    assert body["config"]["is_connected"] is True
    assert body["config"]["is_enabled"] is True
    assert body["config"]["has_key"] is True
    assert body["config"]["tool_count"] == 3
    assert "placeSearchNearby" in body["config"]["tool_names"]
    # Never expose plaintext key in API output
    assert FAKE_VALID_KEY not in json.dumps(body)

    # Toggle pause & resume
    paused = await client.put("/api/tencent-map/config", json={"is_enabled": False})
    assert paused.status_code == 200
    assert paused.json()["is_connected"] is True
    assert paused.json()["is_enabled"] is False

    resumed = await client.put("/api/tencent-map/config", json={"is_enabled": True})
    assert resumed.status_code == 200
    assert resumed.json()["is_enabled"] is True

    # Test saved key
    tested = await client.post("/api/tencent-map/test", json={})
    assert tested.status_code == 200
    assert tested.json()["ok"] is True
    assert tested.json()["tool_count"] == 3

    # Multi-user isolation: second user must NOT see first user's config
    reg2 = await anon_client.post(
        "/api/auth/register",
        json={
            "email": "user2@nomi.test",
            "username": "user2",
            "password": "password123",
            "display_name": "User 2",
        },
        headers={"Authorization": ""},
    )
    assert reg2.status_code == 201
    token2 = reg2.json()["access_token"]
    u2_cfg = await anon_client.get(
        "/api/tencent-map/config",
        headers={"Authorization": f"Bearer {token2}"},
    )
    assert u2_cfg.status_code == 200
    assert u2_cfg.json()["is_connected"] is False

    # Disconnect deletes config
    deleted = await client.delete("/api/tencent-map/config")
    assert deleted.status_code == 204
    after = await client.get("/api/tencent-map/config")
    assert after.status_code == 200
    assert after.json()["is_connected"] is False
    assert after.json()["has_key"] is False


@pytest.mark.asyncio
async def test_tencent_map_chat_stream_agent(
    client: AsyncClient,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    # 1. Connect Tencent Map with mocked probe
    async def ok_probe(api_key: str, endpoint_url: str = tms.TENCENT_MAP_MCP_BASE_URL):
        return "Tencent Map LBS MCP Service", FAKE_TOOLS

    monkeypatch.setattr(tms, "_probe_tencent_map_key", ok_probe)
    conn = await client.post("/api/tencent-map/connect", json={"api_key": FAKE_VALID_KEY})
    assert conn.status_code == 200 and conn.json()["ok"] is True

    # 2. Configure a dummy default LLM provider & report device location
    prov = await client.post(
        "/api/settings/providers",
        json={
            "name": "MockLLM",
            "provider_type": "openai_compatible",
            "base_url": "https://mock.local/v1",
            "api_key": "sk-mock-key",
            "chat_model": "mock-gpt",
            "is_default": True,
        },
    )
    assert prov.status_code == 201

    loc = await client.post(
        "/api/location/update",
        json={
            "latitude": 31.2304,
            "longitude": 121.4737,
            "locality": "上海市",
            "place_name": "人民广场",
            "formatted_address": "上海市黄浦区人民广场",
        },
    )
    assert loc.status_code == 201

    # 3. Mock TencentMapMCPClient & LLMRouter
    called_tools: list[tuple[str, dict[str, Any]]] = []

    class FakeMapMCPClient:
        def __init__(self, api_key: str, endpoint_url: str = "", timeout: float = 22.0) -> None:
            self.api_key = api_key
            self.server_name = "Tencent Map LBS MCP Service"

        async def __aenter__(self):
            return self

        async def __aexit__(self, exc_type, exc, tb):
            return None

        async def initialize(self):
            return {}

        async def list_tools(self):
            return FAKE_TOOLS

        async def call_tool(self, name: str, arguments: dict[str, Any] | None = None):
            called_tools.append((name, arguments or {}))
            return "1. Manner Coffee（人民广场店）地址：上海市黄浦区南京西路200号，距离180米", False

    monkeypatch.setattr(tms, "TencentMapMCPClient", FakeMapMCPClient)

    planner_calls = 0
    captured_system_prompts: list[str] = []

    async def fake_complete_chat(self, provider, messages, temperature=0.0):
        nonlocal planner_calls
        prompt_text = messages[0]["content"]
        # Memory extraction returns empty array
        if "个人记忆提取器" in prompt_text:
            return "[]"
        planner_calls += 1
        assert "31.230400,121.473700" in prompt_text
        if planner_calls == 1:
            return json.dumps(
                {
                    "action": "call_tools",
                    "calls": [
                        {
                            "name": "placeSearchNearby",
                            "arguments": {"keyword": "咖啡馆", "location": "31.230400,121.473700"},
                        }
                    ],
                },
                ensure_ascii=False,
            )
        return json.dumps({"action": "done", "reason": "已找到附近咖啡馆"}, ensure_ascii=False)

    async def fake_stream_chat(self, provider, messages, temperature=0.6):
        captured_system_prompts.append(str(messages[0]["content"]))
        yield "附近推荐 Manner Coffee（人民广场店），距离约 180 米。"

    from app.llm.router import LLMRouter

    monkeypatch.setattr(LLMRouter, "complete_chat", fake_complete_chat)
    monkeypatch.setattr(LLMRouter, "stream_chat", fake_stream_chat)

    stream_res = await client.post(
        "/api/stream/send",
        json={"content": "附近有什么咖啡馆？", "client_timezone": "Asia/Shanghai"},
    )
    assert stream_res.status_code == 200
    assert len(called_tools) == 1
    assert called_tools[0][0] == "placeSearchNearby"
    assert called_tools[0][1]["location"] == "31.230400,121.473700"
    assert any("Manner Coffee" in sp for sp in captured_system_prompts)

    # Check assistant message persisted tencent_map_used metadata
    msgs = await client.get("/api/stream/messages")
    assert msgs.status_code == 200
    assistant_msgs = [m for m in msgs.json() if m["role"] == "assistant"]
    assert len(assistant_msgs) == 1
    used = assistant_msgs[0]["metadata"].get("tencent_map_used")
    assert isinstance(used, list) and len(used) == 1
    assert used[0]["tool"] == "placeSearchNearby"
