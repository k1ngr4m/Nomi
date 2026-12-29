from __future__ import annotations

import asyncio
import email
import imaplib
import logging
import re
from datetime import datetime, timezone
from email.header import decode_header
from email.utils import parsedate_to_datetime
from html import unescape
from zoneinfo import ZoneInfo

from fastapi import HTTPException
from sqlalchemy import delete, select
from sqlalchemy.ext.asyncio import AsyncSession

from app.db.models import EmailAccount, SyncedEmail
from app.schemas import (
    EmailAccountIn,
    EmailAccountOut,
    EmailSyncResponse,
    EmailTestResponse,
    SyncedEmailOut,
)
from app.services.crypto import decrypt_secret, encrypt_secret
from app.services.http_client import validate_public_host

if "ID" not in imaplib.Commands:
    imaplib.Commands["ID"] = ("AUTH", "SELECTED")

logger = logging.getLogger(__name__)
HTML_TAG_RE = re.compile(r"<[^>]+>")
WHITESPACE_RE = re.compile(r"\s+")


def account_to_out(acc: EmailAccount) -> EmailAccountOut:
    return EmailAccountOut(
        id=acc.id,
        name=acc.name,
        email_address=acc.email_address,
        imap_host=acc.imap_host,
        imap_port=acc.imap_port,
        username=acc.username,
        has_password=bool(acc.password.strip()),
        use_ssl=acc.use_ssl,
        folder=acc.folder,
        is_enabled=acc.is_enabled,
        last_synced_at=acc.last_synced_at,
        last_error=acc.last_error,
    )


def email_to_out(item: SyncedEmail) -> SyncedEmailOut:
    return SyncedEmailOut(
        id=item.id,
        account_id=item.account_id,
        subject=item.subject,
        sender=item.sender,
        received_at=item.received_at,
        snippet=item.snippet,
        is_unread=item.is_unread,
        synced_at=item.synced_at,
    )


def _decode_mime_header(raw_value: str | None) -> str:
    if not raw_value:
        return ""
    parts: list[str] = []
    for chunk, charset in decode_header(raw_value):
        if isinstance(chunk, bytes):
            enc = charset or "utf-8"
            try:
                parts.append(chunk.decode(enc, errors="replace"))
            except LookupError:
                parts.append(chunk.decode("utf-8", errors="replace"))
        else:
            parts.append(str(chunk))
    return "".join(parts).strip()


def _extract_snippet(msg: email.message.Message, max_len: int = 800) -> str:
    plain_parts: list[str] = []
    html_parts: list[str] = []

    if msg.is_multipart():
        for part in msg.walk():
            ctype = part.get_content_type()
            disp = str(part.get("Content-Disposition") or "")
            if "attachment" in disp.lower():
                continue
            payload = part.get_payload(decode=True)
            if not payload:
                continue
            charset = part.get_content_charset() or "utf-8"
            try:
                text = payload.decode(charset, errors="replace")
            except LookupError:
                text = payload.decode("utf-8", errors="replace")
            if ctype == "text/plain":
                plain_parts.append(text)
            elif ctype == "text/html":
                html_parts.append(text)
    else:
        payload = msg.get_payload(decode=True)
        if payload:
            charset = msg.get_content_charset() or "utf-8"
            try:
                text = payload.decode(charset, errors="replace")
            except LookupError:
                text = payload.decode("utf-8", errors="replace")
            if msg.get_content_type() == "text/html":
                html_parts.append(text)
            else:
                plain_parts.append(text)

    if plain_parts:
        raw = "\n".join(plain_parts)
    elif html_parts:
        raw = unescape(HTML_TAG_RE.sub(" ", "\n".join(html_parts)))
    else:
        raw = ""

    cleaned = WHITESPACE_RE.sub(" ", raw).strip()
    return cleaned[:max_len]


