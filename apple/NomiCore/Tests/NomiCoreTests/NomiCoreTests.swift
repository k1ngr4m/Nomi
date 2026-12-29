import Foundation
import Testing
@testable import NomiCore

@Suite("NomiCore Tests")
struct NomiCoreTests {
    @Test("SSELineParser parses multi-event stream cleanly")
    func testSSELineParser() {
        var parser = SSELineParser()
        #expect(parser.feed(line: "event: delta") == nil)
        #expect(parser.feed(line: "data: {\"text\":\"你好\"}") == nil)
        let ev1 = parser.feed(line: "")
        #expect(ev1 == SSEEvent(event: "delta", data: "{\"text\":\"你好\"}"))

        #expect(parser.feed(line: ": keepalive") == nil)
        #expect(parser.feed(line: "event: done") == nil)
        #expect(parser.feed(line: "data: {\"id\":\"1\"}") == nil)
        let ev2 = parser.feed(line: "")
        #expect(ev2 == SSEEvent(event: "done", data: "{\"id\":\"1\"}"))
    }

    @Test("SSELineParser raw byte feeding preserves empty-line delimiters")
    func testSSEByteFeeding() {
        var parser = SSELineParser()
        var buffer: [UInt8] = []
        let payload = "event: delta\ndata: {\"text\":\"你好\"}\n\nevent: delta\ndata: {\"text\":\"世界\"}\n\n"
        let events = parser.feedBytes(Array(payload.utf8), buffer: &buffer)
        #expect(events.count == 2)
        #expect(events[0] == SSEEvent(event: "delta", data: "{\"text\":\"你好\"}"))
        #expect(events[1] == SSEEvent(event: "delta", data: "{\"text\":\"世界\"}"))
    }

    @Test("NomiJSON decodes StreamMessage with fractional ISO8601 date and client actions")
    func testStreamMessageDecoding() throws {
        let json = """
        {
          "id": "msg-1",
          "role": "assistant",
          "content": "已为你准备好日程。",
          "metadata": {
            "client_actions": [
              {
                "action": "create_calendar_event",
                "title": "Nomi 产品评审",
                "start_at": "2026-12-19T15:00:00+08:00",
                "end_at": "2026-12-19T16:00:00+08:00",
                "notes": "讨论 Phase 2"
              }
            ],
            "memory_ids": ["mem-1"]
          },
          "created_at": "2026-12-18T05:30:12.123456Z"
        }
        """
        let data = try #require(json.data(using: .utf8))
        let msg = try NomiJSON.makeDecoder().decode(StreamMessage.self, from: data)
        #expect(msg.id == "msg-1")
        #expect(msg.role == .assistant)
        #expect(msg.metadata.clientActions?.count == 1)
        #expect(msg.metadata.clientActions?.first?.title == "Nomi 产品评审")
    }

    @Test("NomiJSON decodes Briefing payload with legacy defaults and structured cards")
    func testBriefingDecoding() throws {
        // Legacy briefing without period / cards
        let legacyJSON = """
        {
          "id": "b-1",
          "briefing_date": "2026-12-18",
          "title": "早安，今天的 2 个重点",
          "summary_markdown": "### 今日概览",
          "highlights": ["上午评审", "下午写代码"],
          "is_read": false,
          "generated_at": "2026-12-18T00:00:00Z"
        }
        """
        let legacyData = try #require(legacyJSON.data(using: .utf8))
        let legacy = try NomiJSON.makeDecoder().decode(Briefing.self, from: legacyData)
        #expect(legacy.briefingDate == "2026-12-18")
        #expect(legacy.period == .morning)
        #expect(legacy.cards.isEmpty)
        #expect(legacy.highlights.count == 2)
        #expect(legacy.isRead == false)

        // Structured evening briefing with DayBriefings bundle
        let bundleJSON = """
        {
          "date": "2026-12-23",
          "morning": null,
          "evening": {
            "id": "b-eve-1",
            "briefing_date": "2026-12-23",
            "period": "evening",
            "title": "晚安，今天的复盘与明日预告",
            "summary_markdown": "### 晚间复盘",
            "highlights": ["还有 1 项待办收尾"],
            "cards": [
              {
                "id": "card-1",
                "category": "今日复盘",
                "badge": "待收尾",
                "icon": "moon.stars",
                "accent": "indigo",
                "title": "还有 1 项待办待收尾",
                "summary": "睡前快速核对",
                "blocks": [
                  {
                    "tone": "warning",
                    "icon": "exclamationmark.triangle",
                    "label": "待核实",
                    "content": "确认明早 10 点的会议材料"
                  },
                  {
                    "tone": "action",
                    "icon": "sparkles",
                    "label": "今晚一步",
                    "content": "整理好文档后安心休息"
                  }
                ],
                "primary_action_label": "同步系统日历",
                "primary_action_type": "sync_calendar",
                "primary_action_prompt": "",
                "ask_prompt": "帮我复盘今天"
              }
            ],
            "is_read": false,
            "generated_at": "2026-12-23T13:15:00Z"
          }
        }
        """
        let bundleData = try #require(bundleJSON.data(using: .utf8))
        let bundle = try NomiJSON.makeDecoder().decode(DayBriefings.self, from: bundleData)
        #expect(bundle.date == "2026-12-23")
        #expect(bundle.morning == nil)
        let evening = try #require(bundle.evening)
        #expect(evening.period == .evening)
        #expect(evening.cards.count == 1)
        #expect(evening.cards[0].blocks.count == 2)
        #expect(evening.cards[0].blocks[0].tone == .warning)
        #expect(evening.cards[0].primaryActionType == .syncCalendar)
    }

