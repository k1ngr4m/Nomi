"""Safe importer for local (.md/.zip) and remote (GitHub / skills.sh / ClawHub / raw URL) skills.

Security guarantees:
- Strict file size and entry count caps to prevent zip bombs.
- Strict Zip Slip / path traversal checks.
- Whitelisted text extensions only for references/; scripts/ are NEVER extracted or executed,
  only detected and reported transparently to the user.
- SSRF-protected outbound HTTP via `safe_http_get`.
"""

from __future__ import annotations

import io
import json
import logging
import posixpath
import re
import zipfile
from pathlib import Path
from typing import Any
from urllib.parse import urlparse

from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.db.models import UserSkill
from app.schemas import SkillImportPreview, SkillReferenceFile, UserSkillOut
from app.services.skill_service import (
    MAX_SKILL_MD_CHARS,
    ensure_official_skills_synced,
    normalize_category,
    normalize_slug,
    parse_skill_markdown,
    sanitize_tools,
    skill_to_out,
)
from app.tools.builtin_tools import safe_http_get

logger = logging.getLogger(__name__)

MAX_MD_UPLOAD_BYTES = 64 * 1024
MAX_ZIP_UPLOAD_BYTES = 5 * 1024 * 1024
MAX_ZIP_ENTRIES = 30
MAX_TOTAL_TEXT_CHARS = 256 * 1024
ALLOWED_REFERENCE_EXTS = {".md", ".txt", ".json", ".yaml", ".yml", ".csv"}
SCRIPT_EXTS = {".py", ".sh", ".bash", ".zsh", ".js", ".ts", ".mjs", ".rb", ".pl", ".ps1", ".bat", ".exe"}

_GITHUB_TREE_RE = re.compile(
    r"^/([^/]+)/([^/]+?)(?:\.git)?(?:/(?:tree|blob)/([^/]+)(?:/(.*))?)?/?$"
)
_SHORTHAND_RE = re.compile(r"^([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+)(?:/(.+))?$")


def _safe_zip_member_path(name: str) -> str | None:
    normalized = name.replace("\\", "/")
    if normalized.startswith("/") or normalized.startswith("~"):
        return None
    cleaned = posixpath.normpath(normalized)
    if cleaned in (".", "") or cleaned.startswith("../") or "/../" in cleaned:
        return None
    if cleaned.startswith("__MACOSX/") or "/.DS_Store" in cleaned or cleaned == ".DS_Store":
        return None
    return cleaned


def _strip_common_root(paths: list[str]) -> str:
    top_segments = {p.split("/", 1)[0] for p in paths if "/" in p}
    if len(top_segments) == 1 and all("/" in p for p in paths):
        return next(iter(top_segments)) + "/"
    return ""


async def _slug_exists_for_user(db: AsyncSession, user_id: str, slug: str) -> bool:
    await ensure_official_skills_synced(db, user_id)
    res = await db.execute(
        select(UserSkill.id).where(UserSkill.user_id == user_id, UserSkill.slug == slug)
    )
    return res.scalar_one_or_none() is not None


async def parse_uploaded_skill_file(
    db: AsyncSession,
    *,
    user_id: str,
    filename: str,
    raw_bytes: bytes,
    source_type: str = "custom",
    source_url: str = "",
) -> SkillImportPreview:
    lower_name = (filename or "").lower().strip()
    if lower_name.endswith(".zip"):
        return await _parse_skill_zip_bytes(
            db,
            user_id=user_id,
            filename=filename,
            raw_bytes=raw_bytes,
            source_type=source_type,
            source_url=source_url,
        )

    if lower_name.endswith((".md", ".markdown", ".txt")):
        if len(raw_bytes) > MAX_MD_UPLOAD_BYTES:
            raise ValueError("Markdown 技能文件不能超过 64 KB")
        text = raw_bytes.decode("utf-8", errors="replace")
        fallback_slug = Path(filename).stem
        if fallback_slug.lower() == "skill":
            fallback_slug = "imported-skill"
        parsed = parse_skill_markdown(text, fallback_slug=fallback_slug)
        exists = await _slug_exists_for_user(db, user_id, parsed["slug"])
        warnings: list[str] = []
        if exists:
            warnings.append(f"你已有同名技能 `{parsed['slug']}`，确认安装时可选择覆盖或重命名。")
        return SkillImportPreview(
            slug=parsed["slug"],
            display_name=parsed["display_name"],
            description=parsed["description"],
            icon=parsed["icon"],
            category=parsed["category"],
            instructions_md=parsed["instructions_md"],
            references=[],
            tools=parsed["tools"],
            source_type="community" if source_type == "community" else "custom",
            source_url=source_url,
            author=parsed["author"] or ("社区导入" if source_type == "community" else "本地导入"),
            version=parsed["version"],
            has_unsupported_scripts=False,
            unsupported_scripts=[],
            warnings=warnings,
            already_exists=exists,
        )

    raise ValueError("仅支持导入 .md 或 .zip 格式的技能文件")