def _connect_imap(
    host: str, port: int, username: str, password: str, use_ssl: bool
) -> imaplib.IMAP4:
    if use_ssl:
        conn: imaplib.IMAP4 = imaplib.IMAP4_SSL(host, port, timeout=20)
    else:
        conn = imaplib.IMAP4(host, port, timeout=20)
    conn.login(username, password)
    # 163/126/yeah.net IMAP servers require RFC 2971 ID command right after login
    if any(dom in host.lower() for dom in ("163.com", "126.com", "yeah.net")):
        try:
            conn._simple_command("ID", '("name" "Nomi" "version" "0.1.0" "vendor" "Nomi")')
        except Exception:
            pass
    return conn


def _test_imap_sync(
    host: str, port: int, username: str, password: str, use_ssl: bool, folder: str
) -> EmailTestResponse:
    try:
        conn = _connect_imap(host, port, username, password, use_ssl)
        try:
            status, data = conn.select(folder, readonly=True)
            if status != "OK":
                return EmailTestResponse(ok=False, message=f"无法打开文件夹 {folder}: {data}")
            count = int(data[0].decode()) if data and data[0] else 0
            return EmailTestResponse(ok=True, message=f"连接成功，{folder} 共有 {count} 封邮件", total_messages=count)
        finally:
            try:
                conn.logout()
            except Exception:
                pass
    except Exception as exc:
        return EmailTestResponse(ok=False, message=str(exc))


def _fetch_recent_imap_sync(
    host: str,
    port: int,
    username: str,
    password: str,
    use_ssl: bool,
    folder: str,
    limit: int = 20,
) -> list[dict]:
    conn = _connect_imap(host, port, username, password, use_ssl)
    items: list[dict] = []
    try:
        status, _ = conn.select(folder, readonly=True)
        if status != "OK":
            raise RuntimeError(f"无法打开文件夹 {folder}")

        # Find unread UIDs
        unread_uids: set[str] = set()
        u_status, u_data = conn.uid("search", None, "UNSEEN")
        if u_status == "OK" and u_data and u_data[0]:
            unread_uids = {uid.decode() for uid in u_data[0].split()}

        # Fetch latest N UIDs
        s_status, s_data = conn.uid("search", None, "ALL")
        if s_status != "OK" or not s_data or not s_data[0]:
            return []

        all_uids = s_data[0].split()
        recent_uids = list(reversed(all_uids[-limit:]))

        for raw_uid in recent_uids:
            uid_str = raw_uid.decode()
            f_status, msg_data = conn.uid("fetch", raw_uid, "(BODY.PEEK[])")
            if f_status != "OK" or not msg_data:
                continue
            raw_bytes: bytes | None = None
            for part in msg_data:
                if isinstance(part, tuple) and len(part) >= 2 and isinstance(part[1], bytes):
                    raw_bytes = part[1]
                    break
            if not raw_bytes:
                continue

            parsed = email.message_from_bytes(raw_bytes)
            subject = _decode_mime_header(parsed.get("Subject")) or "(无主题)"
            sender = _decode_mime_header(parsed.get("From"))
            date_hdr = parsed.get("Date")
            received_at: datetime | None = None
            if date_hdr:
                try:
                    dt = parsedate_to_datetime(date_hdr)
                    if dt.tzinfo is None:
                        dt = dt.replace(tzinfo=timezone.utc)
                    received_at = dt.astimezone(timezone.utc)
                except Exception:
                    received_at = None

            snippet = _extract_snippet(parsed)
            items.append(
                {
                    "message_uid": uid_str,
                    "subject": subject[:300],
                    "sender": sender[:240],
                    "received_at": received_at,
                    "snippet": snippet,
                    "is_unread": uid_str in unread_uids,
                }
            )
    finally:
        try:
            conn.logout()
        except Exception:
            pass
    return items


async def list_email_accounts(db: AsyncSession, user_id: str) -> list[EmailAccountOut]:
    res = await db.execute(
        select(EmailAccount)
        .where(EmailAccount.user_id == user_id)
        .order_by(EmailAccount.created_at.asc())
    )
    return [account_to_out(a) for a in res.scalars().all()]