    @Test("NomiJSON decodes LocationSnapshot and encodes LocationUpdateDraft")
    func testLocationSnapshotCoding() throws {
        let json = """
        {
          "id": "loc-1",
          "latitude": 31.2304,
          "longitude": 121.4737,
          "horizontal_accuracy": 12.5,
          "altitude": 5.0,
          "place_name": "人民广场",
          "locality": "上海市",
          "administrative_area": "上海市",
          "country": "中国",
          "formatted_address": "中国上海市黄浦区人民广场",
          "device_name": "iPhone",
          "source": "apple_app",
          "recorded_at": "2026-12-18T08:00:00Z",
          "created_at": "2026-12-18T08:00:01Z"
        }
        """
        let data = try #require(json.data(using: .utf8))
        let snap = try NomiJSON.makeDecoder().decode(LocationSnapshot.self, from: data)
        #expect(snap.id == "loc-1")
        #expect(snap.displayTitle == "人民广场")
        #expect(snap.displaySubtitle == "中国上海市黄浦区人民广场")
        #expect(snap.horizontalAccuracy == 12.5)

        let draft = LocationUpdateDraft(
            latitude: 31.17,
            longitude: 121.40,
            horizontalAccuracy: 15,
            placeName: "漕河泾",
            locality: "上海市",
            formattedAddress: "中国上海市徐汇区漕河泾",
            deviceName: "Mac"
        )
        let encoded = try NomiJSON.makeEncoder().encode(draft)
        let encodedStr = try #require(String(data: encoded, encoding: .utf8))
        #expect(encodedStr.contains("\"place_name\":\"漕河泾\""))
        #expect(encodedStr.contains("\"formatted_address\":\"中国上海市徐汇区漕河泾\""))
    }

    @Test("NomiAppState detects location-dependent user prompts")
    @MainActor
    func testMessageNeedsLocation() {
        #expect(NomiAppState.messageNeedsLocation("附近有什么好吃的咖啡馆？") == true)
        #expect(NomiAppState.messageNeedsLocation("今天天气怎么样，需要带伞吗") == true)
        #expect(NomiAppState.messageNeedsLocation("我现在去机场怎么走") == true)
        #expect(NomiAppState.messageNeedsLocation("结合我现在的位置和今天的安排，帮我规划接下来两小时。") == true)
        #expect(NomiAppState.messageNeedsLocation("晚上准备出门遛狗，帮我安排一下") == true)
        #expect(NomiAppState.messageNeedsLocation("帮我润色一下这段周报") == false)
    }

    @Test("NomiJSON decodes AuthResponse and NomiUser payload")
    func testAuthResponseDecoding() throws {
        let json = """
        {
          "access_token": "nomi_sess_abc123",
          "token_type": "bearer",
          "expires_at": "2027-06-20T00:00:00Z",
          "user": {
            "id": "user-1",
            "email": "alice@example.com",
            "username": "alice",
            "display_name": "Alice",
            "is_admin": true,
            "has_password": true,
            "has_apple_linked": false,
            "shortcut_token": "nomi_sc_xyz789",
            "created_at": "2026-12-22T05:00:00Z"
          }
        }
        """
        let data = try #require(json.data(using: .utf8))
        let auth = try NomiJSON.makeDecoder().decode(AuthResponse.self, from: data)
        #expect(auth.accessToken == "nomi_sess_abc123")
        #expect(auth.user.accountLabel == "alice@example.com")
        #expect(auth.user.shortcutToken == "nomi_sc_xyz789")
        #expect(auth.user.isAdmin == true)
    }

    @Test("NomiJSON decodes QWeatherConfig, QWeatherTestResult and encodes QWeatherConfigDraft")
    func testQWeatherCoding() throws {
        let json = """
        {
          "is_enabled": true,
          "api_host": "demo.re.qweatherapi.com",
          "api_key_masked": "qw-k...6789",
          "has_api_key": true,
          "auth_mode": "api_key",
          "default_city": "上海",
          "is_configured": true
        }
        """
        let data = try #require(json.data(using: .utf8))
        let cfg = try NomiJSON.makeDecoder().decode(QWeatherConfig.self, from: data)
        #expect(cfg.isEnabled == true)
        #expect(cfg.apiHost == "demo.re.qweatherapi.com")
        #expect(cfg.hasAPIKey == true)
        #expect(cfg.authMode == "api_key")
        #expect(cfg.defaultCity == "上海")
        #expect(cfg.isConfigured == true)

        let testJson = """
        {
          "ok": true,
          "message": "连接成功（API Key 鉴权）",
          "sample_city": "北京 (101010100)",
          "auth_mode": "api_key"
        }
        """
        let testData = try #require(testJson.data(using: .utf8))
        let testResult = try NomiJSON.makeDecoder().decode(QWeatherTestResult.self, from: testData)
        #expect(testResult.ok == true)
        #expect(testResult.sampleCity == "北京 (101010100)")

        let draft = QWeatherConfigDraft(
            isEnabled: true,
            apiHost: "demo.re.qweatherapi.com",
            apiKey: "secret-key",
            defaultCity: "杭州"
        )
        let encoded = try NomiJSON.makeEncoder().encode(draft)
        let encodedStr = try #require(String(data: encoded, encoding: .utf8))
        #expect(encodedStr.contains("\"api_host\":\"demo.re.qweatherapi.com\""))
        #expect(encodedStr.contains("\"default_city\":\"杭州\""))
    }

