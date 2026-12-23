"""Whitelisted, SSRF-safe built-in tools for Nomi official & user skills.

Security guarantees:
- Only explicitly allowlisted tool names can be invoked.
- Outbound HTTP requests (web_fetch & URL skill import) resolve DNS and reject
  all loopback, private, link-local, multicast, reserved, and container host IPs.
- File creation uses safe pure-Python generators (reportlab, openpyxl, csv, UTF-8 text)
  and stores outputs under per-user isolated artifact storage.
"""

from __future__ import annotations

import asyncio
import base64
import csv
import io
import ipaddress
import json
import logging
import re
import socket
from dataclasses import dataclass
from pathlib import Path
from typing import Any
from urllib.parse import urljoin, urlparse

import httpx
from bs4 import BeautifulSoup
from openpyxl import Workbook, load_workbook
from openpyxl.styles import Alignment, Font, PatternFill
from pypdf import PdfReader
from reportlab.lib import colors
from reportlab.lib.pagesizes import A4
from reportlab.lib.styles import ParagraphStyle, getSampleStyleSheet
from reportlab.lib.units import mm
from reportlab.pdfbase import pdfmetrics
from reportlab.pdfbase.cidfonts import UnicodeCIDFont
from reportlab.platypus import HRFlowable, Paragraph, SimpleDocTemplate, Spacer
from sqlalchemy.ext.asyncio import AsyncSession

from app.schemas import GeneratedArtifactOut, StreamAttachmentIn
from app.tools.artifact_service import artifact_to_out, sanitize_filename, save_artifact

logger = logging.getLogger(__name__)

BUILTIN_TOOL_LABELS: dict[str, str] = {
    "pdf_read": "PDF 读取",
    "pdf_create": "PDF 生成",
    "table_read": "表格解析",
    "table_export": "表格导出",
    "web_fetch": "网页正文读取",
    "file_save_markdown": "Markdown 导出",
}

ALLOWED_BUILTIN_TOOLS: frozenset[str] = frozenset(BUILTIN_TOOL_LABELS.keys())

BUILTIN_TOOL_SCHEMAS: dict[str, dict[str, Any]] = {
    "pdf_read": {
        "name": "pdf_read",
        "description": "读取用户本轮上传的 PDF 附件，返回逐页文本和页数。",
        "parameters": {
            "filename": "可选，指定要读取的 PDF 文件名；不填则读取第一个 PDF 附件",
            "max_pages": "可选整数，最多读取页数，默认 30",
        },
    },
    "pdf_create": {
        "name": "pdf_create",
        "description": "生成排版整洁的可下载中文/英文 PDF 文件（支持标题、段落、要点列表）。",
        "parameters": {
            "filename": "文件名，例如 report.pdf",
            "title": "PDF 封面/顶部大标题",
            "subtitle": "可选副标题或日期说明",
            "content_markdown": "正文内容（支持 # / ## 标题、- 列表项与普通段落）",
        },
    },
    "table_read": {
        "name": "table_read",
        "description": "解析用户本轮上传的 CSV 或 Excel (.xlsx) 表格附件，返回工作表、表头、行数、数值列统计和前若干行预览。",
        "parameters": {
            "filename": "可选，指定要读取的表格文件名；不填则读取第一个 CSV/XLSX 附件",
            "sheet_name": "可选，Excel 工作表名",
            "max_rows": "可选整数，最多返回预览行数，默认 40",
        },
    },
    "table_export": {
        "name": "table_export",
        "description": "将结构化表头与行数据导出为可下载的 Excel (.xlsx) 或 CSV 文件。",
        "parameters": {
            "filename": "文件名，如 summary.xlsx 或 data.csv",
            "format": "可选，xlsx 或 csv（默认根据文件名后缀，否则 xlsx）",
            "sheet_name": "可选，Excel 工作表名，默认 Sheet1",
            "headers": "字符串数组，列标题",
            "rows": "二维数组，每一行为对应列的值",
        },
    },
    "web_fetch": {
        "name": "web_fetch",
        "description": "安全读取公开 HTTP/HTTPS 网页的标题与正文文本（自动去除导航与脚本噪音）。",
        "parameters": {
            "url": "必需，要读取的完整 http:// 或 https:// 网址",
            "max_chars": "可选整数，最大返回字符数，默认 10000",
        },
    },
    "file_save_markdown": {
        "name": "file_save_markdown",
        "description": "将整理好的文档内容保存为可下载的 Markdown (.md) 文件。",
        "parameters": {
            "filename": "文件名，如 meeting-notes.md",
            "content": "完整的 Markdown 文本内容",
        },
    },
}

