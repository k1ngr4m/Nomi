import Foundation

public enum ICostLocalSyncError: LocalizedError, Sendable {
    case unsupportedPlatform
    case databaseNotFound(String)
    case nodeNotFound
    case commandFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedPlatform:
            return "请在登录同一账号的 macOS 端 Nomi 中连接 iCost。"
        case .databaseNotFound(let path):
            return "未在本机检测到 iCost 数据库（\(path)）。请先在 Mac 上安装并打开一次 iCost，等待数据同步完成后再试。"
        case .nodeNotFound:
            return "未检测到 Node.js 运行环境。请先在 Mac 上安装 Node.js（v18+）后重试。"
        case .commandFailed(let detail):
            return detail
        }
    }
}

/// Manages zero-command, strictly read-only iCost synchronization on macOS.
/// Copies iCost's `default.realm` into an isolated temp directory on each read so
/// the original database is never locked, modified, or upgraded, then installs a
/// background LaunchAgent for periodic sync and on-demand chat wake-up.
public actor ICostLocalSyncManager {
    public static let shared = ICostLocalSyncManager()

    public init() {}

    public nonisolated var isSupportedOnDevice: Bool {
        #if os(macOS)
        return true
        #else
        return false
        #endif
    }

    #if os(macOS)
    private var homeURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
    }

    private var icostDbURL: URL {
        homeURL
            .appendingPathComponent("Library/Containers/com.gostraight.smallAccountBook/Data/Library/Application Support/default.realm")
    }

    private var engineDirURL: URL {
        homeURL
            .appendingPathComponent("Library/Application Support/Nomi/icost-sync", isDirectory: true)
    }

    private var configFileURL: URL {
        homeURL
            .appendingPathComponent(".config/nomi/icost-sync.json")
    }

    private var launchAgentPlistURL: URL {
        homeURL
            .appendingPathComponent("Library/LaunchAgents/com.nomi.icost-sync.plist")
    }

    private var logDirURL: URL {
        homeURL
            .appendingPathComponent("Library/Logs/nomi-icost-sync", isDirectory: true)
    }

    public func isLocalICostDatabaseAvailable() -> Bool {
        FileManager.default.fileExists(atPath: icostDbURL.path)
    }

    public func isBackgroundAgentInstalled() -> Bool {
        FileManager.default.fileExists(atPath: launchAgentPlistURL.path)
    }

    public func connectAndSync(
        serverURL: String,
        syncToken: String,
        onProgress: @escaping @Sendable (String) async -> Void
    ) async throws {
        await onProgress("正在检测本机 iCost 数据库...")
        guard FileManager.default.fileExists(atPath: icostDbURL.path) else {
            throw ICostLocalSyncError.databaseNotFound(icostDbURL.path)
        }

        await onProgress("正在检测本地运行环境...")
        guard let nodeBin = resolveExecutable("node"),
              let npmBin = resolveExecutable("npm"),
              let npxBin = resolveExecutable("npx") else {
            throw ICostLocalSyncError.nodeNotFound
        }
        let binDir = URL(fileURLWithPath: nodeBin).deletingLastPathComponent().path

        await onProgress("正在初始化只读同步引擎...")
        try writeEngineFiles()
        try writeConfigFile(serverURL: serverURL, syncToken: syncToken)

        let realmBinary = engineDirURL
            .appendingPathComponent("node_modules/realm/prebuilds/node/realm.node")
        if !FileManager.default.fileExists(atPath: realmBinary.path) {
            await onProgress("正在准备 Realm 只读组件（首次约需 15 秒）...")
            let realmPkgDir = engineDirURL.appendingPathComponent("node_modules/realm")
            if !FileManager.default.fileExists(atPath: realmPkgDir.path) {
                try await runProcess(
                    executable: npmBin,
                    arguments: ["install", "--no-audit", "--no-fund", "--ignore-scripts"],
                    workingDirectory: engineDirURL,
                    extraPathDir: binDir
                )
            }
            if !FileManager.default.fileExists(atPath: realmBinary.path) {
                await onProgress("正在拉取 macOS 只读驱动...")
                try await runProcess(
                    executable: npxBin,
                    arguments: ["prebuild-install", "--runtime", "napi", "--target", "6"],
                    workingDirectory: realmPkgDir,
                    extraPathDir: binDir
                )
            }
        }

        await onProgress("正在只读同步全部 iCost 账单到云端...")
        try await runProcess(
            executable: nodeBin,
            arguments: [engineDirURL.appendingPathComponent("src/syncer.js").path, "--once"],
            workingDirectory: engineDirURL,
            extraPathDir: binDir
        )

        await onProgress("正在开启后台常驻与对话实时唤醒...")
        try await installAndStartLaunchAgent(nodeBin: nodeBin)
    }

    public func syncOnceLocally(serverURL: String, syncToken: String) async throws {
        guard FileManager.default.fileExists(atPath: icostDbURL.path) else {
            throw ICostLocalSyncError.databaseNotFound(icostDbURL.path)
        }
        guard let nodeBin = resolveExecutable("node") else {
            throw ICostLocalSyncError.nodeNotFound
        }
        let binDir = URL(fileURLWithPath: nodeBin).deletingLastPathComponent().path
        let realmBinary = engineDirURL.appendingPathComponent("node_modules/realm/prebuilds/node/realm.node")
        guard FileManager.default.fileExists(atPath: realmBinary.path) else {
            try await connectAndSync(serverURL: serverURL, syncToken: syncToken) { _ in }
            return
        }
        try writeEngineFiles()
        try writeConfigFile(serverURL: serverURL, syncToken: syncToken)
        try await runProcess(
            executable: nodeBin,
            arguments: [engineDirURL.appendingPathComponent("src/syncer.js").path, "--once"],
            workingDirectory: engineDirURL,
            extraPathDir: binDir
        )
        if !isBackgroundAgentInstalled() {
            try? await installAndStartLaunchAgent(nodeBin: nodeBin)
        }
    }

    public func uninstallBackgroundAgent() async {
        let fm = FileManager.default
        if fm.fileExists(atPath: launchAgentPlistURL.path) {
            _ = try? await runProcess(
                executable: "/bin/launchctl",
                arguments: ["unload", launchAgentPlistURL.path],
                workingDirectory: homeURL,
                extraPathDir: nil
            )
            try? fm.removeItem(at: launchAgentPlistURL)
        }
    }

    // MARK: - Helpers

    private func resolveExecutable(_ name: String) -> String? {
        let fm = FileManager.default
        var candidates: [String] = [
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
            "/usr/bin/\(name)",
            homeURL.appendingPathComponent(".volta/bin/\(name)").path,
            homeURL.appendingPathComponent(".asdf/shims/\(name)").path,
        ]

        // Scan ~/.nvm/versions/node/*/bin
        let nvmDir = homeURL.appendingPathComponent(".nvm/versions/node")
        if let versions = try? fm.contentsOfDirectory(atPath: nvmDir.path) {
            for v in versions.sorted().reversed() {
                candidates.append(nvmDir.appendingPathComponent("\(v)/bin/\(name)").path)
            }
        }

        for path in candidates where fm.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    private func writeEngineFiles() throws {
        let fm = FileManager.default
        let srcDir = engineDirURL.appendingPathComponent("src", isDirectory: true)
        try fm.createDirectory(at: srcDir, withIntermediateDirectories: true)

        try Self.packageJSONContent.write(
            to: engineDirURL.appendingPathComponent("package.json"),
            atomically: true,
            encoding: .utf8
        )
        try Self.readerJSContent.write(
            to: srcDir.appendingPathComponent("reader.js"),
            atomically: true,
            encoding: .utf8
        )
        try Self.syncerJSContent.write(
            to: srcDir.appendingPathComponent("syncer.js"),
            atomically: true,
            encoding: .utf8
        )
    }

    private func writeConfigFile(serverURL: String, syncToken: String) throws {
        let fm = FileManager.default
        let configDir = configFileURL.deletingLastPathComponent()
        try fm.createDirectory(at: configDir, withIntermediateDirectories: true)

        let trimmedURL = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let payload: [String: Any] = [
            "serverUrl": trimmedURL,
            "syncToken": syncToken.trimmingCharacters(in: .whitespacesAndNewlines),
            "intervalSeconds": 1800,
        ]
        let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted])
        try data.write(to: configFileURL, options: .atomic)
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: configFileURL.path)
    }

    private func installAndStartLaunchAgent(nodeBin: String) async throws {
        let fm = FileManager.default
        let agentsDir = launchAgentPlistURL.deletingLastPathComponent()
        try fm.createDirectory(at: agentsDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: logDirURL, withIntermediateDirectories: true)

        let syncerPath = engineDirURL.appendingPathComponent("src/syncer.js").path
        let stdoutPath = logDirURL.appendingPathComponent("stdout.log").path
        let stderrPath = logDirURL.appendingPathComponent("stderr.log").path

        let plistDict: [String: Any] = [
            "Label": "com.nomi.icost-sync",
            "ProgramArguments": [nodeBin, syncerPath, "--daemon"],
            "RunAtLoad": true,
            "KeepAlive": true,
            "StandardOutPath": stdoutPath,
            "StandardErrorPath": stderrPath,
        ]
        let plistData = try PropertyListSerialization.data(
            fromPropertyList: plistDict,
            format: .xml,
            options: 0
        )
        try plistData.write(to: launchAgentPlistURL, options: .atomic)

        _ = try? await runProcess(
            executable: "/bin/launchctl",
            arguments: ["unload", launchAgentPlistURL.path],
            workingDirectory: homeURL,
            extraPathDir: nil
        )
        try await runProcess(
            executable: "/bin/launchctl",
            arguments: ["load", launchAgentPlistURL.path],
            workingDirectory: homeURL,
            extraPathDir: nil
        )
    }

    private final class BoundedPipeBuffer: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        private let maxBytes = 64 * 1024

        func append(_ chunk: Data) {
            guard !chunk.isEmpty else { return }
            lock.lock()
            data.append(chunk)
            if data.count > maxBytes {
                data.removeFirst(data.count - maxBytes)
            }
            lock.unlock()
        }

        func snapshot() -> Data {
            lock.lock()
            let copy = data
            lock.unlock()
            return copy
        }
    }

    private func runProcess(
        executable: String,
        arguments: [String],
        workingDirectory: URL,
        extraPathDir: String?,
        timeoutSeconds: UInt64 = 180
    ) async throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        proc.currentDirectoryURL = workingDirectory

        var env = ProcessInfo.processInfo.environment
        let defaultPath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        if let extra = extraPathDir, !extra.isEmpty {
            env["PATH"] = "\(extra):\(env["PATH"] ?? defaultPath)"
        } else if env["PATH"] == nil {
            env["PATH"] = defaultPath
        }
        proc.environment = env

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        let outBuf = BoundedPipeBuffer()
        let errBuf = BoundedPipeBuffer()
        let outHandle = outPipe.fileHandleForReading
        let errHandle = errPipe.fileHandleForReading

        outHandle.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
            } else {
                outBuf.append(chunk)
            }
        }
        errHandle.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
            } else {
                errBuf.append(chunk)
            }
        }

        final class ResumeOnce: @unchecked Sendable {
            private let lock = NSLock()
            private var done = false
            private let cont: CheckedContinuation<Void, Error>
            init(_ cont: CheckedContinuation<Void, Error>) { self.cont = cont }
            func resume(with result: Result<Void, Error>) {
                lock.lock()
                let should = !done
                done = true
                lock.unlock()
                if should {
                    cont.resume(with: result)
                }
            }
        }

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let gate = ResumeOnce(continuation)

                let timeoutTask = Task.detached {
                    try? await Task.sleep(for: .seconds(timeoutSeconds))
                    guard !Task.isCancelled else { return }
                    if proc.isRunning {
                        proc.terminate()
                    }
                    outHandle.readabilityHandler = nil
                    errHandle.readabilityHandler = nil
                    gate.resume(with: .failure(ICostLocalSyncError.commandFailed("同步命令执行超时（>\(timeoutSeconds)s）")))
                }

                proc.terminationHandler = { process in
                    timeoutTask.cancel()
                    outHandle.readabilityHandler = nil
                    errHandle.readabilityHandler = nil
                    let trailingOut = outHandle.readDataToEndOfFile()
                    let trailingErr = errHandle.readDataToEndOfFile()
                    outBuf.append(trailingOut)
                    errBuf.append(trailingErr)

                    if process.terminationStatus == 0 {
                        gate.resume(with: .success(()))
                    } else {
                        let errStr = String(data: errBuf.snapshot(), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        let outStr = String(data: outBuf.snapshot(), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        let detail = errStr.isEmpty ? (outStr.isEmpty ? "同步命令执行失败（退出码 \(process.terminationStatus)）" : outStr) : errStr
                        gate.resume(with: .failure(ICostLocalSyncError.commandFailed(String(detail.suffix(360)))))
                    }
                }

                do {
                    try proc.run()
                } catch {
                    timeoutTask.cancel()
                    outHandle.readabilityHandler = nil
                    errHandle.readabilityHandler = nil
                    gate.resume(with: .failure(ICostLocalSyncError.commandFailed(error.localizedDescription)))
                }
            }
        } onCancel: {
            if proc.isRunning {
                proc.terminate()
            }
            outHandle.readabilityHandler = nil
            errHandle.readabilityHandler = nil
        }
    }

    // MARK: - Embedded Read-Only Syncer Engine

    private static let packageJSONContent = """
    {
      "name": "nomi-icost-sync",
      "version": "1.0.0",
      "private": true,
      "dependencies": {
        "realm": "20.2.0"
      }
    }
    """

    private static let readerJSContent = #"""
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
      return process.env.ICOST_DB_PATH || DEFAULT_DB_PATH;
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
      if (!fs.existsSync(dbPath)) return null;
      const st = fs.statSync(dbPath);
      return { dbPath, mtimeMs: Math.round(st.mtimeMs), sizeBytes: st.size };
    }

    function safeStr(v, fallback = '') {
      if (v === null || v === undefined) return fallback;
      return String(v);
    }

    function safeBool(v) { return Boolean(v); }
    function hasClass(realm, className) { return realm.schema.some((s) => s.name === className); }

    function readICostSnapshot(dbPath = resolveDbPath()) {
      const stats = getDbFileStats(dbPath);
      if (!stats) throw new Error(`iCost database not found at ${dbPath}`);

      const tempDir = fs.mkdtempSync(path.join(os.tmpdir(), 'nomi-icost-ro-'));
      const tempDbPath = path.join(tempDir, 'snapshot.realm');
      fs.copyFileSync(dbPath, tempDbPath);

      let realm = null;
      try {
        realm = new Realm({ path: tempDbPath });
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
          books.push({ p_key: '', title: '默认账本', currency: 'CNY', is_archived: false, record_count: 0 });
        }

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

        const categories = [];
        const catByKey = new Map();
        if (hasClass(realm, 'ICRecordTypeModelV2')) {
          for (const c of Array.from(realm.objects('ICRecordTypeModelV2'))) {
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

        const tagTitleByKey = new Map();
        if (hasClass(realm, 'ICRecordTagModel')) {
          for (const t of realm.objects('ICRecordTagModel')) {
            const pKey = safeStr(t.pKey);
            const title = safeStr(t.title);
            if (pKey && title) tagTitleByKey.set(pKey, title);
          }
        }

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

        for (const b of books) b.record_count = bookCounts.get(b.p_key) || 0;
        for (const a of accounts) a.record_count = accCounts.get(a.p_key) || 0;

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
        if (realm) { try { realm.close(); } catch {} }
        try { fs.rmSync(tempDir, { recursive: true, force: true }); } catch {}
      }
    }

    module.exports = { resolveDbPath, getDbFileStats, readICostVersion, readICostSnapshot };
    """#

    private static let syncerJSContent = #"""
    'use strict';
    const fs = require('fs');
    const os = require('os');
    const path = require('path');
    const { resolveDbPath, getDbFileStats, readICostVersion, readICostSnapshot } = require('./reader');

    const CONFIG_PATH = path.join(os.homedir(), '.config', 'nomi', 'icost-sync.json');

    function loadConfig() {
      let fileCfg = {};
      if (fs.existsSync(CONFIG_PATH)) {
        try { fileCfg = JSON.parse(fs.readFileSync(CONFIG_PATH, 'utf8')); } catch {}
      }
      return {
        serverUrl: (process.env.NOMI_SERVER_URL || fileCfg.serverUrl || '').replace(/\/+$/, ''),
        syncToken: (process.env.NOMI_SYNC_TOKEN || fileCfg.syncToken || '').trim(),
        dbPath: process.env.ICOST_DB_PATH || fileCfg.dbPath || resolveDbPath(),
        intervalSeconds: Number(process.env.SYNC_INTERVAL_SECONDS || fileCfg.intervalSeconds || 1800),
      };
    }

    async function apiFetch(cfg, endpoint, options = {}) {
      const url = `${cfg.serverUrl}${endpoint}`;
      const headers = {
        Authorization: `Bearer ${cfg.syncToken}`,
        ...(options.body ? { 'Content-Type': 'application/json' } : {}),
        ...(options.headers || {}),
      };
      const res = await fetch(url, { ...options, headers });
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
      return { mtimeMs: snapshot.db_mtime_ms, sizeBytes: snapshot.db_size_bytes, response: res };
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
    }

    async function runDaemon(cfg) {
      let lastSyncedMtime = 0;
      let lastSyncedSize = 0;
      let lastPeriodicCheckAt = 0;
      let backoffMs = 2000;

      async function syncIfChanged(force = false) {
        const stats = getDbFileStats(cfg.dbPath);
        if (!stats) return;
        if (force || stats.mtimeMs !== lastSyncedMtime || stats.sizeBytes !== lastSyncedSize) {
          const done = await pushFullSync(cfg);
          lastSyncedMtime = done.mtimeMs;
          lastSyncedSize = done.sizeBytes;
        } else {
          await pushNoop(cfg, stats);
        }
        lastPeriodicCheckAt = Date.now();
      }

      try { await syncIfChanged(true); } catch {}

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
          const signal = await apiFetch(cfg, '/api/icost/sync-signal?timeout=25', { method: 'GET' });
          backoffMs = 2000;
          if (signal && signal.sync_requested) {
            await syncIfChanged(signal.reason === 'manual');
          }
        } catch {
          await new Promise((r) => setTimeout(r, backoffMs));
          backoffMs = Math.min(backoffMs * 2, 60000);
        }
      }
    }

    async function main() {
      const args = process.argv.slice(2);
      const cfg = loadConfig();
      if (!cfg.serverUrl || !cfg.syncToken) {
        throw new Error('Missing serverUrl or syncToken');
      }
      if (args.includes('--daemon')) {
        await runDaemon(cfg);
      } else {
        await pushFullSync(cfg);
        process.exit(0);
      }
    }

    main().catch((err) => {
      console.error(err.message);
      process.exit(1);
    });
    """#
    #endif
}