async def _parse_skill_zip_bytes(
    db: AsyncSession,
    *,
    user_id: str,
    filename: str,
    raw_bytes: bytes,
    source_type: str,
    source_url: str,
) -> SkillImportPreview:
    if len(raw_bytes) > MAX_ZIP_UPLOAD_BYTES:
        raise ValueError("技能压缩包不能超过 5 MB")

    try:
        zf = zipfile.ZipFile(io.BytesIO(raw_bytes))
    except zipfile.BadZipFile as exc:
        raise ValueError("无法解压该 .zip 文件，请确认压缩包完整有效") from exc

    with zf:
        infos = [info for info in zf.infolist() if not info.is_dir()]
        if len(infos) > MAX_ZIP_ENTRIES * 3:
            raise ValueError(f"压缩包内文件数过多，请只打包单个技能目录（上限 {MAX_ZIP_ENTRIES} 个有效文件）")

        safe_entries: list[tuple[str, zipfile.ZipInfo]] = []
        for info in infos:
            # Skip symlinks (Unix mode 0120000)
            if (info.external_attr >> 16) & 0o170000 == 0o120000:
                continue
            safe_path = _safe_zip_member_path(info.filename)
            if safe_path is None:
                continue
            safe_entries.append((safe_path, info))

        if not safe_entries:
            raise ValueError("压缩包内未找到有效文件")

        prefix = _strip_common_root([p for p, _ in safe_entries])
        rel_entries = [(p[len(prefix) :] if prefix else p, info) for p, info in safe_entries]

        skill_md_entry: tuple[str, zipfile.ZipInfo] | None = None
        for rel, info in rel_entries:
            if rel.lower() == "skill.md":
                skill_md_entry = (rel, info)
                break
        if skill_md_entry is None:
            for rel, info in rel_entries:
                if rel.lower().endswith("/skill.md"):
                    skill_md_entry = (rel, info)
                    break
        if skill_md_entry is None:
            # Fallback: any single top-level .md file
            md_candidates = [(rel, info) for rel, info in rel_entries if rel.lower().endswith(".md") and "/" not in rel]
            if md_candidates:
                skill_md_entry = md_candidates[0]

        if skill_md_entry is None:
            raise ValueError("压缩包内未找到 SKILL.md 文件")

        skill_md_path, skill_md_info = skill_md_entry
        skill_base_dir = posixpath.dirname(skill_md_path)
        if skill_md_info.file_size > MAX_MD_UPLOAD_BYTES:
            raise ValueError("SKILL.md 体积超过 64 KB 上限")

        skill_md_text = zf.read(skill_md_info).decode("utf-8", errors="replace")
        fallback_slug = (
            Path(skill_base_dir).name
            if skill_base_dir
            else (prefix.rstrip("/") or Path(filename).stem)
        )
        parsed = parse_skill_markdown(skill_md_text, fallback_slug=fallback_slug)

        references: list[SkillReferenceFile] = []
        unsupported_scripts: list[str] = []
        total_chars = len(parsed["instructions_md"])

        for rel, info in rel_entries:
            if rel == skill_md_path:
                continue
            if skill_base_dir:
                if not rel.startswith(skill_base_dir + "/"):
                    continue
                sub_rel = rel[len(skill_base_dir) + 1 :]
            else:
                sub_rel = rel

            lower_sub = sub_rel.lower()
            ext = Path(sub_rel).suffix.lower()

            if lower_sub.startswith("scripts/") or ext in SCRIPT_EXTS:
                unsupported_scripts.append(sub_rel)
                continue

            if ext in ALLOWED_REFERENCE_EXTS and len(references) < 10:
                if info.file_size > MAX_MD_UPLOAD_BYTES:
                    continue
                ref_text = zf.read(info).decode("utf-8", errors="replace")
                if total_chars + len(ref_text) > MAX_TOTAL_TEXT_CHARS:
                    continue
                total_chars += len(ref_text)
                references.append(SkillReferenceFile(name=sub_rel[:160], content=ref_text[:32000]))

    exists = await _slug_exists_for_user(db, user_id, parsed["slug"])
    warnings: list[str] = []
    if unsupported_scripts:
        warnings.append(
            f"检测到 {len(unsupported_scripts)} 个外部脚本文件，出于安全考虑阶段一仅加载指令与参考文档，不会执行这些脚本。"
        )
    if exists:
        warnings.append(f"你已有同名技能 `{parsed['slug']}`，确认安装时可选择覆盖。")

    return SkillImportPreview(
        slug=parsed["slug"],
        display_name=parsed["display_name"],
        description=parsed["description"],
        icon=parsed["icon"],
        category=parsed["category"],
        instructions_md=parsed["instructions_md"],
        references=references,
        tools=parsed["tools"],
        source_type="community" if source_type == "community" else "custom",
        source_url=source_url,
        author=parsed["author"] or ("社区导入" if source_type == "community" else "本地导入"),
        version=parsed["version"],
        has_unsupported_scripts=bool(unsupported_scripts),
        unsupported_scripts=unsupported_scripts[:20],
        warnings=warnings,
        already_exists=exists,
    )