_BLOCKED_HOSTNAMES = {
    "localhost",
    "localhost.localdomain",
    "host.docker.internal",
    "gateway.docker.internal",
    "metadata.google.internal",
}

_PDF_FONT_REGISTERED = False
_PDF_FONT_NAME = "STSong-Light"


def _ensure_pdf_cjk_font() -> str:
    global _PDF_FONT_REGISTERED
    if not _PDF_FONT_REGISTERED:
        pdfmetrics.registerFont(UnicodeCIDFont(_PDF_FONT_NAME))
        _PDF_FONT_REGISTERED = True
    return _PDF_FONT_NAME


def _is_forbidden_ip(ip_str: str) -> bool:
    try:
        ip = ipaddress.ip_address(ip_str)
    except ValueError:
        return True
    return bool(
        ip.is_private
        or ip.is_loopback
        or ip.is_link_local
        or ip.is_multicast
        or ip.is_reserved
        or ip.is_unspecified
    )


async def validate_public_url(raw_url: str) -> str:
    """Validate that URL is http/https and resolves strictly to public IP addresses (SSRF guard)."""
    url = (raw_url or "").strip()
    parsed = urlparse(url)
    if parsed.scheme not in ("http", "https"):
        raise ValueError("仅支持 http:// 或 https:// 公开链接")
    if not parsed.hostname:
        raise ValueError("链接缺少有效域名")

    host = parsed.hostname.strip().lower().rstrip(".")
    if host in _BLOCKED_HOSTNAMES or host.endswith(".local") or host.endswith(".internal"):
        raise ValueError("不允许访问本地或内网地址")

    # Direct IP literal check
    try:
        ip = ipaddress.ip_address(host)
        if _is_forbidden_ip(str(ip)):
            raise ValueError("不允许访问内网或保留 IP 地址")
        return url
    except ValueError as exc:
        if "不允许" in str(exc):
            raise

    # Resolve DNS off the event loop and check all returned IPs
    port = parsed.port or (443 if parsed.scheme == "https" else 80)
    try:
        addr_info = await asyncio.to_thread(
            socket.getaddrinfo, host, port, type=socket.SOCK_STREAM
        )
    except socket.gaierror as exc:
        raise ValueError(f"无法解析目标域名：{host}") from exc

    if not addr_info:
        raise ValueError(f"无法解析目标域名：{host}")

    for info in addr_info:
        sockaddr = info[4]
        ip_str = sockaddr[0]
        if _is_forbidden_ip(ip_str):
            raise ValueError(f"目标地址 {host} 解析到受限内网 IP，已拒绝访问")

    return url


async def safe_http_get(
    raw_url: str,
    *,
    timeout: float = 15.0,
    max_bytes: int = 2 * 1024 * 1024,
    max_redirects: int = 3,
    headers: dict[str, str] | None = None,
) -> tuple[str, str, bytes]:
    """Fetch a public URL with SSRF validation on every redirect hop and strict size caps."""
    current_url = await validate_public_url(raw_url)
    req_headers = {
        "User-Agent": "NomiPersonalAgent/1.0 (+https://nomi.local)",
        "Accept": "text/html,application/xhtml+xml,text/plain,text/markdown,application/json,*/*;q=0.8",
    }
    if headers:
        req_headers.update(headers)

    async with httpx.AsyncClient(timeout=timeout, follow_redirects=False) as client:
        for _ in range(max_redirects + 1):
            async with client.stream("GET", current_url, headers=req_headers) as resp:
                if resp.status_code in (301, 302, 303, 307, 308):
                    location = resp.headers.get("location")
                    if not location:
                        raise ValueError("目标链接重定向地址为空")
                    next_url = urljoin(current_url, location)
                    current_url = await validate_public_url(next_url)
                    continue

                if resp.status_code >= 400:
                    raise ValueError(f"请求失败（HTTP {resp.status_code}）")

                chunks: list[bytes] = []
                total = 0
                async for chunk in resp.aiter_bytes():
                    total += len(chunk)
                    if total > max_bytes:
                        raise ValueError(f"响应内容超过 {max_bytes // (1024 * 1024)} MB 上限")
                    chunks.append(chunk)

                content_type = resp.headers.get("content-type", "application/octet-stream")
                return current_url, content_type, b"".join(chunks)

    raise ValueError("重定向次数过多，已中止请求")


