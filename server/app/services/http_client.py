from __future__ import annotations

import asyncio
import ipaddress
import re
import socket
from collections.abc import Iterable
from urllib.parse import urljoin, urlparse

import httpx

_BLOCKED_HOSTNAMES = frozenset(
    {
        "localhost",
        "localhost.localdomain",
        "ip6-localhost",
        "ip6-loopback",
        "metadata.google.internal",
        "metadata.goog",
        "host.docker.internal",
        "gateway.docker.internal",
    }
)

_SENSITIVE_QUERY_RE = re.compile(
    r"([?&](?:key|api_key|apikey|access_token|token|secret|password|sig|signature)=)[^&\s'\"<>]+",
    re.IGNORECASE,
)

import weakref

_clients_by_loop: weakref.WeakKeyDictionary[
    asyncio.AbstractEventLoop, tuple[object, httpx.AsyncClient]
] = weakref.WeakKeyDictionary()
_fallback_client: tuple[object, httpx.AsyncClient] | None = None


def get_http_client() -> httpx.AsyncClient:
    """Return a pooled httpx.AsyncClient bound to the current running event loop."""
    global _fallback_client
    client_cls = httpx.AsyncClient
    try:
        loop = asyncio.get_running_loop()
    except RuntimeError:
        if (
            _fallback_client is None
            or _fallback_client[0] is not client_cls
            or _fallback_client[1].is_closed
        ):
            _fallback_client = (
                client_cls,
                client_cls(
                    timeout=httpx.Timeout(connect=10.0, read=30.0, write=15.0, pool=10.0),
                    limits=httpx.Limits(
                        max_connections=100,
                        max_keepalive_connections=30,
                        keepalive_expiry=30.0,
                    ),
                    follow_redirects=False,
                ),
            )
        return _fallback_client[1]

    entry = _clients_by_loop.get(loop)
    if entry is None or entry[0] is not client_cls or entry[1].is_closed:
        client = client_cls(
            timeout=httpx.Timeout(connect=10.0, read=30.0, write=15.0, pool=10.0),
            limits=httpx.Limits(
                max_connections=100,
                max_keepalive_connections=30,
                keepalive_expiry=30.0,
            ),
            follow_redirects=False,
        )
        _clients_by_loop[loop] = (client_cls, client)
        return client
    return entry[1]


async def close_http_client() -> None:
    """Close pooled httpx.AsyncClient instances cleanly on application shutdown."""
    global _fallback_client
    try:
        loop = asyncio.get_running_loop()
        entry = _clients_by_loop.pop(loop, None)
        if entry is not None and not entry[1].is_closed:
            await entry[1].aclose()
    except RuntimeError:
        pass
    if _fallback_client is not None and not _fallback_client[1].is_closed:
        await _fallback_client[1].aclose()
    _fallback_client = None


def _is_forbidden_ip(ip_str: str) -> bool:
    try:
        ip = ipaddress.ip_address(ip_str)
    except ValueError:
        return True
    return (
        ip.is_private
        or ip.is_loopback
        or ip.is_link_local
        or ip.is_multicast
        or ip.is_reserved
        or ip.is_unspecified
    )


def validate_public_url_static(
    raw_url: str,
    *,
    allow_http: bool = True,
    allowed_host_suffixes: tuple[str, ...] | None = None,
) -> str:
    """Synchronous static URL validation (scheme, hostname, IP literals, optional allowlist)."""
    url = (raw_url or "").strip()
    parsed = urlparse(url)
    allowed_schemes = ("http", "https") if allow_http else ("https",)
    if parsed.scheme not in allowed_schemes:
        scheme_desc = "http:// 或 https://" if allow_http else "https://"
        raise ValueError(f"仅支持 {scheme_desc} 公开链接")
    if not parsed.hostname:
        raise ValueError("链接缺少有效域名")

    host = parsed.hostname.strip().lower().rstrip(".")
    if (
        host in _BLOCKED_HOSTNAMES
        or host.endswith(".local")
        or host.endswith(".internal")
        or host.endswith(".localhost")
    ):
        raise ValueError("不允许访问本地或内网地址")

    try:
        ip = ipaddress.ip_address(host)
        if _is_forbidden_ip(str(ip)):
            raise ValueError("不允许访问内网或保留 IP 地址")
    except ValueError as exc:
        if "不允许" in str(exc):
            raise

    if allowed_host_suffixes:
        matched = any(
            host == suffix.lstrip(".") or host.endswith(f".{suffix.lstrip('.')}")
            for suffix in allowed_host_suffixes
        )
        if not matched:
            raise ValueError(f"目标域名 {host} 不在允许的服务白名单内")

    return url


