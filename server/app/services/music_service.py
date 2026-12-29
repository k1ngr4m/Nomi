"""Four-platform music connector service for Nomi (NetEase, QQ Music, KuGou, Kuwo).

Pure-Python async port of Meting-Agent (`https://github.com/ELDment/meting-agent`, MIT License,
adapted from Meting by METO Sheel). Supports four independent platform connectors in Nomi's
Integrations Hub:
- `netease`: 网易云音乐
- `tencent`: QQ 音乐
- `kugou`: 酷狗音乐
- `kuwo`: 酷我音乐

Key design & security rules:
1. Only platforms explicitly connected and enabled (`is_connected and is_enabled`) by the user
   are exposed to or invoked during chat turns.
2. Each platform supports either Cookie-less public catalog connection (`cookie=""`) or
   encrypted personal Cookie connection (`has_cookie=True`) to unlock VIP/high-bitrate streams.
3. User Cookies are encrypted at rest with Fernet (domain-separated key), never returned by APIs,
   never sent over plaintext `http://` upstream requests, and never exposed to LLM prompts.
4. Returns structured `MusicTrackCardOut` metadata so Apple clients can render inline audio
   preview cards with live playback URL resolution (`/api/music/resolve`) and synced LRC lyrics.
"""

from __future__ import annotations

import asyncio
import base64
import hashlib
import html
import json
import logging
import re
import secrets
from dataclasses import dataclass
from datetime import datetime, timezone
from typing import Any, cast
from urllib.parse import urlparse

import httpx
from cryptography.fernet import Fernet, InvalidToken
from cryptography.hazmat.primitives import padding as sym_padding
from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.config import get_settings
from app.db.models import AppSetting
from app.llm.router import LLMRouter, ProviderSpec, llm_router
from app.schemas import (
    MusicConnectorsStateOut,
    MusicLyricResponse,
    MusicPlatformConfigOut,
    MusicPlatformConnectResponse,
    MusicPlatformLiteral,
    MusicPlatformTestResponse,
    MusicPlaybackResolveRequest,
    MusicPlaybackResolveResponse,
    MusicTrackCardOut,
)

logger = logging.getLogger(__name__)

MUSIC_SETTING_KEY = "music_connectors_config"

PLATFORM_ORDER: tuple[MusicPlatformLiteral, ...] = ("netease", "tencent", "kugou", "kuwo")

PLATFORM_META: dict[str, dict[str, str]] = {
    "netease": {
        "display_name": "网易云音乐",
        "en_title": "NetEase Cloud Music",
        "web_url": "https://music.163.com",
        "env_key": "METING_NETEASE_COOKIE",
        "probe_keyword": "晴天",
    },
    "tencent": {
        "display_name": "QQ 音乐",
        "en_title": "Tencent Music",
        "web_url": "https://y.qq.com",
        "env_key": "METING_TENCENT_COOKIE",
        "probe_keyword": "晴天",
    },
    "kugou": {
        "display_name": "酷狗音乐",
        "en_title": "KuGou Music",
        "web_url": "https://www.kugou.com",
        "env_key": "METING_KUGOU_COOKIE",
        "probe_keyword": "晴天",
    },
    "kuwo": {
        "display_name": "酷我音乐",
        "en_title": "Kuwo Music",
        "web_url": "https://www.kuwo.cn",
        "env_key": "METING_KUWO_COOKIE",
        "probe_keyword": "晴天",
    },
}

MUSIC_TOOL_NAMES: list[str] = [
    "search",
    "song",
    "album",
    "artist",
    "playlist",
    "lyric",
    "url",
    "pic",
]

UNAVAILABLE_URL: dict[str, Any] = {"url": "", "size": 0, "br": -1}

MAX_PLANNER_ROUNDS = 3
MAX_CALLS_PER_ROUND = 3
MAX_SINGLE_TOOL_CHARS = 8000
MAX_TOTAL_CONTEXT_CHARS = 18000
MAX_TRACK_CARDS = 4


# ---------------------------------------------------------------------------
# Encryption & Cookie Normalization
# ---------------------------------------------------------------------------


def _derive_fernet():
    from app.services.crypto import build_multi_fernet

    return build_multi_fernet("nomi-music-connectors-cookie-v1")


def encrypt_music_cookie(cookie: str) -> str:
    if not cookie:
        return ""
    return _derive_fernet().encrypt(cookie.encode("utf-8")).decode("utf-8")


def decrypt_music_cookie(ciphertext: str) -> str:
    if not ciphertext:
        return ""
    try:
        return _derive_fernet().decrypt(ciphertext.encode("utf-8")).decode("utf-8")
    except (InvalidToken, Exception):
        return ""


def parse_cookie_map(cookie_text: str) -> dict[str, str]:
    values: dict[str, str] = {}
    for part in (cookie_text or "").split(";"):
        sep = part.find("=")
        if sep > 0:
            key = part[:sep].strip()
            val = part[sep + 1 :].strip()
            if key:
                values[key] = val
    return values


def normalize_music_cookie(platform: str, raw_cookie: str | None) -> str:
    """Clean a user-pasted Cookie string, curl snippet, or Meting MCP JSON config.

    Returns `""` when empty (indicating Cookie-less public catalog mode).
    Raises `ValueError` if non-empty input is clearly invalid (e.g. a bare URL or command
    with no cookie content).
    """
    text = (raw_cookie or "").strip()
    if not text:
        return ""

    # 1. Check if user pasted a JSON object (e.g. mcpServers config)
    if text.startswith("{") and text.endswith("}"):
        try:
            obj = json.loads(text)
            if isinstance(obj, dict):
                extracted = _extract_cookie_from_json(platform, obj)
                if extracted is not None:
                    text = extracted.strip()
                    if not text:
                        return ""
        except Exception:
            pass

    # 2. Check if user pasted a curl snippet containing -H 'Cookie: ...' or -b '...'
    if text.lower().startswith("curl "):
        m = re.search(
            r"""(?:-H|--header)\s+['"]cookie\s*:\s*([^'"]+)['"]""",
            text,
            flags=re.IGNORECASE,
        )
        if not m:
            m = re.search(r"""(?:-b|--cookie)\s+['"]([^'"]+)['"]""", text)
        if m:
            text = m.group(1).strip()
        else:
            raise ValueError("未在 curl 命令中找到 Cookie 字段，请直接粘贴 Cookie 字符串。")

    # 3. Strip leading `Cookie:` prefix and surrounding quotes/newlines
    text = re.sub(r"^cookie\s*:\s*", "", text, flags=re.IGNORECASE).strip()
    if (text.startswith('"') and text.endswith('"')) or (
        text.startswith("'") and text.endswith("'")
    ):
        text = text[1:-1].strip()
    text = re.sub(r"[\r\n\t]+", " ", text).strip()

    if not text:
        return ""

    if re.match(r"^https?://\S+$", text, flags=re.IGNORECASE):
        raise ValueError("你粘贴的是网址而非 Cookie，请粘贴登录后的 Cookie 字符串，或留空使用公开曲库连接。")

    if "=" not in text:
        # Allow bare NetEase MUSIC_U hex token if user copied only its value
        if platform == "netease" and re.fullmatch(r"[0-9a-fA-F]{40,512}", text):
            return f"MUSIC_U={text}"
        raise ValueError("Cookie 格式不正确（应形如 key1=value1; key2=value2），也可留空直接连接公开曲库。")

    return text


def _extract_cookie_from_json(platform: str, data: dict[str, Any]) -> str | None:
    env_key = PLATFORM_META.get(platform, {}).get("env_key", "")
    # Direct env keys
    if env_key and isinstance(data.get(env_key), str):
        return str(data[env_key])
    if isinstance(data.get("METING_COOKIE"), str):
        return str(data["METING_COOKIE"])
    if isinstance(data.get("cookie"), str):
        return str(data["cookie"])
    # Nested mcpServers -> <name> -> env
    for val in data.values():
        if isinstance(val, dict):
            found = _extract_cookie_from_json(platform, val)
            if found is not None:
                return found
    return None


# ---------------------------------------------------------------------------
# Four Music Platform Providers (Adapted from Meting-Agent, MIT)
# ---------------------------------------------------------------------------


def _make_track(
    source: str,
    song_id: Any,
    name: Any,
    artists: list[str] | Any,
    album: Any,
    pic_id: Any,
    cover_url: str = "",
) -> dict[str, Any]:
    sid = str(song_id).strip() if song_id is not None else ""
    pid = str(pic_id).strip() if pic_id is not None else ""
    artist_list = [str(a).strip() for a in (artists or []) if str(a).strip()]
    return {
        "id": sid,
        "name": str(name or "").strip(),
        "artist": artist_list,
        "album": str(album or "").strip(),
        "pic_id": pid,
        "url_id": sid,
        "lyric_id": sid,
        "source": source,
        **({"cover_url": cover_url} if cover_url else {}),
    }


def _format_songs(records: Any, formatter: Any) -> list[dict[str, Any]]:
    items = records if isinstance(records, list) else ([records] if records else [])
    out: list[dict[str, Any]] = []
    for item in items:
        if not item:
            continue
        try:
            song = formatter(item)
        except Exception:
            continue
        if song and song.get("id"):
            out.append(song)
    return out


class BaseMusicProvider:
    platform_code: str = ""
    title: str = ""

    def __init__(
        self,
        default_headers: dict[str, str],
        cookie: str = "",
        client: httpx.AsyncClient | None = None,
    ) -> None:
        headers = dict(default_headers)
        if cookie:
            headers["Cookie"] = cookie
        self.headers = headers
        self._external_client = client

    def playback_headers(self) -> dict[str, str]:
        """Safe non-sensitive headers for Apple AVURLAsset CDN playback."""
        out: dict[str, str] = {}
        if "User-Agent" in self.headers:
            out["User-Agent"] = self.headers["User-Agent"]
        if "Referer" in self.headers:
            out["Referer"] = self.headers["Referer"]
        return out

    async def _request(
        self,
        address: str,
        *,
        query: dict[str, Any] | None = None,
        body: dict[str, Any] | str | None = None,
        headers: dict[str, str] | None = None,
        text: bool = False,
        attempts: int = 2,
    ) -> Any:
        merged_headers = {**self.headers, **(headers or {})}
        parsed = urlparse(address)
        if parsed.scheme == "http":
            merged_headers.pop("Cookie", None)
            merged_headers.pop("cookie", None)
        elif merged_headers.get("Cookie") == "":
            merged_headers.pop("Cookie", None)

        method = "GET" if body is None else "POST"
        clean_query = (
            {k: str(v) for k, v in query.items() if v is not None}
            if query is not None
            else None
        )

        async def _do_once(http_client: httpx.AsyncClient) -> str:
            req_kwargs: dict[str, Any] = {
                "params": clean_query,
                "headers": merged_headers,
            }
            if isinstance(body, dict):
                req_kwargs["data"] = {k: str(v) for k, v in body.items() if v is not None}
            elif isinstance(body, str):
                req_kwargs["content"] = body.encode("utf-8")

            resp = await http_client.request(method, address, **req_kwargs)
            if resp.status_code >= 400:
                raise RuntimeError(f"{parsed.hostname} returned HTTP {resp.status_code}")
            return resp.text

        last_err: Exception | None = None
        from app.services.http_client import get_http_client

        for attempt in range(1, max(1, attempts) + 1):
            try:
                client_to_use = self._external_client or get_http_client()
                raw = await _do_once(client_to_use)
                if text:
                    return raw
                try:
                    return json.loads(raw)
                except json.JSONDecodeError as exc:
                    raise RuntimeError(f"{parsed.hostname} returned invalid JSON") from exc
            except Exception as exc:
                last_err = exc
                if attempt >= attempts:
                    break
        raise RuntimeError(f"Request to {parsed.hostname} failed: {last_err}") from last_err