async def upsert_email_account(
    db: AsyncSession,
    user_id: str,
    payload: EmailAccountIn,
    account_id: str | None = None,
) -> EmailAccountOut:
    account: EmailAccount | None = None
    if account_id:
        res = await db.execute(
            select(EmailAccount).where(
                EmailAccount.id == account_id,
                EmailAccount.user_id == user_id,
            )
        )
        account = res.scalar_one_or_none()
        if account is None:
            raise HTTPException(status_code=404, detail="邮箱账号不存在")

    imap_host = payload.imap_host.strip()
    lower_host = imap_host.lower().rstrip(".")
    if (
        lower_host in ("localhost", "127.0.0.1", "::1", "0.0.0.0", "host.docker.internal")
        or lower_host.endswith((".local", ".internal", ".localhost"))
    ):
        raise HTTPException(status_code=400, detail="不允许配置内网或本地 IMAP 地址")

    username = payload.username.strip() or payload.email_address.strip()
    if account is None:
        account = EmailAccount(
            user_id=user_id,
            name=payload.name.strip(),
            email_address=payload.email_address.strip(),
            imap_host=imap_host,
            imap_port=payload.imap_port,
            username=username,
            password=encrypt_secret(payload.password.strip()),
            use_ssl=payload.use_ssl,
            folder=payload.folder.strip() or "INBOX",
            is_enabled=payload.is_enabled,
        )
        db.add(account)
    else:
        account.name = payload.name.strip()
        account.email_address = payload.email_address.strip()
        account.imap_host = imap_host
        account.imap_port = payload.imap_port
        account.username = username
        if payload.password.strip():
            account.password = encrypt_secret(payload.password.strip())
        account.use_ssl = payload.use_ssl
        account.folder = payload.folder.strip() or "INBOX"
        account.is_enabled = payload.is_enabled

    await db.commit()
    await db.refresh(account)
    return account_to_out(account)


async def delete_email_account(db: AsyncSession, user_id: str, account_id: str) -> bool:
    res = await db.execute(
        select(EmailAccount).where(
            EmailAccount.id == account_id,
            EmailAccount.user_id == user_id,
        )
    )
    account = res.scalar_one_or_none()
    if account is None:
        return False
    await db.execute(
        delete(SyncedEmail).where(
            SyncedEmail.account_id == account_id,
            SyncedEmail.user_id == user_id,
        )
    )
    await db.delete(account)
    await db.commit()
    return True


async def test_email_account(
    db: AsyncSession, user_id: str, account_id: str
) -> EmailTestResponse | None:
    res = await db.execute(
        select(EmailAccount).where(
            EmailAccount.id == account_id,
            EmailAccount.user_id == user_id,
        )
    )
    acc = res.scalar_one_or_none()
    if acc is None:
        return None
    plain_password = decrypt_secret(acc.password)
    if not plain_password.strip():
        return EmailTestResponse(ok=False, message="尚未配置授权码/密码")
    try:
        await validate_public_host(acc.imap_host, acc.imap_port)
    except ValueError as exc:
        return EmailTestResponse(ok=False, message=f"IMAP 地址校验失败：{exc}")
    return await asyncio.to_thread(
        _test_imap_sync,
        acc.imap_host,
        acc.imap_port,
        acc.username or acc.email_address,
        plain_password,
        acc.use_ssl,
        acc.folder or "INBOX",
    )