async def _fetch_github_directory_skill(
    db: AsyncSession,
    *,
    user_id: str,
    owner: str,
    repo: str,
    branch: str | None,
    subpath: str,
    original_url: str,
) -> SkillImportPreview:
    """Resolve a GitHub repo/directory into a SkillImportPreview via GitHub API / raw fallback."""
    branches_to_try = [branch] if branch else ["main", "master"]
    clean_sub = subpath.strip("/")
    candidate_paths: list[str] = []
    if clean_sub.lower().endswith(".md"):
        candidate_paths.append(clean_sub)
    elif clean_sub:
        candidate_paths.extend(
            [
                f"{clean_sub}/SKILL.md",
                f"skills/{clean_sub}/SKILL.md",
            ]
        )
    else:
        candidate_paths.append("SKILL.md")

    skill_md_text: str | None = None
    matched_branch = branches_to_try[0]
    matched_dir = clean_sub
    resolved_raw_url = ""

    for br in branches_to_try:
        for rel_path in candidate_paths:
            raw_url = f"https://raw.githubusercontent.com/{owner}/{repo}/{br}/{rel_path}"
            try:
                _, _, body = await safe_http_get(raw_url, max_bytes=MAX_MD_UPLOAD_BYTES)
                skill_md_text = body.decode("utf-8", errors="replace")
                matched_branch = br
                matched_dir = posixpath.dirname(rel_path)
                resolved_raw_url = raw_url
                break
            except Exception:
                continue
        if skill_md_text is not None:
            break

    if skill_md_text is None:
        raise ValueError(
            f"未能在 GitHub 仓库 {owner}/{repo} 中找到 SKILL.md，请检查链接路径是否包含具体技能目录。"
        )

    fallback_slug = Path(matched_dir).name if matched_dir else repo
    parsed = parse_skill_markdown(skill_md_text, fallback_slug=fallback_slug)

    references: list[SkillReferenceFile] = []
    unsupported_scripts: list[str] = []

    # Best-effort GitHub Contents API check for references/ and scripts/
    dir_api_url = (
        f"https://api.github.com/repos/{owner}/{repo}/contents/{matched_dir}?ref={matched_branch}"
        if matched_dir
        else f"https://api.github.com/repos/{owner}/{repo}/contents?ref={matched_branch}"
    )
    try:
        _, _, api_body = await safe_http_get(
            dir_api_url,
            max_bytes=512 * 1024,
            headers={"Accept": "application/vnd.github+json"},
        )
        entries = json.loads(api_body.decode("utf-8", errors="replace"))
        if isinstance(entries, list):
            for entry in entries:
                if not isinstance(entry, dict):
                    continue
                ename = str(entry.get("name") or "")
                etype = str(entry.get("type") or "")
                epath = str(entry.get("path") or "")
                if etype == "dir" and ename.lower() == "scripts":
                    try:
                        sc_url = f"https://api.github.com/repos/{owner}/{repo}/contents/{epath}?ref={matched_branch}"
                        _, _, sc_body = await safe_http_get(
                            sc_url,
                            max_bytes=256 * 1024,
                            headers={"Accept": "application/vnd.github+json"},
                        )
                        sc_items = json.loads(sc_body.decode("utf-8", errors="replace"))
                        if isinstance(sc_items, list):
                            for sc in sc_items:
                                if isinstance(sc, dict) and sc.get("name"):
                                    unsupported_scripts.append(f"scripts/{sc['name']}")
                    except Exception:
                        unsupported_scripts.append("scripts/*")
                elif etype == "dir" and ename.lower() == "references":
                    try:
                        ref_url = f"https://api.github.com/repos/{owner}/{repo}/contents/{epath}?ref={matched_branch}"
                        _, _, ref_body = await safe_http_get(
                            ref_url,
                            max_bytes=256 * 1024,
                            headers={"Accept": "application/vnd.github+json"},
                        )
                        ref_items = json.loads(ref_body.decode("utf-8", errors="replace"))
                        if isinstance(ref_items, list):
                            for rf in ref_items[:8]:
                                if not isinstance(rf, dict) or rf.get("type") != "file":
                                    continue
                                rname = str(rf.get("name") or "")
                                dl_url = str(rf.get("download_url") or "")
                                if Path(rname).suffix.lower() in ALLOWED_REFERENCE_EXTS and dl_url:
                                    try:
                                        _, _, rbytes = await safe_http_get(dl_url, max_bytes=MAX_MD_UPLOAD_BYTES)
                                        references.append(
                                            SkillReferenceFile(
                                                name=f"references/{rname}"[:160],
                                                content=rbytes.decode("utf-8", errors="replace")[:32000],
                                            )
                                        )
                                    except Exception:
                                        continue
                    except Exception:
                        pass
    except Exception as exc:
        logger.debug("Optional GitHub contents API inspection skipped: %s", exc)

    exists = await _slug_exists_for_user(db, user_id, parsed["slug"])
    warnings: list[str] = []
    if unsupported_scripts:
        warnings.append(
            f"检测到 {len(unsupported_scripts)} 个外部脚本文件，阶段一仅加载指令与参考文档，不会执行外部脚本。"
        )
    if exists:
        warnings.append(f"你已有同名技能 `{parsed['slug']}`，确认安装时可选择覆盖。")

    return SkillImportPreview(
        slug=parsed["slug"],
        display_name=parsed["display_name"],
        description=parsed["description"],
        icon=parsed["icon"],
        category=parsed["category"],
        instructions_md=parsed["instructions_md"],
        references=references,
        tools=parsed["tools"],
        source_type="community",
        source_url=original_url or resolved_raw_url,
        author=parsed["author"] or owner,
        version=parsed["version"],
        has_unsupported_scripts=bool(unsupported_scripts),
        unsupported_scripts=unsupported_scripts[:20],
        warnings=warnings,
        already_exists=exists,
    )