def _attachment_bytes(att: StreamAttachmentIn) -> bytes:
    if att.data_base64:
        return base64.b64decode(att.data_base64, validate=False)
    if att.text_content is not None:
        return att.text_content.encode("utf-8")
    return b""


def _find_attachment(
    attachments: list[StreamAttachmentIn],
    *,
    filename: str | None = None,
    extensions: tuple[str, ...] = (),
    mime_prefixes: tuple[str, ...] = (),
) -> StreamAttachmentIn | None:
    if filename:
        target = filename.strip().lower()
        for att in attachments:
            if att.filename.strip().lower() == target:
                return att
        for att in attachments:
            if target in att.filename.strip().lower():
                return att

    for att in attachments:
        lower_name = att.filename.lower()
        lower_mime = att.mime_type.lower()
        if extensions and any(lower_name.endswith(ext) for ext in extensions):
            return att
        if mime_prefixes and any(lower_mime.startswith(p) for p in mime_prefixes):
            return att
    return None


def _run_pdf_read(
    attachments: list[StreamAttachmentIn],
    args: dict[str, Any],
) -> str:
    att = _find_attachment(
        attachments,
        filename=args.get("filename"),
        extensions=(".pdf",),
        mime_prefixes=("application/pdf",),
    )
    if att is None:
        return "未在当前对话附件中找到 PDF 文件。请提醒用户先上传 PDF 附件。"

    raw = _attachment_bytes(att)
    if not raw:
        return f"PDF 附件 {att.filename} 内容为空，无法解析。"

    max_pages = min(max(int(args.get("max_pages") or 30), 1), 60)
    try:
        reader = PdfReader(io.BytesIO(raw))
    except Exception as exc:
        return f"解析 PDF 文件 {att.filename} 失败：{exc}"

    total_pages = len(reader.pages)
    extracted_pages: list[str] = []
    total_chars = 0
    for idx in range(min(total_pages, max_pages)):
        try:
            page_text = (reader.pages[idx].extract_text() or "").strip()
        except Exception:
            page_text = ""
        if page_text:
            block = f"[第 {idx + 1} 页]\n{page_text}"
            if total_chars + len(block) > 18000:
                remaining = max(0, 18000 - total_chars)
                if remaining > 200:
                    extracted_pages.append(block[:remaining] + "\n...(内容过长已截断)")
                break
            extracted_pages.append(block)
            total_chars += len(block)

    if not extracted_pages:
        return (
            f"PDF 文件《{att.filename}》共 {total_pages} 页，但未能提取到可选中文本。"
            "该文档很可能是纯图片扫描件或加密文件，建议用户截取关键页图片发送。"
        )

    header = f"PDF 文件：{att.filename}（共 {total_pages} 页，已读取前 {min(total_pages, max_pages)} 页）"
    return header + "\n\n" + "\n\n".join(extracted_pages)


def _escape_xml(text: str) -> str:
    return (
        text.replace("&", "&amp;")
        .replace("<", "&lt;")
        .replace(">", "&gt;")
    )


def _inline_md_to_rl(text: str) -> str:
    escaped = _escape_xml(text)
    escaped = re.sub(r"\*\*(.+?)\*\*", r"<b>\1</b>", escaped)
    escaped = re.sub(r"`([^`]+)`", r"<font color='#1F6FEB'>\1</font>", escaped)
    return escaped


