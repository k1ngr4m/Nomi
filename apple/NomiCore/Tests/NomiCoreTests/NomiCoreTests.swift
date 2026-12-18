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
}