class NeteaseProvider(BaseMusicProvider):
    platform_code = "netease"
    title = "NetEase Cloud Music"

    _CATALOG_TYPES = {
        10: "album",
        100: "artist",
        1000: "playlist",
    }

    def __init__(self, cookie: str = "", client: httpx.AsyncClient | None = None) -> None:
        device = secrets.token_hex(16).upper()
        req_id = f"{int(datetime.now(timezone.utc).timestamp() * 1000)}_{secrets.randbelow(1000):04d}"
        base_cookie = (
            f"osver=android; appver=8.7.01; os=android; deviceId={device}; "
            f"channel=netease; requestId={req_id}; __remember_me=true"
        )
        effective_cookie = ""
        if cookie.strip():
            cmap = parse_cookie_map(cookie)
            if "os" not in cmap:
                effective_cookie = f"{base_cookie}; {cookie.strip()}"
            else:
                effective_cookie = cookie.strip()
        super().__init__(
            {
                "Referer": "https://music.163.com",
                "Cookie": base_cookie,
                "User-Agent": (
                    "Mozilla/5.0 (Linux; Android 11; M2007J3SC Build/RKQ1.200826.002; wv) "
                    "AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/77.0.3865.120 "
                    "MQQBrowser/6.2 TBS/045714 Mobile Safari/537.36 NeteaseMusic/8.7.01"
                ),
                "Accept-Language": "zh-CN,zh;q=0.9,en-US;q=0.8,en;q=0.7",
                "Content-Type": "application/x-www-form-urlencoded",
            },
            cookie=effective_cookie,
            client=client,
        )

    @staticmethod
    def encrypt_eapi_params(route: str, body: dict[str, Any]) -> str:
        path = f"/api/{route}"
        text = json.dumps(body, separators=(",", ":"), ensure_ascii=False)
        digest = hashlib.md5(f"nobody{path}use{text}md5forencrypt".encode("utf-8")).hexdigest()
        payload = f"{path}-36cd479b6b5-{text}-36cd479b6b5-{digest}".encode("utf-8")
        padder = sym_padding.PKCS7(128).padder()
        padded = padder.update(payload) + padder.finalize()
        cipher = Cipher(algorithms.AES(b"e82ckenh8dichen8"), modes.ECB())
        encryptor = cipher.encryptor()
        encrypted = encryptor.update(padded) + encryptor.finalize()
        return encrypted.hex().upper()

    @staticmethod
    def build_pic_url(pic_id: str, size: int = 300) -> str:
        if not pic_id:
            return ""
        salt = b"3go8&$8*3*3h0k(2)2"
        raw = bytearray(str(pic_id).encode("latin1", errors="ignore"))
        if not raw:
            return ""
        for idx in range(len(raw)):
            raw[idx] ^= salt[idx % len(salt)]
        key = (
            base64.b64encode(hashlib.md5(bytes(raw)).digest())
            .decode("ascii")
            .replace("/", "_")
            .replace("+", "-")
        )
        return f"https://p3.music.126.net/{key}/{pic_id}.jpg?param={size}y{size}"

    @classmethod
    def _format_song(cls, song: dict[str, Any]) -> dict[str, Any]:
        album = song.get("al") or song.get("album") or {}
        pic_url_raw = str(album.get("picUrl") or "")
        m = re.search(r"/(\d+)\.", pic_url_raw)
        pic_id = (
            (m.group(1) if m else "")
            or str(album.get("pic_str") or "")
            or str(album.get("pic") or "")
        )
        cover_url = cls.build_pic_url(pic_id, 300) if pic_id else ""
        if not cover_url and pic_url_raw.startswith("http"):
            cover_url = pic_url_raw.replace("http://", "https://", 1)
        artists = song.get("ar") or song.get("artists") or []
        return _make_track(
            "netease",
            song.get("id"),
            song.get("name"),
            [a.get("name", "") for a in artists if isinstance(a, dict)],
            album.get("name", ""),
            pic_id,
            cover_url=cover_url,
        )

    async def _eapi(self, route: str, body: dict[str, Any]) -> dict[str, Any]:
        params = self.encrypt_eapi_params(route, body)
        result = await self._request(
            f"https://music.163.com/eapi/{route}",
            body={"params": params},
        )
        if not isinstance(result, dict) or result.get("code") != 200:
            code = result.get("code") if isinstance(result, dict) else "(missing)"
            msg = (
                (result.get("message") or result.get("msg") or "")
                if isinstance(result, dict)
                else ""
            )
            raise RuntimeError(f"NetEase returned code {code}{': ' + str(msg) if msg else ''}")
        return result

    async def search(
        self,
        *,
        keyword: str,
        type: int = 1,
        limit: int = 20,
        page: int = 1,
    ) -> list[dict[str, Any]]:
        catalog_type = self._CATALOG_TYPES.get(type)
        if not catalog_type and type not in (1, 1006):
            raise ValueError(f"Unsupported NetEase search type: {type}")
        limit = max(1, min(int(limit), 100))
        page = max(1, int(page))
        result = await self._eapi(
            "cloudsearch/pc",
            {
                "s": keyword,
                "type": type,
                "limit": limit,
                "total": "true",
                "offset": (page - 1) * limit,
            },
        )
        res_body = result.get("result") or {}
        if catalog_type:
            matches = res_body.get(f"{catalog_type}s") or []
            return [
                {
                    "id": str(item.get("id", "")),
                    "name": str(item.get("name", "")),
                    "type": catalog_type,
                    "source": "netease",
                }
                for item in matches
                if isinstance(item, dict) and item.get("id")
            ]
        return _format_songs(res_body.get("songs") or [], self._format_song)

    async def song(self, *, id: str) -> list[dict[str, Any]]:
        sid = str(id).strip()
        if not sid.isdigit():
            raise ValueError("NetEase song IDs must be numeric")
        result = await self._eapi("v3/song/detail/", {"c": f'[{{"id":{sid},"v":0}}]'})
        return _format_songs(result.get("songs") or [], self._format_song)

    async def album(self, *, id: str) -> list[dict[str, Any]]:
        sid = str(id).strip()
        if not sid.isdigit():
            raise ValueError("NetEase album IDs must be numeric")
        result = await self._eapi(
            f"v1/album/{sid}",
            {
                "total": "true",
                "offset": "0",
                "id": sid,
                "limit": "1000",
                "ext": "true",
                "private_cloud": "true",
            },
        )
        return _format_songs(result.get("songs") or [], self._format_song)

    async def artist(self, *, id: str, limit: int = 50) -> list[dict[str, Any]]:
        sid = str(id).strip()
        if not sid.isdigit():
            raise ValueError("NetEase artist IDs must be numeric")
        limit = max(1, min(int(limit), 200))
        result = await self._eapi(
            f"v1/artist/{sid}",
            {
                "ext": "true",
                "private_cloud": "true",
                "top": limit,
                "id": sid,
            },
        )
        return _format_songs(result.get("hotSongs") or [], self._format_song)

    async def playlist(self, *, id: str) -> list[dict[str, Any]]:
        sid = str(id).strip()
        result = await self._eapi(
            "v6/playlist/detail",
            {"s": "0", "id": sid, "n": "1000", "t": "0"},
        )
        pl = result.get("playlist") or {}
        return _format_songs(pl.get("tracks") or [], self._format_song)

    async def url(self, *, id: str, br: int = 320) -> dict[str, Any]:
        sid = str(id).strip()
        result = await self._eapi(
            "song/enhance/player/url",
            {"ids": [sid], "br": int(br) * 1000},
        )
        data_list = result.get("data") or []
        file_obj = data_list[0] if data_list and isinstance(data_list[0], dict) else {}
        uf = file_obj.get("uf") if isinstance(file_obj.get("uf"), dict) else {}
        play_url = str(uf.get("url") or file_obj.get("url") or "").strip()
        if play_url.startswith("http://"):
            play_url = "https://" + play_url[len("http://") :]
        if play_url:
            raw_br = int(file_obj.get("br") or 0)
            return {
                "url": play_url,
                "size": int(file_obj.get("size") or 0),
                "br": raw_br // 1000 if raw_br > 1000 else raw_br,
            }
        return dict(UNAVAILABLE_URL)

    async def lyric(self, *, id: str) -> dict[str, str]:
        sid = str(id).strip()
        result = await self._eapi(
            "song/lyric",
            {"id": sid, "os": "linux", "lv": -1, "kv": -1, "tv": -1},
        )
        lrc = result.get("lrc") if isinstance(result.get("lrc"), dict) else {}
        tlrc = result.get("tlyric") if isinstance(result.get("tlyric"), dict) else {}
        return {
            "lyric": str(lrc.get("lyric") or ""),
            "tlyric": str(tlrc.get("lyric") or ""),
        }

    async def pic(self, *, id: str, size: int = 300) -> dict[str, str]:
        return {"url": self.build_pic_url(str(id).strip(), int(size))}


