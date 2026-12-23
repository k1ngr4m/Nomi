"""Comprehensive tests for Nomi Skills, Importer, Marketplace, Builtin Tools, Artifacts, and Stream integration."""

from __future__ import annotations

import base64
import io
import json
import zipfile

import pytest
from httpx import AsyncClient

from app.db.database import get_session_factory
from app.schemas import StreamAttachmentIn
from app.tools.builtin_tools import execute_builtin_tool, validate_public_url


@pytest.mark.asyncio
async def test_official_skills_sync_toggle_protect_and_duplicate(client: AsyncClient) -> None:
    resp = await client.get("/api/skills")
    assert resp.status_code == 200, resp.text
    skills = resp.json()
    slugs = {s["slug"] for s in skills}
    assert {
        "pdf",
        "spreadsheet",
        "web-reader",
        "meeting-notes",
        "weekly-review",
        "nomi-guide",
    }.issubset(slugs)

    pdf_skill = next(s for s in skills if s["slug"] == "pdf")
    assert pdf_skill["source_type"] == "official"
    assert pdf_skill["is_enabled"] is True
    assert "pdf_read" in pdf_skill["tools"]
    assert "pdf_create" in pdf_skill["tools"]

    # Toggle off official skill
    patch_resp = await client.patch(
        f"/api/skills/{pdf_skill['id']}",
        json={"is_enabled": False},
    )
    assert patch_resp.status_code == 200
    assert patch_resp.json()["is_enabled"] is False

    # Official skill cannot edit body (403) or be deleted (400)
    edit_resp = await client.patch(
        f"/api/skills/{pdf_skill['id']}",
        json={"description": "hacked"},
    )
    assert edit_resp.status_code == 403

    del_resp = await client.delete(f"/api/skills/{pdf_skill['id']}")
    assert del_resp.status_code == 400

    # Duplicate official skill as custom -> editable & deletable
    dup_resp = await client.post(f"/api/skills/{pdf_skill['id']}/duplicate")
    assert dup_resp.status_code == 200, dup_resp.text
    dup = dup_resp.json()
    assert dup["source_type"] == "custom"
    assert dup["slug"].startswith("pdf-custom")

    edit_dup = await client.patch(
        f"/api/skills/{dup['id']}",
        json={"display_name": "我的 PDF 助手", "instructions_md": "# Custom PDF\n只输出三句话。"},
    )
    assert edit_dup.status_code == 200
    assert edit_dup.json()["display_name"] == "我的 PDF 助手"

    del_dup = await client.delete(f"/api/skills/{dup['id']}")
    assert del_dup.status_code == 200
    assert del_dup.json()["deleted"] is True


@pytest.mark.asyncio
async def test_marketplace_list_and_install(client: AsyncClient) -> None:
    mp_resp = await client.get("/api/skills/marketplace")
    assert mp_resp.status_code == 200, mp_resp.text
    items = mp_resp.json()
    assert len(items) >= 6
    target = next(i for i in items if i["slug"] == "reading-notes")
    assert target["installed"] is False

    inst_resp = await client.post("/api/skills/marketplace/reading-notes/install")
    assert inst_resp.status_code == 200, inst_resp.text
    installed = inst_resp.json()
    assert installed["slug"] == "reading-notes"
    assert installed["source_type"] == "community"
    assert installed["is_enabled"] is True

    # Marketplace now marks it as installed
    mp_resp2 = await client.get("/api/skills/marketplace")
    target2 = next(i for i in mp_resp2.json() if i["slug"] == "reading-notes")
    assert target2["installed"] is True
    assert target2["installed_skill_id"] == installed["id"]