def _build_pdf_bytes(title: str, subtitle: str, content_markdown: str) -> bytes:
    font_name = _ensure_pdf_cjk_font()
    buf = io.BytesIO()
    doc = SimpleDocTemplate(
        buf,
        pagesize=A4,
        leftMargin=20 * mm,
        rightMargin=20 * mm,
        topMargin=20 * mm,
        bottomMargin=20 * mm,
        title=title or "Nomi Report",
    )

    styles = getSampleStyleSheet()
    title_style = ParagraphStyle(
        "NomiTitle",
        parent=styles["Title"],
        fontName=font_name,
        fontSize=19,
        leading=26,
        textColor=colors.HexColor("#181A1F"),
        spaceAfter=6,
        alignment=0,
    )
    subtitle_style = ParagraphStyle(
        "NomiSubtitle",
        parent=styles["Normal"],
        fontName=font_name,
        fontSize=10.5,
        leading=15,
        textColor=colors.HexColor("#666B75"),
        spaceAfter=12,
    )
    h1_style = ParagraphStyle(
        "NomiH1",
        parent=styles["Heading1"],
        fontName=font_name,
        fontSize=15,
        leading=22,
        textColor=colors.HexColor("#181A1F"),
        spaceBefore=12,
        spaceAfter=6,
    )
    h2_style = ParagraphStyle(
        "NomiH2",
        parent=styles["Heading2"],
        fontName=font_name,
        fontSize=12.5,
        leading=18,
        textColor=colors.HexColor("#262A33"),
        spaceBefore=10,
        spaceAfter=4,
    )
    body_style = ParagraphStyle(
        "NomiBody",
        parent=styles["Normal"],
        fontName=font_name,
        fontSize=10.5,
        leading=17,
        textColor=colors.HexColor("#2C3038"),
        spaceAfter=6,
    )
    bullet_style = ParagraphStyle(
        "NomiBullet",
        parent=body_style,
        leftIndent=14,
        firstLineIndent=-9,
        spaceAfter=4,
    )

    story: list[Any] = []
    if title.strip():
        story.append(Paragraph(_escape_xml(title.strip()), title_style))
    if subtitle.strip():
        story.append(Paragraph(_escape_xml(subtitle.strip()), subtitle_style))
    if story:
        story.append(HRFlowable(width="100%", thickness=0.6, color=colors.HexColor("#E2E4E9")))
        story.append(Spacer(1, 8))

    for raw_line in (content_markdown or "").splitlines():
        line = raw_line.strip()
        if not line:
            story.append(Spacer(1, 5))
            continue
        if line in ("---", "***", "___"):
            story.append(HRFlowable(width="100%", thickness=0.5, color=colors.HexColor("#E5E7EB")))
            story.append(Spacer(1, 6))
            continue
        if line.startswith("### "):
            story.append(Paragraph(_inline_md_to_rl(line[4:]), h2_style))
        elif line.startswith("## "):
            story.append(Paragraph(_inline_md_to_rl(line[3:]), h1_style))
        elif line.startswith("# "):
            story.append(Paragraph(_inline_md_to_rl(line[2:]), h1_style))
        elif line.startswith("- ") or line.startswith("* "):
            story.append(Paragraph(f"• {_inline_md_to_rl(line[2:])}", bullet_style))
        else:
            story.append(Paragraph(_inline_md_to_rl(line), body_style))

    if not story:
        story.append(Paragraph("（空白文档）", body_style))

    doc.build(story)
    return buf.getvalue()


async def _run_pdf_create(
    db: AsyncSession,
    *,
    user_id: str,
    skill_slug: str,
    args: dict[str, Any],
) -> tuple[str, GeneratedArtifactOut]:
    title = str(args.get("title") or "Nomi 报告").strip()
    subtitle = str(args.get("subtitle") or "").strip()
    content_md = str(args.get("content_markdown") or args.get("content") or "").strip()
    raw_filename = str(args.get("filename") or f"{title}.pdf").strip()
    if not raw_filename.lower().endswith(".pdf"):
        raw_filename += ".pdf"
    filename = sanitize_filename(raw_filename, default_ext=".pdf")

    pdf_bytes = await asyncio.to_thread(_build_pdf_bytes, title, subtitle, content_md)
    row = await save_artifact(
        db,
        user_id=user_id,
        skill_slug=skill_slug,
        filename=filename,
        mime_type="application/pdf",
        content_bytes=pdf_bytes,
    )
    out = artifact_to_out(row)
    return (
        f"已成功生成 PDF 文件《{out.filename}》（大小 {out.size_bytes} 字节，ID: {out.id}），用户可直接通过消息卡片预览或下载。",
        out,
    )


