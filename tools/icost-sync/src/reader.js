'use strict';

const fs = require('fs');
const os = require('os');
const path = require('path');
const { execFileSync } = require('child_process');
const Realm = require('realm');

const BUNDLE_ID = 'com.gostraight.smallAccountBook';
const DEFAULT_DB_PATH = path.join(
  os.homedir(),
  'Library',
  'Containers',
  BUNDLE_ID,
  'Data',
  'Library',
  'Application Support',
  'default.realm'
);
const DEFAULT_APP_PATH = process.env.ICOST_APP_PATH || '/Applications/iCost.app';

const RECORD_TYPE_LABELS = {
  0: 'expense',
  1: 'income',
  2: 'unknown_2',
  3: 'transfer',
  4: 'expense_claim',
};

function resolveDbPath() {
  if (process.env.ICOST_DB_PATH) {
    return process.env.ICOST_DB_PATH;
  }
  return DEFAULT_DB_PATH;
}

function readICostVersion() {
  const infoPlist = path.join(DEFAULT_APP_PATH, 'Contents', 'Info.plist');
  try {
    return execFileSync(
      '/usr/bin/plutil',
      ['-extract', 'CFBundleShortVersionString', 'raw', '-o', '-', infoPlist],
      { encoding: 'utf8' }
    ).trim();
  } catch {
    return '';
  }
}

function getDbFileStats(dbPath = resolveDbPath()) {
  if (!fs.existsSync(dbPath)) {
    return null;
  }
  const st = fs.statSync(dbPath);
  return {
    dbPath,
    mtimeMs: Math.round(st.mtimeMs),
    sizeBytes: st.size,
  };
}

function safeStr(v, fallback = '') {
  if (v === null || v === undefined) return fallback;
  return String(v);
}

function safeBool(v) {
  return Boolean(v);
}

function hasClass(realm, className) {
  return realm.schema.some((s) => s.name === className);
}

/**
 * Strictly read-only extraction of iCost's local Realm database.
 * Copies default.realm into an isolated temp directory before opening so that
 * iCost's original database is NEVER locked, modified, or format-upgraded.
 */
