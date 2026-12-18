import os
from collections.abc import AsyncGenerator
from pathlib import Path

import pytest
from httpx import ASGITransport, AsyncClient

os.environ["NOMI_ACCESS_TOKEN"] = "test-secret-token"
os.environ["NOMI_ENABLE_SCHEDULER"] = "false"

from app.config import get_settings  # noqa: E402
from app.db.database import init_db  # noqa: E402
from app.main import create_app  # noqa: E402


@pytest.fixture
async def client(tmp_path: Path) -> AsyncGenerator[AsyncClient, None]:
    db_file = tmp_path / "test_nomi.db"
    os.environ["NOMI_DATABASE_URL"] = f"sqlite+aiosqlite:///{db_file}"
    get_settings.cache_clear()

    await init_db(os.environ["NOMI_DATABASE_URL"])
    app = create_app()
    transport = ASGITransport(app=app)
    async with AsyncClient(
        transport=transport,
        base_url="http://testserver",
        headers={"Authorization": "Bearer test-secret-token"},
    ) as ac:
        yield ac
