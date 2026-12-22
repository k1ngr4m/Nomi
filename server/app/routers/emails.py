from fastapi import APIRouter, Depends, HTTPException, Query
from sqlalchemy.ext.asyncio import AsyncSession

from app.auth import get_current_user
from app.db.database import get_db
from app.db.models import User
from app.schemas import (
    EmailAccountIn,
    EmailAccountOut,
    EmailSyncResponse,
    EmailTestResponse,
    SyncedEmailOut,
)
from app.services.email_service import (
    delete_email_account,
    list_email_accounts,
    list_recent_emails,
    sync_email_accounts,
    test_email_account,
    upsert_email_account,
)

router = APIRouter(
    prefix="/api/emails",
    tags=["emails"],
)


@router.get("/accounts", response_model=list[EmailAccountOut])
async def get_email_accounts(
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> list[EmailAccountOut]:
    return await list_email_accounts(db, user_id=current_user.id)


@router.post("/accounts", response_model=EmailAccountOut, status_code=201)
async def create_email_account(
    payload: EmailAccountIn,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> EmailAccountOut:
    return await upsert_email_account(db, user_id=current_user.id, payload=payload)


@router.put("/accounts/{account_id}", response_model=EmailAccountOut)
async def edit_email_account(
    account_id: str,
    payload: EmailAccountIn,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> EmailAccountOut:
    return await upsert_email_account(
        db, user_id=current_user.id, payload=payload, account_id=account_id
    )


@router.delete("/accounts/{account_id}", status_code=204)
async def remove_email_account(
    account_id: str,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> None:
    ok = await delete_email_account(db, user_id=current_user.id, account_id=account_id)
    if not ok:
        raise HTTPException(status_code=404, detail="Email account not found")


@router.post("/accounts/{account_id}/test", response_model=EmailTestResponse)
async def test_account_connection(
    account_id: str,
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> EmailTestResponse:
    res = await test_email_account(db, user_id=current_user.id, account_id=account_id)
    if res is None:
        raise HTTPException(status_code=404, detail="Email account not found")
    return res


@router.post("/sync", response_model=EmailSyncResponse)
async def trigger_email_sync(
    account_id: str | None = Query(default=None),
    limit_per_account: int = Query(default=20, ge=1, le=50),
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> EmailSyncResponse:
    return await sync_email_accounts(
        db,
        user_id=current_user.id,
        account_id=account_id,
        limit_per_account=limit_per_account,
    )


@router.get("/recent", response_model=list[SyncedEmailOut])
async def get_recent_emails(
    limit: int = Query(default=20, ge=1, le=100),
    unread_only: bool = Query(default=False),
    current_user: User = Depends(get_current_user),
    db: AsyncSession = Depends(get_db),
) -> list[SyncedEmailOut]:
    return await list_recent_emails(
        db, user_id=current_user.id, limit=limit, unread_only=unread_only
    )
