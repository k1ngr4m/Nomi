import asyncio
from datetime import datetime, timezone
from zoneinfo import ZoneInfo

import pytest
from httpx import AsyncClient

from app.db.database import get_session_factory
from app.services.icost_service import fetch_icost_context_for_chat, is_icost_query, sync_broker


def _sample_sync_payload(now_dt: datetime) -> dict:
    ts_now = int(now_dt.timestamp() * 1000)
    ts_prev_month = int((now_dt.replace(day=1).timestamp() - 86400 * 5) * 1000)
    return {
        "device_name": "MacBook Pro",
        "icost_version": "4.7.1",
        "db_mtime_ms": ts_now,
        "db_size_bytes": 6766592,
        "timezone": "Asia/Shanghai",
        "books": [
            {
                "p_key": "book_1",
                "title": "日常账本",
                "currency": "CNY",
                "is_archived": False,
                "record_count": 4,
            }
        ],
        "accounts": [
            {
                "p_key": "acc_1",
                "account_name": "招商银行",
                "classify_name": "储蓄卡",
                "price": "12500.50",
                "currency": "CNY",
                "is_hidden": False,
                "is_archived": False,
                "is_no_count": False,
                "record_count": 3,
            },
            {
                "p_key": "acc_2",
                "account_name": "花呗",
                "classify_name": "信用账户",
                "price": "-500.50",
                "currency": "CNY",
                "is_hidden": False,
                "is_archived": False,
                "is_no_count": False,
                "record_count": 1,
            },
        ],
        "categories": [
            {"p_key": "cat_food", "title": "餐饮", "record_type": "expense", "book_id": "book_1"},
            {"p_key": "cat_coffee", "title": "咖啡", "record_type": "expense", "parent_title": "餐饮", "book_id": "book_1"},
            {"p_key": "cat_salary", "title": "工资", "record_type": "income", "book_id": "book_1"},
        ],
        "budgets": [
            {"p_key": "bud_1", "title": "月度总预算", "amount": "5000.00", "period": "month"}
        ],
        "records": [
            {
                "p_key": "rec_1",
                "record_type": "expense",
                "price": "45.50",
                "currency": "CNY",
                "category_pkey": "cat_food",
                "category_title": "餐饮",
                "remark": "午饭拉面",
                "account_id": "acc_1",
                "account_name": "招商银行",
                "book_pkey": "book_1",
                "book_title": "日常账本",
                "tags": ["工作日"],
                "timestamp_ms": ts_now,
            },
            {
                "p_key": "rec_2",
                "record_type": "expense",
                "price": "32.00",
                "currency": "CNY",
                "category_pkey": "cat_coffee",
                "category_title": "咖啡",
                "parent_category_title": "餐饮",
                "remark": "瑞幸拿铁",
                "account_id": "acc_2",
                "account_name": "花呗",
                "book_pkey": "book_1",
                "book_title": "日常账本",
                "tags": [],
                "timestamp_ms": ts_now - 3600 * 1000,
                "discount_price": "2.00",
            },
            {
                "p_key": "rec_3",
                "record_type": "income",
                "price": "18000.00",
                "currency": "CNY",
                "category_pkey": "cat_salary",
                "category_title": "工资",
                "remark": "本月薪资",
                "account_id": "acc_1",
                "account_name": "招商银行",
                "book_pkey": "book_1",
                "book_title": "日常账本",
                "tags": [],
                "timestamp_ms": ts_now - 7200 * 1000,
            },
            {
                "p_key": "rec_4",
                "record_type": "expense",
                "price": "200.00",
                "currency": "CNY",
                "category_pkey": "cat_food",
                "category_title": "餐饮",
                "remark": "上月聚餐",
                "account_id": "acc_1",
                "account_name": "招商银行",
                "book_pkey": "book_1",
                "book_title": "日常账本",
                "tags": [],
                "timestamp_ms": ts_prev_month,
            },
        ],
    }


@pytest.mark.asyncio
async def test_icost_sync_summary_config_and_clear(client: AsyncClient) -> None:
    # Initial summary
    res = await client.get("/api/icost/summary")
    assert res.status_code == 200
    data = res.json()
    assert data["is_enabled"] is False
    assert data["has_data"] is False
    assert data["sync_token"].startswith("nomi_sc_")
    sync_token = data["sync_token"]

    # Sync using per-user shortcut_token (as Mac syncer does)
    now_sh = datetime.now(ZoneInfo("Asia/Shanghai"))
    payload = _sample_sync_payload(now_sh)
    sync_res = await client.post(
        "/api/icost/sync",
        json=payload,
        headers={"Authorization": f"Bearer {sync_token}"},
    )
    assert sync_res.status_code == 200, sync_res.text
    synced = sync_res.json()
    assert synced["is_enabled"] is True
    assert synced["has_data"] is True
    assert synced["record_count"] == 4
    assert synced["book_count"] == 1
    assert synced["account_count"] == 2
    # Current month expense: 45.50 + (32.00 - 2.00) = 75.50
    assert synced["current_month_expense"] == "75.50"
    assert synced["current_month_income"] == "18000.00"
    assert synced["last_month_expense"] == "200.00"
    # Net assets: 12500.50 - 500.50 = 12000.00
    assert synced["net_assets"] == "12000.00"
    assert synced["sync_token"] == ""  # Never leaked on /sync

    # Toggle off
    cfg_res = await client.put("/api/icost/config", json={"is_enabled": False})
    assert cfg_res.status_code == 200
    assert cfg_res.json()["is_enabled"] is False

    # Toggle back on
    cfg_res2 = await client.put("/api/icost/config", json={"is_enabled": True})
    assert cfg_res2.status_code == 200
    assert cfg_res2.json()["is_enabled"] is True

    # Clear data
    del_res = await client.delete("/api/icost/data")
    assert del_res.status_code == 200
    cleared = del_res.json()
    assert cleared["has_data"] is False
    assert cleared["record_count"] == 0


