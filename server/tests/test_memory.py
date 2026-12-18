import pytest
from httpx import AsyncClient


@pytest.mark.asyncio
async def test_memory_crud_and_fts_search(client: AsyncClient) -> None:
    r1 = await client.post(
        "/api/memories",
        json={
            "category": "project",
            "content": "正在开发开源个人 AI 助理项目 Nomi，支持 iOS 和 macOS",
            "importance": 5,
        },
    )
    assert r1.status_code == 201
    mem1 = r1.json()

    r2 = await client.post(
        "/api/memories",
        json={
            "category": "preference",
            "content": "每天早上 8 点喜欢喝手冲咖啡并阅读晨间简报",
            "importance": 4,
        },
    )
    assert r2.status_code == 201

    # Search with FTS5 / hybrid
    search_res = await client.get("/api/memories", params={"q": "Nomi"})
    assert search_res.status_code == 200
    results = search_res.json()
    assert len(results) >= 1
    assert results[0]["id"] == mem1["id"]

    # Update memory
    patch_res = await client.patch(
        f"/api/memories/{mem1['id']}",
        json={"importance": 4, "content": "Nomi 是一款温暖极简风格的个人 AI 助理"},
    )
    assert patch_res.status_code == 200
    assert "温暖极简" in patch_res.json()["content"]

    # Delete memory (soft delete)
    del_res = await client.delete(f"/api/memories/{mem1['id']}")
    assert del_res.status_code == 204

    list_res = await client.get("/api/memories")
    assert all(m["id"] != mem1["id"] for m in list_res.json())
