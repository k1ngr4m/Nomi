from __future__ import annotations

import logging

from app.services.http_client import get_http_client, validate_public_url

logger = logging.getLogger(__name__)


async def send_push_webhook(webhook_url: str, title: str, body: str) -> None:
    """Fire-and-forget push notification via the user-configured webhook (Bark/ntfy/etc.)."""
    raw_url = (webhook_url or "").strip()
    if not raw_url:
        return
    try:
        safe_url = await validate_public_url(raw_url)
        await get_http_client().post(
            safe_url,
            json={"title": title, "body": body[:500]},
            timeout=15.0,
        )
    except Exception as exc:
        logger.warning("Push webhook failed: %s", exc)
