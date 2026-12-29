from __future__ import annotations

import base64
import hashlib
import json
from datetime import datetime, timezone
from typing import Any
from urllib.parse import quote_plus

import pytest
from httpx import AsyncClient

from app.db.database import get_session_factory
from app.llm.router import ProviderSpec
from app.services import sf_express_service as sfs


FAKE_PARTNER_ID = "YXKJ_DEMO_01"
FAKE_CHECK_WORD = "CheckWordSecret123456"
FAKE_MONTHLY_CARD = "7551234567"
FAKE_WAYBILL_ACTIVE = "SF1011603494291"
FAKE_WAYBILL_DONE = "SF1011603494299"


def test_sanitizers_and_digest() -> None:
    assert sfs.sanitize_partner_id(f"  {FAKE_PARTNER_ID} ") == FAKE_PARTNER_ID
    assert sfs.sanitize_check_word(f'"{FAKE_CHECK_WORD}"') == FAKE_CHECK_WORD
    assert sfs.sanitize_environment("SANDBOX") == "sandbox"
    assert sfs.sanitize_environment("production") == "production"
    assert sfs.sanitize_check_phone_list("1234，5678 13800139999") == "1234,5678,13800139999"
    assert sfs.sanitize_check_phone_list("+86-17606745824") == "17606745824"
    assert sfs.extract_phone_last4("1234,17606745824") == "1234,5824"
    assert sfs.extract_full_phones("1234,17606745824") == ["17606745824"]
    assert sfs.mask_monthly_card(FAKE_MONTHLY_CARD) == "755****4567"
    assert sfs.normalize_waybill_no(" sf 1011603494291 ") == FAKE_WAYBILL_ACTIVE

    with pytest.raises(sfs.SfExpressError):
        sfs.sanitize_check_phone_list("abc")
    with pytest.raises(sfs.SfExpressError):
        sfs.sanitize_check_word("short")
    with pytest.raises(sfs.SfExpressError):
        sfs.sanitize_environment("staging")

    # Verify standard Fengqiao MD5+Base64 digest formula
    msg_data = '{"trackingNumber":["SF1011603494291"]}'
    ts = "1735459200"
    expected = base64.b64encode(
        hashlib.md5(quote_plus(f"{msg_data}{ts}{FAKE_CHECK_WORD}").encode("utf-8")).digest()
    ).decode("ascii")
    assert sfs.compute_msg_digest(msg_data, ts, FAKE_CHECK_WORD) == expected


def test_intent_detection() -> None:
    assert sfs.is_sf_express_related_turn("帮我查一下 SF1011603494291 到哪了") is True
    assert sfs.is_sf_express_related_turn("SF1583550484706预计什么时候派送") is True
    assert sfs.is_sf_express_related_turn("查SF1583550484706") is True
    assert sfs.is_sf_express_related_turn("顺丰从深圳寄到北京多少钱") is True
    assert sfs.is_sf_express_related_turn("我最近的快递更新了吗") is True
    assert sfs.is_sf_express_related_turn("今天天气怎么样") is False
    assert (
        sfs.is_sf_express_related_turn("尾号是 8899", last_turn_used_sf=True) is True
    )
    assert (
        sfs.is_sf_express_related_turn("手机号是17606745824", last_turn_used_sf=True)
        is True
    )
    assert (
        sfs.is_sf_express_related_turn(
            "不要用尾号 用完整的",
            recent_messages=[("user", "SF1583550484706预计什么时候派送")],
            last_turn_used_sf=False,
        )
        is True
    )