def _summarize_table_rows(headers: list[str], rows: list[list[Any]], max_rows: int) -> str:
    lines: list[str] = [
        f"列数：{len(headers)}，数据行数：{len(rows)}",
        "表头：" + " | ".join(headers),
    ]

    # Numeric column summary
    numeric_summaries: list[str] = []
    for col_idx, col_name in enumerate(headers):
        nums: list[float] = []
        for r in rows:
            if col_idx >= len(r):
                continue
            val = r[col_idx]
            if isinstance(val, (int, float)) and not isinstance(val, bool):
                nums.append(float(val))
            elif isinstance(val, str):
                cleaned = val.strip().replace(",", "").replace("¥", "").replace("$", "")
                if cleaned:
                    try:
                        nums.append(float(cleaned))
                    except ValueError:
                        pass
        if len(nums) >= max(2, len(rows) // 3):
            numeric_summaries.append(
                f"- {col_name}: 有效数 {len(nums)} 条，合计 {sum(nums):.2f}，均值 {sum(nums)/len(nums):.2f}，最小 {min(nums):.2f}，最大 {max(nums):.2f}"
            )
    if numeric_summaries:
        lines.append("\n数值列统计：\n" + "\n".join(numeric_summaries[:12]))

    preview_rows = rows[:max_rows]
    if preview_rows:
        lines.append(f"\n前 {len(preview_rows)} 行预览：")
        for idx, r in enumerate(preview_rows, start=1):
            formatted = " | ".join("" if v is None else str(v) for v in r[: len(headers)])
            lines.append(f"{idx}. {formatted}")
        if len(rows) > len(preview_rows):
            lines.append(f"...（其余 {len(rows) - len(preview_rows)} 行已省略）")
    return "\n".join(lines)[:16000]


def _run_table_read(
    attachments: list[StreamAttachmentIn],
    args: dict[str, Any],
) -> str:
    att = _find_attachment(
        attachments,
        filename=args.get("filename"),
        extensions=(".xlsx", ".csv", ".tsv"),
        mime_prefixes=(
            "text/csv",
            "application/csv",
            "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        ),
    )
    if att is None:
        return "未在当前对话附件中找到 CSV 或 Excel (.xlsx) 文件。请提醒用户上传表格文件。"

    raw = _attachment_bytes(att)
    if not raw:
        return f"表格文件 {att.filename} 内容为空。"

    max_rows = min(max(int(args.get("max_rows") or 40), 5), 100)
    lower_name = att.filename.lower()

    if lower_name.endswith(".xlsx") or "spreadsheetml" in att.mime_type.lower():
        try:
            wb = load_workbook(io.BytesIO(raw), read_only=True, data_only=True)
            sheet_names = wb.sheetnames
            requested_sheet = str(args.get("sheet_name") or "").strip()
            sheet = wb[requested_sheet] if requested_sheet in sheet_names else wb[sheet_names[0]]
            all_rows = [list(r) for r in sheet.iter_rows(values_only=True)]
            wb.close()
        except Exception as exc:
            return f"解析 Excel 文件 {att.filename} 失败：{exc}"

        non_empty = [r for r in all_rows if any(c is not None and str(c).strip() != "" for c in r)]
        if not non_empty:
            return f"Excel 文件 {att.filename} 的工作表「{sheet.title}」为空。"
        headers = [str(c).strip() if c is not None else f"列{i+1}" for i, c in enumerate(non_empty[0])]
        data_rows = non_empty[1:]
        prefix = f"Excel 文件：{att.filename}（工作表列表：{', '.join(sheet_names)}；当前工作表：{sheet.title}）\n"
        return prefix + _summarize_table_rows(headers, data_rows, max_rows)

    # CSV / TSV
    try:
        text = raw.decode("utf-8-sig")
    except UnicodeDecodeError:
        text = raw.decode("gb18030", errors="replace")
    delimiter = "\t" if lower_name.endswith(".tsv") else ","
    reader = csv.reader(io.StringIO(text), delimiter=delimiter)
    all_rows = [r for r in reader if any(cell.strip() for cell in r)]
    if not all_rows:
        return f"CSV 文件 {att.filename} 为空。"
    headers = [c.strip() or f"列{i+1}" for i, c in enumerate(all_rows[0])]
    data_rows = all_rows[1:]
    return f"CSV 文件：{att.filename}\n" + _summarize_table_rows(headers, data_rows, max_rows)


def _build_xlsx_bytes(sheet_name: str, headers: list[str], rows: list[list[Any]]) -> bytes:
    wb = Workbook()
    ws = wb.active
    ws.title = (sheet_name or "Sheet1")[:31]

    header_fill = PatternFill(start_color="F2F4F8", end_color="F2F4F8", fill_type="solid")
    header_font = Font(bold=True, color="1D2129")

    if headers:
        ws.append(headers)
        for col_idx in range(1, len(headers) + 1):
            cell = ws.cell(row=1, column=col_idx)
            cell.fill = header_fill
            cell.font = header_font
            cell.alignment = Alignment(vertical="center")

    for row in rows:
        ws.append([("" if v is None else v) for v in row])

    for col in ws.columns:
        max_len = 8
        col_letter = col[0].column_letter
        for cell in col:
            val_str = str(cell.value or "")
            # Approximate CJK width as 2
            display_len = sum(2 if ord(ch) > 127 else 1 for ch in val_str)
            if display_len > max_len:
                max_len = min(display_len, 42)
        ws.column_dimensions[col_letter].width = max_len + 3

    buf = io.BytesIO()
    wb.save(buf)
    return buf.getvalue()


async def _run_table_export(
    db: AsyncSession,
    *,
    user_id: str,
    skill_slug: str,
    args: dict[str, Any],
) -> tuple[str, GeneratedArtifactOut]:
    headers = [str(h) for h in (args.get("headers") or [])]
    raw_rows = args.get("rows") or []
    rows: list[list[Any]] = [
        list(r) if isinstance(r, (list, tuple)) else [r] for r in raw_rows
    ]
    fmt = str(args.get("format") or "").strip().lower()
    raw_filename = str(args.get("filename") or "").strip()
    if not fmt:
        fmt = "csv" if raw_filename.lower().endswith(".csv") else "xlsx"

    if fmt == "csv":
        if not raw_filename:
            raw_filename = "nomi-table.csv"
        elif not raw_filename.lower().endswith(".csv"):
            raw_filename += ".csv"
        filename = sanitize_filename(raw_filename, default_ext=".csv")
        sio = io.StringIO()
        writer = csv.writer(sio)
        if headers:
            writer.writerow(headers)
        for r in rows:
            writer.writerow(["" if v is None else v for v in r])
        content_bytes = sio.getvalue().encode("utf-8-sig")
        mime_type = "text/csv"
    else:
        if not raw_filename:
            raw_filename = "nomi-table.xlsx"
        elif not raw_filename.lower().endswith(".xlsx"):
            raw_filename += ".xlsx"
        filename = sanitize_filename(raw_filename, default_ext=".xlsx")
        sheet_name = str(args.get("sheet_name") or "Sheet1").strip()
        content_bytes = await asyncio.to_thread(_build_xlsx_bytes, sheet_name, headers, rows)
        mime_type = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"

    row = await save_artifact(
        db,
        user_id=user_id,
        skill_slug=skill_slug,
        filename=filename,
        mime_type=mime_type,
        content_bytes=content_bytes,
    )
    out = artifact_to_out(row)
    return (
        f"已成功导出表格文件《{out.filename}》（{len(headers)} 列 × {len(rows)} 行，大小 {out.size_bytes} 字节，ID: {out.id}）。",
        out,
    )


async def _run_web_fetch(args: dict[str, Any]) -> str:
    url = str(args.get("url") or "").strip()
    if not url:
        return "缺少要读取的 url 参数。"
    max_chars = min(max(int(args.get("max_chars") or 10000), 1000), 16000)

    try:
        final_url, content_type, body = await safe_http_get(url)
    except Exception as exc:
        return f"读取网页 {url} 失败：{exc}"

    lower_ct = content_type.lower()
    if "html" in lower_ct or body.lstrip().startswith((b"<!", b"<html", b"<HTML")):
        soup = BeautifulSoup(body.decode("utf-8", errors="replace"), "html.parser")
        title = (soup.title.string or "").strip() if soup.title and soup.title.string else ""
        for tag in soup(["script", "style", "noscript", "svg", "nav", "footer", "aside", "form", "iframe"]):
            tag.decompose()
        root = soup.find("article") or soup.find("main") or soup.body or soup
        text = root.get_text("\n", strip=True)
        # Collapse blank lines
        lines = [ln.strip() for ln in text.splitlines() if ln.strip()]
        cleaned = "\n".join(lines)
        if len(cleaned) > max_chars:
            cleaned = cleaned[:max_chars] + "\n...(正文过长已截断)"
        return f"网页标题：{title or '(无标题)'}\n链接：{final_url}\n\n{cleaned}"

    if "text/" in lower_ct or "json" in lower_ct or "xml" in lower_ct:
        text = body.decode("utf-8", errors="replace").strip()
        if len(text) > max_chars:
            text = text[:max_chars] + "\n...(内容过长已截断)"
        return f"链接：{final_url}\n类型：{content_type}\n\n{text}"

    return f"链接 {final_url} 返回了非文本内容（{content_type}，{len(body)} 字节），无法按网页正文解析。"


async def _run_file_save_markdown(
    db: AsyncSession,
    *,
    user_id: str,
    skill_slug: str,
    args: dict[str, Any],
) -> tuple[str, GeneratedArtifactOut]:
    content = str(args.get("content") or "").strip()
    raw_filename = str(args.get("filename") or "nomi-document.md").strip()
    if not raw_filename.lower().endswith((".md", ".txt")):
        raw_filename += ".md"
    filename = sanitize_filename(raw_filename, default_ext=".md")
    mime_type = "text/plain" if filename.lower().endswith(".txt") else "text/markdown"

    row = await save_artifact(
        db,
        user_id=user_id,
        skill_slug=skill_slug,
        filename=filename,
        mime_type=mime_type,
        content_bytes=content.encode("utf-8"),
    )
    out = artifact_to_out(row)
    return (
        f"已成功保存文档《{out.filename}》（大小 {out.size_bytes} 字节，ID: {out.id}），用户可直接预览或下载。",
        out,
    )


@dataclass
class BuiltinToolExecutionResult:
    tool_name: str
    output_text: str
    artifact: GeneratedArtifactOut | None = None


async def execute_builtin_tool(
    db: AsyncSession,
    *,
    user_id: str,
    skill_slug: str,
    tool_name: str,
    arguments: dict[str, Any],
    attachments: list[StreamAttachmentIn],
    allowed_tools: set[str],
) -> BuiltinToolExecutionResult:
    if tool_name not in ALLOWED_BUILTIN_TOOLS or tool_name not in allowed_tools:
        return BuiltinToolExecutionResult(
            tool_name=tool_name,
            output_text=f"工具 {tool_name} 不在当前激活技能的允许白名单内，已拒绝执行。",
        )

    try:
        if tool_name == "pdf_read":
            return BuiltinToolExecutionResult(
                tool_name=tool_name,
                output_text=_run_pdf_read(attachments, arguments),
            )
        if tool_name == "pdf_create":
            text, art = await _run_pdf_create(
                db, user_id=user_id, skill_slug=skill_slug, args=arguments
            )
            return BuiltinToolExecutionResult(tool_name=tool_name, output_text=text, artifact=art)
        if tool_name == "table_read":
            return BuiltinToolExecutionResult(
                tool_name=tool_name,
                output_text=_run_table_read(attachments, arguments),
            )
        if tool_name == "table_export":
            text, art = await _run_table_export(
                db, user_id=user_id, skill_slug=skill_slug, args=arguments
            )
            return BuiltinToolExecutionResult(tool_name=tool_name, output_text=text, artifact=art)
        if tool_name == "web_fetch":
            return BuiltinToolExecutionResult(
                tool_name=tool_name,
                output_text=await _run_web_fetch(arguments),
            )
        if tool_name == "file_save_markdown":
            text, art = await _run_file_save_markdown(
                db, user_id=user_id, skill_slug=skill_slug, args=arguments
            )
            return BuiltinToolExecutionResult(tool_name=tool_name, output_text=text, artifact=art)
    except Exception as exc:
        logger.warning("Builtin tool %s failed: %s", tool_name, exc)
        return BuiltinToolExecutionResult(
            tool_name=tool_name,
            output_text=f"执行工具 {tool_name} 时发生错误：{exc}",
        )

    return BuiltinToolExecutionResult(
        tool_name=tool_name,
        output_text=f"未知工具：{tool_name}",
    )


def format_tool_schemas_for_planner(allowed_tools: list[str]) -> str:
    specs = [
        BUILTIN_TOOL_SCHEMAS[name]
        for name in allowed_tools
        if name in BUILTIN_TOOL_SCHEMAS
    ]
    return json.dumps(specs, ensure_ascii=False, indent=2)
