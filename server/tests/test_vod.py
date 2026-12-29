from __future__ import annotations

from typing import Any

import pytest
from httpx import AsyncClient

from app.services import vod_service
from app.services.vod_service import (
    extract_vod_search_query,
    parse_maccms_play_lines,
    rewrite_m3u8_content,
)


def test_parse_maccms_play_lines_prioritizes_m3u8() -> None:
    lines = parse_maccms_play_lines(
        play_from="hhyun$$$hhm3u8",
        play_url=(
            "第1集$https://play.hhuus.com/play/abc#第2集$https://play.hhuus.com/play/def"
            "$$$"
            "第1集$https://play.hhuus.com/play/abc/index.m3u8#第2集$https://play.hhuus.com/play/def/index.m3u8"
        ),
        play_note="$$$",
    )
    assert len(lines) == 2
    assert lines[0].name == "hhm3u8"
    assert lines[0].is_direct_stream is True
    assert len(lines[0].episodes) == 2
    assert lines[0].episodes[0].name == "第1集"
    assert lines[0].episodes[0].url.endswith("index.m3u8")
    assert lines[1].name == "hhyun"
    assert lines[1].is_direct_stream is False


def test_rewrite_m3u8_content_fixes_relative_key_and_strips_short_ad() -> None:
    segs = "\n".join(
        f"#EXTINF:5.0,\nseg{i}.ts" for i in range(35)
    )
    ad_segs = "\n".join(
        f"#EXTINF:3.0,\n/video/adjump/time/1796910749849000000{i}.ts" for i in range(9)
    )
    playlist = (
        "#EXTM3U\n"
        "#EXT-X-VERSION:3\n"
        "#EXT-X-TARGETDURATION:6\n"
        '#EXT-X-KEY:METHOD=AES-128,URI="enc.key",IV=0x00\n'
        f"{segs}\n"
        "#EXT-X-DISCONTINUITY\n"
        f"{ad_segs}\n"
        "#EXT-X-DISCONTINUITY\n"
        "#EXTINF:5.0,\nseg35.ts\n"
        "#EXT-X-ENDLIST\n"
    )
    rewritten = rewrite_m3u8_content(
        playlist,
        base_url="https://play.hhuus.com/play/demo/index.m3u8",
        strip_ads=True,
    )
    assert 'URI="https://play.hhuus.com/play/demo/enc.key"' in rewritten
    assert "https://play.hhuus.com/play/demo/seg0.ts" in rewritten
    assert "adjump" not in rewritten
    assert "https://play.hhuus.com/play/demo/seg35.ts" in rewritten


def test_normalize_title_key_merges_cn_seasons() -> None:
    assert vod_service._normalize_title_key("喜人奇妙夜3") == vod_service._normalize_title_key("喜人奇妙夜第三季")


def test_extract_vod_search_query() -> None:
    assert extract_vod_search_query("帮我搜一下《流浪地球》") == "流浪地球"
    assert extract_vod_search_query("我想看电影三体") == "三体"
    assert extract_vod_search_query("帮我找一下庆余年") == "庆余年"
    assert extract_vod_search_query("放一首周杰伦的晴天") is None
    assert extract_vod_search_query("今天天气怎么样") is None

    # Regression: non-VOD queries with generic verbs ("查一下/帮我找/搜一下") must never trigger VOD
    assert (
        extract_vod_search_query("帮我查一下我的顺丰单号 SF1583550484706 的最新物流进度。")
        is None
    )
    assert extract_vod_search_query("查一下我的快递到哪了") is None
    assert extract_vod_search_query("帮我查一下明天的高铁票") is None
    assert extract_vod_search_query("帮我找一下上周的会议纪要") is None
    assert extract_vod_search_query("搜一下这个报错怎么解决") is None
    assert extract_vod_search_query("我想看我的日程安排") is None
    assert extract_vod_search_query("帮我找一下最近的工作进度信息") is None


def test_vod_card_relevance_filters_unrelated_maccms_results() -> None:
    from app.schemas import VodMediaCard

    unrelated = VodMediaCard(
        id="bfzy:999",
        source_id="src-1",
        source_name="bfzy",
        vod_id="999",
        title="狭路相逢 2007",
        year="2007",
        type_name="国产剧",
        remarks="已完结",
        episode_count=25,
    )
    related = VodMediaCard(
        id="bfzy:100",
        source_id="src-1",
        source_name="bfzy",
        vod_id="100",
        title="流浪地球2",
        year="2023",
        type_name="科幻片",
        remarks="HD",
        episode_count=1,
    )
    assert vod_service._is_vod_card_relevant("SF1583550484706", unrelated) is False
    assert vod_service._is_vod_card_relevant("顺丰单号物流进度", unrelated) is False
    assert vod_service._is_vod_card_relevant("流浪地球", related) is True
    assert vod_service._is_vod_card_relevant("喜人奇妙夜第三季", related) is False


