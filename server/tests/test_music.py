import json
from datetime import datetime, timezone
from typing import Any

import pytest
from httpx import AsyncClient
from sqlalchemy import select

from app.db.database import get_session_factory
from app.db.models import AppSetting
from app.llm.router import ProviderSpec, llm_router
from app.services import music_service
from app.services.music_service import (
    NeteaseProvider,
    TencentProvider,
    decrypt_music_cookie,
    normalize_music_cookie,
)


def test_normalize_music_cookie_variants() -> None:
    # Empty -> public catalog mode
    assert normalize_music_cookie("netease", "") == ""
    assert normalize_music_cookie("tencent", "   ") == ""

    # Standard Cookie header or raw pairs
    assert (
        normalize_music_cookie("netease", "Cookie: MUSIC_U=abcdef123; __csrf=xyz")
        == "MUSIC_U=abcdef123; __csrf=xyz"
    )

    # Bare NetEase MUSIC_U hex value
    bare_hex = "a" * 64
    assert normalize_music_cookie("netease", bare_hex) == f"MUSIC_U={bare_hex}"

    # Meting-Agent mcpServers JSON snippet
    mcp_json = json.dumps(
        {
            "mcpServers": {
                "meting": {
                    "command": "npx",
                    "args": ["-y", "@eldment/meting-agent@latest"],
                    "env": {
                        "METING_NETEASE_COOKIE": "MUSIC_U=from_mcp_json; os=pc",
                        "METING_TENCENT_COOKIE": "",
                    },
                }
            }
        }
    )
    assert (
        normalize_music_cookie("netease", mcp_json)
        == "MUSIC_U=from_mcp_json; os=pc"
    )
    assert normalize_music_cookie("tencent", mcp_json) == ""

    # curl snippet
    curl_cmd = "curl 'https://music.163.com/' -H 'Cookie: MUSIC_U=from_curl; appver=8.0'"
    assert (
        normalize_music_cookie("netease", curl_cmd)
        == "MUSIC_U=from_curl; appver=8.0"
    )

    # Reject accidental URL paste
    with pytest.raises(ValueError, match="网址"):
        normalize_music_cookie("tencent", "https://y.qq.com/n/ryqq/player")


def test_netease_pic_and_eapi_deterministic() -> None:
    pic_url = NeteaseProvider.build_pic_url("109951165793855495", 300)
    assert (
        pic_url
        == "https://p3.music.126.net/u1R5Vy6ihSKBzaOXvo14kg==/109951165793855495.jpg?param=300y300"
    )
    encrypted = NeteaseProvider.encrypt_eapi_params("v3/song/detail/", {"c": '[{"id":186016,"v":0}]'})
    assert len(encrypted) > 64
    assert encrypted == encrypted.upper()

    qq_pic = TencentProvider.build_pic_url("0025NhlN2yWrP4", 300)
    assert (
        qq_pic
        == "https://y.gtimg.cn/music/photo_new/T002R300x300M0000025NhlN2yWrP4.jpg?max_age=2592000"
    )


