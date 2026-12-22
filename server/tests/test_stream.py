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


@pytest.mark.asyncio
async def test_stream_chat_with_attachments(
    client: AsyncClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    captured_messages: list[dict] = []

    await client.post(
        "/api/settings/providers",
        json={
            "name": "MockVision",
            "provider_type": "openai_compatible",
            "base_url": "https://mock.local/v1",
            "api_key": "sk-mock-key",
            "chat_model": "gpt-4o-mini",
            "is_default": True,
        },
    )

    async def fake_stream_chat(
        self, provider: ProviderSpec | None, messages: list[dict], temperature: float = 0.6
    ) -> AsyncGenerator[str, None]:
        captured_messages.extend(messages)
        yield "已收到图片和文件内容。"

    async def fake_complete_chat(
        self, provider: ProviderSpec | None, messages: list[dict], temperature: float = 0.3
    ) -> str:
        return "[]"

    monkeypatch.setattr(type(llm_router), "stream_chat", fake_stream_chat)
    monkeypatch.setattr(type(llm_router), "complete_chat", fake_complete_chat)

    res = await client.post(
        "/api/stream/send",
        json={
            "content": "",
            "attachments": [
                {
                    "kind": "image",
                    "filename": "receipt.jpg",
                    "mime_type": "image/jpeg",
                    "data_base64": "aGVsbG8=",
                    "size_bytes": 5,
                },
                {
                    "kind": "file",
                    "filename": "notes.txt",
                    "mime_type": "text/plain",
                    "text_content": "项目会议纪要：周五上线",
                    "size_bytes": 33,
                },
            ],
        },
    )
    assert res.status_code == 200
    assert "event: user_message" in res.text
    assert "event: done" in res.text

    # Verify multimodal payload was passed to LLM
    user_payload = captured_messages[-1]["content"]
    assert isinstance(user_payload, list)
    assert any(p.get("type") == "image" and p.get("filename") == "receipt.jpg" for p in user_payload)
    assert any(p.get("type") == "text" and "项目会议纪要：周五上线" in p.get("text", "") for p in user_payload)

    # Verify attachment metadata persisted without raw base64
    hist = await client.get("/api/stream/messages")
    msgs = hist.json()
    user_msg = [m for m in msgs if m["role"] == "user"][-1]
    atts = user_msg["metadata"]["attachments"]
    assert len(atts) == 2
    assert atts[0]["filename"] == "receipt.jpg"
    assert atts[1]["filename"] == "notes.txt"
    assert "data_base64" not in atts[0]