function readICostSnapshot(dbPath = resolveDbPath()) {
  const stats = getDbFileStats(dbPath);
  if (!stats) {
    throw new Error(`iCost database not found at ${dbPath}`);
  }

  const tempDir = fs.mkdtempSync(path.join(os.tmpdir(), 'nomi-icost-ro-'));
  const tempDbPath = path.join(tempDir, 'snapshot.realm');
  fs.copyFileSync(dbPath, tempDbPath);

  let realm = null;
  try {
    realm = new Realm({ path: tempDbPath });
    // 1. Books
    const books = [];
    const bookTitleByKey = new Map();
    if (hasClass(realm, 'ICMutipleBookModel')) {
      for (const b of realm.objects('ICMutipleBookModel')) {
        const pKey = safeStr(b.pKey);
        const title = safeStr(b.title, '默认账本');
        bookTitleByKey.set(pKey, title);
        books.push({
          p_key: pKey,
          title,
          currency: safeStr(b.currency, 'CNY'),
          is_archived: safeBool(b.isArchived),
          record_count: 0,
        });
      }
    }
    if (books.length === 0) {
      books.push({
        p_key: '',
        title: '默认账本',
        currency: 'CNY',
        is_archived: false,
        record_count: 0,
      });
    }

    // 2. Accounts / Assets
    const accounts = [];
    const accountNameByKey = new Map();
    if (hasClass(realm, 'ICAssetModel')) {
      for (const a of realm.objects('ICAssetModel')) {
        const pKey = safeStr(a.pKey);
        const name = safeStr(a.accountName);
        if (pKey && name) accountNameByKey.set(pKey, name);
        accounts.push({
          p_key: pKey,
          account_name: name,
          classify_name: safeStr(a.classifyName),
          price: safeStr(a.price, '0'),
          currency: safeStr(a.currency, 'CNY'),
          is_hidden: safeBool(a.isHidden),
          is_archived: safeBool(a.isArchieve),
          is_no_count: safeBool(a.isNoCount),
          record_count: 0,
        });
      }
    }

    // 3. Categories
    const categories = [];
    const catByKey = new Map();
    if (hasClass(realm, 'ICRecordTypeModelV2')) {
      const rawCats = Array.from(realm.objects('ICRecordTypeModelV2'));
      for (const c of rawCats) {
        catByKey.set(safeStr(c.pKey), {
          title: safeStr(c.title),
          parentKey: safeStr(c.releatedTypePkey),
          type: c.type,
          bookId: safeStr(c.bookId),
          isDeleted: safeBool(c.isDeleted),
          isArchived: safeBool(c.isArchived),
        });
      }
      for (const [pKey, info] of catByKey.entries()) {
        if (info.isDeleted || info.isArchived) continue;
        const parent = info.parentKey ? catByKey.get(info.parentKey) : null;
        categories.push({
          p_key: pKey,
          title: info.title,
          record_type: info.type === 1 ? 'income' : 'expense',
          parent_title: parent ? parent.title : '',
          book_id: info.bookId,
        });
      }
    }

    // 4. Tags
    const tagTitleByKey = new Map();
    if (hasClass(realm, 'ICRecordTagModel')) {
      for (const t of realm.objects('ICRecordTagModel')) {
        const pKey = safeStr(t.pKey);
        const title = safeStr(t.title);
        if (pKey && title) tagTitleByKey.set(pKey, title);
      }
    }

    // 5. Budgets
    const budgets = [];
    if (hasClass(realm, 'ICBudgetModel')) {
      for (const b of realm.objects('ICBudgetModel')) {
        if (safeBool(b.isDeleted)) continue;
        budgets.push({
          p_key: safeStr(b.pKey),
          title: safeStr(b.title || b.name, '预算'),
          amount: safeStr(b.amount || b.price || b.budgetPrice, '0'),
          period: safeStr(b.period || b.cycleType, 'month'),
          book_pkey: safeStr(b.mutipleBookPkey || b.bookId),
          category_pkey: safeStr(b.typePkey || b.categoryPkey),
        });
      }
    }

    // 6. Records
    const records = [];
    const bookCounts = new Map();
    const accCounts = new Map();

    if (hasClass(realm, 'ICRecordModel')) {
      for (const r of realm.objects('ICRecordModel')) {
        const pKey = safeStr(r.pKey);
        if (!pKey) continue;

        const bookPkey = safeStr(r.mutipleBookPkey);
        const bookTitle = bookTitleByKey.get(bookPkey) || '默认账本';
        bookCounts.set(bookPkey, (bookCounts.get(bookPkey) || 0) + 1);

        const accountId = safeStr(r.accountID);
        const fromId = safeStr(r.fromAccountID);
        const toId = safeStr(r.toAccountID);
        if (accountId) accCounts.set(accountId, (accCounts.get(accountId) || 0) + 1);
        if (fromId) accCounts.set(fromId, (accCounts.get(fromId) || 0) + 1);
        if (toId) accCounts.set(toId, (accCounts.get(toId) || 0) + 1);

        const catPkey = safeStr(r.typePkey);
        const catInfo = catByKey.get(catPkey);
        const catTitle = safeStr(r.typeIconTitle) || (catInfo ? catInfo.title : '');
        const parentCat = catInfo && catInfo.parentKey ? catByKey.get(catInfo.parentKey) : null;

        const tags = [];
        const rawTagKeys = safeStr(r.tagKeys);
        if (rawTagKeys) {
          for (const tk of rawTagKeys.split(',').map((s) => s.trim()).filter(Boolean)) {
            tags.push(tagTitleByKey.get(tk) || tk);
          }
        }

        records.push({
          p_key: pKey,
          record_type: RECORD_TYPE_LABELS[r.type] || `type_${r.type}`,
          price: safeStr(r.price, '0'),
          currency: safeStr(r.currency, 'CNY'),
          category_pkey: catPkey,
          category_title: catTitle,
          parent_category_title: parentCat ? parentCat.title : '',
          remark: safeStr(r.remark),
          account_id: accountId,
          account_name: accountNameByKey.get(accountId) || '',
          from_account_name: accountNameByKey.get(fromId) || '',
          to_account_name: accountNameByKey.get(toId) || '',
          book_pkey: bookPkey,
          book_title: bookTitle,
          tags,
          timestamp_ms: Math.round(Number(r.timestamp || 0)),
          claim_status: Number(r.claimStatusType || 0),
          no_count: safeBool(r.isNotCountOutcome),
          no_budget: safeBool(r.isNoCountBudget),
          discount_price: safeStr(r.discountPrice, '0'),
          refund_price: safeStr(r.refundPrice, '0'),
          fee_price: safeStr(r.feePrice, '0'),
        });
      }
    }

    for (const b of books) {
      b.record_count = bookCounts.get(b.p_key) || 0;
    }
    for (const a of accounts) {
      a.record_count = accCounts.get(a.p_key) || 0;
    }

    return {
      device_name: os.hostname().replace(/\.local$/, ''),
      icost_version: readICostVersion(),
      db_mtime_ms: stats.mtimeMs,
      db_size_bytes: stats.size,
      timezone: Intl.DateTimeFormat().resolvedOptions().timeZone || 'Asia/Shanghai',
      synced_at: new Date().toISOString(),
      books,
      accounts,
      categories,
      budgets,
      records,
    };
  } finally {
    if (realm) {
      try {
        realm.close();
      } catch {
        // ignore close errors
      }
    }
    try {
      fs.rmSync(tempDir, { recursive: true, force: true });
    } catch {
      // ignore cleanup errors
    }
  }
}

module.exports = {
  resolveDbPath,
  getDbFileStats,
  readICostVersion,
  readICostSnapshot,
};