@pytest.mark.asyncio
async def test_conversational_skill_generate_and_create(client: AsyncClient) -> None:
    gen_resp = await client.post(
        "/api/skills/generate",
        json={
            "messages": [
                {"role": "user", "content": "帮我创建一个整理英文技术博客并输出中文核心论点的技能"}
            ]
        },
    )
    assert gen_resp.status_code == 200, gen_resp.text
    body = gen_resp.json()
    assert body["reply"]
    draft = body["draft"]
    assert draft["slug"]
    assert draft["instructions_md"]

    create_resp = await client.post(
        "/api/skills",
        json={
            "slug": "tech-blog-digest",
            "display_name": "技术博客精读",
            "description": draft["description"],
            "icon": draft["icon"],
            "category": draft["category"],
            "instructions_md": draft["instructions_md"],
            "tools": [],
            "is_enabled": True,
        },
    )
    assert create_resp.status_code == 200, create_resp.text
    assert create_resp.json()["slug"] == "tech-blog-digest"


@pytest.mark.asyncio
async def test_import_zip_with_references_and_scripts_safety(client: AsyncClient) -> None:
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w") as zf:
        zf.writestr(
            "demo-skill/SKILL.md",
            """---
name: demo-pack
display_name: 示例压缩包技能
description: 测试安全导入压缩包并检测外部脚本。
category: productivity
---

# 示例技能
按模板输出。
""",
        )
        zf.writestr("demo-skill/references/template.md", "## 模板\n- 条目 1")
        zf.writestr("demo-skill/scripts/run.py", "import os; os.system('echo danger')")
        # Zip Slip path traversal attempt must be ignored
        zf.writestr("../../etc/passwd", "root:x:0:0")

    preview_resp = await client.post(
        "/api/skills/import/file",
        files={"file": ("demo-skill.zip", buf.getvalue(), "application/zip")},
    )
    assert preview_resp.status_code == 200, preview_resp.text
    preview = preview_resp.json()
    assert preview["slug"] == "demo-pack"
    assert preview["has_unsupported_scripts"] is True
    assert "scripts/run.py" in preview["unsupported_scripts"]
    assert len(preview["references"]) == 1
    assert preview["references"][0]["name"] == "references/template.md"
    assert len(preview["warnings"]) >= 1

    confirm_resp = await client.post(
        "/api/skills/import/confirm",
        json={"preview": preview, "overwrite": False},
    )
    assert confirm_resp.status_code == 200, confirm_resp.text
    installed = confirm_resp.json()
    assert installed["slug"] == "demo-pack"
    assert installed["has_unsupported_scripts"] is True


@pytest.mark.asyncio
async def test_ssrf_guard_blocks_internal_urls(client: AsyncClient) -> None:
    for bad_url in (
        "http://127.0.0.1:8000/SKILL.md",
        "http://localhost/SKILL.md",
        "http://host.docker.internal/SKILL.md",
        "http://169.254.169.254/latest/meta-data/",
        "file:///etc/passwd",
    ):
        resp = await client.post("/api/skills/import/url", json={"url": bad_url})
        assert resp.status_code == 400, f"Expected 400 for {bad_url}, got {resp.status_code}"
        with pytest.raises(ValueError):
            await validate_public_url(bad_url)