@pytest.mark.asyncio
async def test_music_platform_lifecycle_public_and_cookie(
    client: AsyncClient,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    probed_calls: list[tuple[str, str]] = []

    async def fake_probe(platform: str, cookie: str) -> int:
        probed_calls.append((platform, cookie))
        return 3

    monkeypatch.setattr(music_service, "_probe_music_platform", fake_probe)

    # 1. Initial configs: all 4 platforms disconnected
    all_resp = await client.get("/api/music/configs")
    assert all_resp.status_code == 200
    platforms = all_resp.json()["platforms"]
    assert set(platforms.keys()) == {"netease", "tencent", "kugou", "kuwo"}
    assert all(not p["is_connected"] for p in platforms.values())

    # 2. Connect NetEase in Cookie-less public mode
    conn_public = await client.post("/api/music/netease/connect", json={"cookie": ""})
    assert conn_public.status_code == 200
    body = conn_public.json()
    assert body["ok"] is True
    assert body["config"]["is_connected"] is True
    assert body["config"]["is_enabled"] is True
    assert body["config"]["has_cookie"] is False

    # 3. Connect QQ Music with personal Cookie and verify encryption at rest
    secret_cookie = "uin=o12345678; qm_keyst=SUPER_SECRET_QM_KEY"
    conn_cookie = await client.post(
        "/api/music/tencent/connect",
        json={"cookie": secret_cookie},
    )
    assert conn_cookie.status_code == 200
    c_body = conn_cookie.json()
    assert c_body["ok"] is True
    assert c_body["config"]["is_connected"] is True
    assert c_body["config"]["has_cookie"] is True
    assert "SUPER_SECRET_QM_KEY" not in conn_cookie.text

    factory = get_session_factory()
    async with factory() as db:
        row = (
            await db.execute(
                select(AppSetting).where(AppSetting.key == music_service.MUSIC_SETTING_KEY)
            )
        ).scalar_one()
        assert "SUPER_SECRET_QM_KEY" not in row.value_json
        stored = json.loads(row.value_json)["platforms"]["tencent"]
        assert decrypt_music_cookie(stored["cookie_encrypted"]) == secret_cookie

    # 4. Clear Cookie back to public mode while staying connected
    cleared = await client.put(
        "/api/music/tencent/config",
        json={"clear_cookie": True},
    )
    assert cleared.status_code == 200
    assert cleared.json()["is_connected"] is True
    assert cleared.json()["has_cookie"] is False

    # 5. Pause & disconnect
    paused = await client.put("/api/music/netease/config", json={"is_enabled": False})
    assert paused.status_code == 200
    assert paused.json()["is_enabled"] is False

    deleted = await client.delete("/api/music/netease/config")
    assert deleted.status_code == 204
    after = await client.get("/api/music/netease/config")
    assert after.json()["is_connected"] is False


@pytest.mark.asyncio
async def test_resolve_playback_and_lyric_endpoints(
    client: AsyncClient,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    class FakeNetease:
        def playback_headers(self) -> dict[str, str]:
            return {"Referer": "https://music.163.com", "User-Agent": "NomiTestUA"}

        async def url(self, *, id: str, br: int = 320) -> dict[str, Any]:
            return {
                "url": f"https://m8.music.126.net/live/{id}.mp3",
                "br": 320,
                "size": 9876543,
            }

        async def lyric(self, *, id: str) -> dict[str, str]:
            return {
                "lyric": "[00:00.00]故事的小黄花\n[00:04.50]从出生那年就飘着\n",
                "tlyric": "",
            }

        async def pic(self, *, id: str, size: int = 300) -> dict[str, str]:
            return {"url": f"https://p3.music.126.net/mock/{id}.jpg"}

    monkeypatch.setattr(
        music_service,
        "make_music_provider",
        lambda platform, cookie="", client=None: FakeNetease(),
    )

    res = await client.post(
        "/api/music/resolve",
        json={
            "platform": "netease",
            "song_id": "186016",
            "url_id": "186016",
            "pic_id": "109951165",
            "lyric_id": "186016",
            "br": 320,
            "include_lyric": True,
        },
    )
    assert res.status_code == 200
    payload = res.json()
    assert payload["ok"] is True
    assert payload["play_url"] == "https://m8.music.126.net/live/186016.mp3"
    assert payload["br"] == 320
    assert "故事的小黄花" in payload["lyric"]
    assert payload["headers"]["Referer"] == "https://music.163.com"
    assert "Cookie" not in payload["headers"]

    lrc_res = await client.get("/api/music/netease/lyric", params={"lyric_id": "186016"})
    assert lrc_res.status_code == 200
    assert "从出生那年就飘着" in lrc_res.json()["lyric"]


@pytest.mark.asyncio
async def test_chat_only_invokes_connected_platforms(
    client: AsyncClient,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    async def fake_probe(platform: str, cookie: str) -> int:
        return 2

    monkeypatch.setattr(music_service, "_probe_music_platform", fake_probe)

    provider = ProviderSpec(
        provider_type="openai_compatible",
        base_url="https://api.example.com/v1",
        api_key="sk-test",
        chat_model="gpt-test",
    )

    factory = get_session_factory()
    async with factory() as db:
        from app.db.models import User

        user = (await db.execute(select(User))).scalars().first()
        assert user is not None

        # When NO platform is connected -> must NOT invoke LLM planner or music APIs
        text0, used0, cards0 = await music_service.fetch_music_context_for_chat(
            db=db,
            user_id=user.id,
            user_text="帮我搜一下周杰伦的晴天试听",
            now_local=datetime.now(timezone.utc),
            recent_messages=[],
            last_turn_used_music=False,
            provider=provider,
        )
        assert used0 is False
        assert text0 == ""
        assert cards0 == []

    # Connect ONLY netease (tencent remains disconnected)
    await client.post("/api/music/netease/connect", json={"cookie": ""})

    executed_ops: list[tuple[str, str]] = []

    async def fake_execute(
        platform: str,
        operation: str,
        params: dict[str, Any],
        *,
        cookie: str = "",
        client: Any = None,
    ) -> Any:
        executed_ops.append((platform, operation))
        return [
            {
                "id": "186016",
                "name": "晴天",
                "artist": ["周杰伦"],
                "album": "叶惠美",
                "pic_id": "109951165793855495",
                "url_id": "186016",
                "lyric_id": "186016",
                "source": "netease",
                "cover_url": "https://p3.music.126.net/mock/186016.jpg",
            }
        ]

    monkeypatch.setattr(music_service, "execute_music_operation", fake_execute)

    plan_rounds = iter(
        [
            # Round 1 tries both connected netease and disconnected tencent
            json.dumps(
                {
                    "done": False,
                    "calls": [
                        {"operation": "search", "platform": "netease", "keyword": "周杰伦 晴天"},
                        {"operation": "search", "platform": "tencent", "keyword": "周杰伦 晴天"},
                    ],
                    "select_tracks": [],
                }
            ),
            json.dumps(
                {
                    "done": True,
                    "calls": [],
                    "select_tracks": [{"platform": "netease", "id": "186016"}],
                }
            ),
        ]
    )

    async def fake_complete_chat(*args: Any, **kwargs: Any) -> str:
        return next(plan_rounds)

    monkeypatch.setattr(llm_router, "complete_chat", fake_complete_chat)

    async with factory() as db:
        from app.db.models import User

        user = (await db.execute(select(User))).scalars().first()
        assert user is not None

        ctx_text, used, cards = await music_service.fetch_music_context_for_chat(
            db=db,
            user_id=user.id,
            user_text="帮我搜一下周杰伦的晴天试听",
            now_local=datetime.now(timezone.utc),
            recent_messages=[],
            last_turn_used_music=False,
            provider=provider,
        )

    assert used is True
    # Disconnected `tencent` must have been blocked!
    assert executed_ops == [("netease", "search")]
    assert len(cards) == 1
    assert cards[0].platform == "netease"
    assert cards[0].name == "晴天"
    assert cards[0].artist == "周杰伦"
    assert cards[0].cover_url == "https://p3.music.126.net/mock/186016.jpg"
    assert "晴天" in ctx_text


def test_should_attempt_music_for_chat_conversational_followups() -> None:
    fn = music_service.should_attempt_music_for_chat

    # Short song title reply right after asking about music capability
    assert (
        fn(
            "我不配",
            recent_messages=[
                ("user", "你能搜索音乐吗"),
                ("assistant", "可以帮你找歌，你想找哪首歌？"),
            ],
            last_turn_used_music=False,
        )
        is True
    )

    # Direct play request without the word "歌"
    assert (
        fn(
            "你能播放一下吗",
            recent_messages=[
                ("user", "我不配"),
                ("assistant", "你是想找周杰伦的《我不配》吗？收录在专辑《我很忙》。"),
            ],
            last_turn_used_music=False,
        )
        is True
    )

    # Non-music playback requests should not falsely trigger
    assert fn("帮我播放一下这个视频", recent_messages=[], last_turn_used_music=False) is False
    assert fn("明天天气怎么样", recent_messages=[("user", "搜歌")], last_turn_used_music=True) is False

    # Regression: topic switch after music turns must not trigger QQ Music / NetEase
    assert (
        fn(
            "帮我查一下我的顺丰单号 SF1583550484706 的最新物流进度。",
            recent_messages=[("user", "放一首周杰伦的晴天"), ("assistant", "已为你找到《晴天》")],
            last_turn_used_music=True,
        )
        is False
    )
    assert (
        fn(
            "帮我写一封请假说明吧，明天家里有点事需要休息一天。",
            recent_messages=[("user", "搜歌"), ("assistant", "你想听什么歌？")],
            last_turn_used_music=True,
        )
        is False
    )
    assert (
        fn(
            "帮我查一下国家大歌剧院怎么去",
            recent_messages=[],
            last_turn_used_music=False,
        )
        is False
    )
    assert (
        fn(
            "帮我搜一下谷歌账号怎么找回",
            recent_messages=[],
            last_turn_used_music=False,
        )
        is False
    )
    # Explicit music follow-up after a music turn still works
    assert (
        fn(
            "换一首周杰伦的",
            recent_messages=[("user", "放一首晴天"), ("assistant", "已为你找到《晴天》")],
            last_turn_used_music=True,
        )
        is True
    )