class TencentProvider(BaseMusicProvider):
    platform_code = "tencent"
    title = "Tencent Music"

    _API = "https://c.y.qq.com"
    _QUALITIES: tuple[tuple[str, int, str, str], ...] = (
        ("size_flac", 999, "F000", "flac"),
        ("size_320mp3", 320, "M800", "mp3"),
        ("size_192aac", 192, "C600", "m4a"),
        ("size_128mp3", 128, "M500", "mp3"),
        ("size_96aac", 96, "C400", "m4a"),
        ("size_48aac", 48, "C200", "m4a"),
        ("size_24aac", 24, "C100", "m4a"),
    )

    def __init__(self, cookie: str = "", client: httpx.AsyncClient | None = None) -> None:
        super().__init__(
            {
                "Referer": "https://y.qq.com/",
                "Cookie": (
                    "pgv_pvi=22038528; pgv_si=s3156287488; pgv_pvid=5535248600; "
                    "yplayer_open=1; ts_last=y.qq.com/portal/player.html; "
                    "ts_uid=4847550686; yq_index=0; qqmusic_fromtag=66; player_exist=1"
                ),
                "User-Agent": "QQ%E9%9F%B3%E4%B9%90/54409 CFNetwork/901.1 Darwin/17.6.0 (x86_64)",
                "Accept-Language": "zh-CN,zh;q=0.8,gl;q=0.6,zh-TW;q=0.4",
            },
            cookie=cookie.strip(),
            client=client,
        )

    @staticmethod
    def build_pic_url(pic_id: str, size: int = 300) -> str:
        pid = str(pic_id or "").strip()
        if not pid:
            return ""
        valid_size = size if size in (300, 500, 800, 1200) else 300
        return f"https://y.gtimg.cn/music/photo_new/T002R{valid_size}x{valid_size}M000{pid}.jpg?max_age=2592000"

    @classmethod
    def _format_song(cls, entry: dict[str, Any]) -> dict[str, Any]:
        song = entry.get("musicData") if isinstance(entry.get("musicData"), dict) else entry
        album_obj = song.get("album") if isinstance(song.get("album"), dict) else None
        album_name = (
            album_obj.get("title")
            if album_obj and album_obj.get("title") is not None
            else song.get("albumname", "")
        )
        pic_id = str(
            (album_obj.get("mid") if album_obj else None) or song.get("albummid") or ""
        ).strip()
        singers = song.get("singer") or []
        return _make_track(
            "tencent",
            song.get("songmid") or song.get("mid"),
            song.get("songname") or song.get("name"),
            [s.get("name", "") for s in singers if isinstance(s, dict)],
            str(album_name or "").strip(),
            pic_id,
            cover_url=cls.build_pic_url(pic_id, 300),
        )

    @staticmethod
    def _decode_lyric(encoded: str) -> str:
        if not encoded:
            return ""
        try:
            decoded = base64.b64decode(encoded).decode("utf-8", errors="replace")
        except Exception:
            decoded = encoded
        return html.unescape(decoded)

    async def _single(self, song_mid: str) -> dict[str, Any]:
        res = await self._request(
            f"{self._API}/v8/fcg-bin/fcg_play_single_song.fcg",
            query={"songmid": song_mid, "platform": "yqq", "format": "json"},
        )
        return res if isinstance(res, dict) else {}

    async def search(
        self,
        *,
        keyword: str,
        page: int = 1,
        limit: int = 20,
        type: int = 1,
    ) -> list[dict[str, Any]]:
        limit = max(1, min(int(limit), 100))
        page = max(1, int(page))
        cookie_str = self.headers.get("Cookie", "")
        uin_match = re.search(r"(?:^|;\s*)(?:wxuin|uin|o_cookie)=o?0*(\d+)", cookie_str)
        uin = uin_match.group(1) if uin_match else "0"
        payload = {
            "comm": {
                "ct": 11,
                "cv": 13020508,
                "uin": uin,
                "QIMEI36": secrets.token_hex(18),
            },
            "req": {
                "method": "DoSearchForQQMusicMobile",
                "module": "music.search.SearchCgiService",
                "param": {
                    "searchid": str(secrets.randbelow(90_000_000_000_000_000) + 10_000_000_000_000_000),
                    "num_per_page": limit,
                    "page_num": page,
                    "query": keyword,
                    "search_type": 0,
                    "grp": 1,
                },
            },
        }
        try:
            res = await self._request(
                "https://u.y.qq.com/cgi-bin/musicu.fcg",
                body=json.dumps(payload, ensure_ascii=False),
                headers={"Content-Type": "application/json;charset=utf-8"},
            )
            body = (((res or {}).get("req") or {}).get("data") or {}).get("body") or {}
            songs = body.get("item_song") or (body.get("song") or {}).get("list") or []
            formatted = _format_songs(songs, self._format_song)
            if formatted:
                return formatted
        except Exception as exc:
            logger.debug("QQ Music musicu.fcg search fallback: %s", exc)

        # Cloud-IP Cookie-less fallback via smartbox_new.fcg + single song metadata hydration
        try:
            sb = await self._request(
                f"{self._API}/splcloud/fcgi-bin/smartbox_new.fcg",
                query={
                    "format": "json",
                    "key": keyword,
                    "inCharset": "utf-8",
                    "outCharset": "utf-8",
                },
            )
            sb_items = (((sb or {}).get("data") or {}).get("song") or {}).get("itemlist") or []
            if isinstance(sb_items, list) and sb_items:
                sliced = [it for it in sb_items[: min(limit, 20)] if isinstance(it, dict) and it.get("mid")]
                sem = asyncio.Semaphore(6)

                async def _bounded_song(mid: str):
                    async with sem:
                        return await self.song(id=mid)

                hydrated = await asyncio.gather(
                    *(_bounded_song(str(it["mid"])) for it in sliced),
                    return_exceptions=True,
                )
                out: list[dict[str, Any]] = []
                for it, detail in zip(sliced, hydrated):
                    if isinstance(detail, list) and detail:
                        out.append(detail[0])
                    else:
                        singer_str = str(it.get("singer") or "").strip()
                        out.append(
                            _make_track(
                                "tencent",
                                it.get("mid"),
                                it.get("name"),
                                [singer_str] if singer_str else [],
                                "",
                                "",
                            )
                        )
                if out:
                    return out
        except Exception as exc:
            logger.debug("QQ Music smartbox search fallback: %s", exc)

        res_legacy = await self._request(
            f"{self._API}/soso/fcgi-bin/search_for_qq_cp",
            query={"format": "json", "p": page, "n": limit, "w": keyword},
        )
        legacy_songs = (((res_legacy or {}).get("data") or {}).get("song") or {}).get("list") or []
        return _format_songs(legacy_songs, self._format_song)

    async def song(self, *, id: str) -> list[dict[str, Any]]:
        res = await self._single(str(id).strip())
        return _format_songs(res.get("data") or [], self._format_song)

    async def album(self, *, id: str) -> list[dict[str, Any]]:
        res = await self._request(
            f"{self._API}/v8/fcg-bin/fcg_v8_album_detail_cp.fcg",
            query={"albummid": str(id).strip(), "platform": "mac", "format": "json", "newsong": 1},
        )
        songs = ((res or {}).get("data") or {}).get("getSongInfo") or []
        return _format_songs(songs, self._format_song)

    async def artist(self, *, id: str, limit: int = 50) -> list[dict[str, Any]]:
        limit = max(1, min(int(limit), 200))
        res = await self._request(
            f"{self._API}/v8/fcg-bin/fcg_v8_singer_track_cp.fcg",
            query={
                "singermid": str(id).strip(),
                "begin": 0,
                "num": limit,
                "order": "listen",
                "platform": "mac",
                "newsong": 1,
            },
        )
        songs = ((res or {}).get("data") or {}).get("list") or []
        return _format_songs(songs, self._format_song)

    async def playlist(self, *, id: str) -> list[dict[str, Any]]:
        res = await self._request(
            f"{self._API}/v8/fcg-bin/fcg_v8_playlist_cp.fcg",
            query={
                "id": str(id).strip(),
                "format": "json",
                "newsong": 1,
                "platform": "jqspaframe.json",
            },
        )
        cdlist = ((res or {}).get("data") or {}).get("cdlist") or []
        songs = cdlist[0].get("songlist") if cdlist and isinstance(cdlist[0], dict) else []
        return _format_songs(songs or [], self._format_song)

    async def url(self, *, id: str, br: int = 320) -> dict[str, Any]:
        details = await self._single(str(id).strip())
        data_list = details.get("data") or []
        song = data_list[0] if data_list and isinstance(data_list[0], dict) else None
        file_info = song.get("file") if song and isinstance(song.get("file"), dict) else None
        if not song or not file_info:
            return dict(UNAVAILABLE_URL)

        cookie_str = self.headers.get("Cookie", "")
        uin_match = re.search(r"(?:^|;\s*)(?:wxuin|uin|o_cookie)=o?0*(\d+)", cookie_str)
        uin = uin_match.group(1) if uin_match else "0"
        media_mid = file_info.get("media_mid") or song.get("mid") or str(id).strip()

        param = {
            "guid": str(secrets.randbelow(10_000_000_000)),
            "songmid": [song.get("mid")] * len(self._QUALITIES),
            "filename": [f"{prefix}{media_mid}.{ext}" for _, _, prefix, ext in self._QUALITIES],
            "songtype": [song.get("type", 0)] * len(self._QUALITIES),
            "uin": uin,
            "loginflag": 1,
            "platform": "20",
        }
        response = await self._request(
            "https://u.y.qq.com/cgi-bin/musicu.fcg",
            query={
                "format": "json",
                "platform": "yqq.json",
                "needNewCode": 0,
                "data": json.dumps(
                    {
                        "req_0": {
                            "module": "vkey.GetVkeyServer",
                            "method": "CgiGetVkey",
                            "param": param,
                        }
                    },
                    separators=(",", ":"),
                ),
            },
        )
        keys = ((response or {}).get("req_0") or {}).get("data") or {}
        midurlinfo = keys.get("midurlinfo") or []
        sips = keys.get("sip") or []
        sip_base = str(sips[0] or "").strip() if sips else ""
        if sip_base.startswith("http://"):
            sip_base = "https://" + sip_base[len("http://") :]

        for idx, (size_key, bitrate, _, _) in enumerate(self._QUALITIES):
            entry = midurlinfo[idx] if idx < len(midurlinfo) and isinstance(midurlinfo[idx], dict) else {}
            purl = str(entry.get("purl") or "").strip()
            vkey = str(entry.get("vkey") or "").strip()
            if bitrate <= int(br) and file_info.get(size_key) and purl and (vkey or "vkey=" in purl) and sip_base:
                return {
                    "url": sip_base + purl,
                    "size": int(file_info.get(size_key) or 0),
                    "br": bitrate,
                }
        return dict(UNAVAILABLE_URL)

    async def lyric(self, *, id: str) -> dict[str, str]:
        raw = await self._request(
            f"{self._API}/lyric/fcgi-bin/fcg_query_lyric_new.fcg",
            query={"songmid": str(id).strip(), "g_tk": "5381"},
            text=True,
        )
        stripped = str(raw or "").strip()
        m = re.match(r"^[\w.]+\((.*)\);?$", stripped, flags=re.DOTALL)
        payload = m.group(1) if m else stripped
        data = json.loads(payload)
        return {
            "lyric": self._decode_lyric(str(data.get("lyric") or "")),
            "tlyric": self._decode_lyric(str(data.get("trans") or "")),
        }

    async def pic(self, *, id: str, size: int = 300) -> dict[str, str]:
        return {"url": self.build_pic_url(str(id).strip(), int(size))}