    @Test("NomiJSON decodes TencentDocsConfig, TencentDocsConnectResult, and TencentDocsTestResult")
    func testTencentDocsCoding() throws {
        let connectJSON = """
        {
          "ok": true,
          "message": "连接成功 · 已验证 Tencent Docs MCP（可用 2 项文档能力）",
          "config": {
            "is_connected": true,
            "is_enabled": true,
            "has_token": true,
            "server_name": "Tencent Docs MCP",
            "tool_count": 2,
            "tool_names": ["search_docs", "read_doc"],
            "connected_at": "2026-12-22T08:00:00Z",
            "last_verified_at": "2026-12-22T08:00:00Z",
            "last_error": "",
            "auth_url": "https://docs.qq.com/scenario/open-claw.html?nlc=1"
          }
        }
        """
        let connectData = try #require(connectJSON.data(using: .utf8))
        let connectRes = try NomiJSON.makeDecoder().decode(TencentDocsConnectResult.self, from: connectData)
        #expect(connectRes.ok == true)
        #expect(connectRes.config.isConnected == true)
        #expect(connectRes.config.isEnabled == true)
        #expect(connectRes.config.toolCount == 2)
        #expect(connectRes.config.toolNames == ["search_docs", "read_doc"])
        #expect(connectRes.config.authURL == "https://docs.qq.com/scenario/open-claw.html?nlc=1")

        let testJSON = """
        {
          "ok": true,
          "message": "连接正常",
          "server_name": "Tencent Docs MCP",
          "tool_count": 2,
          "tool_names": ["search_docs", "read_doc"]
        }
        """
        let testData = try #require(testJSON.data(using: .utf8))
        let testRes = try NomiJSON.makeDecoder().decode(TencentDocsTestResult.self, from: testData)
        #expect(testRes.ok == true)
        #expect(testRes.serverName == "Tencent Docs MCP")
        #expect(testRes.toolCount == 2)
    }

    @Test("NomiJSON decodes TencentMapConfig, TencentMapConnectResult, and TencentMapTestResult")
    func testTencentMapCoding() throws {
        let connectJSON = """
        {
          "ok": true,
          "message": "连接成功 · 已验证 Tencent Map LBS MCP Service（可用 3 项地图能力）",
          "config": {
            "is_connected": true,
            "is_enabled": true,
            "has_key": true,
            "server_name": "Tencent Map LBS MCP Service",
            "tool_count": 3,
            "tool_names": ["placeSearchNearby", "directionDriving", "weather"],
            "connected_at": "2026-12-22T08:00:00Z",
            "last_verified_at": "2026-12-22T08:00:00Z",
            "last_error": "",
            "guide_url": "https://lbs.qq.com/service/webService/webServiceGuide/webServiceOverview",
            "quick_key_url": "https://lbs.qq.com/dev/console/key/add",
            "faq_url": "https://lbs.qq.com/faq/accountQuota/faqKey",
            "console_url": "https://lbs.qq.com/dev/console/application/mine"
          }
        }
        """
        let connectData = try #require(connectJSON.data(using: .utf8))
        let connectRes = try NomiJSON.makeDecoder().decode(TencentMapConnectResult.self, from: connectData)
        #expect(connectRes.ok == true)
        #expect(connectRes.config.isConnected == true)
        #expect(connectRes.config.isEnabled == true)
        #expect(connectRes.config.hasKey == true)
        #expect(connectRes.config.toolCount == 3)
        #expect(connectRes.config.toolNames == ["placeSearchNearby", "directionDriving", "weather"])
        #expect(connectRes.config.quickKeyURL == "https://lbs.qq.com/dev/console/key/add")

        let testJSON = """
        {
          "ok": true,
          "message": "连接正常",
          "server_name": "Tencent Map LBS MCP Service",
          "tool_count": 3,
          "tool_names": ["placeSearchNearby", "directionDriving", "weather"]
        }
        """
        let testData = try #require(testJSON.data(using: .utf8))
        let testRes = try NomiJSON.makeDecoder().decode(TencentMapTestResult.self, from: testData)
        #expect(testRes.ok == true)
        #expect(testRes.serverName == "Tencent Map LBS MCP Service")
        #expect(testRes.toolCount == 3)
    }

    @Test("NomiJSON decodes AppleHealthState and encodes AppleHealthSyncDraft")
    @MainActor
    func testAppleHealthCodingAndIntent() throws {
        let json = """
        {
          "is_enabled": true,
          "has_data": true,
          "synced_at": "2026-12-22T06:00:00Z",
          "device_name": "iPhone 16 Pro",
          "days_covered": 1,
          "profile": {
            "biological_sex": "男",
            "age": 29,
            "blood_type": "O+",
            "height_cm": 176.5,
            "latest_weight_kg": 69.2,
            "latest_bmi": 22.2,
            "latest_body_fat_pct": 16.8
          },
          "today": {
            "date": "2026-12-22",
            "steps": 8420,
            "active_energy_kcal": 485.0,
            "sleep_hours": 7.2,
            "resting_heart_rate": 58.0,
            "extra_metrics": {"步行速度": "4.8 km/h"}
          },
          "daily_summaries": [
            {
              "date": "2026-12-22",
              "steps": 8420,
              "active_energy_kcal": 485.0,
              "sleep_hours": 7.2,
              "resting_heart_rate": 58.0,
              "extra_metrics": {"步行速度": "4.8 km/h"}
            }
          ],
          "latest_metrics": [
            {
              "key": "blood_pressure",
              "label": "血压",
              "category": "vitals",
              "value_text": "118/76 mmHg",
              "recorded_at": "2026-12-21T22:00:00Z"
            }
          ],
          "recent_workouts": [
            {
              "activity_type": "跑步",
              "start_at": "2026-12-22T00:10:00Z",
              "end_at": "2026-12-22T00:45:00Z",
              "duration_minutes": 35.0,
              "energy_kcal": 340.0,
              "distance_km": 5.4,
              "source_name": "Apple Watch"
            }
          ]
        }
        """
        let data = try #require(json.data(using: .utf8))
        let state = try NomiJSON.makeDecoder().decode(AppleHealthState.self, from: data)
        #expect(state.isEnabled == true)
        #expect(state.hasData == true)
        #expect(state.today?.steps == 8420)
        #expect(state.today?.sleepHours == 7.2)
        #expect(state.recentWorkouts.first?.activityType == "跑步")

        let draft = AppleHealthSyncDraft(
            deviceName: "iPhone",
            dailySummaries: [AppleHealthDailySummary(date: "2026-12-22", steps: 5000, sleepHours: 7.5)]
        )
        let encoded = try NomiJSON.makeEncoder().encode(draft)
        let encodedStr = try #require(String(data: encoded, encoding: .utf8))
        #expect(encodedStr.contains("\"steps\":5000"))
        #expect(encodedStr.contains("\"sleep_hours\":7.5"))

        #expect(NomiAppState.messageNeedsHealth("我昨晚睡眠怎么样？") == true)
        #expect(NomiAppState.messageNeedsHealth("今天步数够不够？") == true)
        #expect(NomiAppState.messageNeedsHealth("帮我润色一段邮件") == false)
    }