async def parse_skill_from_url(
    db: AsyncSession,
    *,
    user_id: str,
    raw_url: str,
) -> SkillImportPreview:
    """Resolve a GitHub URL, skills.sh / ClawHub identifier, raw SKILL.md URL, or .zip URL."""
    cleaned = (raw_url or "").strip()
    if not cleaned:
        raise ValueError("请输入有效的技能链接或仓库标识")

    # 1. Support shorthand `owner/repo` or `owner/repo/skill-name` (skills.sh / GitHub CLI style)
    if "://" not in cleaned:
        shorthand = _SHORTHAND_RE.match(cleaned)
        if shorthand:
            owner, repo, sub = shorthand.group(1), shorthand.group(2), shorthand.group(3) or ""
            return await _fetch_github_directory_skill(
                db,
                user_id=user_id,
                owner=owner,
                repo=repo,
                branch=None,
                subpath=sub,
                original_url=f"https://github.com/{owner}/{repo}" + (f"/tree/main/{sub}" if sub else ""),
            )
        cleaned = "https://" + cleaned

    parsed_url = urlparse(cleaned)
    host = (parsed_url.hostname or "").lower()

    # 2. skills.sh URL: https://skills.sh/<owner>/<repo>/<skill>
    if host in ("skills.sh", "www.skills.sh"):
        parts = [p for p in parsed_url.path.split("/") if p]
        if len(parts) >= 2:
            owner, repo = parts[0], parts[1]
            sub = "/".join(parts[2:]) if len(parts) > 2 else ""
            return await _fetch_github_directory_skill(
                db,
                user_id=user_id,
                owner=owner,
                repo=repo,
                branch=None,
                subpath=sub,
                original_url=cleaned,
            )

    # 3. GitHub repo / tree / blob URL
    if host in ("github.com", "www.github.com"):
        m = _GITHUB_TREE_RE.match(parsed_url.path)
        if m:
            owner, repo, branch, subpath = m.group(1), m.group(2), m.group(3), m.group(4) or ""
            return await _fetch_github_directory_skill(
                db,
                user_id=user_id,
                owner=owner,
                repo=repo,
                branch=branch,
                subpath=subpath,
                original_url=cleaned,
            )

    # 4. Direct URL (.zip or raw SKILL.md / markdown)
    final_url, content_type, body = await safe_http_get(
        cleaned, max_bytes=MAX_ZIP_UPLOAD_BYTES
    )
    lower_path = urlparse(final_url).path.lower()
    if lower_path.endswith(".zip") or "zip" in content_type.lower():
        return await parse_uploaded_skill_file(
            db,
            user_id=user_id,
            filename=Path(lower_path).name or "community-skill.zip",
            raw_bytes=body,
            source_type="community",
            source_url=final_url,
        )

    filename = Path(urlparse(final_url).path).name or "SKILL.md"
    if not filename.lower().endswith((".md", ".markdown", ".txt")):
        filename = "SKILL.md"
    return await parse_uploaded_skill_file(
        db,
        user_id=user_id,
        filename=filename,
        raw_bytes=body,
        source_type="community",
        source_url=final_url,
    )


