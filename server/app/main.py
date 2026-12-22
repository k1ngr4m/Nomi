from __future__ import annotations

import logging
from contextlib import asynccontextmanager
from zoneinfo import ZoneInfo

from apscheduler.schedulers.asyncio import AsyncIOScheduler
from apscheduler.triggers.cron import CronTrigger
from apscheduler.triggers.interval import IntervalTrigger
from fastapi import FastAPI
from fastapi.middleware.cors import CORSMiddleware

from app.config import get_settings
from app.db.database import get_session_factory, init_db
from app.routers import briefings, calendar, emails, health, location, memories, settings, sms, stream
from app.services.briefing_service import generate_today_briefing
from app.services.email_service import sync_email_accounts
from app.services.settings_service import ensure_default_provider_from_env, get_preferences

logging.basicConfig(level=logging.INFO)
logger = logging.getLogger(__name__)

scheduler = AsyncIOScheduler()


async def _scheduled_morning_briefing_job() -> None:
    logger.info("Running scheduled morning briefing job")
    factory = get_session_factory()
    async with factory() as db:
        await sync_email_accounts(db)
        await generate_today_briefing(db, force=False)


async def _scheduled_email_sync_job() -> None:
    logger.info("Running scheduled email sync job")
    factory = get_session_factory()
    async with factory() as db:
        await sync_email_accounts(db)


@asynccontextmanager
async def lifespan(app: FastAPI):
    cfg = get_settings()
    await init_db(cfg.database_url)

    factory = get_session_factory()
    async with factory() as db:
        await ensure_default_provider_from_env(db)
        prefs = await get_preferences(db)

    if cfg.enable_scheduler and not scheduler.running:
        try:
            tz = ZoneInfo(prefs.timezone)
        except Exception:
            tz = ZoneInfo("UTC")
        scheduler.add_job(
            _scheduled_morning_briefing_job,
            trigger=CronTrigger(
                hour=prefs.briefing_hour,
                minute=prefs.briefing_minute,
                timezone=tz,
            ),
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
        logger.info(
            "Scheduler started: morning briefing at %02d:%02d (%s)",
            prefs.briefing_hour,
            prefs.briefing_minute,
            prefs.timezone,
        )

    yield

    if scheduler.running:
        scheduler.shutdown(wait=False)


def create_app() -> FastAPI:
    app = FastAPI(
        title="Nomi Personal AI Assistant Server",
        version="0.1.0",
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
    app.include_router(stream.router)
    app.include_router(briefings.router)
    app.include_router(memories.router)
    app.include_router(calendar.router)
    app.include_router(emails.router)
    app.include_router(sms.router)
    app.include_router(location.router)
    app.include_router(settings.router)
    return app


app = create_app()