class KugouProvider(BaseMusicProvider):
    platform_code = "kugou"
    title = "KuGou Music"

    _CDN = "http://mobilecdn.kugou.com/api/v3"

    def __init__(self, cookie: str = "", client: httpx.AsyncClient | None = None) -> None:
        self._raw_cookie = cookie.strip()
        super().__init__(
            {
                "User-Agent": "IPhone-8990-searchSong",
                "UNI-UserAgent": "iOS11.4-Phone8990-1009-0-WiFi",
            },
            cookie=self._raw_cookie,
            client=client,
        )

    @staticmethod
    def _md5(text: str) -> str:
        return hashlib.md5(text.encode("utf-8")).hexdigest()

    @classmethod
    def _format_song(cls, song: dict[str, Any]) -> dict[str, Any]:
        filename = str(song.get("filename") or song.get("fileName") or "")
        name = str(song.get("songName") or song.get("songname") or filename)
        artists: list[str] = []
        if isinstance(song.get("authors"), list):
            artists = [
                str(a.get("author_name", "")).strip()
                for a in song["authors"]
                if isinstance(a, dict) and a.get("author_name")
            ]
        elif " - " in filename:
            sep = filename.find(" - ")
            artists = [p.strip() for p in filename[:sep].split("、") if p.strip()]
            name = filename[sep + 3 :].strip()
        song_hash = str(song.get("hash") or "").strip()
        album_img = str(song.get("album_img") or "").replace("{size}", "400").strip()
        if album_img.startswith("http://"):
            album_img = "https://" + album_img[len("http://") :]
        return _make_track(
            "kugou",
            song_hash,
            name,
            artists,
            song.get("album_name") or "",
            song_hash,
            cover_url=album_img,
        )

    async def _list(self, path: str, query: dict[str, Any]) -> list[dict[str, Any]]:
        res = await self._request(
            f"{self._CDN}/{path}",
            query={"area_code": 1, "version": 8990, **query},
        )
        info = ((res or {}).get("data") or {}).get("info") or []
        return _format_songs(info, self._format_song)

    async def search(
        self,
        *,
        keyword: str,
        page: int = 1,
        limit: int = 20,
        type: int = 1,
    ) -> list[dict[str, Any]]:
        limit = max(1, min(int(limit), 100))
        page = max(1, int(page))
        return await self._list(
            "search/song",
            {
                "api_ver": 1,
                "correct": 1,
                "pagesize": limit,
                "plat": 2,
                "tag": 1,
                "sver": 5,
                "showtype": 10,
                "page": page,
                "keyword": keyword,
            },
        )

    async def album(self, *, id: str) -> list[dict[str, Any]]:
        return await self._list(
            "album/song",
            {"albumid": str(id).strip(), "plat": 2, "page": 1, "pagesize": -1},
        )

    async def artist(self, *, id: str, limit: int = 50) -> list[dict[str, Any]]:
        limit = max(1, min(int(limit), 200))
        return await self._list(
            "singer/song",
            {"singerid": str(id).strip(), "page": 1, "plat": 0, "pagesize": limit},
        )

    async def playlist(self, *, id: str) -> list[dict[str, Any]]:
        return await self._list(
            "special/song",
            {"specialid": str(id).strip(), "plat": 2, "page": 1, "pagesize": -1},
        )

    async def _single(self, song_hash: str) -> dict[str, Any]:
        res = await self._request(
            "https://m.kugou.com/app/i/getSongInfo.php",
            body={"cmd": "playInfo", "hash": song_hash, "from": "mkugou"},
        )
        return res if isinstance(res, dict) else {}

    async def song(self, *, id: str) -> list[dict[str, Any]]:
        return _format_songs(await self._single(str(id).strip()), self._format_song)

    async def pic(self, *, id: str, size: int = 400) -> dict[str, str]:
        res = await self._single(str(id).strip())
        img = str(res.get("album_img") or "").replace("{size}", str(size or 400)).strip()
        if img.startswith("http://"):
            img = "https://" + img[len("http://") :]
        return {"url": img}

    async def lyric(self, *, id: str) -> dict[str, str]:
        song_hash = str(id).strip()
        res = await self._request(
            "https://krcs.kugou.com/search",
            query={"keyword": "%20-%20", "ver": 1, "hash": song_hash, "client": "mobi", "man": "yes"},
        )
        candidates = (res or {}).get("candidates") or []
        candidate = candidates[0] if candidates and isinstance(candidates[0], dict) else None
        if not candidate:
            return {"lyric": "", "tlyric": ""}
        data = await self._request(
            "https://lyrics.kugou.com/download",
            query={
                "charset": "utf8",
                "accesskey": candidate.get("accesskey"),
                "id": candidate.get("id"),
                "client": "mobi",
                "fmt": "lrc",
                "ver": 1,
            },
        )
        content_b64 = str((data or {}).get("content") or "")
        try:
            lyric_text = base64.b64decode(content_b64).decode("utf-8", errors="replace") if content_b64 else ""
        except Exception:
            lyric_text = ""
        return {"lyric": lyric_text, "tlyric": ""}

    async def _signed_song_info(
        self,
        cmap: dict[str, str],
        identifier: dict[str, str],
    ) -> dict[str, Any]:
        mid = cmap.get("mid") or cmap.get("kg_mid") or ""
        params: dict[str, str] = {
            "srcappid": "2919",
            "clientver": "20000",
            "clienttime": str(int(datetime.now(timezone.utc).timestamp() * 1000)),
            "mid": mid,
            "uuid": cmap.get("uuid") or mid,
            "dfid": cmap.get("dfid") or cmap.get("kg_dfid") or "",
            "appid": "1014",
            "platid": "4",
            **identifier,
            "token": cmap.get("t", ""),
            "userid": cmap.get("KugooID", ""),
        }
        secret = "NVPh5oo715z5DIWAeQlhMDsWXXQV4hwt"
        fields = "".join(sorted(f"{k}={v}" for k, v in params.items()))
        signature = self._md5(f"{secret}{fields}{secret}")
        res = await self._request(
            "https://wwwapi.kugou.com/play/songinfo",
            query={**params, "signature": signature},
        )
        return res if isinstance(res, dict) else {}

    async def url(self, *, id: str, br: int = 320) -> dict[str, Any]:
        song_hash = str(id).strip()
        cmap = parse_cookie_map(self._raw_cookie)
        if cmap.get("t") and cmap.get("KugooID"):
            try:
                song_res = await self._signed_song_info(cmap, {"hash": song_hash})
                audio_id = str(((song_res.get("data") or {}).get("encode_album_audio_id")) or "")
                if audio_id:
                    play_res = await self._signed_song_info(
                        cmap, {"encode_album_audio_id": audio_id}
                    )
                    file_data = play_res.get("data") or {}
                    play_url = str(
                        file_data.get("play_url") or file_data.get("play_backup_url") or ""
                    ).strip()
                    if play_url:
                        return {
                            "url": play_url,
                            "size": int(file_data.get("filesize") or 0),
                            "br": int(file_data.get("bitrate") or -1),
                        }
            except Exception as exc:
                logger.debug("KuGou signed songinfo fallback to public tracker: %s", exc)

        # Public fallback channel
        priv = await self._request(
            "http://media.store.kugou.com/v1/get_res_privilege",
            body=json.dumps(
                {
                    "relate": 1,
                    "userid": "0",
                    "vip": 0,
                    "appid": 1000,
                    "token": "",
                    "behavior": "download",
                    "area_code": "1",
                    "clientver": "8990",
                    "resource": [{"id": 0, "type": "audio", "hash": song_hash}],
                }
            ),
        )
        data_items = (priv or {}).get("data") or []
        goods = (
            data_items[0].get("relate_goods")
            if data_items and isinstance(data_items[0], dict)
            else []
        ) or []

        best = dict(UNAVAILABLE_URL)
        # Probe candidates in descending bitrate order (<= target br) and stop on the first valid URL
        candidates: list[tuple[int, str]] = []
        for item in goods:
            if not isinstance(item, dict):
                continue
            info = item.get("info") if isinstance(item.get("info"), dict) else {}
            try:
                bitrate = int(info.get("bitrate") or 0)
            except Exception:
                bitrate = 0
            item_hash = str(item.get("hash") or "").strip()
            if item_hash and 0 < bitrate <= int(br):
                candidates.append((bitrate, item_hash))
        candidates.sort(key=lambda pair: pair[0], reverse=True)

        for bitrate, item_hash in candidates:
            file_res = await self._request(
                "https://trackercdn.kugou.com/i/v2/",
                query={
                    "hash": item_hash,
                    "key": self._md5(f"{item_hash}kgcloudv2"),
                    "pid": 3,
                    "behavior": "play",
                    "cmd": "25",
                    "version": 8990,
                },
            )
            raw_url = (file_res or {}).get("url")
            play_url = (
                str(raw_url[0]).strip()
                if isinstance(raw_url, list) and raw_url
                else str(raw_url or "").strip()
            )
            if play_url:
                raw_br = int((file_res or {}).get("bitRate") or 0)
                best = {
                    "url": play_url,
                    "size": int((file_res or {}).get("fileSize") or 0),
                    "br": raw_br // 1000 if raw_br > 1000 else (raw_br or bitrate),
                }
                break

        # Final fallback via mkugou playInfo (works for free previews)
        if not best["url"]:
            single = await self._single(song_hash)
            fallback_url = str(single.get("url") or "").strip()
            if fallback_url:
                raw_br = int(single.get("bitRate") or 128)
                best = {
                    "url": fallback_url,
                    "size": int(single.get("fileSize") or 0),
                    "br": raw_br // 1000 if raw_br > 1000 else raw_br,
                }
        return best