    @Test("NomiJSON decodes ConnectedDevice and encodes DeviceHeartbeatPayload")
    func testConnectedDeviceCoding() throws {
        let json = """
        {
          "device_id": "ios-1234",
          "device_name": "iPhone 15 Pro",
          "device_type": "iphone",
          "model_name": "iPhone 15 Pro",
          "os_name": "iOS",
          "os_version": "18.3",
          "is_current": true,
          "is_online": true,
          "is_logged_in": true,
          "last_seen_at": "2026-12-22T06:04:00Z",
          "permissions": [
            {
              "key": "location",
              "system_status": "authorized",
              "sharing_enabled": true,
              "last_uploaded_at": "2026-12-22T06:04:00Z"
            },
            {
              "key": "apple_health",
              "system_status": "authorized",
              "sharing_enabled": true,
              "last_uploaded_at": "2026-12-22T06:04:00Z"
            },
            {
              "key": "calendar",
              "system_status": "denied",
              "sharing_enabled": false,
              "last_uploaded_at": null
            },
            {
              "key": "reminders",
              "system_status": "not_determined",
              "sharing_enabled": false,
              "last_uploaded_at": null
            }
          ],
          "created_at": "2026-12-22T05:00:00Z",
          "updated_at": "2026-12-22T06:04:00Z"
        }
        """
        let data = try #require(json.data(using: .utf8))
        let device = try NomiJSON.makeDecoder().decode(ConnectedDevice.self, from: data)
        #expect(device.deviceID == "ios-1234")
        #expect(device.deviceType == .iphone)
        #expect(device.listTitle == "iPhone 15 Pro (iOS 18.3)")
        #expect(device.statusDisplayText == "本机 · 在线")
        #expect(device.permissions.count == 4)
        #expect(device.permission(for: .location)?.sharingEnabled == true)
        #expect(device.permission(for: .calendar)?.systemStatus == .denied)

        let profile = DeviceProfile(
            deviceID: "mac-5678",
            deviceName: "好吃哈奇的 MacBook Pro",
            deviceType: .mac,
            modelName: "MacBook Pro",
            osName: "macOS",
            osVersion: "15.3"
        )
        let hb = DeviceHeartbeatPayload(
            profile: profile,
            permissions: [
                DevicePermissionReport(key: .location, systemStatus: .authorized),
                DevicePermissionReport(key: .calendar, systemStatus: .authorized),
            ]
        )
        let encoded = try NomiJSON.makeEncoder().encode(hb)
        let encodedStr = try #require(String(data: encoded, encoding: .utf8))
        #expect(encodedStr.contains("\"device_id\":\"mac-5678\""))
        #expect(encodedStr.contains("\"device_type\":\"mac\""))
        #expect(encodedStr.contains("\"system_status\":\"authorized\""))
    }

    @Test("MarkdownBlockParser parses headings, lists, quotes, tables, rules, and streaming code blocks")
    func testMarkdownBlockParser() {
        let sample = """
        # 今日总结

        这是一段包含 **粗体** 和 `inline` 的文字。

        - [x] 完成连接设备开发
        - [ ] 适配对话 Markdown
          - 子项说明

        1. 第一步
        2. 第二步

        > 提示：这是一段引用
        > - 引用里的列表

        | 项目 | 状态 | 进度 |
        | :--- | :---: | ---: |
        | 后端 | 完成 | 100% |
        | 客户端 | 进行中 | 90% |

        ---

        ```swift
        let greeting = "Hello Nomi"
        print(greeting)
        ```
        """

        let blocks = MarkdownBlockParser.parse(sample)
        #expect(blocks.count == 8)
        #expect(blocks[0] == .heading(level: 1, text: "今日总结"))
        #expect(blocks[1] == .paragraph(text: "这是一段包含 **粗体** 和 `inline` 的文字。"))
        if case let .bulletList(items) = blocks[2] {
            #expect(items.count == 3)
            #expect(items[0].isTask && items[0].isChecked)
            #expect(items[1].isTask && !items[1].isChecked)
            #expect(items[2].indentLevel == 1)
        } else {
            Issue.record("Expected bulletList at index 2")
        }
        if case let .orderedList(items) = blocks[3] {
            #expect(items.count == 2)
            #expect(items[0].marker == "1.")
            #expect(items[1].marker == "2.")
        } else {
            Issue.record("Expected orderedList at index 3")
        }
        if case let .blockquote(inner) = blocks[4] {
            #expect(inner.count == 2)
        } else {
            Issue.record("Expected blockquote at index 4")
        }
        if case let .table(headers, alignments, rows) = blocks[5] {
            #expect(headers == ["项目", "状态", "进度"])
            #expect(alignments == [.leading, .center, .trailing])
            #expect(rows.count == 2)
            #expect(rows[0] == ["后端", "完成", "100%"])
        } else {
            Issue.record("Expected table at index 5")
        }
        #expect(blocks[6] == .thematicBreak)
        #expect(blocks[7] == .codeBlock(language: "swift", code: "let greeting = \"Hello Nomi\"\nprint(greeting)", isClosed: true))

        // Streaming unclosed code fence should still parse gracefully
        let streaming = "正在写代码：\n\n```python\ndef hello():\n    return 42"
        let streamingBlocks = MarkdownBlockParser.parse(streaming)
        #expect(streamingBlocks.count == 2)
        #expect(streamingBlocks[1] == .codeBlock(language: "python", code: "def hello():\n    return 42", isClosed: false))
    }

