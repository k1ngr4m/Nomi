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
    artifacts,
    auth,
    baidu_netdisk,
    briefings,
    calendar,
    devices,
    emails,
    health,
    icost,
    location,
    mcdonalds,
    memories,
    music,
    photos,
    settings,
    skills,
    stream,
    tencent_docs,
    tencent_map,
    weather,
    wecom,
)
from app.services.briefing_service import generate_today_briefing, get_day_briefings
from app.services.email_service import sync_email_accounts
from app.services.memory_synthesis_service import synthesize_user_memories
from app.services.settings_service import get_preferences
from app.version import __version__

logging.basicConfig(level=logging.INFO)
logger = logging.getLogger(__name__)

scheduler = AsyncIOScheduler()


async def _scheduled_briefings_job() -> None:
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
                now_hm = (now_local.hour, now_local.minute)
                today_bundle = await get_day_briefings(db, user.id)

                need_morning = (
                    prefs.morning_briefing_enabled
                    and today_bundle.morning is None
                    and now_hm >= (prefs.briefing_hour, prefs.briefing_minute)
                )
                need_evening = (
                    prefs.evening_briefing_enabled
                    and today_bundle.evening is None
                    and now_hm
                    >= (prefs.evening_briefing_hour, prefs.evening_briefing_minute)
                )
                if need_morning or need_evening:
                    await sync_email_accounts(db, user_id=user.id)
                if need_morning:
                    await generate_today_briefing(
                        db, user_id=user.id, period="morning", force=False
                    )
                if need_evening:
                    await generate_today_briefing(
                        db, user_id=user.id, period="evening", force=False
                    )
            except Exception as exc:
                logger.warning("Scheduled briefing job failed for user %s: %s", user.id, exc)


async def _scheduled_email_sync_job() -> None:
    logger.info("Running scheduled email sync job")
    factory = get_session_factory()
    async with factory() as db:
        await sync_email_accounts(db)


async def _scheduled_memory_synthesis_job() -> None:
    logger.info("Running scheduled incremental memory synthesis job")
    factory = get_session_factory()
    async with factory() as db:
        res = await db.execute(select(User))
        users = list(res.scalars().all())
        for user in users:
            try:
                await synthesize_user_memories(
                    db=db, user_id=user.id, scope="all", force=False
                )
            except Exception as exc:
                logger.warning("Scheduled memory synthesis failed for user %s: %s", user.id, exc)


@asynccontextmanager
async def lifespan(app: FastAPI):
    cfg = get_settings()
    await init_db(cfg.database_url)

    if cfg.enable_scheduler and not scheduler.running:
        scheduler.add_job(
            _scheduled_briefings_job,
            trigger=IntervalTrigger(minutes=10),
            id="daily_briefings",
            replace_existing=True,
        )
        scheduler.add_job(
            _scheduled_email_sync_job,
            trigger=IntervalTrigger(minutes=15),
            id="periodic_email_sync",
            replace_existing=True,
        )
        scheduler.add_job(
            _scheduled_memory_synthesis_job,
            trigger=IntervalTrigger(hours=24),
            id="daily_memory_synthesis",
            replace_existing=True,
        )
        scheduler.start()
        logger.info(
            "Multi-user scheduler started (briefing check 10m, email sync 15m, memory synthesis 24h)"
        )

    yield

    if scheduler.running:
        scheduler.shutdown(wait=False)


def create_app() -> FastAPI:
    app = FastAPI(
        title="Nomi Personal AI Assistant Server",
        version=__version__,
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
    app.include_router(mcdonalds.router)
    app.include_router(baidu_netdisk.router)
    app.include_router(music.router)
    app.include_router(icost.router)
    app.include_router(wecom.router)
    app.include_router(apple_health.router)
    app.include_router(photos.router)
    app.include_router(skills.router)
    app.include_router(artifacts.router)
    app.include_router(settings.router)
    return app


app = create_app()
