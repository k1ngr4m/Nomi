#!/usr/bin/env node
'use strict';

const fs = require('fs');
const os = require('os');
const path = require('path');
const {
  resolveDbPath,
  getDbFileStats,
  readICostVersion,
  readICostSnapshot,
} = require('./reader');

const CONFIG_PATH = path.join(os.homedir(), '.config', 'nomi', 'icost-sync.json');

function loadConfig() {
  let fileCfg = {};
  if (fs.existsSync(CONFIG_PATH)) {
    try {
      fileCfg = JSON.parse(fs.readFileSync(CONFIG_PATH, 'utf8'));
    } catch (err) {
      console.error(`[icost-sync] Failed to parse ${CONFIG_PATH}:`, err.message);
    }
  }

  const serverUrl = (process.env.NOMI_SERVER_URL || fileCfg.serverUrl || '').replace(/\/+$/, '');
  const syncToken = (process.env.NOMI_SYNC_TOKEN || fileCfg.syncToken || '').trim();
  const dbPath = process.env.ICOST_DB_PATH || fileCfg.dbPath || resolveDbPath();
  const intervalSeconds = Number(
    process.env.SYNC_INTERVAL_SECONDS || fileCfg.intervalSeconds || 1800
  );

  return { serverUrl, syncToken, dbPath, intervalSeconds };
}

function log(msg) {
  console.log(`[${new Date().toISOString()}] [icost-sync] ${msg}`);
}

async function apiFetch(cfg, endpoint, options = {}) {
  const url = `${cfg.serverUrl}${endpoint}`;
  const headers = {
    Authorization: `Bearer ${cfg.syncToken}`,
    ...(options.body ? { 'Content-Type': 'application/json' } : {}),
    ...(options.headers || {}),
  };
  const res = await fetch(url, {
    ...options,
    headers,
  });
  if (!res.ok) {
    const text = await res.text().catch(() => '');
    throw new Error(`HTTP ${res.status} on ${endpoint}: ${text.slice(0, 300)}`);
  }
  return res.json();
}

async function pushFullSync(cfg) {
  const snapshot = readICostSnapshot(cfg.dbPath);
  const res = await apiFetch(cfg, '/api/icost/sync', {
    method: 'POST',
    body: JSON.stringify(snapshot),
  });
  log(
    `Synced ${snapshot.records.length} records (${snapshot.books.length} books, ${snapshot.accounts.length} accounts). ` +
      `Current month expense: ¥${res.current_month_expense}, income: ¥${res.current_month_income}`
  );
  return {
    mtimeMs: snapshot.db_mtime_ms,
    sizeBytes: snapshot.db_size_bytes,
    response: res,
  };
}

async function pushNoop(cfg, stats) {
  await apiFetch(cfg, '/api/icost/sync-noop', {
    method: 'POST',
    body: JSON.stringify({
      device_name: os.hostname().replace(/\.local$/, ''),
      icost_version: readICostVersion(),
      db_mtime_ms: stats ? stats.mtimeMs : 0,
      db_size_bytes: stats ? stats.sizeBytes : 0,
    }),
  });
  log('On-demand check: default.realm unchanged, sent sync-noop.');
}

async function runCheckLocal(cfg) {
  const snapshot = readICostSnapshot(cfg.dbPath);
  console.log(
    JSON.stringify(
      {
        dbPath: cfg.dbPath,
        icostVersion: snapshot.icost_version,
        dbSizeBytes: snapshot.db_size_bytes,
        books: snapshot.books.length,
        accounts: snapshot.accounts.length,
        categories: snapshot.categories.length,
        budgets: snapshot.budgets.length,
        records: snapshot.records.length,
        sampleLatest: snapshot.records
          .slice()
          .sort((a, b) => b.timestamp_ms - a.timestamp_ms)
          .slice(0, 3),
      },
      null,
      2
    )
  );
}

async function runDaemon(cfg) {
  if (!cfg.serverUrl || !cfg.syncToken) {
    console.error(
      `[icost-sync] Missing NOMI_SERVER_URL or NOMI_SYNC_TOKEN. Run install-launchagent.sh or configure ${CONFIG_PATH}`
    );
    process.exit(1);
  }

  let lastSyncedMtime = 0;
  let lastSyncedSize = 0;
  let lastPeriodicCheckAt = 0;
  let backoffMs = 2000;

  async function syncIfChanged(force = false) {
    const stats = getDbFileStats(cfg.dbPath);
    if (!stats) {
      log(`Waiting for iCost database at ${cfg.dbPath}...`);
      return;
    }
    const changed =
      force || stats.mtimeMs !== lastSyncedMtime || stats.sizeBytes !== lastSyncedSize;
    if (changed) {
      const done = await pushFullSync(cfg);
      lastSyncedMtime = done.mtimeMs;
      lastSyncedSize = done.sizeBytes;
    } else {
      await pushNoop(cfg, stats);
    }
    lastPeriodicCheckAt = Date.now();
  }

  log(`Starting daemon against ${cfg.serverUrl} (db: ${cfg.dbPath})`);

  // Initial sync on startup
  try {
    await syncIfChanged(true);
  } catch (err) {
    log(`Initial sync failed (will retry): ${err.message}`);
  }

  // Long-poll loop for on-demand chat sync + periodic mtime check
  while (true) {
    try {
      const now = Date.now();
      if (now - lastPeriodicCheckAt >= cfg.intervalSeconds * 1000) {
        const stats = getDbFileStats(cfg.dbPath);
        if (stats && (stats.mtimeMs !== lastSyncedMtime || stats.sizeBytes !== lastSyncedSize)) {
          await syncIfChanged(true);
        } else {
          lastPeriodicCheckAt = now;
        }
      }

      const signal = await apiFetch(cfg, '/api/icost/sync-signal?timeout=25', {
        method: 'GET',
      });
      backoffMs = 2000;

      if (signal && signal.sync_requested) {
        const forceFull = signal.reason === 'manual';
        log(`Received on-demand sync signal (reason=${signal.reason || 'chat_query'})`);
        await syncIfChanged(forceFull);
      }
    } catch (err) {
      log(`Signal/sync loop error: ${err.message}. Retrying in ${Math.round(backoffMs / 1000)}s...`);
      await new Promise((r) => setTimeout(r, backoffMs));
      backoffMs = Math.min(backoffMs * 2, 60000);
    }
  }
}

async function main() {
  const args = process.argv.slice(2);
  const cfg = loadConfig();

  if (args.includes('--check-local')) {
    await runCheckLocal(cfg);
    process.exit(0);
  }

  if (args.includes('--daemon')) {
    await runDaemon(cfg);
    return;
  }

  // Default: --once
  if (!cfg.serverUrl || !cfg.syncToken) {
    console.error(
      `[icost-sync] Missing NOMI_SERVER_URL or NOMI_SYNC_TOKEN. Pass env vars or create ${CONFIG_PATH}`
    );
    process.exit(1);
  }
  await pushFullSync(cfg);
  process.exit(0);
}

main().catch((err) => {
  console.error('[icost-sync] Fatal error:', err.message);
  process.exit(1);
});