class KuwoProvider(BaseMusicProvider):
    platform_code = "kuwo"
    title = "Kuwo Music"

    _WEB = "https://www.kuwo.cn"
    _MOBILE = "https://m.kuwo.cn"
    _DEFAULT_TOKEN = "3E7JFQ7MRPL"
    _UA = (
        "Mozilla/5.0 (Windows NT 10.0; WOW64) AppleWebKit/537.36 "
        "(KHTML, like Gecko) Chrome/91.0.4472.77 Safari/537.36"
    )

    def __init__(self, cookie: str = "", client: httpx.AsyncClient | None = None) -> None:
        default_cookie = (
            "Hm_lvt_cdb524f42f0ce19b169a8071123a4797=1623339177,1623339183; "
            "_ga=GA1.2.1195980605.1579367081; "
            "Hm_lpvt_cdb524f42f0ce19b169a8071123a4797=1623339982; "
            f"kw_token={self._DEFAULT_TOKEN}; _gid=GA1.2.747985028.1623339179; _gat=1"
        )
        csrf_token = self._DEFAULT_TOKEN
        effective_cookie = ""
        if cookie.strip():
            cmap = parse_cookie_map(cookie)
            if cmap.get("kw_token"):
                csrf_token = cmap["kw_token"]
                effective_cookie = cookie.strip()
            else:
                effective_cookie = f"kw_token={self._DEFAULT_TOKEN}; {cookie.strip()}"
        super().__init__(
            {
                "Cookie": default_cookie,
                "csrf": csrf_token,
                "Referer": f"{self._WEB}/",
                "User-Agent": self._UA,
            },
            cookie=effective_cookie,
            client=client,
        )

    @classmethod
    def _format_song(cls, data: dict[str, Any]) -> dict[str, Any]:
        song = data.get("songinfo") if isinstance(data.get("songinfo"), dict) else data
        raw_id = (
            song.get("rid")
            or song.get("musicrid")
            or song.get("musicrId")
            or song.get("DC_TARGETID")
            or song.get("MUSICRID")
            or song.get("id")
            or ""
        )
        sid = re.sub(r"^MUSIC_", "", str(raw_id).strip())
        name = html.unescape(
            str(
                song.get("name")
                or song.get("songName")
                or song.get("SONGNAME")
                or song.get("NAME")
                or ""
            )
        )
        artist = html.unescape(
            str(song.get("artist") or song.get("ARTIST") or song.get("FARTIST") or "")
        )
        lrclist = data.get("lrclist") if isinstance(data.get("lrclist"), list) else []
        first_line = str(lrclist[0].get("lineLyric") or "") if lrclist and isinstance(lrclist[0], dict) else ""
        sep = first_line.rfind("-")
        if sep > 0:
            name = name or first_line[:sep].strip()
            artist = artist or first_line[sep + 1 :].strip()
        album = html.unescape(
            str(song.get("album") or song.get("albumName") or song.get("ALBUM") or "")
        )
        cover_url = str(
            song.get("pic") or song.get("albumpic") or song.get("hts_MVPIC") or ""
        ).strip()
        if cover_url.startswith("http://"):
            cover_url = "https://" + cover_url[len("http://") :]
        return _make_track(
            "kuwo",
            sid,
            name,
            [p.strip() for p in artist.split("&") if p.strip()] if artist else [],
            album,
            sid,
            cover_url=cover_url,
        )

    async def search(
        self,
        *,
        keyword: str,
        limit: int = 20,
        page: int = 1,
        type: int = 1,
    ) -> list[dict[str, Any]]:
        limit = max(1, min(int(limit), 100))
        page = max(1, int(page))
        res = await self._request(
            f"{self._WEB}/search/searchMusicBykeyWord",
            query={
                "vipver": 1,
                "client": "kt",
                "ft": "music",
                "cluster": 0,
                "strategy": 2012,
                "encoding": "utf8",
                "rformat": "json",
                "mobi": 1,
                "issubtitle": 1,
                "show_copyright_off": 1,
                "pn": page - 1,
                "rn": limit,
                "all": keyword,
            },
        )
        return _format_songs((res or {}).get("abslist") or [], self._format_song)

    async def album(self, *, id: str) -> list[dict[str, Any]]:
        res = await self._request(
            f"{self._WEB}/api/www/album/albumInfo",
            query={"albumId": str(id).strip(), "pn": 1, "rn": 1000, "httpsStatus": 1},
        )
        songs = ((res or {}).get("data") or {}).get("musicList") or []
        return _format_songs(songs, self._format_song)

    async def artist(self, *, id: str, limit: int = 50) -> list[dict[str, Any]]:
        limit = max(1, min(int(limit), 200))
        res = await self._request(
            f"{self._WEB}/api/www/artist/artistMusic",
            query={"artistid": str(id).strip(), "pn": 1, "rn": limit, "httpsStatus": 1},
        )
        songs = ((res or {}).get("data") or {}).get("list") or []
        return _format_songs(songs, self._format_song)

    async def playlist(self, *, id: str) -> list[dict[str, Any]]:
        res = await self._request(
            f"{self._WEB}/api/www/playlist/playListInfo",
            query={"pid": str(id).strip(), "pn": 1, "rn": 1000, "httpsStatus": 1},
        )
        songs = ((res or {}).get("data") or {}).get("musicList") or []
        return _format_songs(songs, self._format_song)

    async def _song_info(self, song_id: str, is_complete: Any) -> dict[str, Any]:
        variants: tuple[dict[str, Any], ...] = ({"httpsStatus": 1}, {"from": "web"}, {})
        info: dict[str, Any] | None = None
        last_err: Exception | None = None
        for attempt in range(len(variants) * 2):
            try:
                res = await self._request(
                    f"{self._MOBILE}/newh5/singles/songinfoandlrc",
                    headers={"Cookie": "", "Referer": f"{self._MOBILE}/"},
                    query={"musicId": song_id, **variants[attempt % len(variants)]},
                    attempts=1,
                )
            except Exception as exc:
                last_err = exc
                if info is None and attempt + 1 >= len(variants):
                    raise
                continue
            if info is None:
                info = {"songinfo": {}, "lrclist": []}
            data = (res.get("data") if isinstance(res, dict) else None) or res or {}
            if isinstance(data, dict):
                sinfo = data.get("songinfo") if isinstance(data.get("songinfo"), dict) else data
                if isinstance(sinfo, dict):
                    for k, v in sinfo.items():
                        if k != "lrclist" and v not in (None, ""):
                            info["songinfo"][k] = v
                if isinstance(data.get("lrclist"), list) and data["lrclist"]:
                    info["lrclist"] = data["lrclist"]
            if is_complete(info):
                break
        if info is None:
            if last_err:
                raise last_err
            return {"songinfo": {}, "lrclist": []}
        return info

    async def song(self, *, id: str) -> list[dict[str, Any]]:
        info = await self._song_info(
            str(id).strip(),
            lambda d: bool((d.get("songinfo") or {}).get("id")),
        )
        return _format_songs(info, self._format_song)

    async def pic(self, *, id: str, size: int = 300) -> dict[str, str]:
        info = await self._song_info(
            str(id).strip(),
            lambda d: bool(
                (d.get("songinfo") or {}).get("pic")
                or (d.get("songinfo") or {}).get("albumpic")
            ),
        )
        sinfo = info.get("songinfo") or {}
        pic_url = str(sinfo.get("pic") or sinfo.get("albumpic") or "").strip()
        if pic_url.startswith("http://"):
            pic_url = "https://" + pic_url[len("http://") :]
        return {"url": pic_url}

    async def url(self, *, id: str, br: int = 320) -> dict[str, Any]:
        sid = str(id).strip()
        rid = sid if sid.startswith("MUSIC_") else f"MUSIC_{sid}"
        raw = await self._request(
            "https://antiserver.kuwo.cn/anti.s",
            query={"type": "convert_url3", "rid": rid, "format": "mp3", "response": "url"},
            text=True,
        )
        text = str(raw or "").strip()
        if text.startswith("http://") or text.startswith("https://"):
            return {"url": text, "size": 0, "br": int(br)}
        try:
            parsed = json.loads(text)
            if isinstance(parsed, dict) and parsed.get("code") == 200:
                if parsed.get("url"):
                    return {"url": str(parsed["url"]), "size": 0, "br": int(br)}
                nested = parsed.get("data") if isinstance(parsed.get("data"), dict) else {}
                if nested.get("url"):
                    return {"url": str(nested["url"]), "size": 0, "br": 128}
        except Exception:
            pass
        return {"url": "", "size": 0, "br": -1}

    async def lyric(self, *, id: str) -> dict[str, str]:
        info = await self._song_info(
            str(id).strip(),
            lambda d: len(d.get("lrclist") or []) > 0,
        )
        lines: list[str] = []
        for entry in info.get("lrclist") or []:
            if not isinstance(entry, dict):
                continue
            try:
                ticks = round(float(entry.get("time") or 0) * 100)
            except Exception:
                ticks = 0
            minutes = f"{ticks // 6000:02d}"
            seconds = f"{(ticks // 100) % 60:02d}"
            fraction = f"{ticks % 100:02d}"
            line_lyric = html.unescape(str(entry.get("lineLyric") or ""))
            lines.append(f"[{minutes}:{seconds}.{fraction}]{line_lyric}\n")
        return {"lyric": "".join(lines), "tlyric": ""}


PROVIDER_CLASSES: dict[str, type[BaseMusicProvider]] = {
    "netease": NeteaseProvider,
    "tencent": TencentProvider,
    "kugou": KugouProvider,
    "kuwo": KuwoProvider,
}


def make_music_provider(
    platform: str,
    cookie: str = "",
    client: httpx.AsyncClient | None = None,
) -> BaseMusicProvider:
    cls = PROVIDER_CLASSES.get(platform)
    if cls is None:
        raise ValueError(f"不支持的音乐平台: {platform}")
    return cls(cookie=cookie, client=client)


async def execute_music_operation(
    platform: str,
    operation: str,
    params: dict[str, Any],
    *,
    cookie: str = "",
    client: httpx.AsyncClient | None = None,
) -> Any:
    if operation == "platforms":
        return [
            {"code": code, "name": PLATFORM_META[code]["display_name"]}
            for code in PLATFORM_ORDER
        ]
    provider = make_music_provider(platform, cookie=cookie, client=client)
    op = operation.strip().lower()
    if op == "search":
        keyword = str(params.get("keyword") or "").strip()
        if not keyword:
            raise ValueError("search 操作缺少 keyword 参数")
        return await provider.search(
            keyword=keyword,
            page=int(params.get("page") or 1),
            limit=int(params.get("limit") or 15),
            type=int(params.get("type") or 1),
        )
    if op == "song":
        return await provider.song(id=str(params.get("id") or ""))
    if op == "album":
        return await provider.album(id=str(params.get("id") or ""))
    if op == "artist":
        return await provider.artist(
            id=str(params.get("id") or ""),
            limit=int(params.get("limit") or 30),
        )
    if op == "playlist":
        return await provider.playlist(id=str(params.get("id") or ""))
    if op == "url":
        return await provider.url(
            id=str(params.get("id") or ""),
            br=int(params.get("br") or 320),
        )
    if op == "lyric":
        return await provider.lyric(id=str(params.get("id") or ""))
    if op == "pic":
        return await provider.pic(
            id=str(params.get("id") or ""),
            size=int(params.get("size") or 300),
        )
    raise ValueError(f"不支持的音乐操作: {operation}")


# ---------------------------------------------------------------------------
# Per-User Storage & Configuration Endpoints
# ---------------------------------------------------------------------------


def _parse_iso_dt(value: Any) -> datetime | None:
    if not value or not isinstance(value, str):
        return None
    try:
        return datetime.fromisoformat(value)
    except Exception:
        return None


async def _load_raw_music_store(db: AsyncSession, user_id: str) -> dict[str, dict[str, Any]]:
    res = await db.execute(
        select(AppSetting).where(
            AppSetting.user_id == user_id,
            AppSetting.key == MUSIC_SETTING_KEY,
        )
    )
    row = res.scalar_one_or_none()
    if row is None or not row.value_json:
        return {}
    try:
        parsed = json.loads(row.value_json)
        if isinstance(parsed, dict) and isinstance(parsed.get("platforms"), dict):
            return {
                k: v
                for k, v in parsed["platforms"].items()
                if k in PLATFORM_META and isinstance(v, dict)
            }
    except Exception:
        pass
    return {}


async def _save_raw_music_store(
    db: AsyncSession,
    user_id: str,
    platforms_store: dict[str, dict[str, Any]],
) -> None:
    payload = json.dumps({"platforms": platforms_store}, ensure_ascii=False)
    res = await db.execute(
        select(AppSetting).where(
            AppSetting.user_id == user_id,
            AppSetting.key == MUSIC_SETTING_KEY,
        )
    )
    row = res.scalar_one_or_none()
    if row is None:
        row = AppSetting(user_id=user_id, key=MUSIC_SETTING_KEY, value_json=payload)
        db.add(row)
    else:
        row.value_json = payload
    await db.commit()


def _entry_to_config_out(platform: str, entry: dict[str, Any] | None) -> MusicPlatformConfigOut:
    meta = PLATFORM_META[platform]
    data = entry or {}
    cookie_enc = str(data.get("cookie_encrypted") or "")
    has_cookie = bool(cookie_enc and decrypt_music_cookie(cookie_enc))
    is_connected = bool(data.get("is_connected", False))
    is_enabled = bool(data.get("is_enabled", False)) if is_connected else False
    return MusicPlatformConfigOut(
        platform=cast(MusicPlatformLiteral, platform),
        display_name=meta["display_name"],
        is_connected=is_connected,
        is_enabled=is_enabled,
        has_cookie=has_cookie,
        tool_count=len(MUSIC_TOOL_NAMES),
        tool_names=list(MUSIC_TOOL_NAMES),
        connected_at=_parse_iso_dt(data.get("connected_at")),
        last_verified_at=_parse_iso_dt(data.get("last_verified_at")),
        last_error=str(data.get("last_error") or ""),
        web_url=meta["web_url"],
    )


