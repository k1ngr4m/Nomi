from __future__ import annotations

import logging

import httpx

logger = logging.getLogger(__name__)


async def send_push_webhook(webhook_url: str, title: str, body: str) -> None:
    """Fire-and-forget push notification via the user-configured webhook (Bark/ntfy/etc.)."""
    if not webhook_url.strip():
        return
    try:
        async with httpx.AsyncClient(timeout=15.0) as client:
            await client.post(
                webhook_url.strip(),
                json={"title": title, "body": body[:500]},
            )
    except Exception as exc:
        logger.warning("Push webhook failed: %s", exc)