async def validate_public_host(host: str, port: int = 443) -> str:
    """Validate that a raw hostname/IP does not resolve to local or private networks."""
    cleaned = (host or "").strip().lower().rstrip(".")
    if not cleaned:
        raise ValueError("目标主机地址不能为空")
    if (
        cleaned in _BLOCKED_HOSTNAMES
        or cleaned.endswith(".local")
        or cleaned.endswith(".internal")
        or cleaned.endswith(".localhost")
    ):
        raise ValueError("不允许连接本地或内网地址")

    try:
        ip = ipaddress.ip_address(cleaned)
        if _is_forbidden_ip(str(ip)):
            raise ValueError("不允许连接内网或保留 IP 地址")
        return cleaned
    except ValueError as exc:
        if "不允许" in str(exc):
            raise

    try:
        addr_info = await asyncio.to_thread(
            socket.getaddrinfo, cleaned, port, type=socket.SOCK_STREAM
        )
    except socket.gaierror as exc:
        raise ValueError(f"无法解析目标域名：{cleaned}") from exc

    if not addr_info:
        raise ValueError(f"无法解析目标域名：{cleaned}")

    for info in addr_info:
        ip_str = info[4][0]
        if _is_forbidden_ip(ip_str):
            raise ValueError(f"目标地址 {cleaned} 解析到受限内网 IP，已拒绝访问")

    return cleaned


async def validate_public_url(
    raw_url: str,
    *,
    allow_http: bool = True,
    allowed_host_suffixes: tuple[str, ...] | None = None,
) -> str:
    """Validate that URL is public http/https and resolves strictly to public IP addresses."""
    url = validate_public_url_static(
        raw_url,
        allow_http=allow_http,
        allowed_host_suffixes=allowed_host_suffixes,
    )
    parsed = urlparse(url)
    host = (parsed.hostname or "").strip().lower().rstrip(".")
    port = parsed.port or (443 if parsed.scheme == "https" else 80)
    await validate_public_host(host, port)
    return url


async def safe_http_get(
    raw_url: str,
    *,
    timeout: float = 15.0,
    max_bytes: int = 2 * 1024 * 1024,
    max_redirects: int = 3,
    headers: dict[str, str] | None = None,
    allow_http: bool = True,
    allowed_host_suffixes: tuple[str, ...] | None = None,
) -> tuple[str, str, bytes]:
    """Fetch a public URL with SSRF validation on every redirect hop and strict size caps."""
    current_url = await validate_public_url(
        raw_url,
        allow_http=allow_http,
        allowed_host_suffixes=allowed_host_suffixes,
    )
    req_headers = {
        "User-Agent": "NomiPersonalAgent/1.0 (+https://nomi.local)",
        "Accept": "text/html,application/xhtml+xml,text/plain,text/markdown,application/json,*/*;q=0.8",
    }
    if headers:
        req_headers.update(headers)

    client = get_http_client()
    for _ in range(max_redirects + 1):
        async with client.stream(
            "GET", current_url, headers=req_headers, timeout=timeout
        ) as resp:
            if resp.status_code in (301, 302, 303, 307, 308):
                location = resp.headers.get("location")
                if not location:
                    raise ValueError("目标链接重定向地址为空")
                next_url = urljoin(current_url, location)
                current_url = await validate_public_url(
                    next_url,
                    allow_http=allow_http,
                    allowed_host_suffixes=allowed_host_suffixes,
                )
                continue

            if resp.status_code >= 400:
                raise ValueError(f"请求失败（HTTP {resp.status_code}）")

            chunks: list[bytes] = []
            total = 0
            async for chunk in resp.aiter_bytes():
                total += len(chunk)
                if total > max_bytes:
                    raise ValueError(
                        f"响应内容超过 {max(1, max_bytes // (1024 * 1024))} MB 上限"
                    )
                chunks.append(chunk)

            content_type = resp.headers.get("content-type", "application/octet-stream")
            return current_url, content_type, b"".join(chunks)

    raise ValueError("重定向次数过多，已中止请求")


def redact_secrets(text: str, extra_secrets: Iterable[str] = ()) -> str:
    """Redact sensitive query parameters and explicit secret tokens from logs/errors."""
    cleaned = _SENSITIVE_QUERY_RE.sub(r"\1***", str(text or ""))
    for secret in extra_secrets:
        s = (secret or "").strip()
        if len(s) >= 6:
            cleaned = cleaned.replace(s, "***")
    return cleaned