    @Test("MarkdownInlineParser renders CJK punctuation-flanked bold and strikethrough cleanly")
    func testMarkdownInlineCJKFlanking() {
        let samples = [
            ("**今晚建议：**留出 8 小时左右的睡眠窗口", "今晚建议：留出 8 小时左右的睡眠窗口", "今晚建议："),
            ("**今晚建议： **留出 8 小时", "今晚建议： 留出 8 小时", "今晚建议："),
            ("这是**「重点」**内容", "这是「重点」内容", "「重点」"),
            ("**（补充）**说明", "（补充）说明", "（补充）"),
        ]

        for (raw, expectedPlain, expectedBold) in samples {
            let parsed = MarkdownInlineParser.parseInline(raw)
            let plain = String(parsed.characters)
            #expect(plain == expectedPlain)
            #expect(!plain.contains("**"))
            #expect(!plain.contains("\u{E000}"))
            let boldRuns = parsed.runs
                .filter { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true }
                .map { String(parsed[$0.range].characters) }
            #expect(boldRuns.contains(expectedBold))
        }

        // Inline code spans with ** must NOT be modified
        let codeSample = MarkdownInlineParser.parseInline("请保留 `**原文**` 里的星号")
        #expect(String(codeSample.characters) == "请保留 **原文** 里的星号")

        // Math expression `2 ** 3 ** 4` should stay untouched
        let mathSample = MarkdownInlineParser.parseInline("2 ** 3 ** 4")
        #expect(String(mathSample.characters) == "2 ** 3 ** 4")
    }