@pytest.mark.asyncio
async def test_icost_chat_context_and_on_demand_signal(client: AsyncClient) -> None:
    summary = (await client.get("/api/icost/summary")).json()
    sync_token = summary["sync_token"]
    now_sh = datetime.now(ZoneInfo("Asia/Shanghai"))
    await client.post(
        "/api/icost/sync",
        json=_sample_sync_payload(now_sh),
        headers={"Authorization": f"Bearer {sync_token}"},
    )

    assert is_icost_query("我这个月餐饮花了多少？") is True
    assert is_icost_query("明天天气怎么样") is False

    # Look up user_id via /api/auth/me
    me = (await client.get("/api/auth/me")).json()
    user_id = me["id"]

    factory = get_session_factory()
    async with factory() as db:
        ctx, used = await fetch_icost_context_for_chat(
            db=db,
            user_id=user_id,
            user_text="帮我查一下这个月餐饮花了多少钱，还有净资产",
            now_local=now_sh,
            tz_name="Asia/Shanghai",
        )
        assert used is True
        assert "75.50" in ctx
        assert "12000.00" in ctx
        assert "午饭拉面" in ctx

        # Unrelated query does not inject iCost context
        ctx2, used2 = await fetch_icost_context_for_chat(
            db=db,
            user_id=user_id,
            user_text="帮我写一首关于春天的诗",
            now_local=now_sh,
            tz_name="Asia/Shanghai",
        )
        assert used2 is False
        assert ctx2 == ""

    # Verify on-demand signal wakes up waiting Mac syncer
    sync_broker.mark_agent_seen(user_id)
    poll_task = asyncio.create_task(
        sync_broker.wait_for_signal(user_id=user_id, timeout_seconds=5.0)
    )
    await asyncio.sleep(0.05)

    async def _finish_sync() -> None:
        await asyncio.sleep(0.1)
        await client.post(
            "/api/icost/sync-noop",
            json={"device_name": "MacBook Pro", "icost_version": "4.7.1"},
            headers={"Authorization": f"Bearer {sync_token}"},
        )

    fin_task = asyncio.create_task(_finish_sync())
    responded = await sync_broker.request_and_wait(
        user_id=user_id, reason="chat_query", wait_seconds=2.0, force=True
    )
    signal = await poll_task
    await fin_task
    assert responded is True
    assert signal.sync_requested is True
    assert signal.reason == "chat_query"


@pytest.mark.asyncio
async def test_icost_full_year_income_category_and_followup_search(client: AsyncClient) -> None:
    summary = (await client.get("/api/icost/summary")).json()
    sync_token = summary["sync_token"]
    now_sh = datetime.now(ZoneInfo("Asia/Shanghai"))
    payload = _sample_sync_payload(now_sh)
    # Put salary record in an earlier month of the same year (not current month)
    earlier_month = now_sh.replace(month=1 if now_sh.month > 1 else 1, day=15)
    payload["records"][2]["timestamp_ms"] = int(earlier_month.timestamp() * 1000)

    await client.post(
        "/api/icost/sync",
        json=payload,
        headers={"Authorization": f"Bearer {sync_token}"},
    )
    user_id = (await client.get("/api/auth/me")).json()["id"]

    factory = get_session_factory()
    async with factory() as db:
        # 1. Category search without specifying month should search current year and return 工资 income
        ctx, used = await fetch_icost_context_for_chat(
            db=db,
            user_id=user_id,
            user_text="我的收入的分类中有一个应该是工资 你搜索一下",
            now_local=now_sh,
            tz_name="Asia/Shanghai",
        )
        assert used is True
        assert "18000.00" in ctx
        assert "工资" in ctx
        assert "历年收支总览" in ctx
        assert "全年收入分类汇总" in ctx

        # 2. Follow-up question "你不能查询全年的吗" must still trigger iCost and return full year
        ctx_fu, used_fu = await fetch_icost_context_for_chat(
            db=db,
            user_id=user_id,
            user_text="你不能查询全年的吗",
            now_local=now_sh,
            tz_name="Asia/Shanghai",
            last_turn_used_icost=True,
        )
        assert used_fu is True
        assert f"{now_sh.year}年" in ctx_fu
        assert "18000.00" in ctx_fu