async def sync_email_accounts(
    db: AsyncSession,
    user_id: str | None = None,
    account_id: str | None = None,
    limit_per_account: int = 20,
) -> EmailSyncResponse:
    stmt = select(EmailAccount)
    if user_id is not None:
        stmt = stmt.where(EmailAccount.user_id == user_id)
    if account_id:
        stmt = stmt.where(EmailAccount.id == account_id)
    else:
        stmt = stmt.where(EmailAccount.is_enabled.is_(True))
    res = await db.execute(stmt)
    accounts = list(res.scalars().all())

    synced_accounts = 0
    fetched_total = 0
    errors: list[str] = []

    sem = asyncio.Semaphore(5)

    async def _fetch_for_account(acc: EmailAccount) -> tuple[EmailAccount, list[dict] | None, str | None]:
        plain_password = decrypt_secret(acc.password)
        if not plain_password.strip():
            return acc, None, "未配置邮箱授权码/密码"
        async with sem:
            try:
                await validate_public_host(acc.imap_host, acc.imap_port)
                fetched = await asyncio.to_thread(
                    _fetch_recent_imap_sync,
                    acc.imap_host,
                    acc.imap_port,
                    acc.username or acc.email_address,
                    plain_password,
                    acc.use_ssl,
                    acc.folder or "INBOX",
                    limit_per_account,
                )
                return acc, fetched, None
            except Exception as exc:
                logger.warning("Email sync failed for %s: %s", acc.email_address, exc)
                return acc, None, str(exc)

    fetch_results = await asyncio.gather(*(_fetch_for_account(acc) for acc in accounts))

    for acc, fetched, err in fetch_results:
        if err is not None or fetched is None:
            acc.last_error = err or "同步失败"
            errors.append(f"{acc.name}: {acc.last_error}")
            await db.commit()
            continue

        now = datetime.now(timezone.utc)
        uids = [item["message_uid"] for item in fetched if item.get("message_uid")]
        existing_by_uid: dict[str, SyncedEmail] = {}
        if uids:
            ex_res = await db.execute(
                select(SyncedEmail).where(
                    SyncedEmail.account_id == acc.id,
                    SyncedEmail.message_uid.in_(uids),
                )
            )
            existing_by_uid = {row.message_uid: row for row in ex_res.scalars().all()}

        for item in fetched:
            existing = existing_by_uid.get(item["message_uid"])
            if existing is None:
                db.add(
                    SyncedEmail(
                        user_id=acc.user_id,
                        account_id=acc.id,
                        message_uid=item["message_uid"],
                        subject=item["subject"],
                        sender=item["sender"],
                        received_at=item["received_at"],
                        snippet=item["snippet"],
                        is_unread=item["is_unread"],
                        synced_at=now,
                    )
                )
            else:
                existing.user_id = acc.user_id
                existing.subject = item["subject"]
                existing.sender = item["sender"]
                existing.received_at = item["received_at"]
                existing.snippet = item["snippet"]
                existing.is_unread = item["is_unread"]
                existing.synced_at = now
        acc.last_synced_at = now
        acc.last_error = ""
        synced_accounts += 1
        fetched_total += len(fetched)
        await db.commit()
    return EmailSyncResponse(
        synced_accounts=synced_accounts,
        fetched_emails=fetched_total,
        errors=errors,
    )


async def list_recent_emails(
    db: AsyncSession, user_id: str, limit: int = 20, unread_only: bool = False
) -> list[SyncedEmailOut]:
    stmt = select(SyncedEmail).where(SyncedEmail.user_id == user_id)
    if unread_only:
        stmt = stmt.where(SyncedEmail.is_unread.is_(True))
    stmt = stmt.order_by(
        SyncedEmail.received_at.desc().nulls_last(),
        SyncedEmail.synced_at.desc(),
    ).limit(limit)
    res = await db.execute(stmt)
    return [email_to_out(e) for e in res.scalars().all()]


def format_emails_for_prompt(
    emails: list[SyncedEmailOut], tz_name: str = "Asia/Shanghai"
) -> str:
    if not emails:
        return ""
    try:
        tz = ZoneInfo(tz_name)
    except Exception:
        tz = timezone.utc
    lines: list[str] = []
    for em in emails[:12]:
        badge = "未读" if em.is_unread else "已读"
        if em.received_at:
            dt = em.received_at if em.received_at.tzinfo else em.received_at.replace(tzinfo=timezone.utc)
            time_str = dt.astimezone(tz).strftime("%m-%d %H:%M")
        else:
            time_str = ""
        snippet = em.snippet[:140].replace("\n", " ")
        lines.append(f"- [{badge}] {time_str} 来自 {em.sender} | 主题：{em.subject} | 摘要：{snippet}")
    return "\n".join(lines)