async def get_all_music_configs(
    db: AsyncSession,
    *,
    user_id: str,
) -> MusicConnectorsStateOut:
    store = await _load_raw_music_store(db, user_id)
    return MusicConnectorsStateOut(
        platforms={
            code: _entry_to_config_out(code, store.get(code)) for code in PLATFORM_ORDER
        }
    )


async def get_music_platform_config(
    db: AsyncSession,
    *,
    user_id: str,
    platform: str,
) -> MusicPlatformConfigOut:
    if platform not in PLATFORM_META:
        raise ValueError(f"不支持的音乐平台: {platform}")
    store = await _load_raw_music_store(db, user_id)
    return _entry_to_config_out(platform, store.get(platform))


async def _probe_music_platform(platform: str, cookie: str) -> int:
    keyword = PLATFORM_META[platform]["probe_keyword"]
    results = await execute_music_operation(
        platform,
        "search",
        {"keyword": keyword, "limit": 3, "page": 1},
        cookie=cookie,
    )
    if not isinstance(results, list) or len(results) == 0:
        raise RuntimeError(f"{PLATFORM_META[platform]['display_name']}暂未返回有效曲目结果")
    return len(results)


async def connect_music_platform(
    db: AsyncSession,
    *,
    user_id: str,
    platform: str,
    raw_cookie: str = "",
) -> MusicPlatformConnectResponse:
    if platform not in PLATFORM_META:
        raise ValueError(f"不支持的音乐平台: {platform}")
    meta = PLATFORM_META[platform]
    store = await _load_raw_music_store(db, user_id)
    existing = store.get(platform)

    try:
        cleaned_cookie = normalize_music_cookie(platform, raw_cookie)
    except ValueError as exc:
        return MusicPlatformConnectResponse(
            ok=False,
            message=str(exc),
            config=_entry_to_config_out(platform, existing),
        )

    now_iso = datetime.now(timezone.utc).isoformat()
    try:
        sample_count = await _probe_music_platform(platform, cleaned_cookie)
    except Exception as exc:
        err_msg = f"连接{meta['display_name']}失败：{exc}"
        if existing:
            existing["last_error"] = err_msg
            store[platform] = existing
            await _save_raw_music_store(db, user_id, store)
        return MusicPlatformConnectResponse(
            ok=False,
            message=err_msg,
            config=_entry_to_config_out(platform, existing),
        )

    entry: dict[str, Any] = {
        "is_connected": True,
        "is_enabled": True,
        "cookie_encrypted": encrypt_music_cookie(cleaned_cookie) if cleaned_cookie else "",
        "connected_at": (existing or {}).get("connected_at") or now_iso,
        "last_verified_at": now_iso,
        "last_error": "",
    }
    store[platform] = entry
    await _save_raw_music_store(db, user_id, store)
    mode_label = "已保存加密 Cookie" if cleaned_cookie else "公开曲库模式"
    return MusicPlatformConnectResponse(
        ok=True,
        message=f"已连接{meta['display_name']}（{mode_label}，探测返回 {sample_count} 首曲目）",
        config=_entry_to_config_out(platform, entry),
    )


async def update_music_platform_config(
    db: AsyncSession,
    *,
    user_id: str,
    platform: str,
    is_enabled: bool | None = None,
    clear_cookie: bool = False,
) -> MusicPlatformConfigOut:
    if platform not in PLATFORM_META:
        raise ValueError(f"不支持的音乐平台: {platform}")
    store = await _load_raw_music_store(db, user_id)
    entry = dict(store.get(platform) or {})
    if not entry.get("is_connected"):
        return _entry_to_config_out(platform, entry)
    if is_enabled is not None:
        entry["is_enabled"] = bool(is_enabled)
    if clear_cookie:
        entry["cookie_encrypted"] = ""
        entry["last_error"] = ""
    store[platform] = entry
    await _save_raw_music_store(db, user_id, store)
    return _entry_to_config_out(platform, entry)


async def delete_music_platform_config(
    db: AsyncSession,
    *,
    user_id: str,
    platform: str,
) -> None:
    if platform not in PLATFORM_META:
        raise ValueError(f"不支持的音乐平台: {platform}")
    store = await _load_raw_music_store(db, user_id)
    if platform in store:
        store.pop(platform, None)
        await _save_raw_music_store(db, user_id, store)


async def test_music_platform_connection(
    db: AsyncSession,
    *,
    user_id: str,
    platform: str,
    raw_cookie: str = "",
) -> MusicPlatformTestResponse:
    if platform not in PLATFORM_META:
        raise ValueError(f"不支持的音乐平台: {platform}")
    meta = PLATFORM_META[platform]
    store = await _load_raw_music_store(db, user_id)
    entry = store.get(platform) or {}

    if raw_cookie.strip():
        try:
            cookie_to_use = normalize_music_cookie(platform, raw_cookie)
        except ValueError as exc:
            return MusicPlatformTestResponse(ok=False, message=str(exc))
    else:
        cookie_to_use = decrypt_music_cookie(str(entry.get("cookie_encrypted") or ""))

    now_iso = datetime.now(timezone.utc).isoformat()
    try:
        sample_count = await _probe_music_platform(platform, cookie_to_use)
    except Exception as exc:
        err_msg = f"{meta['display_name']}连接测试失败：{exc}"
        if entry.get("is_connected"):
            entry["last_error"] = err_msg
            store[platform] = entry
            await _save_raw_music_store(db, user_id, store)
        return MusicPlatformTestResponse(
            ok=False,
            message=err_msg,
            has_cookie=bool(cookie_to_use),
        )

    if entry.get("is_connected"):
        entry["last_verified_at"] = now_iso
        entry["last_error"] = ""
        store[platform] = entry
        await _save_raw_music_store(db, user_id, store)

    mode_label = "Cookie 已生效" if cookie_to_use else "公开曲库正常"
    return MusicPlatformTestResponse(
        ok=True,
        message=f"{meta['display_name']}连接正常（{mode_label}）",
        has_cookie=bool(cookie_to_use),
        sample_count=sample_count,
    )


async def resolve_music_playback(
    db: AsyncSession,
    *,
    user_id: str,
    req: MusicPlaybackResolveRequest,
) -> MusicPlaybackResolveResponse:
    """Dynamically resolve a fresh CDN playback URL, cover artwork, and LRC lyrics."""
    platform = req.platform
    store = await _load_raw_music_store(db, user_id)
    entry = store.get(platform) or {}
    cookie = decrypt_music_cookie(str(entry.get("cookie_encrypted") or ""))

    url_target = (req.url_id or req.song_id).strip()
    lyric_target = (req.lyric_id or req.song_id).strip()
    pic_target = (req.pic_id or req.song_id).strip()

    async with httpx.AsyncClient(
        timeout=httpx.Timeout(15.0, connect=8.0),
        follow_redirects=True,
    ) as client:
        provider = make_music_provider(platform, cookie=cookie, client=client)

        url_task = asyncio.create_task(provider.url(id=url_target, br=req.br))
        lyric_task = (
            asyncio.create_task(provider.lyric(id=lyric_target))
            if req.include_lyric and lyric_target
            else None
        )
        pic_task = (
            asyncio.create_task(provider.pic(id=pic_target, size=300))
            if pic_target
            else None
        )

        play_url = ""
        br_val = -1
        size_val = 0
        err_msg = ""
        try:
            url_res = await url_task
            play_url = str(url_res.get("url") or "").strip()
            br_val = int(url_res.get("br") or -1)
            size_val = int(url_res.get("size") or 0)
        except Exception as exc:
            err_msg = str(exc)

        lyric_text = ""
        tlyric_text = ""
        if lyric_task is not None:
            try:
                lrc_res = await lyric_task
                lyric_text = str(lrc_res.get("lyric") or "")
                tlyric_text = str(lrc_res.get("tlyric") or "")
            except Exception:
                pass

        cover_url = ""
        if pic_task is not None:
            try:
                pic_res = await pic_task
                cover_url = str(pic_res.get("url") or "")
            except Exception:
                pass

        if not play_url and not err_msg:
            if cookie:
                err_msg = f"暂无法获取该曲目播放链接（可能受{PLATFORM_META[platform]['display_name']}版权限制或 Cookie 已过期）"
            else:
                err_msg = f"该曲目需配置{PLATFORM_META[platform]['display_name']} VIP Cookie 后才可播放"

        return MusicPlaybackResolveResponse(
            ok=bool(play_url),
            platform=platform,
            song_id=req.song_id,
            play_url=play_url,
            br=br_val,
            size=size_val,
            headers=provider.playback_headers(),
            cover_url=cover_url,
            lyric=lyric_text,
            tlyric=tlyric_text,
            message="ok" if play_url else err_msg,
        )


async def fetch_music_lyric(
    db: AsyncSession,
    *,
    user_id: str,
    platform: MusicPlatformLiteral,
    lyric_id: str,
) -> MusicLyricResponse:
    store = await _load_raw_music_store(db, user_id)
    entry = store.get(platform) or {}
    cookie = decrypt_music_cookie(str(entry.get("cookie_encrypted") or ""))
    provider = make_music_provider(platform, cookie=cookie)
    try:
        res = await provider.lyric(id=lyric_id.strip())
        lyric_text = str(res.get("lyric") or "")
        tlyric_text = str(res.get("tlyric") or "")
        return MusicLyricResponse(
            ok=True,
            platform=platform,
            lyric_id=lyric_id,
            lyric=lyric_text,
            tlyric=tlyric_text,
            message="" if lyric_text.strip() else "暂无歌词",
        )
    except Exception as exc:
        return MusicLyricResponse(
            ok=False,
            platform=platform,
            lyric_id=lyric_id,
            message=f"获取歌词失败：{exc}",
        )


# ---------------------------------------------------------------------------
# Chat Intent Detection & Multi-Round Planner
# ---------------------------------------------------------------------------

_MUSIC_STRONG_KEYWORDS: tuple[str, ...] = (
    "网易云",
    "云音乐",
    "qq音乐",
    "qq 音乐",
    "酷狗",
    "酷我",
    "搜歌",
    "找歌",
    "查歌",
    "听歌",
    "点歌",
    "放首歌",
    "放一首",
    "播首歌",
    "播一首",
    "来首歌",
    "来一首歌",
    "试听",
    "歌词",
    "歌单",
    "曲库",
    "专辑曲目",
    "热门歌曲",
    "代表作",
    "谁唱的",
    "原唱",
    "翻唱",
    "单曲",
    "playlist",
    "lyrics",
)

_MUSIC_PLAY_TRIGGERS: tuple[str, ...] = (
    "播放",
    "放一下",
    "播一下",
    "听一下",
    "放出来",
    "放给我听",
    "播给我听",
)

_NON_MUSIC_PLAY_NOUNS: tuple[str, ...] = (
    "视频",
    "电影",
    "电视剧",
    "剧集",
    "连续剧",
    "动漫",
    "番剧",
    "综艺",
    "纪录片",
    "影视",
    "短片",
    "录像",
    "录音",
    "播客",
    "ppt",
    "幻灯片",
    "动画",
    "快递",
    "包裹",
    "门口",
    "手机",
    "文件",
    "资料",
    "语音",
    "消息",
    "想法",
    "意见",
    "建议",
    "代码",
    "教程",
    "新闻",
)

