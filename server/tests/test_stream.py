from collections.abc import AsyncGenerator
import pytest
from httpx import AsyncClient

from app.llm.router import ProviderSpec, llm_router


@pytest.mark.asyncio
async def test_stream_chat_sse_and_action_extraction(
    client: AsyncClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    # Configure a dummy provider so stream_user_turn runs the full pipeline
    await client.post(
        "/api/settings/providers",
        json={
            "name": "MockLLM",
            "provider_type": "openai_compatible",
            "base_url": "https://mock.local/v1",
            "api_key": "sk-mock-key",
            "chat_model": "mock-model",
            "is_default": True,
        },
    )

    async def fake_stream_chat(
        self, provider: ProviderSpec | None, messages: list[dict[str, str]], temperature: float = 0.6
    ) -> AsyncGenerator[str, None]:
        yield "好的，我已经记下明天下午的评审，"
        yield '为你准备了日程卡片。\n```nomi_action\n{"action": "create_calendar_event", "title": "产品评审", "start_at": "2026-12-19T15:00:00+08:00", "end_at": "2026-12-19T16:00:00+08:00", "notes": ""}\n```'

    async def fake_complete_chat(
        self, provider: ProviderSpec | None, messages: list[dict[str, str]], temperature: float = 0.3
    ) -> str:
        return '[{"category": "project", "content": "明天下午3点有产品评审", "importance": 4}]'

    monkeypatch.setattr(type(llm_router), "stream_chat", fake_stream_chat)
    monkeypatch.setattr(type(llm_router), "complete_chat", fake_complete_chat)

    res = await client.post(
        "/api/stream/send",
        json={"content": "帮我明天下午3点安排一个产品评审"},
    )
    assert res.status_code == 200
    body = res.text
    assert "event: user_message" in body
    assert "event: delta" in body
    assert "event: memories_extracted" in body
    assert "event: done" in body

    # Verify history persisted cleanly with client_actions extracted
    hist = await client.get("/api/stream/messages")
    assert hist.status_code == 200
    msgs = hist.json()
    assert len(msgs) == 2
    assert msgs[0]["role"] == "user"
    assert msgs[1]["role"] == "assistant"
    assert "```nomi_action" not in msgs[1]["content"]
    assert msgs[1]["metadata"]["client_actions"][0]["title"] == "产品评审"

    # Verify background memory extraction persisted
    mems = await client.get("/api/memories")
    assert any("产品评审" in m["content"] for m in mems.json())