@pytest.mark.asyncio
async def test_sf_express_config_connect_test_and_isolation(
    client: AsyncClient,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    # Default disconnected state
    res = await client.get("/api/sf-express/config")
    assert res.status_code == 200
    body = res.json()
    assert body["is_connected"] is False
    assert body["is_enabled"] is False
    assert body["environment"] == "production"

    calls: list[dict[str, Any]] = []

    async def fake_fetch_token(self: sfs.SfExpressClient, *, force_refresh: bool = False) -> str:
        calls.append(
            {
                "partner_id": self.partner_id,
                "check_word": self.check_word,
                "environment": self.environment,
                "force_refresh": force_refresh,
            }
        )
        if self.check_word == "BadCheckWord999":
            raise sfs.SfExpressError("身份认证失败", is_auth_error=True, code="A1011")
        return "mock-oauth-token-123"

    monkeypatch.setattr(sfs.SfExpressClient, "fetch_access_token", fake_fetch_token)

    # Failed auth should not connect
    bad_resp = await client.post(
        "/api/sf-express/connect",
        json={
            "partner_id": FAKE_PARTNER_ID,
            "check_word": "BadCheckWord999",
            "environment": "sandbox",
        },
    )
    assert bad_resp.status_code == 200
    assert bad_resp.json()["ok"] is False
    assert bad_resp.json()["config"]["is_connected"] is False

    # Successful connect in sandbox mode with defaults
    ok_resp = await client.post(
        "/api/sf-express/connect",
        json={
            "partner_id": FAKE_PARTNER_ID,
            "check_word": FAKE_CHECK_WORD,
            "environment": "sandbox",
            "default_check_phone": "1234, 5678",
            "monthly_card": FAKE_MONTHLY_CARD,
        },
    )
    assert ok_resp.status_code == 200
    data = ok_resp.json()
    assert data["ok"] is True
    cfg = data["config"]
    assert cfg["is_connected"] is True
    assert cfg["is_enabled"] is True
    assert cfg["environment"] == "sandbox"
    assert cfg["partner_id"] == FAKE_PARTNER_ID
    assert cfg["default_check_phone"] == "1234,5678"
    assert cfg["has_monthly_card"] is True
    assert cfg["monthly_card_masked"] == "755****4567"
    # Secrets must never leak in API payload
    assert FAKE_CHECK_WORD not in json.dumps(data)
    assert FAKE_MONTHLY_CARD not in json.dumps(data)

    # Re-saving sandbox without re-entering check_word or monthly_card preserves sandbox secrets
    edit_sandbox = await client.post(
        "/api/sf-express/connect",
        json={
            "partner_id": FAKE_PARTNER_ID,
            "check_word": "",
            "environment": "sandbox",
            "default_check_phone": "9988",
            "monthly_card": "",
        },
    )
    assert edit_sandbox.status_code == 200
    edited_sb = edit_sandbox.json()
    assert edited_sb["ok"] is True
    assert edited_sb["config"]["environment"] == "sandbox"
    assert edited_sb["config"]["default_check_phone"] == "9988"
    assert edited_sb["config"]["has_monthly_card"] is True

    # Connecting production without check_word must NOT inherit sandbox check_word
    prod_missing_word = await client.post(
        "/api/sf-express/connect",
        json={
            "partner_id": "PROD_PARTNER_02",
            "check_word": "",
            "environment": "production",
        },
    )
    assert prod_missing_word.status_code == 200
    assert prod_missing_word.json()["ok"] is False

    # Connect production with separate credentials; sandbox profile must remain intact
    prod_word = "ProdSecretWord987654"
    prod_resp = await client.post(
        "/api/sf-express/connect",
        json={
            "partner_id": "PROD_PARTNER_02",
            "check_word": prod_word,
            "environment": "production",
            "default_check_phone": "6666",
            "monthly_card": "0109876543",
        },
    )
    assert prod_resp.status_code == 200
    prod_data = prod_resp.json()
    assert prod_data["ok"] is True
    prod_cfg = prod_data["config"]
    assert prod_cfg["environment"] == "production"
    assert prod_cfg["partner_id"] == "PROD_PARTNER_02"
    assert prod_cfg["default_check_phone"] == "6666"
    assert prod_cfg["monthly_card_masked"] == "010****6543"
    assert prod_cfg["profiles"]["production"]["is_connected"] is True
    assert prod_cfg["profiles"]["production"]["partner_id"] == "PROD_PARTNER_02"
    assert prod_cfg["profiles"]["sandbox"]["is_connected"] is True
    assert prod_cfg["profiles"]["sandbox"]["partner_id"] == FAKE_PARTNER_ID
    assert prod_cfg["profiles"]["sandbox"]["default_check_phone"] == "9988"
    assert prod_word not in json.dumps(prod_data)

    # Switch active environment back to sandbox via PUT without touching credentials
    switch_resp = await client.put(
        "/api/sf-express/config",
        json={"environment": "sandbox"},
    )
    assert switch_resp.status_code == 200
    switched = switch_resp.json()
    assert switched["environment"] == "sandbox"
    assert switched["partner_id"] == FAKE_PARTNER_ID
    assert switched["default_check_phone"] == "9988"

    # PUT toggle & per-environment test endpoint
    put_resp = await client.put(
        "/api/sf-express/config",
        json={"is_enabled": False},
    )
    assert put_resp.status_code == 200
    assert put_resp.json()["is_enabled"] is False

    test_prod = await client.post(
        "/api/sf-express/test",
        json={"environment": "production"},
    )
    assert test_prod.status_code == 200
    assert test_prod.json()["ok"] is True
    assert test_prod.json()["environment"] == "production"
    assert calls[-1]["partner_id"] == "PROD_PARTNER_02"
    assert calls[-1]["check_word"] == prod_word

    # Delete only sandbox environment -> production remains connected and becomes active
    del_sb = await client.delete("/api/sf-express/config?environment=sandbox")
    assert del_sb.status_code == 204
    after_sb = (await client.get("/api/sf-express/config")).json()
    assert after_sb["is_connected"] is True
    assert after_sb["environment"] == "production"
    assert after_sb["partner_id"] == "PROD_PARTNER_02"
    assert after_sb["profiles"]["sandbox"]["is_connected"] is False
    assert after_sb["profiles"]["production"]["is_connected"] is True

    # Delete all environments
    del_resp = await client.delete("/api/sf-express/config")
    assert del_resp.status_code == 204
    after = await client.get("/api/sf-express/config")
    assert after.json()["is_connected"] is False
    assert after.json()["profiles"]["production"]["is_connected"] is False


@pytest.mark.asyncio
async def test_sf_express_query_suite_tracking_and_chat_planner(
    client: AsyncClient,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    async def fake_fetch_token(self: sfs.SfExpressClient, *, force_refresh: bool = False) -> str:
        return "mock-token"

    service_calls: list[tuple[str, dict[str, Any]]] = []

    async def fake_call_service(
        self: sfs.SfExpressClient,
        service_code: str,
        msg_data_obj: dict[str, Any],
        *,
        prefer_oauth: bool = True,
    ) -> dict[str, Any]:
        service_calls.append((service_code, msg_data_obj))
        if service_code == sfs.SERVICE_SEARCH_ROUTES:
            resps = []
            for no in msg_data_obj["trackingNumber"]:
                if no == FAKE_WAYBILL_ACTIVE:
                    resps.append(
                        {
                            "mailNo": no,
                            "routes": [
                                {
                                    "acceptTime": "2026-12-28 10:00:00",
                                    "acceptAddress": "深圳市",
                                    "remark": "顺丰速运已收取快件",
                                    "opCode": "50",
                                },
                                {
                                    "acceptTime": "2026-12-29 09:30:00",
                                    "acceptAddress": "北京市",
                                    "remark": "快件交给张师傅，正在派送途中",
                                    "opCode": "44",
                                },
                            ],
                        }
                    )
                else:
                    resps.append(
                        {
                            "mailNo": no,
                            "routes": [
                                {
                                    "acceptTime": "2026-12-27 16:20:00",
                                    "acceptAddress": "上海市",
                                    "remark": "快件已签收，签收人：本人",
                                    "opCode": "80",
                                }
                            ],
                        }
                    )
            return {"routeResps": resps}

        if service_code == sfs.SERVICE_SEARCH_PROMITM:
            return {"searchNo": msg_data_obj["searchNo"], "promiseTm": "2026-12-29 18:00:00"}

        if service_code == sfs.SERVICE_QUERY_DELIVERTM:
            return {
                "deliverTmDto": [
                    {
                        "businessType": "1",
                        "businessTypeDesc": "顺丰特快",
                        "fee": "23",
                        "deliverTime": "2026-12-30 12:00:00",
                    },
                    {
                        "businessType": "2",
                        "businessTypeDesc": "顺丰标快",
                        "fee": "18",
                        "deliverTime": "2026-12-31 18:00:00",
                    },
                ]
            }
        raise AssertionError(f"Unexpected service_code: {service_code}")

    monkeypatch.setattr(sfs.SfExpressClient, "fetch_access_token", fake_fetch_token)
    monkeypatch.setattr(sfs.SfExpressClient, "call_service", fake_call_service)

    # Connect first with a full default phone number
    conn = await client.post(
        "/api/sf-express/connect",
        json={
            "partner_id": FAKE_PARTNER_ID,
            "check_word": FAKE_CHECK_WORD,
            "environment": "production",
            "default_check_phone": "17606745824",
        },
    )
    assert conn.status_code == 200
    assert conn.json()["ok"] is True

    # Resolve current user id
    me = await client.get("/api/auth/me")
    user_id = me.json()["id"]

    class FakeRouter:
        def __init__(self) -> None:
            self.round = 0

        async def complete_chat(self, provider: Any, messages: list[dict[str, Any]], **kwargs: Any) -> str:
            self.round += 1
            if self.round == 1:
                return json.dumps(
                    {
                        "action": "call_tools",
                        "calls": [
                            {
                                "name": "search_routes",
                                "arguments": {
                                    "tracking_numbers": [FAKE_WAYBILL_ACTIVE, FAKE_WAYBILL_DONE],
                                    "labels": {FAKE_WAYBILL_ACTIVE: "新耳机"},
                                },
                            },
                            {
                                "name": "search_promise_time",
                                "arguments": {"waybill_no": FAKE_WAYBILL_ACTIVE},
                            },
                            {
                                "name": "query_deliver_time_and_price",
                                "arguments": {
                                    "src_province": "广东省",
                                    "src_city": "深圳市",
                                    "dest_province": "北京市",
                                    "dest_city": "北京市",
                                    "weight": 2.0,
                                },
                            },
                        ],
                    },
                    ensure_ascii=False,
                )
            return json.dumps({"action": "done", "reason": "complete"})

    fake_provider = ProviderSpec(
        provider_type="openai_compatible",
        base_url="http://mock",
        api_key="sk-mock",
        chat_model="mock",
    )

    session_factory = get_session_factory()
    async with session_factory() as db:
        context_text, trace_meta = await sfs.fetch_sf_express_context_for_chat(
            db=db,
            user_id=user_id,
            user_text=f"查一下 {FAKE_WAYBILL_ACTIVE} 和 {FAKE_WAYBILL_DONE}，再算下深圳到北京 2kg 顺丰运费",
            now_local=datetime(2026, 12, 29, 15, 0, tzinfo=timezone.utc),
            provider=fake_provider,
            router=FakeRouter(),  # type: ignore[arg-type]
        )

    assert len(trace_meta) == 3
    assert all(not entry["is_error"] for entry in trace_meta)
    assert "正在派送途中" in context_text
    assert "2026-12-29 18:00:00" in context_text
    assert "顺丰特快" in context_text
    assert "¥23" in context_text

    # Verify route search receives last 4 digits while promise-time receives full phone number
    route_call = next(payload for code, payload in service_calls if code == sfs.SERVICE_SEARCH_ROUTES)
    assert route_call["checkPhoneNo"] == "5824"
    prom_call = next(payload for code, payload in service_calls if code == sfs.SERVICE_SEARCH_PROMITM)
    assert prom_call["checkType"] == 1
    assert prom_call["checkNos"] == ["17606745824"]

    # Verify suffix-only config without monthly card rejects promise-time with clear prompt
    await client.put("/api/sf-express/config", json={"default_check_phone": "5824"})
    async with session_factory() as db:
        cfg_suffix = await sfs.get_sf_express_stored_config(db, user_id)
        with pytest.raises(sfs.SfExpressError, match="完整手机号"):
            await sfs.query_sf_promise_time(
                db, user_id, cfg_suffix, waybill_no="SF9999999999999", check_phone_no="5824"
            )
    await client.put("/api/sf-express/config", json={"default_check_phone": "17606745824"})

    # Verify parcels were automatically saved in tracking book
    parcels_res = await client.get("/api/sf-express/parcels")
    assert parcels_res.status_code == 200
    parcels = parcels_res.json()["parcels"]
    assert len(parcels) == 2
    active = next(p for p in parcels if p["waybill_no"] == FAKE_WAYBILL_ACTIVE)
    done = next(p for p in parcels if p["waybill_no"] == FAKE_WAYBILL_DONE)
    assert active["label"] == "新耳机"
    assert active["status_text"] == "派送中"
    assert active["is_delivered"] is False
    assert active["promise_time"] == "2026-12-29 18:00:00"
    assert done["status_text"] == "已签收"
    assert done["is_delivered"] is True

    # Refresh active parcels should only query the undelivered parcel
    service_calls.clear()
    refresh_res = await client.post("/api/sf-express/parcels/refresh")
    assert refresh_res.status_code == 200
    assert refresh_res.json()["ok"] is True
    assert refresh_res.json()["refreshed_count"] == 1
    assert service_calls[0][0] == sfs.SERVICE_SEARCH_ROUTES
    assert service_calls[0][1]["trackingNumber"] == [FAKE_WAYBILL_ACTIVE]

    # Delete a tracked parcel
    del_parcel = await client.delete(f"/api/sf-express/parcels/{FAKE_WAYBILL_DONE}")
    assert del_parcel.status_code == 204
    remaining = (await client.get("/api/sf-express/parcels")).json()["parcels"]
    assert [p["waybill_no"] for p in remaining] == [FAKE_WAYBILL_ACTIVE]