_MUSIC_CONTEXT_CUES: tuple[str, ...] = (
    "音乐",
    "找歌",
    "搜歌",
    "听歌",
    "点歌",
    "歌词",
    "歌单",
    "专辑",
    "歌手",
    "单曲",
    "原唱",
    "翻唱",
    "试听",
    "曲库",
    "网易云",
    "qq音乐",
    "qq 音乐",
    "酷狗",
    "酷我",
    "哪首歌",
)

_MUSIC_SOFT_VERBS: tuple[str, ...] = (
    "听",
    "放",
    "播",
    "播放",
    "搜",
    "找",
    "查",
    "推荐",
    "想听",
    "来首",
    "来一首",
    "换一首",
    "下一首",
)

_MUSIC_SOFT_NOUNS: tuple[str, ...] = (
    "歌",
    "歌曲",
    "音乐",
    "曲子",
    "纯音乐",
    "轻音乐",
    "bgm",
    "ost",
    "主题曲",
    "片尾曲",
    "插曲",
    "专辑",
    "歌手",
    "乐队",
)

_MUSIC_FALSE_NOUN_SUBSTRS: tuple[str, ...] = (
    "谷歌",
    "歌剧院",
    "歌舞厅",
    "歌舞",
    "歌颂",
    "诗歌",
    "国歌",
)

_NON_MUSIC_OVERRIDE_KEYWORDS: tuple[str, ...] = (
    "天气",
    "气温",
    "下雨",
    "日程",
    "日历",
    "提醒",
    "待办",
    "会议",
    "邮件",
    "邮箱",
    "网盘",
    "百度云",
    "百度网盘",
    "麦当劳",
    "优惠券",
    "汉堡",
    "外卖",
    "点餐",
    "记账",
    "账单",
    "消费",
    "支出",
    "预算",
    "企微",
    "企业微信",
    "腾讯文档",
    "文档",
    "表格",
    "excel",
    "csv",
    "pdf",
    "ppt",
    "快递",
    "顺丰",
    "物流",
    "运单",
    "单号",
    "包裹",
    "寄件",
    "派送",
    "签收",
    "运费",
    "中通",
    "圆通",
    "韵达",
    "申通",
    "邮政",
    "ems",
    "极兔",
    "地图",
    "导航",
    "路线",
    "怎么去",
    "打车",
    "地铁",
    "公交",
    "周边",
    "附近",
    "航班",
    "机票",
    "高铁",
    "火车",
    "酒店",
    "医院",
    "挂号",
    "健康",
    "睡眠",
    "步数",
    "心率",
    "体重",
    "血压",
    "相册",
    "照片",
    "截图",
    "股票",
    "基金",
    "汇率",
    "新闻",
    "翻译",
    "代码",
    "报错",
    "bug",
    "合同",
    "发票",
    "报销",
    "密码",
    "账号",
    "电影",
    "电视剧",
    "剧集",
    "综艺",
    "动漫",
    "番剧",
    "纪录片",
    "影视",
    "片源",
    "vod",
    "第一季",
    "第二季",
    "第三季",
    "第四季",
    "第五季",
    "第六季",
)

_NON_MUSIC_CODE_RE = re.compile(r"(?:[A-Za-z]{1,4}\d{6,}|\d{8,})")

_MUSIC_FOLLOWUP_CUES: tuple[str, ...] = (
    "第一首",
    "第二首",
    "第三首",
    "这首",
    "那首",
    "换一首",
    "下一首",
    "上一首",
    "再来一首",
    "再找",
    "再搜",
    "换个版本",
    "其他版本",
    "live",
    "纯音乐",
    "伴奏",
    "试听",
    "播放",
    "放一下",
    "播一下",
    "听一下",
    "歌词",
    "词",
    "谁唱的",
    "哪张专辑",
    "换个歌手",
    "换个平台",
    "还有吗",
)

_NON_MUSIC_FOLLOWUP_STARTS: tuple[str, ...] = (
    "帮我查",
    "查一下",
    "查询",
    "帮我写",
    "帮我算",
    "帮我翻",
    "帮我总结",
    "帮我分析",
    "帮我看看",
    "今天",
    "明天",
    "昨天",
    "为什么",
    "怎么",
    "如何",
    "什么是",
    "多少",
    "哪里",
    "几点",
    "断开",
    "删除",
    "设置",
    "配置",
)


def _strip_music_false_nouns(low: str) -> str:
    cleaned = low
    for token in _MUSIC_FALSE_NOUN_SUBSTRS:
        cleaned = cleaned.replace(token, "")
    return cleaned


def has_explicit_music_intent(user_text: str) -> bool:
    """Return True when user_text explicitly requests music/song lookup or playback."""
    low = (user_text or "").strip().lower()
    if not low:
        return False

    if any(kw in low for kw in _MUSIC_STRONG_KEYWORDS):
        return True

    if any(kw in low for kw in _NON_MUSIC_OVERRIDE_KEYWORDS) or _NON_MUSIC_CODE_RE.search(low):
        return False

    cleaned = _strip_music_false_nouns(low)
    if any(v in cleaned for v in _MUSIC_SOFT_VERBS) and any(n in cleaned for n in _MUSIC_SOFT_NOUNS):
        return True

    if "《" in low and "》" in low and any(
        cue in low for cue in ("听", "唱", "词", "曲", "歌", "专", "放", "播")
    ):
        return True

    return False


def _looks_like_short_music_reply(low: str) -> bool:
    """True when a short follow-up looks like a bare song/artist title rather than a new task."""
    if not low or len(low) > 16:
        return False
    if _NON_MUSIC_CODE_RE.search(low):
        return False
    if any(kw in low for kw in _NON_MUSIC_OVERRIDE_KEYWORDS):
        return False
    if any(prefix in low for prefix in _NON_MUSIC_FOLLOWUP_STARTS):
        return False
    if any(p in low for p in ("？", "?", "。", "！", "!", "，", ",")):
        return False
    return True


def should_attempt_music_for_chat(
    user_text: str,
    *,
    recent_messages: list[tuple[str, str]] | None = None,
    last_turn_used_music: bool = False,
) -> bool:
    low = (user_text or "").strip().lower()
    if not low:
        return False

    if has_explicit_music_intent(low):
        return True

    # Clearly non-music domain request or tracking/order ID -> block unless explicit music keyword matched above
    if any(kw in low for kw in _NON_MUSIC_OVERRIDE_KEYWORDS) or _NON_MUSIC_CODE_RE.search(low):
        return False

    in_recent_music_context = False
    if recent_messages:
        tail = " ".join(text.lower() for _, text in recent_messages[-2:])
        in_recent_music_context = any(cue in tail for cue in _MUSIC_CONTEXT_CUES)

    # Direct play/preview request (e.g. "你能播放一下吗", "放一下听听") unless about video/non-music
    if any(trigger in low for trigger in _MUSIC_PLAY_TRIGGERS) and not any(
        non_music in low for non_music in _NON_MUSIC_PLAY_NOUNS
    ):
        if last_turn_used_music or in_recent_music_context or len(low) <= 24:
            return True

    if last_turn_used_music or in_recent_music_context:
        if any(cue in low for cue in _MUSIC_FOLLOWUP_CUES):
            return True
        if _looks_like_short_music_reply(low):
            return True

    return False


_JSON_FENCE_RE = re.compile(r"```(?:json)?\s*([\s\S]*?)```", re.IGNORECASE)


def _parse_planner_json(raw: str) -> dict[str, Any]:
    text = (raw or "").strip()
    m = _JSON_FENCE_RE.search(text)
    if m:
        text = m.group(1).strip()
    start = text.find("{")
    end = text.rfind("}")
    if start >= 0 and end > start:
        text = text[start : end + 1]
    parsed = json.loads(text)
    return parsed if isinstance(parsed, dict) else {}


def _build_music_planner_prompt(
    enabled_platforms: list[tuple[str, str, bool]],
    now_local: datetime,
) -> str:
    platform_lines = "\n".join(
        f"- `{code}`: {name}（{'已配置个人 Cookie' if has_cookie else '公开曲库模式'}）"
        for code, name, has_cookie in enabled_platforms
    )
    allowed_codes = "|".join(code for code, _, _ in enabled_platforms)
    return f"""你是 Nomi 的音乐查询规划器。用户当前【仅连接并启用】了以下音乐平台：
{platform_lines}

当前时间：{now_local.strftime('%Y-%m-%d %H:%M')}

硬性规则：
0. **意图门控（最高优先级）**：先判断「用户本轮消息」是否真的在请求搜索、播放、试听、推荐歌曲/音乐/专辑/歌手/歌单或查询歌词。如果用户本轮已切换到其他话题（如查快递/顺丰物流、查天气、查路线、日程/邮件/文档/记账、查电影电视剧、技术问答或普通闲聊），**严禁调用任何工具，严禁复用历史歌曲**，必须立即返回 `{{"done": true, "calls": [], "select_tracks": []}}`！
1. `platform` 参数【只能】从 `{allowed_codes}` 中选择，严禁调用未在上方列出的平台。
2. 支持的 `operation` 及参数：
   - `search`: `{{"platform": "...", "keyword": "关键词", "limit": 8, "page": 1, "type": 1}}`
     （注：仅 `netease` 支持 `type`: `1` 单曲、`10` 专辑、`100` 歌手、`1000` 歌单、`1006` 按歌词搜歌；其他平台只搜单曲）
   - `song`: `{{"platform": "...", "id": "歌曲id"}}`
   - `album`: `{{"platform": "...", "id": "专辑id"}}`
   - `artist`: `{{"platform": "...", "id": "歌手id", "limit": 20}}`
   - `playlist`: `{{"platform": "...", "id": "歌单id"}}`
   - `lyric`: `{{"platform": "...", "id": "lyric_id"}}`（仅在用户明确询问歌词或按词确认歌曲时调用）
   - `url`: `{{"platform": "...", "id": "url_id", "br": 320}}`（客户端试听卡片会自动按需实时换链，一般无需调用，除非用户要求检查哪个平台可播放）
3. `select_tracks`：当你准备结束查询（`"done": true`）时，可在 `"select_tracks"` 数组中列出最多 {MAX_TRACK_CARDS} 首最贴合用户意图的曲目 `{{"platform": "...", "id": "歌曲id"}}`，客户端将在消息下方渲染带同步歌词的内嵌试听卡片！
4. 当用户要求播放/试听某首歌（如「你能播放一下吗」）或直接说出歌名（如「我不配」）时，务必结合近期对话上下文补全歌名与歌手，先调用 `search` 找到该曲目，并在 `select_tracks` 中返回最匹配的曲目 ID，这样客户端就会直接呈现可点击播放的内嵌音频卡片。
5. 如果本轮对话只是泛问功能介绍（如「你能搜索音乐吗」）且未指明具体歌曲/歌手/歌单，直接返回 `{{"done": true, "calls": [], "select_tracks": []}}`。

请严格输出 JSON 对象（不要输出额外文字）：
{{
  "done": false,
  "calls": [
    {{"operation": "search", "platform": "{enabled_platforms[0][0]}", "keyword": "...", "limit": 6}}
  ],
  "select_tracks": []
}}"""