    @Test("NomiJSON decodes MemoryFolder, MemoryItem with title/folder, and AppleHealthWeeklyReport")
    func testMemoryFoldersAndHealthWeeklyReportCoding() throws {
        let folderJSON = """
        {
          "id": "folder-1",
          "name": "关于电池",
          "icon": "folder",
          "item_count": 2,
          "created_at": "2026-12-22T08:00:00Z",
          "updated_at": "2026-12-22T08:00:00Z"
        }
        """
        let folder = try NomiJSON.makeDecoder().decode(MemoryFolder.self, from: #require(folderJSON.data(using: .utf8)))
        #expect(folder.name == "关于电池")
        #expect(folder.itemCount == 2)

        let memoryJSON = """
        {
          "id": "mem-10",
          "category": "health",
          "folder_id": "folder-1",
          "folder_name": "关于电池",
          "title": "睡眠基线",
          "content": "## 睡眠基线\\n\\n每晚 7 小时 30 分钟",
          "importance": 5,
          "source_message_id": null,
          "created_at": "2026-12-22T08:00:00Z",
          "updated_at": "2026-12-22T09:00:00Z"
        }
        """
        let mem = try NomiJSON.makeDecoder().decode(MemoryItem.self, from: #require(memoryJSON.data(using: .utf8)))
        #expect(mem.category == .health)
        #expect(mem.folderID == "folder-1")
        #expect(mem.folderName == "关于电池")
        #expect(mem.displayTitle == "睡眠基线")
        #expect(mem.bucketDisplayName == "关于电池")

        let reportJSON = """
        {
          "week_key": "2026-10-12..2026-10-18",
          "start_date": "2026-10-12",
          "end_date": "2026-10-18",
          "title": "健康周报 · 2026-10-12 ~ 10-18",
          "preview": "上周平均每晚 7 小时 57 分，比前一周多 42 分钟",
          "summary_markdown": "## 概览\\n睡眠表现优秀",
          "highlights": ["睡眠增加 42 分钟"],
          "is_ai_generated": true,
          "generated_at": "2026-10-19T00:00:00Z"
        }
        """
        let report = try NomiJSON.makeDecoder().decode(
            AppleHealthWeeklyReport.self,
            from: #require(reportJSON.data(using: .utf8))
        )
        #expect(report.weekKey == "2026-10-12..2026-10-18")
        #expect(report.isAIGenerated == true)
        #expect(report.highlights.count == 1)
    }

    @Test("NomiAppVersion parses Info.plist keys and formats display labels")
    func testAppVersionFormatting() {
        let parsed = NomiAppVersion.from(infoDictionary: [
            "CFBundleShortVersionString": "0.2.0",
            "CFBundleVersion": "2",
        ])
        #expect(parsed.marketingVersion == "0.2.0")
        #expect(parsed.buildNumber == "2")
        #expect(parsed.shortLabel == "v0.2.0")
        #expect(parsed.fullLabel == "v0.2.0 (2)")

        let devParsed = NomiAppVersion.from(
            infoDictionary: [
                "CFBundleShortVersionString": "0.3.1",
                "CFBundleVersion": "5",
            ],
            platformDisplayVersion: "0.3.1.0002"
        )
        #expect(devParsed.marketingVersion == "0.3.1")
        #expect(devParsed.displayVersion == "0.3.1.0002")
        #expect(devParsed.shortLabel == "v0.3.1.0002")
        #expect(devParsed.fullLabel == "v0.3.1.0002 (5)")

        let fallback = NomiAppVersion.from(infoDictionary: nil)
        #expect(fallback.marketingVersion == "0.0.0")
        #expect(fallback.buildNumber == "1")
    }

    @Test("NomiJSON decodes McDonaldsConfig, McDonaldsConnectResult, and McDonaldsTestResult")
    func testMcDonaldsDecoding() throws {
        let connectJSON = """
        {
          "ok": true,
          "message": "连接成功",
          "config": {
            "is_connected": true,
            "is_enabled": true,
            "has_token": true,
            "server_name": "麦当劳中国 MCP",
            "tool_count": 3,
            "tool_names": ["query-my-coupons", "query-meals", "calculate-price"],
            "connected_at": "2026-12-23T08:00:00Z",
            "last_verified_at": "2026-12-23T08:05:00Z",
            "last_error": "",
            "auth_url": "https://open.mcd.cn/mcp",
            "doc_url": "https://open.mcd.cn/mcp/doc"
          }
        }
        """
        let connectRes = try NomiJSON.makeDecoder().decode(
            McDonaldsConnectResult.self,
            from: #require(connectJSON.data(using: .utf8))
        )
        #expect(connectRes.ok == true)
        #expect(connectRes.config.isConnected == true)
        #expect(connectRes.config.isEnabled == true)
        #expect(connectRes.config.toolCount == 3)
        #expect(connectRes.config.authURL == "https://open.mcd.cn/mcp")

        let testJSON = """
        {
          "ok": true,
          "message": "连接正常",
          "server_name": "麦当劳中国 MCP",
          "tool_count": 3,
          "tool_names": ["query-my-coupons", "query-meals", "calculate-price"]
        }
        """
        let testRes = try NomiJSON.makeDecoder().decode(
            McDonaldsTestResult.self,
            from: #require(testJSON.data(using: .utf8))
        )
        #expect(testRes.ok == true)
        #expect(testRes.toolCount == 3)
    }

    @Test("NomiJSON decodes NomiSkill, MarketplaceSkill, and StreamMessage with used_skills and artifacts")
    func decodeSkillsAndArtifacts() throws {
        let skillJSON = """
        {
          "id": "sk-1",
          "slug": "pdf",
          "display_name": "PDF 助手",
          "description": "读取和生成 PDF 文件",
          "icon": "doc.richtext",
          "category": "document",
          "source_type": "official",
          "source_url": "",
          "author": "Nomi Official",
          "version": "1.0.0",
          "instructions_md": "# PDF",
          "references": [{"name": "guide.md", "content": "hello"}],
          "tools": ["pdf_read", "pdf_create"],
          "tool_labels": ["PDF 读取", "PDF 生成"],
          "has_unsupported_scripts": false,
          "unsupported_scripts": [],
          "is_enabled": true,
          "usage_count": 3,
          "last_used_at": "2026-12-23T10:00:00Z",
          "created_at": "2026-12-23T09:00:00Z",
          "updated_at": "2026-12-23T10:00:00Z"
        }
        """
        let skill = try NomiJSON.makeDecoder().decode(
            NomiSkill.self,
            from: #require(skillJSON.data(using: .utf8))
        )
        #expect(skill.slug == "pdf")
        #expect(skill.sourceType == .official)
        #expect(skill.sourceType.displayLabel == "官方")
        #expect(skill.tools == ["pdf_read", "pdf_create"])
        #expect(skill.references.count == 1)

        let msgJSON = """
        {
          "id": "msg-skill-1",
          "role": "assistant",
          "content": "已为你生成报告 PDF。",
          "metadata": {
            "used_skills": [
              {"slug": "pdf", "display_name": "PDF 助手", "description": "处理 PDF", "trigger_mode": "explicit"}
            ],
            "artifacts": [
              {"id": "art-1", "skill_slug": "pdf", "filename": "report.pdf", "mime_type": "application/pdf", "size_bytes": 12048, "created_at": "2026-12-23T10:05:00Z"}
            ]
          },
          "created_at": "2026-12-23T10:05:00.123Z"
        }
        """
        let message = try NomiJSON.makeDecoder().decode(
            StreamMessage.self,
            from: #require(msgJSON.data(using: .utf8))
        )
        #expect(message.metadata.usedSkills?.first?.slug == "pdf")
        #expect(message.metadata.usedSkills?.first?.triggerMode == "explicit")
        #expect(message.metadata.artifacts?.first?.filename == "report.pdf")
        #expect(message.metadata.artifacts?.first?.sizeBytes == 12048)
    }

    @Test("NomiJSON decodes PhotosState, photo search NomiClientAction, and enforces iPhone-only PhotoLibraryManager")
    func testPhotosModelsAndPlatformGuard() throws {
        let stateJSON = """
        {
          "is_enabled": true,
          "has_data": true,
          "authorization_scope": "limited",
          "device_id": "iphone-1",
          "device_name": "iPhone 16 Pro",
          "os_version": "18.3",
          "total_photos": 128,
          "total_videos": 9,
          "favorites_count": 14,
          "screenshots_count": 21,
          "albums": [
            {"id": "alb-1", "title": "旅行", "asset_count": 40, "album_type": "user"}
          ],
          "earliest_date": "2024-05-01T00:00:00Z",
          "latest_date": "2026-12-23T12:00:00Z",
          "synced_at": "2026-12-23T12:05:00Z"
        }
        """
        let state = try NomiJSON.makeDecoder().decode(
            PhotosState.self,
            from: #require(stateJSON.data(using: .utf8))
        )
        #expect(state.isEnabled == true)
        #expect(state.hasData == true)
        #expect(state.authorizationScope == "limited")
        #expect(state.totalPhotos == 128)
        #expect(state.albums.first?.title == "旅行")

        let actionJSON = """
        {
          "action": "search_photos",
          "title": "上周的旅行照片",
          "start_at": "2026-12-16T00:00:00+08:00",
          "end_at": "2026-12-23T23:59:59+08:00",
          "album": "旅行",
          "media_type": "image",
          "favorites_only": true,
          "screenshots_only": false,
          "limit": 12
        }
        """
        let action = try NomiJSON.makeDecoder().decode(
            NomiClientAction.self,
            from: #require(actionJSON.data(using: .utf8))
        )
        #expect(action.action == "search_photos")
        #expect(action.album == "旅行")
        #expect(action.mediaType == "image")
        #expect(action.favoritesOnly == true)
        #expect(action.limit == 12)

        #expect(DevicePermissionKey.photos.rawValue == "photos")
        let manager = PhotoLibraryManager()
        #if os(macOS)
        #expect(manager.isAvailable == false)
        #expect(manager.currentAuthorizationState() == .unsupported)
        #endif
    }

    @Test("LRC lyric parser merges bilingual translations and locates active line")
    func lrcLyricParserAndActiveLine() {
        let lrc = """
        [ti:晴天]
        [ar:周杰伦]
        [00:00.00]故事的小黄花
        [00:04.50]从出生那年就飘着
        [00:09.20]童年的荡秋千
        """
        let tlrc = """
        [00:00.00]The little yellow flower of the story
        [00:04.50]Drifting since the year of birth
        """
        let lines = LrcLyricParser.parse(lyric: lrc, tlyric: tlrc)
        #expect(lines.count == 3)
        #expect(lines[0].text == "故事的小黄花")
        #expect(lines[0].translation == "The little yellow flower of the story")
        #expect(lines[1].time == 4.5)
        #expect(lines[2].translation == nil)

        #expect(LrcLyricParser.activeLineIndex(in: lines, at: 0.0) == 0)
        #expect(LrcLyricParser.activeLineIndex(in: lines, at: 4.49) == 1)
        #expect(LrcLyricParser.activeLineIndex(in: lines, at: 12.0) == 2)

        // Plain untimed lyrics fallback
        let plain = LrcLyricParser.parse(lyric: "第一句歌词\n第二句歌词")
        #expect(plain.count == 2)
        #expect(plain[0].time == nil)
        #expect(LrcLyricParser.activeLineIndex(in: plain, at: 3.0) == nil)
    }

    @Test("MessageMetadata decodes music_tracks cards cleanly")
    func messageMetadataDecodesMusicTracks() throws {
        let json = """
        {
          "music_tracks": [
            {
              "id": "netease:186016",
              "platform": "netease",
              "platform_name": "网易云音乐",
              "song_id": "186016",
              "name": "晴天",
              "artist": "周杰伦",
              "album": "叶惠美",
              "pic_id": "109951165793855495",
              "url_id": "186016",
              "lyric_id": "186016",
              "cover_url": "https://p3.music.126.net/cover.jpg"
            }
          ]
        }
        """.data(using: .utf8)!
        let meta = try NomiJSON.makeDecoder().decode(MessageMetadata.self, from: json)
        #expect(meta.musicTracks?.count == 1)
        #expect(meta.musicTracks?.first?.platform == .netease)
        #expect(meta.musicTracks?.first?.name == "晴天")
        #expect(meta.musicTracks?.first?.platform.logoAssetName == "LogoNeteaseMusic")
    }

    @Test("CalendarSyncResult decodes incremental stats and formats toast messages")
    @MainActor
    func testCalendarSyncIncrementalToast() throws {
        let json = """
        {
          "synced_count": 53,
          "total_active": 53,
          "created_count": 1,
          "updated_count": 2,
          "deleted_count": 0,
          "changed_count": 3,
          "calendar_changed_count": 2,
          "reminder_changed_count": 1
        }
        """.data(using: .utf8)!
        let deltaResult = try NomiJSON.makeDecoder().decode(CalendarSyncResult.self, from: json)
        #expect(deltaResult.changedCount == 3)
        #expect(deltaResult.calendarChangedCount == 2)
        #expect(deltaResult.reminderChangedCount == 1)

        // Auto sync with changes pops incremental count
        #expect(
            NomiAppState.calendarSyncToastMessage(result: deltaResult, scope: .all, isManual: false)
                == "已增量同步 3 条系统日程与提醒"
        )
        #expect(
            NomiAppState.calendarSyncToastMessage(result: deltaResult, scope: .calendar, isManual: true)
                == "已增量同步 2 条日历日程"
        )
        #expect(
            NomiAppState.calendarSyncToastMessage(result: deltaResult, scope: .reminders, isManual: true)
                == "已增量同步 1 条待办提醒"
        )
        #expect(
            NomiAppState.calendarSyncToastMessage(result: deltaResult, scope: .all, isManual: true, silent: true)
                == nil
        )

        // Zero changes: auto sync stays silent, manual sync reports up-to-date
        let noChange = CalendarSyncResult(syncedCount: 53, totalActive: 53)
        #expect(NomiAppState.calendarSyncToastMessage(result: noChange, scope: .all, isManual: false) == nil)
        #expect(
            NomiAppState.calendarSyncToastMessage(result: noChange, scope: .all, isManual: true)
                == "系统日程与提醒已是最新"
        )
        #expect(
            NomiAppState.calendarSyncToastMessage(result: noChange, scope: .calendar, isManual: true)
                == "日历已是最新"
        )
        #expect(
            NomiAppState.calendarSyncToastMessage(result: noChange, scope: .reminders, isManual: true)
                == "待办提醒已是最新"
        )
    }

    @Test("BackgroundSyncPolicy enforces per-source cooldowns across triggers")
    func testBackgroundSyncPolicyCooldowns() {
        let policy = BackgroundSyncPolicy()
        let base = Date(timeIntervalSince1970: 1_766_000_000)

        // Never uploaded -> always due
        #expect(policy.shouldSync(key: .appleHealth, trigger: .bgAppRefresh, lastUploadedAt: nil, now: base) == true)
        #expect(policy.shouldSync(key: .photos, trigger: .bgAppRefresh, lastUploadedAt: nil, now: base) == true)

        // HealthKit immediate delivery (sleep/workout/weight) uses 2m cooldown vs 15m standard cooldown
        #expect(
            policy.shouldSync(
                key: .appleHealth,
                trigger: .healthImmediateDelivery,
                lastUploadedAt: base,
                now: base.addingTimeInterval(90)
            ) == false
        )
        #expect(
            policy.shouldSync(
                key: .appleHealth,
                trigger: .healthImmediateDelivery,
                lastUploadedAt: base,
                now: base.addingTimeInterval(130)
            ) == true
        )
        #expect(
            policy.shouldSync(
                key: .appleHealth,
                trigger: .healthDelivery,
                lastUploadedAt: base,
                now: base.addingTimeInterval(10 * 60)
            ) == false
        )
        #expect(
            policy.shouldSync(
                key: .appleHealth,
                trigger: .healthDelivery,
                lastUploadedAt: base,
                now: base.addingTimeInterval(16 * 60)
            ) == true
        )

        // Significant location uses 3m cooldown; periodic uses 30m
        #expect(
            policy.shouldSync(
                key: .location,
                trigger: .significantLocation,
                lastUploadedAt: base,
                now: base.addingTimeInterval(4 * 60)
            ) == true
        )
        #expect(
            policy.shouldSync(
                key: .location,
                trigger: .macPeriodic,
                lastUploadedAt: base,
                now: base.addingTimeInterval(10 * 60)
            ) == false
        )

        // EventKit change uses 1m cooldown; Photos change uses 5m cooldown
        #expect(
            policy.shouldSync(
                key: .calendar,
                trigger: .eventStoreChanged,
                lastUploadedAt: base,
                now: base.addingTimeInterval(65)
            ) == true
        )
        #expect(
            policy.shouldSync(
                key: .photos,
                trigger: .photoLibraryChanged,
                lastUploadedAt: base,
                now: base.addingTimeInterval(3 * 60)
            ) == false
        )
        #expect(
            policy.shouldSync(
                key: .photos,
                trigger: .photoLibraryChanged,
                lastUploadedAt: base,
                now: base.addingTimeInterval(6 * 60)
            ) == true
        )
    }

    @Test("DeviceIdentityStore persists and clears local background sync preferences")
    func testDeviceIdentitySyncPreferencesPersistence() throws {
        let suiteName = "com.kingram.nomi.tests.bg.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = DeviceIdentityStore(service: suiteName, defaults: defaults)
        // Defaults before explicit persistence
        #expect(store.isLocalSharingEnabled(.location) == true)
        #expect(store.isLocalSharingEnabled(.calendar) == true)
        #expect(store.isIntegrationEnabled(.appleHealth) == false)
        #expect(store.isIntegrationEnabled(.photos) == false)
        #expect(store.isIntegrationEnabled(.calendar) == true)

        store.setLocalSharingEnabled(false, for: .location)
        store.setIntegrationEnabled(true, for: .appleHealth)
        store.setIntegrationEnabled(true, for: .photos)

        #expect(store.isLocalSharingEnabled(.location) == false)
        #expect(store.isIntegrationEnabled(.appleHealth) == true)
        #expect(store.isIntegrationEnabled(.photos) == true)

        store.clearCachedSyncPreferences()
        #expect(store.isLocalSharingEnabled(.location) == true)
        #expect(store.isIntegrationEnabled(.appleHealth) == false)
        #expect(store.isIntegrationEnabled(.photos) == false)
    }

    @Test("NomiJSON decodes SFExpressConfig, SFExpressParcel, ConnectResult, TestResult, and RefreshResult")
    func testSFExpressModelsDecoding() throws {
        let configJSON = """
        {
          "is_connected": true,
          "is_enabled": true,
          "has_check_word": true,
          "partner_id": "YXKJ_DEMO_01",
          "environment": "sandbox",
          "default_check_phone": "1234,5678",
          "has_monthly_card": true,
          "monthly_card_masked": "755****4567",
          "tracked_parcel_count": 2,
          "active_parcel_count": 1,
          "connected_at": "2026-12-29T07:00:00Z",
          "last_verified_at": "2026-12-29T07:05:00Z",
          "last_error": "",
          "profiles": {
            "production": {
              "environment": "production",
              "is_connected": true,
              "has_check_word": true,
              "partner_id": "PROD_PARTNER_02",
              "default_check_phone": "6666",
              "has_monthly_card": false,
              "monthly_card_masked": "",
              "last_error": ""
            },
            "sandbox": {
              "environment": "sandbox",
              "is_connected": true,
              "has_check_word": true,
              "partner_id": "YXKJ_DEMO_01",
              "default_check_phone": "1234,5678",
              "has_monthly_card": true,
              "monthly_card_masked": "755****4567",
              "last_error": ""
            }
          },
          "console_url": "https://open.sf-express.com/",
          "doc_url": "https://open.sf-express.com/developSupport/734349"
        }
        """
        let config = try NomiJSON.makeDecoder().decode(
            SFExpressConfig.self,
            from: #require(configJSON.data(using: .utf8))
        )
        #expect(config.isConnected == true)
        #expect(config.environment == .sandbox)
        #expect(config.partnerId == "YXKJ_DEMO_01")
        #expect(config.defaultCheckPhone == "1234,5678")
        #expect(config.monthlyCardMasked == "755****4567")
        #expect(config.activeParcelCount == 1)
        #expect(config.anyConnected == true)
        #expect(config.connectedEnvironmentCount == 2)
        #expect(config.profile(for: .production).partnerId == "PROD_PARTNER_02")
        #expect(config.profile(for: .sandbox).partnerId == "YXKJ_DEMO_01")

        let refreshJSON = """
        {
          "ok": true,
          "message": "已刷新 1 个在途包裹",
          "refreshed_count": 1,
          "parcels": [
            {
              "waybill_no": "SF1011603494291",
              "label": "新耳机",
              "status_text": "派送中",
              "last_opcode": "44",
              "last_remark": "正在派送途中",
              "last_accept_address": "北京市",
              "last_accept_time": "2026-12-29 09:30:00",
              "promise_time": "2026-12-29 18:00:00",
              "is_delivered": false,
              "last_queried_at": "2026-12-29T07:05:00Z",
              "updated_at": "2026-12-29T07:05:00Z"
            }
          ]
        }
        """
        let refresh = try NomiJSON.makeDecoder().decode(
            SFExpressParcelRefreshResult.self,
            from: #require(refreshJSON.data(using: .utf8))
        )
        #expect(refresh.ok == true)
        #expect(refresh.refreshedCount == 1)
        #expect(refresh.parcels.first?.waybillNo == "SF1011603494291")
        #expect(refresh.parcels.first?.label == "新耳机")
        #expect(refresh.parcels.first?.isDelivered == false)

        let testJSON = """
        {
          "ok": true,
          "message": "连接正常",
          "environment": "production",
          "auth_mode": "oauth2"
        }
        """
        let testRes = try NomiJSON.makeDecoder().decode(
            SFExpressTestResult.self,
            from: #require(testJSON.data(using: .utf8))
        )
        #expect(testRes.ok == true)
        #expect(testRes.environment == .production)
        #expect(testRes.authMode == "oauth2")
    }
}
