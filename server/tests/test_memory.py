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


@pytest.mark.asyncio
async def test_memory_folders_titles_categories_and_safe_delete(client: AsyncClient) -> None:
    # Create custom folder
    f_res = await client.post("/api/memories/folders", json={"name": "关于电池", "icon": "folder"})
    assert f_res.status_code == 201
    folder = f_res.json()
    assert folder["name"] == "关于电池"
    assert folder["item_count"] == 0

    # Duplicate folder name should return 409
    dup_res = await client.post("/api/memories/folders", json={"name": "关于电池"})
    assert dup_res.status_code == 409

    # Create memory with title inside custom folder and with new preset category 'health'
    m1_res = await client.post(
        "/api/memories",
        json={
            "category": "fact",
            "folder_id": folder["id"],
            "title": "iPhone 电池保养习惯",
            "content": "充电上限设为 80%，避免高温边充边玩。",
            "importance": 4,
        },
    )
    assert m1_res.status_code == 201
    m1 = m1_res.json()
    assert m1["title"] == "iPhone 电池保养习惯"
    assert m1["folder_id"] == folder["id"]
    assert m1["folder_name"] == "关于电池"

    m2_res = await client.post(
        "/api/memories",
        json={
            "category": "health",
            "title": "sleep",
            "content": "## 睡眠基线\n\n- 近期平均每晚 7 小时 30 分",
            "importance": 5,
        },
    )
    assert m2_res.status_code == 201
    m2 = m2_res.json()
    assert m2["category"] == "health"
    assert m2["title"] == "sleep"

    # Folder item_count should now be 1
    folders_list = (await client.get("/api/memories/folders")).json()
    assert any(f["id"] == folder["id"] and f["item_count"] == 1 for f in folders_list)

    # Rename folder
    ren_res = await client.patch(f"/api/memories/folders/{folder['id']}", json={"name": "设备与电池"})
    assert ren_res.status_code == 200
    assert ren_res.json()["name"] == "设备与电池"

    # Search by title
    q_res = await client.get("/api/memories", params={"q": "电池保养"})
    assert q_res.status_code == 200
    assert any(item["id"] == m1["id"] for item in q_res.json())

    # Move memory out of custom folder to 'work' preset via clear_folder
    move_res = await client.patch(
        f"/api/memories/{m1['id']}",
        json={"category": "work", "clear_folder": True, "title": "设备维护规则"},
    )
    assert move_res.status_code == 200
    assert move_res.json()["folder_id"] is None
    assert move_res.json()["category"] == "work"
    assert move_res.json()["title"] == "设备维护规则"

    # Move it back to custom folder, then delete folder -> memory must survive with folder_id=None
    await client.patch(f"/api/memories/{m1['id']}", json={"folder_id": folder["id"]})
    del_f = await client.delete(f"/api/memories/folders/{folder['id']}")
    assert del_f.status_code == 204

    remaining = (await client.get("/api/memories")).json()
    preserved = [m for m in remaining if m["id"] == m1["id"]]
    assert len(preserved) == 1
    assert preserved[0]["folder_id"] is None
