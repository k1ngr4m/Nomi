import AppIntents
import Foundation
import NomiCore

struct SyncSMSToNomiIntent: AppIntent {
    static let title: LocalizedStringResource = "同步短信到 Nomi"
    static let description = IntentDescription("将收到的短信发件人与内容直接同步到你的 Nomi 个人助理，无需手动配置 URL 或 Token。")
    static let openAppWhenRun: Bool = false

    @Parameter(title: "发件人", default: "")
    var sender: String

    @Parameter(title: "短信内容")
    var body: String

    static var parameterSummary: some ParameterSummary {
        Summary("将来自 \(\.$sender) 的短信 \(\.$body) 同步到 Nomi")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBody.isEmpty else {
            return .result(dialog: "短信内容为空，已跳过同步。")
        }

        let config = ServerConfigStore().load()
        guard !config.accessToken.isEmpty else {
            return .result(dialog: "请先打开 Nomi App 登录你的账号，然后再同步短信。")
        }
        let client = NomiAPIClient(baseURL: config.serverURL, accessToken: config.accessToken)
        let saved = try await client.ingestSMS(
            sender: sender.trimmingCharacters(in: .whitespacesAndNewlines),
            body: trimmedBody,
            source: "ios_app_intent"
        )
        return .result(dialog: "已将来自 \(saved.sender) 的短信同步到 Nomi。")
    }
}

struct NomiAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: SyncSMSToNomiIntent(),
            phrases: [
                "用 \(.applicationName) 同步短信",
                "同步短信到 \(.applicationName)"
            ],
            shortTitle: "同步短信到 Nomi",
            systemImageName: "message.fill"
        )
    }
}