async def install_imported_skill(
    db: AsyncSession,
    *,
    user_id: str,
    preview: SkillImportPreview,
    overwrite: bool = False,
) -> UserSkillOut:
    await ensure_official_skills_synced(db, user_id)
    slug = normalize_slug(preview.slug)
    res = await db.execute(
        select(UserSkill).where(UserSkill.user_id == user_id, UserSkill.slug == slug)
    )
    existing = res.scalar_one_or_none()
    if existing is not None:
        if existing.source_type == "official":
            raise ValueError(f"技能标识 `{slug}` 为官方内置技能占用，请修改技能标识后再安装。")
        if not overwrite:
            raise ValueError(f"已存在同名技能 `{slug}`，请勾选覆盖更新后再确认安装。")

    refs_json = json.dumps([r.model_dump() for r in preview.references], ensure_ascii=False)
    tools_json = json.dumps(sanitize_tools(preview.tools), ensure_ascii=False)
    meta_json = json.dumps(
        {
            "author": preview.author or ("社区导入" if preview.source_type == "community" else "本地导入"),
            "version": preview.version or "1.0.0",
        },
        ensure_ascii=False,
    )
    scripts_json = json.dumps(preview.unsupported_scripts[:20], ensure_ascii=False)
    instructions = (preview.instructions_md or "").strip()[:MAX_SKILL_MD_CHARS]
    if not instructions:
        raise ValueError("技能正文不能为空")

    if existing is not None:
        existing.display_name = preview.display_name.strip()[:100]
        existing.description = preview.description.strip()[:2000]
        existing.icon = preview.icon.strip()[:48] or "wand.and.stars"
        existing.category = normalize_category(preview.category)
        existing.source_type = "community" if preview.source_type == "community" else "custom"
        existing.source_url = preview.source_url or ""
        existing.source_meta_json = meta_json
        existing.instructions_md = instructions
        existing.references_json = refs_json
        existing.tools_json = tools_json
        existing.has_unsupported_scripts = bool(preview.has_unsupported_scripts)
        existing.unsupported_scripts_json = scripts_json
        existing.is_enabled = True
        await db.commit()
        await db.refresh(existing)
        return skill_to_out(existing)

    row = UserSkill(
        user_id=user_id,
        slug=slug,
        display_name=preview.display_name.strip()[:100],
        description=preview.description.strip()[:2000],
        icon=preview.icon.strip()[:48] or "wand.and.stars",
        category=normalize_category(preview.category),
        source_type="community" if preview.source_type == "community" else "custom",
        source_url=preview.source_url or "",
        source_meta_json=meta_json,
        instructions_md=instructions,
        references_json=refs_json,
        tools_json=tools_json,
        has_unsupported_scripts=bool(preview.has_unsupported_scripts),
        unsupported_scripts_json=scripts_json,
        is_enabled=True,
    )
    db.add(row)
    await db.commit()
    await db.refresh(row)
    return skill_to_out(row)
