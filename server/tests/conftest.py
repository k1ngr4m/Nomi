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
async def anon_client(tmp_path: Path) -> AsyncGenerator[AsyncClient, None]:
    db_file = tmp_path / "test_nomi.db"
    os.environ["NOMI_DATABASE_URL"] = f"sqlite+aiosqlite:///{db_file}"
    get_settings.cache_clear()

    await init_db(os.environ["NOMI_DATABASE_URL"])
    app = create_app()
    transport = ASGITransport(app=app)
    async with AsyncClient(transport=transport, base_url="http://testserver") as ac:
        yield ac


@pytest.fixture
async def client(anon_client: AsyncClient) -> AsyncGenerator[AsyncClient, None]:
    reg = await anon_client.post(
        "/api/auth/register",
        json={
            "email": "admin@nomi.test",
            "username": "admin",
            "password": "password123",
            "display_name": "Admin",
            "device_name": "pytest",
        },
    )
    assert reg.status_code == 201, reg.text
    token = reg.json()["access_token"]
    anon_client.headers["Authorization"] = f"Bearer {token}"
    yield anon_client