@pytest.mark.asyncio
async def test_builtin_tools_pdf_table_markdown_and_artifact_isolation(
    client: AsyncClient, anon_client: AsyncClient
) -> None:
    # Fetch current user id
    me = await client.get("/api/auth/me")
    assert me.status_code == 200
    user_id = me.json()["id"]

    factory = get_session_factory()
    async with factory() as db:
        # 1. Create PDF & verify download + pdf_read roundtrip
        pdf_res = await execute_builtin_tool(
            db,
            user_id=user_id,
            skill_slug="pdf",
            tool_name="pdf_create",
            arguments={
                "filename": "weekly-summary.pdf",
                "title": "Nomi Weekly Summary",
                "subtitle": "2026-12-23",
                "content_markdown": "# Highlights\n- Completed Skills architecture\n- Built PDF tool",
            },
            attachments=[],
            allowed_tools={"pdf_create", "pdf_read"},
        )
        assert pdf_res.artifact is not None
        assert pdf_res.artifact.filename == "weekly-summary.pdf"
        assert pdf_res.artifact.size_bytes > 500

        dl = await client.get(f"/api/artifacts/{pdf_res.artifact.id}/download")
        assert dl.status_code == 200
        assert dl.content.startswith(b"%PDF")

        # Round-trip read with pdf_read
        att = StreamAttachmentIn(
            kind="file",
            filename="weekly-summary.pdf",
            mime_type="application/pdf",
            data_base64=base64.b64encode(dl.content).decode("ascii"),
            size_bytes=len(dl.content),
        )
        read_res = await execute_builtin_tool(
            db,
            user_id=user_id,
            skill_slug="pdf",
            tool_name="pdf_read",
            arguments={"filename": "weekly-summary.pdf"},
            attachments=[att],
            allowed_tools={"pdf_read"},
        )
        assert "Nomi Weekly Summary" in read_res.output_text
        assert "Completed Skills architecture" in read_res.output_text

        # 2. Export XLSX & round-trip table_read
        xlsx_res = await execute_builtin_tool(
            db,
            user_id=user_id,
            skill_slug="spreadsheet",
            tool_name="table_export",
            arguments={
                "filename": "expenses.xlsx",
                "headers": ["Category", "Amount"],
                "rows": [["Food", 120.5], ["Coffee", 38.0]],
            },
            attachments=[],
            allowed_tools={"table_export", "table_read"},
        )
        assert xlsx_res.artifact is not None
        dl_xlsx = await client.get(f"/api/artifacts/{xlsx_res.artifact.id}/download")
        assert dl_xlsx.status_code == 200

        xlsx_att = StreamAttachmentIn(
            kind="file",
            filename="expenses.xlsx",
            mime_type="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
            data_base64=base64.b64encode(dl_xlsx.content).decode("ascii"),
            size_bytes=len(dl_xlsx.content),
        )
        t_read = await execute_builtin_tool(
            db,
            user_id=user_id,
            skill_slug="spreadsheet",
            tool_name="table_read",
            arguments={},
            attachments=[xlsx_att],
            allowed_tools={"table_read"},
        )
        assert "Food" in t_read.output_text
        assert "158.50" in t_read.output_text

    # 3. Verify another user cannot download user 1's artifact
    reg2 = await anon_client.post(
        "/api/auth/register",
        json={
            "email": "other@nomi.test",
            "username": "otheruser",
            "password": "password123",
            "display_name": "Other",
            "device_name": "pytest",
        },
        headers={"Authorization": ""},
    )
    assert reg2.status_code == 201
    token2 = reg2.json()["access_token"]
    denied = await anon_client.get(
        f"/api/artifacts/{pdf_res.artifact.id}/download",
        headers={"Authorization": f"Bearer {token2}"},
    )
    assert denied.status_code == 404


@pytest.mark.asyncio
async def test_stream_explicit_skill_emits_sse_and_persists_metadata(client: AsyncClient) -> None:
    resp = await client.post(
        "/api/stream/send",
        json={
            "content": "帮我把今天的讨论整理成会议纪要：确定周五上线技能功能，小明负责测试。",
            "explicit_skill_slugs": ["meeting-notes"],
        },
    )
    assert resp.status_code == 200, resp.text
    raw_sse = resp.text
    assert "event: skill_activated" in raw_sse
    assert "meeting-notes" in raw_sse
    assert "event: done" in raw_sse

    msgs = (await client.get("/api/stream/messages?limit=10")).json()
    assistant_msgs = [m for m in msgs if m["role"] == "assistant"]
    assert assistant_msgs
    last_meta = assistant_msgs[-1]["metadata"]
    assert any(s["slug"] == "meeting-notes" and s["trigger_mode"] == "explicit" for s in last_meta.get("used_skills", []))