@pytest.mark.asyncio
async def test_fetch_vod_context_blocks_sf_express_and_unrelated_cards(
    client: AsyncClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    from sqlalchemy import select
    from app.db.database import get_session_factory
    from app.db.models import User

    await client.post(
        "/api/vod/sources",
        json={"name": "bfzy", "base_url": "https://bfzyapi.com/api.php/provide/vod"},
    )

    called_queries: list[str] = []

    async def fake_fetch(
        base_url: str,
        params: dict[str, str],
        custom_headers: dict[str, str] | None = None,
        timeout: float = 10.0,
    ) -> dict[str, Any]:
        del base_url, custom_headers, timeout
        called_queries.append(params.get("wd", ""))
        return {
            "code": 1,
            "total": 1,
            "list": [
                {
                    "vod_id": "999",
                    "vod_name": "狭路相逢 2007",
                    "type_name": "国产剧",
                    "vod_year": "2007",
                    "vod_remarks": "已完结",
                    "vod_play_from": "bfzym3u8",
                    "vod_play_url": "第1集$https://v.bf.example/1/index.m3u8",
                }
            ],
        }

    monkeypatch.setattr(vod_service, "_fetch_maccms_json", fake_fetch)

    factory = get_session_factory()
    async with factory() as db:
        user = (await db.execute(select(User))).scalars().first()
        assert user is not None

        # 1. SF Express query must never even call VOD sources
        ctx, used, cards = await vod_service.fetch_vod_context_for_chat(
            db=db,
            user_id=user.id,
            user_text="帮我查一下我的顺丰单号 SF1583550484706 的最新物流进度。",
        )
        assert used is False
        assert ctx == ""
        assert cards == []
        assert called_queries == []

        # 2. Even if an explicit VOD query gets unrelated fallback results, cards are filtered out
        ctx2, used2, cards2 = await vod_service.fetch_vod_context_for_chat(
            db=db,
            user_id=user.id,
            user_text="我想看电影星际穿越",
        )
        assert used2 is True
        assert cards2 == []
        assert "未搜索到" in ctx2


@pytest.mark.asyncio
async def test_vod_sources_crud_search_and_history(
    client: AsyncClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    # 1. Create two sources
    r1 = await client.post(
        "/api/vod/sources",
        json={"name": "豪华资源", "base_url": "https://hhzyapi.com/api.php/provide/vod"},
    )
    assert r1.status_code == 201
    src1 = r1.json()

    r2 = await client.post(
        "/api/vod/sources",
        json={"name": "暴风资源", "base_url": "https://bfzyapi.com/api.php/provide/vod"},
    )
    assert r2.status_code == 201
    src2 = r2.json()

    # Duplicate URL rejected
    dup = await client.post(
        "/api/vod/sources",
        json={"name": "重复源", "base_url": "https://hhzyapi.com/api.php/provide/vod/"},
    )
    assert dup.status_code == 409

    # List sources
    lst = await client.get("/api/vod/sources")
    assert lst.status_code == 200
    assert lst.json()["enabled_count"] == 2

    # 2. Mock remote MacCMS JSON responses for search aggregation
    async def fake_fetch(
        base_url: str,
        params: dict[str, str],
        custom_headers: dict[str, str] | None = None,
        timeout: float = 10.0,
    ) -> dict[str, Any]:
        del params, custom_headers, timeout
        if "hhzyapi" in base_url:
            return {
                "code": 1,
                "total": 1,
                "list": [
                    {
                        "vod_id": "101",
                        "vod_name": "流浪地球",
                        "type_name": "科幻片",
                        "vod_year": "2019",
                        "vod_remarks": "HD",
                        "vod_pic": "https://example.com/p1.jpg",
                        "vod_play_from": "hhyun$$$hhm3u8",
                        "vod_play_note": "$$$",
                        "vod_play_url": (
                            "HD$https://play.hhuus.com/play/1"
                            "$$$"
                            "HD$https://play.hhuus.com/play/1/index.m3u8"
                        ),
                    }
                ],
            }
        return {
            "code": 1,
            "total": 1,
            "list": [
                {
                    "vod_id": "202",
                    "vod_name": "流浪地球",
                    "type_name": "科幻片",
                    "vod_year": "2019",
                    "vod_remarks": "超清",
                    "vod_pic": "https://example.com/p2.jpg",
                    "vod_play_from": "bfzym3u8",
                    "vod_play_note": "",
                    "vod_play_url": "超清$https://v.bf.example/1/index.m3u8",
                }
            ],
        }

    monkeypatch.setattr(vod_service, "_fetch_maccms_json", fake_fetch)

    search_resp = await client.get("/api/vod/search", params={"q": "流浪地球"})
    assert search_resp.status_code == 200
    data = search_resp.json()
    assert len(data["items"]) == 1
    card = data["items"][0]
    assert card["title"] == "流浪地球"
    assert card["first_episode_url"].endswith(".m3u8")
    assert len(card["alternate_sources"]) == 1

    # 3. Watch history upsert & read
    hist_put = await client.put(
        "/api/vod/history",
        json={
            "source_id": src1["id"],
            "source_name": "豪华资源",
            "vod_id": "101",
            "vod_name": "流浪地球",
            "vod_pic": "https://example.com/p1.jpg",
            "line_name": "hhm3u8",
            "episode_name": "HD",
            "episode_index": 0,
            "episode_url": "https://play.hhuus.com/play/1/index.m3u8",
            "position_seconds": 125.5,
            "duration_seconds": 7200.0,
        },
    )
    assert hist_put.status_code == 200
    hist_item = hist_put.json()
    assert hist_item["position_seconds"] == 125.5

    hist_list = await client.get("/api/vod/history")
    assert hist_list.status_code == 200
    assert len(hist_list.json()) == 1

    # 4. Disable & delete source
    upd = await client.put(f"/api/vod/sources/{src2['id']}", json={"is_enabled": False})
    assert upd.status_code == 200
    assert upd.json()["is_enabled"] is False

    rm = await client.delete(f"/api/vod/sources/{src2['id']}")
    assert rm.status_code == 204
