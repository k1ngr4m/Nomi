import json
from datetime import datetime, timezone
from unittest.mock import AsyncMock

import pytest
from httpx import AsyncClient

from app.db.database import get_session_factory
from app.llm.router import LLMRouter, ProviderSpec
from app.services.memory_service import extract_memories_from_turn, get_profile_memory
from app.services.memory_synthesis_service import synthesize_user_memories


@pytest.mark.asyncio
async def test_multi_source_synthesis_privacy_fingerprint_and_profile(client: AsyncClient) -> None:
    # 1. Seed rich calendar + metadata
    cal_payload = {
        "events": [
            {
                "external_id": "cal-1",
                "kind": "calendar",
                "title": "国庆节",
                "calendar_name": "中国大陆节假日",
                "is_all_day": True,
                "start_at": "2026-10-01T00:00:00Z",
            },
            {
                "external_id": "cal-2",
                "kind": "calendar",
                "title": "麦当劳优惠券使用提醒",
                "calendar_name": "个人",
                "is_all_day": False,
                "start_at": "2026-11-12T10:00:00Z",
            },
            {
                "external_id": "rem-1",
                "kind": "reminder",
                "title": "逸曜信息 测试工程师 线下面试",
                "calendar_name": "BOSS直聘",
                "is_completed": False,
                "start_at": "2026-02-18T10:00:00Z",
            },
        ],
        "replace_missing": True,
        "metadata": {
            "device_name": "iPhone 14 Pro Max",
            "window_start": "2026-09-23",
            "window_end": "2027-01-06",
            "total_events_in_window": 2,
            "events_with_attendees": 0,
            "calendar_lists": [
                {"title": "个人", "is_writable": True, "source_title": "iCloud"},
                {"title": "携程", "is_writable": True, "source_title": "iCloud"},
                {"title": "中国大陆节假日", "is_writable": False, "source_title": "Subscribed"},
            ],
            "reminder_lists": [
                {"title": "工作", "incomplete_count": 0, "completed_count": 5},
                {"title": "BOSS直聘", "incomplete_count": 1, "completed_count": 0},
            ],
            "completed_reminders": [
                {
                    "title": "接口测试用例编写",
                    "list_name": "工作",
                    "completed_at": "2025-04-12T08:00:00Z",
                }
            ],
        },
    }
    res_cal = await client.post("/api/calendar/sync", json=cal_payload)
    assert res_cal.status_code == 200, res_cal.text

    # 2. Seed iCost with sensitive card digits in account name to test privacy sanitization
    summary = (await client.get("/api/icost/summary")).json()
    sync_token = summary["sync_token"]
    now_ms = int(datetime.now(timezone.utc).timestamp() * 1000)
    res_icost = await client.post(
        "/api/icost/sync",
        headers={"Authorization": f"Bearer {sync_token}"},
        json={
            "device_name": "MacBook-Pro",
            "icost_version": "4.7.2",
            "books": [{"p_key": "b1", "title": "默认账本"}],
            "accounts": [
                {
                    "p_key": "a1",
                    "account_name": "招商银行储蓄卡57429999",
                    "classify_name": "储蓄卡",
                    "price": "88888.88",
                }
            ],
            "records": [
                {
                    "p_key": "r1",
                    "record_type": "expense",
                    "price": "1200.00",
                    "category_title": "数码产品",
                    "remark": "私密备注XYZ",
                    "account_id": "a1",
                    "account_name": "招商银行储蓄卡57429999",
                    "timestamp_ms": now_ms,
                }
            ],
        },
    )
    assert res_icost.status_code == 200, res_icost.text

    # 3. Trigger synthesis via HTTP (deterministic fallback works even without an LLM key)
    synth_res = await client.post("/api/memories/synthesize", json={"scope": "all", "force": True})
    assert synth_res.status_code == 200, synth_res.text
    body = synth_res.json()
    assert "calendar-and-reminders" in body["generated_slugs"]
    assert "finance-and-lifestyle" in body["generated_slugs"]
    assert "profile" in body["generated_slugs"]

    mems = {m["doc_slug"]: m for m in body["memories"] if m.get("doc_slug")}
    assert "calendar-and-reminders" in mems
    assert "iPhone 14 Pro Max" in mems["calendar-and-reminders"]["title"]
    assert "携程" in mems["calendar-and-reminders"]["content"]
    assert mems["calendar-and-reminders"]["memory_kind"] == "source_doc"

    # Privacy check: bank card suffix, raw balance, and private remark MUST NOT leak into iCost memory doc
    icost_doc = mems["finance-and-lifestyle"]["content"]
    assert "数码产品" in icost_doc
    assert "57429999" not in icost_doc
    assert "88888.88" not in icost_doc
    assert "私密备注XYZ" not in icost_doc

    assert mems["profile"]["memory_kind"] == "profile"
    assert mems["profile"]["doc_slug"] == "profile"

    # 4. Re-running with force=False should skip unchanged docs via SHA-256 fingerprint
    synth_res2 = await client.post("/api/memories/synthesize", json={"scope": "all", "force": False})
    assert synth_res2.status_code == 200
    body2 = synth_res2.json()
    assert body2["updated_count"] == 0
    assert body2["skipped_count"] >= 2

    # 5. Status endpoint reports generated docs
    status_res = await client.get("/api/memories/synthesis-status")
    assert status_res.status_code == 200
    st = status_res.json()
    slugs = {s["doc_slug"]: s for s in st["sources"]}
    assert slugs["profile"]["exists"] is True
    assert slugs["calendar-and-reminders"]["exists"] is True


@pytest.mark.asyncio
async def test_chat_memory_consolidation_updates_existing_note(client: AsyncClient) -> None:
    # Create an existing note
    create_res = await client.post(
        "/api/memories",
        json={
            "category": "preference",
            "title": "咖啡偏好",
            "content": "from Chat (2026-10-01): 喜欢喝拿铁。",
            "importance": 3,
        },
    )
    assert create_res.status_code == 201
    existing_id = create_res.json()["id"]
    user_id = (await client.get("/api/auth/me")).json()["id"]

    # Mock LLM router returning an UPDATE consolidation action
    mock_router = LLMRouter()
    mock_router.complete_chat = AsyncMock(  # type: ignore[method-assign]
        return_value=json.dumps(
            [
                {
                    "action": "update",
                    "target_id": existing_id,
                    "title": "咖啡偏好",
                    "category": "preference",
                    "content": "from Chat (2026-10-01): 喜欢喝拿铁。\nfrom Chat (2026-12-23): 不加糖，偏好燕麦奶。",
                    "importance": 4,
                }
            ],
            ensure_ascii=False,
        )
    )
    mock_router.embed_text = AsyncMock(return_value=None)  # type: ignore[method-assign]
    fake_provider = ProviderSpec(
        provider_type="openai_compatible",
        base_url="https://example.com/v1",
        api_key="sk-test",
        chat_model="gpt-4o-mini",
        embedding_model="",
    )

    factory = get_session_factory()
    async with factory() as db:
        saved = await extract_memories_from_turn(
            db=db,
            user_id=user_id,
            user_text="我喝咖啡一般不加糖，喜欢燕麦拿铁",
            assistant_text="记下了，下次推荐无糖燕麦拿铁。",
            source_message_id="msg-123",
            provider=fake_provider,
            router=mock_router,
        )
        assert len(saved) == 1
        assert saved[0].id == existing_id
        assert "燕麦奶" in saved[0].content
        assert saved[0].importance == 4

    # Verify total preference notes did NOT duplicate
    list_res = await client.get("/api/memories", params={"category": "preference"})
    assert len(list_res.json()) == 1
