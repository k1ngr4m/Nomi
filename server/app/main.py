from __future__ import annotations

import logging
from contextlib import asynccontextmanager
from datetime import datetime, timezone
from zoneinfo import ZoneInfo

from apscheduler.schedulers.asyncio import AsyncIOScheduler
from apscheduler.triggers.interval import IntervalTrigger
from fastapi import FastAPI
from fastapi.middleware.cors import CORSMiddleware
from sqlalchemy import select

from app.config import get_settings
from app.db.database import get_session_factory, init_db
from app.db.models import User
from app.routers import (
    apple_health,
    auth,
    briefings,
    calendar,
    devices,
    emails,
    health,
    location,
    memories,
    settings,
    stream,
    tencent_docs,
    tencent_map,
    weather,
)
from app.services.briefing_service import generate_today_briefing
from app.services.email_service import sync_email_accounts
from app.services.settings_service import get_preferences

logging.basicConfig(level=logging.INFO)
logger = logging.getLogger(__name__)

scheduler = AsyncIOScheduler()


async def _scheduled_morning_briefing_job() -> None:
    factory = get_session_factory()
    async with factory() as db:
        res = await db.execute(select(User))
        users = list(res.scalars().all())
        for user in users:
            try:
                prefs = await get_preferences(db, user.id)
                try:
                    tz = ZoneInfo(prefs.timezone)
                except Exception:
                    tz = timezone.utc
                now_local = datetime.now(tz)
                if (now_local.hour, now_local.minute) >= (
                    prefs.briefing_hour,
                    prefs.briefing_minute,
                ):
                    await sync_email_accounts(db, user_id=user.id)
                    await generate_today_briefing(db, user_id=user.id, force=False)
            except Exception as exc:
                logger.warning("Morning briefing job failed for user %s: %s", user.id, exc)


async def _scheduled_email_sync_job() -> None:
    logger.info("Running scheduled email sync job")
    factory = get_session_factory()
    async with factory() as db:
        await sync_email_accounts(db)


@asynccontextmanager
async def lifespan(app: FastAPI):
    cfg = get_settings()
    await init_db(cfg.database_url)

    if cfg.enable_scheduler and not scheduler.running:
        scheduler.add_job(
            _scheduled_morning_briefing_job,
            trigger=IntervalTrigger(minutes=10),
            id="daily_morning_briefing",
            replace_existing=True,
        )
        scheduler.add_job(
            _scheduled_email_sync_job,
            trigger=IntervalTrigger(minutes=15),
            id="periodic_email_sync",
            replace_existing=True,
        )
        scheduler.start()
        logger.info("Multi-user scheduler started (briefing check every 10m, email sync every 15m)")

    yield

    if scheduler.running:
        scheduler.shutdown(wait=False)


def create_app() -> FastAPI:
    app = FastAPI(
        title="Nomi Personal AI Assistant Server",
        version="0.2.0",
        lifespan=lifespan,
    )
    app.add_middleware(
        CORSMiddleware,
        allow_origins=["*"],
        allow_credentials=True,
        allow_methods=["*"],
        allow_headers=["*"],
    )
    app.include_router(health.router)
    app.include_router(auth.router)
    app.include_router(devices.router)
    app.include_router(stream.router)
    app.include_router(briefings.router)
    app.include_router(memories.router)
    app.include_router(calendar.router)
    app.include_router(emails.router)
    app.include_router(location.router)
    app.include_router(weather.router)
    app.include_router(tencent_docs.router)
    app.include_router(tencent_map.router)
    app.include_router(apple_health.router)
    app.include_router(settings.router)
    return app


app = create_app()
