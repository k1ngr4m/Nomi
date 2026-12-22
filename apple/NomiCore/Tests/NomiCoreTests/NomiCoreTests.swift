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

    @Test("NomiJSON decodes Briefing payload")
    func testBriefingDecoding() throws {
        let json = """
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
        let data = try #require(json.data(using: .utf8))
        let briefing = try NomiJSON.makeDecoder().decode(Briefing.self, from: data)
        #expect(briefing.briefingDate == "2026-12-18")
        #expect(briefing.highlights.count == 2)
        #expect(briefing.isRead == false)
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
}