@dataclass
class _CollectedTrack:
    platform: str
    song_id: str
    name: str
    artist: str
    album: str
    pic_id: str
    url_id: str
    lyric_id: str
    cover_url: str


async def _hydrate_missing_covers(
    cards: list[MusicTrackCardOut],
    cookies_by_platform: dict[str, str],
    client: httpx.AsyncClient,
) -> None:
    pending: list[tuple[MusicTrackCardOut, asyncio.Task[dict[str, str]]]] = []
    for card in cards:
        if card.cover_url or not card.pic_id:
            continue
        provider = make_music_provider(
            card.platform,
            cookie=cookies_by_platform.get(card.platform, ""),
            client=client,
        )
        pending.append((card, asyncio.create_task(provider.pic(id=card.pic_id, size=300))))

    if not pending:
        return

    try:
        results = await asyncio.wait_for(
            asyncio.gather(*(t for _, t in pending), return_exceptions=True),
            timeout=3.5,
        )
        for (card, _), res in zip(pending, results):
            if isinstance(res, dict):
                url = str(res.get("url") or "").strip()
                if url:
                    card.cover_url = url
    except asyncio.TimeoutError:
        for _, task in pending:
            if not task.done():
                task.cancel()


async def fetch_music_context_for_chat(
    *,
    db: AsyncSession,
    user_id: str,
    user_text: str,
    now_local: datetime,
    recent_messages: list[tuple[str, str]] | None,
    last_turn_used_music: bool,
    provider: ProviderSpec,
    router: LLMRouter = llm_router,
) -> tuple[str, bool, list[MusicTrackCardOut]]:
    """Run music lookup across ONLY user-connected & enabled music platforms.

    Returns `(prompt_context_text, music_used, track_cards)`.
    """
    store = await _load_raw_music_store(db, user_id)
    enabled_platforms: list[tuple[str, str, bool]] = []
    cookies_by_platform: dict[str, str] = {}
    for code in PLATFORM_ORDER:
        entry = store.get(code)
        if not entry or not entry.get("is_connected") or not entry.get("is_enabled"):
            continue
        cookie = decrypt_music_cookie(str(entry.get("cookie_encrypted") or ""))
        cookies_by_platform[code] = cookie
        enabled_platforms.append((code, PLATFORM_META[code]["display_name"], bool(cookie)))

    if not enabled_platforms:
        return "", False, []

    connected_summary = "、".join(
        f"{name}({'已配置Cookie' if has_ck else '公开曲库'})"
        for _, name, has_ck in enabled_platforms
    )
    capability_banner = (
        f"当前已连接并启用的音乐平台：{connected_summary}。"
        "你支持通过上述已连接平台搜索歌曲、查询专辑/歌手/歌单与歌词，并在对话下方挂载内嵌音频试听与同步歌词卡片。"
    )

    if not should_attempt_music_for_chat(
        user_text,
        recent_messages=recent_messages,
        last_turn_used_music=last_turn_used_music,
    ):
        return capability_banner, False, []

    enabled_codes = {code for code, _, _ in enabled_platforms}
    planner_system = _build_music_planner_prompt(enabled_platforms, now_local)
    history_snippet = ""
    if recent_messages:
        snippet_lines = [
            f"{'用户' if role == 'user' else 'Nomi'}: {content[:260]}"
            for role, content in recent_messages[-4:]
        ]
        history_snippet = "近期对话上下文：\n" + "\n".join(snippet_lines) + "\n\n"

    planner_messages: list[dict[str, Any]] = [
        {"role": "system", "content": planner_system},
        {"role": "user", "content": f"{history_snippet}用户本轮消息：{user_text}"},
    ]

    track_catalog: dict[str, _CollectedTrack] = {}
    discovery_order: list[str] = []
    prioritized_keys: list[str] = []
    planner_selected_keys: list[str] = []
    tool_logs: list[str] = []
    total_chars = 0

    def _record_tracks(platform: str, items: Any, prioritize: bool = False) -> None:
        if not isinstance(items, list):
            return
        for item in items:
            if not isinstance(item, dict):
                continue
            sid = str(item.get("id") or "").strip()
            name = str(item.get("name") or "").strip()
            if not sid or not name or item.get("type") in ("album", "artist", "playlist"):
                continue
            key = f"{platform}:{sid}"
            artists_raw = item.get("artist")
            if isinstance(artists_raw, list):
                artist_str = " / ".join(str(a).strip() for a in artists_raw if str(a).strip())
            else:
                artist_str = str(artists_raw or "").strip()
            collected = _CollectedTrack(
                platform=platform,
                song_id=sid,
                name=name,
                artist=artist_str,
                album=str(item.get("album") or "").strip(),
                pic_id=str(item.get("pic_id") or "").strip(),
                url_id=str(item.get("url_id") or sid).strip(),
                lyric_id=str(item.get("lyric_id") or sid).strip(),
                cover_url=str(item.get("cover_url") or "").strip(),
            )
            if key not in track_catalog:
                track_catalog[key] = collected
                discovery_order.append(key)
            else:
                existing_tr = track_catalog[key]
                if collected.cover_url and not existing_tr.cover_url:
                    existing_tr.cover_url = collected.cover_url
            if prioritize and key not in prioritized_keys:
                prioritized_keys.append(key)

    async with httpx.AsyncClient(
        timeout=httpx.Timeout(15.0, connect=8.0),
        follow_redirects=True,
    ) as http_client:
        for _round in range(MAX_PLANNER_ROUNDS):
            try:
                raw_plan = await router.complete_chat(
                    provider,
                    planner_messages,
                    temperature=0.1,
                )
                plan = _parse_planner_json(raw_plan)
            except Exception as exc:
                logger.warning("Music planner parse/LLM failed: %s", exc)
                break

            for sel in plan.get("select_tracks") or []:
                if isinstance(sel, dict):
                    p = str(sel.get("platform") or "").strip().lower()
                    sid = str(sel.get("id") or "").strip()
                    if p in enabled_codes and sid:
                        k = f"{p}:{sid}"
                        if k not in planner_selected_keys:
                            planner_selected_keys.append(k)

            calls = plan.get("calls") or []
            if plan.get("done") or not isinstance(calls, list) or not calls:
                break

            round_results: list[str] = []
            for call in calls[:MAX_CALLS_PER_ROUND]:
                if not isinstance(call, dict):
                    continue
                op = str(call.get("operation") or "").strip().lower()
                plat = str(call.get("platform") or "").strip().lower()
                if plat not in enabled_codes:
                    round_results.append(
                        f"[{op}@{plat}] 已拒绝：用户未连接或未启用该音乐平台（仅允许 {', '.join(sorted(enabled_codes))}）。"
                    )
                    continue

                try:
                    res = await execute_music_operation(
                        plat,
                        op,
                        call,
                        cookie=cookies_by_platform.get(plat, ""),
                        client=http_client,
                    )
                    if op in ("search", "album", "artist", "playlist"):
                        _record_tracks(plat, res, prioritize=False)
                    elif op == "song":
                        _record_tracks(plat, res, prioritize=True)
                    elif op in ("lyric", "url") and call.get("id"):
                        target_key = f"{plat}:{str(call['id']).strip()}"
                        if target_key not in track_catalog:
                            try:
                                song_items = await execute_music_operation(
                                    plat,
                                    "song",
                                    {"id": str(call["id"]).strip()},
                                    cookie=cookies_by_platform.get(plat, ""),
                                    client=http_client,
                                )
                                _record_tracks(plat, song_items, prioritize=True)
                            except Exception:
                                pass
                        elif target_key not in prioritized_keys:
                            prioritized_keys.append(target_key)

                    serialized = json.dumps(res, ensure_ascii=False)
                    if len(serialized) > MAX_SINGLE_TOOL_CHARS:
                        serialized = serialized[:MAX_SINGLE_TOOL_CHARS] + "...(truncated)"
                    entry_log = f"[{PLATFORM_META[plat]['display_name']} · {op}({json.dumps({k: v for k, v in call.items() if k not in ('operation', 'platform', 'cookie')}, ensure_ascii=False)})]\n{serialized}"
                except Exception as exc:
                    entry_log = f"[{PLATFORM_META[plat]['display_name']} · {op}] 调用失败：{exc}"

                round_results.append(entry_log)
                if total_chars + len(entry_log) <= MAX_TOTAL_CONTEXT_CHARS:
                    tool_logs.append(entry_log)
                    total_chars += len(entry_log)

            if not round_results:
                break

            planner_messages.append({"role": "assistant", "content": json.dumps(plan, ensure_ascii=False)})
            planner_messages.append(
                {
                    "role": "user",
                    "content": "工具返回结果：\n"
                    + "\n\n".join(round_results)
                    + "\n\n请判断是否还需继续查询；若信息已足够，请返回 `{\"done\": true, \"calls\": [], \"select_tracks\": [{\"platform\": \"...\", \"id\": \"...\"}]}`。",
                }
            )

        if not tool_logs:
            return capability_banner, False, []

        # Ensure any explicitly selected track not yet in track_catalog is fetched
        for sel_key in planner_selected_keys[:MAX_TRACK_CARDS]:
            if sel_key not in track_catalog:
                plat, sid = sel_key.split(":", 1)
                try:
                    song_items = await execute_music_operation(
                        plat,
                        "song",
                        {"id": sid},
                        cookie=cookies_by_platform.get(plat, ""),
                        client=http_client,
                    )
                    _record_tracks(plat, song_items, prioritize=True)
                except Exception:
                    pass

        chosen_keys: list[str] = []
        for candidate_list in (
            planner_selected_keys,
            prioritized_keys,
            discovery_order[:3],
        ):
            for k in candidate_list:
                if k in track_catalog and k not in chosen_keys:
                    chosen_keys.append(k)
                    if len(chosen_keys) >= MAX_TRACK_CARDS:
                        break
            if chosen_keys:
                break

        cards: list[MusicTrackCardOut] = []
        for k in chosen_keys[:MAX_TRACK_CARDS]:
            tr = track_catalog[k]
            cards.append(
                MusicTrackCardOut(
                    id=k,
                    platform=cast(MusicPlatformLiteral, tr.platform),
                    platform_name=PLATFORM_META[tr.platform]["display_name"],
                    song_id=tr.song_id,
                    name=tr.name,
                    artist=tr.artist,
                    album=tr.album,
                    pic_id=tr.pic_id,
                    url_id=tr.url_id,
                    lyric_id=tr.lyric_id,
                    cover_url=tr.cover_url,
                )
            )

        await _hydrate_missing_covers(cards, cookies_by_platform, http_client)

    connected_summary = "、".join(
        f"{name}({'Cookie模式' if has_ck else '公开曲库'})"
        for _, name, has_ck in enabled_platforms
    )
    cards_summary = (
        "\n已自动挂载到本条消息下方的内嵌音频试听卡片（支持点击实时播放与展开同步 LRC 歌词）：\n"
        + "\n".join(
            f"- {c.name} — {c.artist or '未知歌手'}（{c.platform_name}）" for c in cards
        )
        if cards
        else ""
    )
    context_text = (
        f"当前已启用音乐连接器：{connected_summary}\n\n"
        + "\n\n".join(tool_logs)
        + ("\n" + cards_summary if cards_summary else "")
    )
    return context_text, True, cards
