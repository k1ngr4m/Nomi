import SwiftUI
import CoreImage.CIFilterBuiltins
import NomiCore
#if canImport(UIKit)
import Photos
import PhotosUI
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

enum IntegrationCategory: String, CaseIterable, Identifiable {
    case all = "全部"
    case productivity = "办公协作"
    case life = "生活出行"
    case media = "影音娱乐"
    case native = "系统原生"

    var id: String { rawValue }
}

struct MailIntegrationSpec: Identifiable, Hashable {
    let id: String
    let name: String
    let subtitle: String
    let iconName: String
    let logoAsset: String
    let iconColors: [Color]
    let imapHost: String
    let imapPort: Int
    let emailPlaceholder: String
    let authCodeLabel: String
    let authCodeSteps: [String]
    let helpURL: String?

    static let presets: [MailIntegrationSpec] = [
        MailIntegrationSpec(
            id: "qq",
            name: "QQ 邮箱",
            subtitle: "查找邮件，梳理重点",
            iconName: "envelope.fill",
            logoAsset: "LogoQQMail",
            iconColors: [Color(red: 0.98, green: 0.72, blue: 0.14), Color(red: 0.95, green: 0.45, blue: 0.15)],
            imapHost: "imap.qq.com",
            imapPort: 993,
            emailPlaceholder: "例如 123456@qq.com",
            authCodeLabel: "16 位 IMAP 授权码",
            authCodeSteps: [
                "打开 QQ 邮箱网页版 → 顶部「设置」→「账号」",
                "向下滚动找到「POP3/IMAP/SMTP 服务」，开启「IMAP/SMTP 服务」",
                "按提示验证后复制生成的 16 位授权码粘贴到上方"
            ],
            helpURL: "https://mail.qq.com"
        ),
        MailIntegrationSpec(
            id: "163",
            name: "网易邮箱",
            subtitle: "查找邮件，梳理重点",
            iconName: "envelope.open.fill",
            logoAsset: "LogoNeteaseMail",
            iconColors: [Color(red: 0.85, green: 0.18, blue: 0.18), Color(red: 0.68, green: 0.10, blue: 0.14)],
            imapHost: "imap.163.com",
            imapPort: 993,
            emailPlaceholder: "例如 name@163.com",
            authCodeLabel: "客户端授权密码",
            authCodeSteps: [
                "登录网易邮箱网页版 → 顶部「设置」→「POP3/SMTP/IMAP」",
                "开启「IMAP/SMTP 服务」并新增客户端授权密码",
                "复制生成的授权密码粘贴到上方（已内置 163 安全握手）"
            ],
            helpURL: "https://mail.163.com"
        ),
        MailIntegrationSpec(
            id: "gmail",
            name: "Gmail",
            subtitle: "查找邮件，梳理重点",
            iconName: "tray.full.fill",
            logoAsset: "LogoGmail",
            iconColors: [Color(red: 0.92, green: 0.26, blue: 0.21), Color(red: 0.26, green: 0.52, blue: 0.96)],
            imapHost: "imap.gmail.com",
            imapPort: 993,
            emailPlaceholder: "例如 you@gmail.com",
            authCodeLabel: "Google 应用专用密码",
            authCodeSteps: [
                "前往 Google 账号「安全性」开启两步验证",
                "搜索「应用专用密码」并为 Nomi 创建一个 16 位密码",
                "将生成的 16 位密码粘贴到上方"
            ],
            helpURL: "https://myaccount.google.com/apppasswords"
        ),
        MailIntegrationSpec(
            id: "icloud",
            name: "iCloud 邮箱",
            subtitle: "查找邮件，梳理重点",
            iconName: "icloud.fill",
            logoAsset: "LogoICloudMail",
            iconColors: [Color(red: 0.22, green: 0.58, blue: 0.98), Color(red: 0.12, green: 0.42, blue: 0.88)],
            imapHost: "imap.mail.me.com",
            imapPort: 993,
            emailPlaceholder: "例如 you@icloud.com",
            authCodeLabel: "Apple App 专用密码",
            authCodeSteps: [
                "登录 account.apple.com →「登录与安全性」→「App 专用密码」",
                "生成一个新的 App 专用密码并粘贴到上方"
            ],
            helpURL: "https://account.apple.com"
        ),
        MailIntegrationSpec(
            id: "outlook",
            name: "Outlook",
            subtitle: "查找邮件，梳理重点",
            iconName: "paperplane.fill",
            logoAsset: "LogoOutlook",
            iconColors: [Color(red: 0.05, green: 0.45, blue: 0.82), Color(red: 0.02, green: 0.62, blue: 0.86)],
            imapHost: "outlook.office365.com",
            imapPort: 993,
            emailPlaceholder: "例如 you@outlook.com",
            authCodeLabel: "邮箱密码 / 应用密码",
            authCodeSteps: [
                "在 Outlook 网页版设置中确认已启用 IMAP 访问",
                "如已开启双重验证，请使用 Microsoft 账号应用密码"
            ],
            helpURL: "https://outlook.live.com"
        )
    ]
}

struct IntegrationsHubView: View {
    @Bindable var state: NomiAppState
    var isMacSettingsPane: Bool = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.macRightPaneTopInset) private var macRightPaneTopInset
    @State private var searchText: String = ""
    @State private var selectedCategory: IntegrationCategory = .all

    private var isEmbeddedInMacRightPane: Bool {
        macRightPaneTopInset > 0 && !isMacSettingsPane
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if isMacSettingsPane || isEmbeddedInMacRightPane {
                    HStack(alignment: .center, spacing: 12) {
                        if isEmbeddedInMacRightPane {
                            MacRightPaneBackButton()
                        }

                        Text(isMacSettingsPane ? "连接应用" : "应用与集成")
                            .font(.system(size: isEmbeddedInMacRightPane ? 24 : 20, weight: isEmbeddedInMacRightPane ? .bold : .semibold))
                            .foregroundStyle(NomiTheme.inkPrimary)

                        Spacer()

                        HStack(spacing: 6) {
                            Image(systemName: "magnifyingglass")
                                .font(.caption)
                                .foregroundStyle(NomiTheme.inkSecondary)
                            TextField("搜索应用与集成", text: $searchText)
                                .textFieldStyle(.plain)
                                .font(.subheadline)
                                .foregroundStyle(NomiTheme.inkPrimary)
                                .frame(width: 170)
                            if !searchText.isEmpty {
                                Button {
                                    searchText = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.caption)
                                        .foregroundStyle(NomiTheme.inkSecondary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(
                            colorScheme == .dark ? Color.white.opacity(0.07) : Color.white,
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().stroke(
                                colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.06),
                                lineWidth: 0.75
                            )
                        )
                    }
                    .padding(.bottom, 2)
                }

                // Category pills
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(IntegrationCategory.allCases) { cat in
                            Button {
                                selectedCategory = cat
                            } label: {
                                Text(cat.rawValue)
                                    .font(.subheadline.weight(.medium))
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 8)
                                    .background(
                                        selectedCategory == cat ? NomiTheme.inkPrimary : NomiTheme.surface,
                                        in: Capsule()
                                    )
                                    .foregroundStyle(
                                        selectedCategory == cat ? NomiTheme.canvas : NomiTheme.inkPrimary
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if selectedCategory == .all || selectedCategory == .productivity {
                    let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    let showWeCom = q.isEmpty
                        || "企业微信企微日程待办会议消息邮件文档微盘通讯录办公协作智能机器人".contains(q)
                        || "wecom".contains(q)
                        || "wxwork".contains(q)
                        || "wechat".contains(q)
                        || "work".contains(q)
                    let showTencentDocs = q.isEmpty
                        || "腾讯文档表格智能表格演示文稿幻灯片会议纪要办公协作".contains(q)
                        || "tencent".contains(q)
                        || "docs".contains(q)
                        || "mcp".contains(q)
                        || "qq".contains(q)
                    let showBaiduNetdisk = q.isEmpty
                        || "百度网盘百度云度盘网盘文件搜索语义检索分享容量云盘办公协作".contains(q)
                        || "baidu".contains(q)
                        || "netdisk".contains(q)
                        || "pan".contains(q)
                        || "mcp".contains(q)

                    if showWeCom || showTencentDocs || showBaiduNetdisk || !filteredMailSpecs.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("办公协作")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(NomiTheme.inkSecondary)
                                .padding(.leading, 4)

                            if showWeCom {
                                NavigationLink {
                                    WeComIntegrationDetailView(state: state)
                                } label: {
                                    wecomIntegrationRow
                                }
                                .buttonStyle(.plain)
                            }

                            if showTencentDocs {
                                NavigationLink {
                                    TencentDocsIntegrationDetailView(state: state)
                                } label: {
                                    tencentDocsIntegrationRow
                                }
                                .buttonStyle(.plain)
                            }

                            if showBaiduNetdisk {
                                NavigationLink {
                                    BaiduNetdiskIntegrationDetailView(state: state)
                                } label: {
                                    baiduNetdiskIntegrationRow
                                }
                                .buttonStyle(.plain)
                            }

                            ForEach(filteredMailSpecs) { spec in
                                let connected = connectedAccount(for: spec)
                                NavigationLink {
                                    MailIntegrationDetailView(state: state, spec: spec)
                                } label: {
                                    integrationRowContent(
                                        title: spec.name,
                                        subtitle: spec.subtitle,
                                        iconName: spec.iconName,
                                        iconColors: spec.iconColors,
                                        logoAsset: spec.logoAsset,
                                        isConnected: connected != nil
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                if selectedCategory == .all || selectedCategory == .life {
                    let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    let showTencentMap = q.isEmpty
                        || "腾讯地图位置服务地点路线导航周边附近天气出行生活出行生活服务".contains(q)
                        || "map".contains(q)
                        || "tencent".contains(q)
                        || "lbs".contains(q)
                        || "mcp".contains(q)
                        || "qq".contains(q)
                    let showWeather = q.isEmpty
                        || "和风天气预报气象空气质量预警生活服务生活出行".contains(q)
                        || "weather".contains(q)
                        || "qweather".contains(q)
                    let showMcDonalds = q.isEmpty
                        || "麦当劳麦门金拱门麦乐送麦咖啡优惠券积分点餐外卖自取餐饮美食生活出行生活服务".contains(q)
                        || "mcd".contains(q)
                        || "mcdonalds".contains(q)
                        || "mccafe".contains(q)
                        || "mcp".contains(q)
                    let showICost = q.isEmpty
                        || "icost记账账单账本开销支出收入预算资产财务对账生活出行生活服务".contains(q)
                        || "icost".contains(q)
                        || "cost".contains(q)
                    let showSFExpress = q.isEmpty
                        || "顺丰速运顺风快递物流单号包裹查件派送运费时效丰桥生活出行生活服务".contains(q)
                        || "sf".contains(q)
                        || "express".contains(q)
                        || "kuaidi".contains(q)

                    if showTencentMap || showWeather || showMcDonalds || showICost || showSFExpress {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("生活出行")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(NomiTheme.inkSecondary)
                                .padding(.leading, 4)

                            if showSFExpress {
                                NavigationLink {
                                    SFExpressIntegrationDetailView(state: state)
                                } label: {
                                    sfExpressIntegrationRow
                                }
                                .buttonStyle(.plain)
                            }

                            if showICost {
                                NavigationLink {
                                    ICostIntegrationDetailView(state: state)
                                } label: {
                                    icostIntegrationRow
                                }
                                .buttonStyle(.plain)
                            }

                            if showMcDonalds {
                                NavigationLink {
                                    McDonaldsIntegrationDetailView(state: state)
                                } label: {
                                    mcdonaldsIntegrationRow
                                }
                                .buttonStyle(.plain)
                            }

                            if showTencentMap {
                                NavigationLink {
                                    TencentMapIntegrationDetailView(state: state)
                                } label: {
                                    tencentMapIntegrationRow
                                }
                                .buttonStyle(.plain)
                            }

                            if showWeather {
                                NavigationLink {
                                    QWeatherIntegrationDetailView(state: state)
                                } label: {
                                    integrationRowContent(
                                        title: "和风天气",
                                        subtitle: weatherSubtitle,
                                        iconName: "cloud.sun.fill",
                                        iconColors: [Color(red: 0.14, green: 0.62, blue: 0.96), Color(red: 0.08, green: 0.42, blue: 0.86)],
                                        logoAsset: "LogoQWeather",
                                        isConnected: state.qweatherConfig.isConfigured && state.qweatherConfig.isEnabled
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                if selectedCategory == .all || selectedCategory == .media {
                    let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    let matchingMusicSpecs = MusicIntegrationSpec.presets.filter { spec in
                        q.isEmpty || spec.matchesSearch(q)
                    }
                    let showVod = q.isEmpty
                        || "vod影视电影电视剧动漫综艺视频播放m3u8点播资源".contains(q)
                        || "vod".contains(q)

                    if !matchingMusicSpecs.isEmpty || showVod {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("影音娱乐")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(NomiTheme.inkSecondary)
                                .padding(.leading, 4)

                            if showVod {
                                NavigationLink {
                                    VodHubDetailView(state: state)
                                } label: {
                                    integrationRowContent(
                                        title: "VOD 影视源",
                                        subtitle: "搜索并播放自定义影视源",
                                        iconName: "play.tv.fill",
                                        iconColors: [
                                            Color(red: 0.22, green: 0.42, blue: 0.92),
                                            Color(red: 0.48, green: 0.24, blue: 0.86)
                                        ],
                                        isConnected: state.enabledVodSourceCount > 0
                                    )
                                }
                                .buttonStyle(.plain)
                            }

                            ForEach(matchingMusicSpecs) { spec in
                                let cfg = state.musicConfig(for: spec.platform)
                                NavigationLink {
                                    MusicPlatformIntegrationDetailView(state: state, spec: spec)
                                } label: {
                                    integrationRowContent(
                                        title: spec.name,
                                        subtitle: spec.subtitle,
                                        iconName: "music.note",
                                        iconColors: spec.accentColors,
                                        logoAsset: spec.logoAsset,
                                        isConnected: cfg.isConnected && cfg.isEnabled
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                if selectedCategory == .all || selectedCategory == .native {
                    let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    let showCalendar = q.isEmpty || "日历日程苹果系统".contains(q) || "apple".contains(q) || "calendar".contains(q)
                    let showReminders = q.isEmpty || "提醒事项待办清单苹果系统".contains(q) || "apple".contains(q) || "reminder".contains(q) || "todo".contains(q)
                    let showLocation = q.isEmpty || "定位位置坐标地理天气出行".contains(q) || "location".contains(q) || "iphone".contains(q) || "gps".contains(q)
                    let showHealth = q.isEmpty || "苹果健康睡眠步数心率运动体能训练血氧体重健康数据".contains(q) || "apple".contains(q) || "health".contains(q)
                    let showPhotos = q.isEmpty || "照片相册图片视频图库苹果系统".contains(q) || "apple".contains(q) || "photo".contains(q) || "photos".contains(q)

                    if showCalendar || showReminders || showLocation || showHealth || showPhotos {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("系统原生")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(NomiTheme.inkSecondary)
                                .padding(.leading, 4)

                            if showCalendar {
                                NavigationLink {
                                    CalendarIntegrationDetailView(state: state)
                                } label: {
                                    integrationRowContent(
                                        title: "Apple 日历",
                                        subtitle: calendarSubtitle,
                                        iconName: "calendar",
                                        iconColors: [NomiTheme.accent, Color(red: 0.85, green: 0.34, blue: 0.24)],
                                        logoAsset: "LogoAppleCalendar",
                                        isConnected: state.calendarAuthStatus.isAuthorized && state.isLocalSharingEnabled(.calendar)
                                    )
                                }
                                .buttonStyle(.plain)
                            }

                            if showReminders {
                                NavigationLink {
                                    RemindersIntegrationDetailView(state: state)
                                } label: {
                                    integrationRowContent(
                                        title: "提醒事项",
                                        subtitle: remindersSubtitle,
                                        iconName: "checklist",
                                        iconColors: [Color(red: 0.20, green: 0.56, blue: 0.98), Color(red: 0.28, green: 0.38, blue: 0.90)],
                                        logoAsset: "LogoAppleReminders",
                                        isConnected: state.remindersAuthStatus.isAuthorized && state.isLocalSharingEnabled(.reminders)
                                    )
                                }
                                .buttonStyle(.plain)
                            }

                            if showLocation {
                                NavigationLink {
                                    LocationIntegrationDetailView(state: state)
                                } label: {
                                    locationIntegrationRow
                                }
                                .buttonStyle(.plain)
                            }

                            if showHealth {
                                NavigationLink {
                                    AppleHealthIntegrationDetailView(state: state)
                                } label: {
                                    integrationRowContent(
                                        title: "Apple 健康",
                                        subtitle: appleHealthSubtitle,
                                        iconName: "heart.fill",
                                        iconColors: [Color(red: 1.0, green: 0.22, blue: 0.37), Color(red: 0.88, green: 0.10, blue: 0.30)],
                                        logoAsset: "LogoAppleHealth",
                                        isConnected: state.appleHealth.isEnabled
                                    )
                                }
                                .buttonStyle(.plain)
                            }

                            if showPhotos {
                                NavigationLink {
                                    PhotosIntegrationDetailView(state: state)
                                } label: {
                                    integrationRowContent(
                                        title: "Photos",
                                        subtitle: photosSubtitle,
                                        iconName: "photo.on.rectangle.angled",
                                        iconColors: [Color(red: 0.98, green: 0.56, blue: 0.20), Color(red: 0.22, green: 0.58, blue: 0.98)],
                                        logoAsset: "LogoApplePhotos",
                                        isConnected: state.isPhotosAvailableInAccount
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, isMacSettingsPane ? 28 : 16)
            .padding(.top, isMacSettingsPane ? 22 : (isEmbeddedInMacRightPane ? 8 + macRightPaneTopInset : 16))
            .padding(.bottom, 28)
        }
        .background(
            isMacSettingsPane
                ? (colorScheme == .dark
                    ? Color(red: 0.086, green: 0.090, blue: 0.102)
                    : Color(red: 0.969, green: 0.969, blue: 0.973))
                : NomiTheme.canvas
        )
        .navigationTitle((isMacSettingsPane || isEmbeddedInMacRightPane) ? "" : "应用与集成")
        .navigationBarBackButtonHidden(isEmbeddedInMacRightPane)
        .modifier(ConditionalSearchableModifier(enabled: !isMacSettingsPane && !isEmbeddedInMacRightPane, text: $searchText))
        .task {
            await state.refreshEventKitAuthStatuses()
            state.refreshPhotosAuthState()
            await state.refreshMusicConfigs()
        }
    }

    private var calendarSubtitle: String {
        "查看日程，安排每天计划"
    }

    private var remindersSubtitle: String {
        "安排待办，跟进重要提醒"
    }

    private var appleHealthSubtitle: String {
        "查看运动睡眠，关注日常健康"
    }

    private var photosSubtitle: String {
        "找到你想看的照片"
    }

    private var weatherSubtitle: String {
        "查询天气，掌握预报和预警"
    }

    private var wecomSubtitle: String {
        "梳理工作消息，安排日程"
    }

    private var wecomIntegrationRow: some View {
        HStack(spacing: 14) {
            wecomBadge(size: 44, cornerRadius: 12)

            VStack(alignment: .leading, spacing: 3) {
                Text("企业微信")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                Text(wecomSubtitle)
                    .font(.caption)
                    .foregroundStyle(NomiTheme.inkSecondary)
                    .lineLimit(1)
            }

            Spacer()

            if state.wecomConfig.isConnected && state.wecomConfig.isEnabled {
                Image(systemName: "checkmark")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Color.green)
                    .frame(width: 32, height: 32)
                    .background(Color.green.opacity(0.16), in: Circle())
            } else {
                Image(systemName: "plus")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                    .frame(width: 32, height: 32)
                    .background(NomiTheme.hairline.opacity(0.6), in: Circle())
            }
        }
        .padding(14)
        .background(integrationCardFill, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(integrationCardBorder, lineWidth: 0.65)
        )
    }

    private var tencentDocsSubtitle: String {
        "查找文档，整理和更新内容"
    }

    private var tencentDocsIntegrationRow: some View {
        HStack(spacing: 14) {
            tencentDocsBadge(size: 44, cornerRadius: 12)

            VStack(alignment: .leading, spacing: 3) {
                Text("腾讯文档")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                Text(tencentDocsSubtitle)
                    .font(.caption)
                    .foregroundStyle(NomiTheme.inkSecondary)
                    .lineLimit(1)
            }

            Spacer()

            if state.tencentDocsConfig.isConnected && state.tencentDocsConfig.isEnabled {
                Image(systemName: "checkmark")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Color.green)
                    .frame(width: 32, height: 32)
                    .background(Color.green.opacity(0.16), in: Circle())
            } else {
                Image(systemName: "plus")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                    .frame(width: 32, height: 32)
                    .background(NomiTheme.hairline.opacity(0.6), in: Circle())
            }
        }
        .padding(14)
        .background(integrationCardFill, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(integrationCardBorder, lineWidth: 0.65)
        )
    }

    private var tencentMapSubtitle: String {
        "查找地点，规划路线和出行"
    }

    private var sfExpressSubtitle: String {
        "查物流轨迹、预计派送与运费时效"
    }

    private var mcdonaldsSubtitle: String {
        "查积分和优惠券，点餐下单"
    }

    private var baiduNetdiskSubtitle: String {
        "搜索文件、查摘要与管理网盘"
    }

    private var baiduNetdiskIntegrationRow: some View {
        HStack(spacing: 14) {
            baiduNetdiskBadge(size: 44, cornerRadius: 12)

            VStack(alignment: .leading, spacing: 3) {
                Text("百度网盘")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                Text(baiduNetdiskSubtitle)
                    .font(.caption)
                    .foregroundStyle(NomiTheme.inkSecondary)
                    .lineLimit(1)
            }

            Spacer()

            if state.baiduNetdiskConfig.isConnected && state.baiduNetdiskConfig.isEnabled {
                Image(systemName: "checkmark")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Color.green)
                    .frame(width: 32, height: 32)
                    .background(Color.green.opacity(0.16), in: Circle())
            } else {
                Image(systemName: "plus")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                    .frame(width: 32, height: 32)
                    .background(NomiTheme.hairline.opacity(0.6), in: Circle())
            }
        }
        .padding(14)
        .background(integrationCardFill, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(integrationCardBorder, lineWidth: 0.65)
        )
    }

    private var icostIntegrationRow: some View {
        HStack(spacing: 14) {
            icostBadge(size: 44, cornerRadius: 12)

            VStack(alignment: .leading, spacing: 3) {
                Text("iCost")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                Text("查询历史账单，统计收支与资产")
                    .font(.caption)
                    .foregroundStyle(NomiTheme.inkSecondary)
                    .lineLimit(1)
            }

            Spacer()

            if state.icostState.hasData && state.icostState.isEnabled {
                Image(systemName: "checkmark")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Color.green)
                    .frame(width: 32, height: 32)
                    .background(Color.green.opacity(0.16), in: Circle())
            } else {
                Image(systemName: "plus")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                    .frame(width: 32, height: 32)
                    .background(NomiTheme.hairline.opacity(0.6), in: Circle())
            }
        }
        .padding(14)
        .background(integrationCardFill, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(integrationCardBorder, lineWidth: 0.65)
        )
    }

    private var mcdonaldsIntegrationRow: some View {
        HStack(spacing: 14) {
            mcdonaldsBadge(size: 44, cornerRadius: 12)

            VStack(alignment: .leading, spacing: 3) {
                Text("麦当劳")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                Text(mcdonaldsSubtitle)
                    .font(.caption)
                    .foregroundStyle(NomiTheme.inkSecondary)
                    .lineLimit(1)
            }

            Spacer()

            if state.mcdonaldsConfig.isConnected && state.mcdonaldsConfig.isEnabled {
                Image(systemName: "checkmark")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Color.green)
                    .frame(width: 32, height: 32)
                    .background(Color.green.opacity(0.16), in: Circle())
            } else {
                Image(systemName: "plus")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                    .frame(width: 32, height: 32)
                    .background(NomiTheme.hairline.opacity(0.6), in: Circle())
            }
        }
        .padding(14)
        .background(integrationCardFill, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(integrationCardBorder, lineWidth: 0.65)
        )
    }

    private var tencentMapIntegrationRow: some View {
        HStack(spacing: 14) {
            tencentMapBadge(size: 44, cornerRadius: 12)

            VStack(alignment: .leading, spacing: 3) {
                Text("腾讯地图")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                Text(tencentMapSubtitle)
                    .font(.caption)
                    .foregroundStyle(NomiTheme.inkSecondary)
                    .lineLimit(1)
            }

            Spacer()

            if state.tencentMapConfig.isConnected && state.tencentMapConfig.isEnabled {
                Image(systemName: "checkmark")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Color.green)
                    .frame(width: 32, height: 32)
                    .background(Color.green.opacity(0.16), in: Circle())
            } else {
                Image(systemName: "plus")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                    .frame(width: 32, height: 32)
                    .background(NomiTheme.hairline.opacity(0.6), in: Circle())
            }
        }
        .padding(14)
        .background(integrationCardFill, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(integrationCardBorder, lineWidth: 0.65)
        )
    }

    private var sfExpressIntegrationRow: some View {
        HStack(spacing: 14) {
            sfExpressBadge(size: 44, cornerRadius: 12)

            VStack(alignment: .leading, spacing: 3) {
                Text("顺丰速运")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                Text(sfExpressSubtitle)
                    .font(.caption)
                    .foregroundStyle(NomiTheme.inkSecondary)
                    .lineLimit(1)
            }

            Spacer()

            if state.sfExpressConfig.isConnected && state.sfExpressConfig.isEnabled {
                Image(systemName: "checkmark")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Color.green)
                    .frame(width: 32, height: 32)
                    .background(Color.green.opacity(0.16), in: Circle())
            } else {
                Image(systemName: "plus")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                    .frame(width: 32, height: 32)
                    .background(NomiTheme.hairline.opacity(0.6), in: Circle())
            }
        }
        .padding(14)
        .background(integrationCardFill, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(integrationCardBorder, lineWidth: 0.65)
        )
    }

    private var locationDisplayTitle: String {
        #if os(iOS)
        return "iPhone Location"
        #else
        return "Mac Location"
        #endif
    }

    private var locationIntegrationRow: some View {
        HStack(spacing: 14) {
            locationPinBadge(size: 44, cornerRadius: 12, pinSize: 22)

            VStack(alignment: .leading, spacing: 3) {
                Text(locationDisplayTitle)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                Text("获取当前位置，作为参考")
                    .font(.caption)
                    .foregroundStyle(NomiTheme.inkSecondary)
                    .lineLimit(1)
            }

            Spacer()

            if state.locationAuthState == .authorized {
                Image(systemName: "checkmark")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Color.green)
                    .frame(width: 32, height: 32)
                    .background(Color.green.opacity(0.16), in: Circle())
            } else {
                Image(systemName: "plus")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                    .frame(width: 32, height: 32)
                    .background(NomiTheme.hairline.opacity(0.6), in: Circle())
            }
        }
        .padding(14)
        .background(integrationCardFill, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(integrationCardBorder, lineWidth: 0.65)
        )
    }

    private var filteredMailSpecs: [MailIntegrationSpec] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return MailIntegrationSpec.presets }
        return MailIntegrationSpec.presets.filter {
            $0.name.lowercased().contains(q)
                || $0.subtitle.lowercased().contains(q)
                || $0.imapHost.lowercased().contains(q)
                || "邮箱".contains(q)
                || "mail".contains(q)
        }
    }

    private func connectedAccount(for spec: MailIntegrationSpec) -> EmailAccount? {
        state.emailAccounts.first {
            $0.imapHost.lowercased() == spec.imapHost.lowercased()
                || $0.name.localizedCaseInsensitiveContains(spec.name)
        }
    }

    private func integrationRow(
        title: String,
        subtitle: String,
        iconName: String,
        iconColors: [Color],
        logoAsset: String? = nil,
        isConnected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            integrationRowContent(
                title: title,
                subtitle: subtitle,
                iconName: iconName,
                iconColors: iconColors,
                logoAsset: logoAsset,
                isConnected: isConnected
            )
        }
        .buttonStyle(.plain)
    }

    private func integrationRowContent(
        title: String,
        subtitle: String,
        iconName: String,
        iconColors: [Color],
        logoAsset: String? = nil,
        isConnected: Bool
    ) -> some View {
        HStack(spacing: 14) {
            if let logoAsset {
                officialLogoBadge(logoAsset, size: 44, cornerRadius: 12)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(LinearGradient(colors: iconColors, startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 44, height: 44)
                    Image(systemName: iconName)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(Color.white)
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(NomiTheme.inkSecondary)
                    .lineLimit(1)
            }

            Spacer()

            if isConnected {
                Image(systemName: "checkmark")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Color.green)
                    .frame(width: 32, height: 32)
                    .background(Color.green.opacity(0.16), in: Circle())
            } else {
                Image(systemName: "plus")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                    .frame(width: 32, height: 32)
                    .background(NomiTheme.hairline.opacity(0.6), in: Circle())
            }
        }
        .padding(14)
        .background(integrationCardFill, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(integrationCardBorder, lineWidth: 0.65)
        )
    }

    private var integrationCardFill: Color {
        guard isMacSettingsPane else { return NomiTheme.surface }
        return colorScheme == .dark
            ? Color(red: 0.137, green: 0.145, blue: 0.165)
            : Color.white
    }

    private var integrationCardBorder: Color {
        guard isMacSettingsPane else { return NomiTheme.hairline }
        return colorScheme == .dark ? Color.white.opacity(0.07) : Color.black.opacity(0.04)
    }
}

private struct ConditionalSearchableModifier: ViewModifier {
    let enabled: Bool
    @Binding var text: String

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.searchable(text: $text, prompt: "搜索")
        } else {
            content
        }
    }
}

private struct IntegrationSheetCloseButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(NomiTheme.inkPrimary)
                .frame(width: 34, height: 34)
                .background(NomiTheme.elevated, in: Circle())
                .overlay(Circle().stroke(NomiTheme.hairline.opacity(0.6), lineWidth: 0.6))
                .shadow(color: Color.black.opacity(0.08), radius: 8, x: 0, y: 2)
        }
        .buttonStyle(.plain)
    }
}

private struct MacIntegrationDetailHeaderModifier: ViewModifier {
    let title: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.macRightPaneTopInset) private var macRightPaneTopInset

    func body(content: Content) -> some View {
        #if os(macOS)
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(NomiTheme.inkPrimary)
                        .frame(width: 34, height: 34)
                        .background(NomiTheme.elevated, in: Circle())
                        .overlay(Circle().stroke(NomiTheme.hairline.opacity(0.6), lineWidth: 0.6))
                        .shadow(color: Color.black.opacity(0.06), radius: 6, x: 0, y: 2)
                }
                .buttonStyle(.plain)

                Text(title)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)

                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.top, 14 + macRightPaneTopInset)
            .padding(.bottom, 10)
            .background(NomiTheme.canvas)

            content
        }
        .background(NomiTheme.canvas)
        .navigationBarBackButtonHidden(true)
        .navigationTitle("")
        #else
        content
            .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

extension View {
    func integrationDetailHeader(title: String) -> some View {
        modifier(MacIntegrationDetailHeaderModifier(title: title))
    }
}

private struct MailIntegrationFlowSheet: View {
    @Bindable var state: NomiAppState
    let spec: MailIntegrationSpec
    let existingAccount: EmailAccount?
    @Environment(\.dismiss) private var dismiss

    @State private var step: Int = 0 // 0 = Today AI intro card, 1 = Quick connect form
    @State private var emailAddress: String = ""
    @State private var authCode: String = ""
    @State private var showAdvanced: Bool = false
    @State private var imapHost: String = ""
    @State private var imapPort: String = "993"
    @State private var folder: String = "INBOX"
    @State private var isConnecting: Bool = false
    @State private var statusMessage: String?
    @State private var isError: Bool = false

    var body: some View {
        Group {
            if step == 0 && existingAccount == nil {
                introStepView
                    .overlay(alignment: .topTrailing) {
                        IntegrationSheetCloseButton { dismiss() }
                            .padding(.top, 16)
                            .padding(.trailing, 16)
                    }
            } else {
                NavigationStack {
                    connectFormView
                        .toolbar {
                            #if os(iOS)
                            ToolbarItem(placement: .topBarTrailing) {
                                IntegrationSheetCloseButton { dismiss() }
                            }
                            #else
                            ToolbarItem(placement: .primaryAction) {
                                IntegrationSheetCloseButton { dismiss() }
                            }
                            #endif
                        }
                }
            }
        }
        .background(NomiTheme.canvas)
        .onAppear {
            imapHost = existingAccount?.imapHost ?? spec.imapHost
            imapPort = String(existingAccount?.imapPort ?? spec.imapPort)
            folder = existingAccount?.folder ?? "INBOX"
            emailAddress = existingAccount?.emailAddress ?? ""
            if existingAccount != nil {
                step = 1
            }
        }
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 540)
        #endif
    }

    // MARK: - Step 0: Today AI-style Consent & Value Intro Card

    private var introStepView: some View {
        VStack(spacing: 24) {
            Spacer(minLength: 8)

            VStack(spacing: 12) {
                officialLogoBadge(spec.logoAsset, size: 64, cornerRadius: 16)

                Text(spec.name)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(NomiTheme.inkPrimary)

                Text(spec.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(NomiTheme.inkSecondary)
            }

            VStack(alignment: .leading, spacing: 18) {
                trustRow(
                    icon: "sparkles",
                    title: "让 Nomi 更好地帮你",
                    desc: "连接 \(spec.name) 后，Nomi 会在后台自动同步近期邮件、提炼重点，并融入对话和每日晨间简报（不会修改原邮件未读状态）。"
                )
                trustRow(
                    icon: "lock.shield",
                    title: "数据由你掌控",
                    desc: "你的授权码仅保存在你自己的 Nomi 服务器中，绝不与任何第三方共享，随时可以断开连接。"
                )
                trustRow(
                    icon: "eye",
                    title: "需要保持关注",
                    desc: "AI 可能会出错，重要邮件与通知请以原邮箱为准。"
                )
            }
            .padding(.horizontal, 8)

            Spacer()

            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    step = 1
                }
            } label: {
                Text("继续")
                    .font(.headline)
                    .foregroundStyle(NomiTheme.canvas)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 15)
                    .background(NomiTheme.inkPrimary, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(24)
    }

    private func trustRow(icon: String, title: String, desc: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(NomiTheme.inkPrimary)
                .frame(width: 24, height: 24)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                Text(desc)
                    .font(.caption)
                    .foregroundStyle(NomiTheme.inkSecondary)
                    .lineSpacing(3)
            }
        }
    }

    // MARK: - Step 1: Zero-Jargon 2-Field Connect View

    private var connectFormView: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(LinearGradient(colors: spec.iconColors, startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 36, height: 36)
                        Image(systemName: spec.iconName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.white)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(spec.name)
                            .font(.headline)
                        Text("已自动预设 \(spec.imapHost):\(spec.imapPort) SSL")
                            .font(.caption)
                            .foregroundStyle(NomiTheme.inkSecondary)
                    }
                }
                .padding(.vertical, 4)

                TextField(spec.emailPlaceholder, text: $emailAddress)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.emailAddress)
                    #endif

                SecureField(
                    existingAccount == nil ? spec.authCodeLabel : "\(spec.authCodeLabel)（留空保持不变）",
                    text: $authCode
                )
            }

            Section("如何获取授权码") {
                ForEach(Array(spec.authCodeSteps.enumerated()), id: \.offset) { idx, line in
                    HStack(alignment: .top, spacing: 8) {
                        Text("\(idx + 1).")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(NomiTheme.accent)
                        Text(line)
                            .font(.caption)
                            .foregroundStyle(NomiTheme.inkSecondary)
                    }
                }
                if let urlStr = spec.helpURL, let url = URL(string: urlStr) {
                    Link("打开 \(spec.name) 网页版获取授权码", destination: url)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(NomiTheme.accent)
                }
            }

            Section {
                DisclosureGroup("高级 IMAP 设置", isExpanded: $showAdvanced) {
                    TextField("IMAP 主机", text: $imapHost)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                    TextField("端口", text: $imapPort)
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        #endif
                    TextField("文件夹", text: $folder)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                }
                .font(.caption)
            }

            if let msg = statusMessage {
                Section {
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(isError ? NomiTheme.accent : Color.green)
                }
            }

            Section {
                Button {
                    Task { await connectAndSync() }
                } label: {
                    HStack {
                        Spacer()
                        if isConnecting {
                            ProgressView().controlSize(.small)
                            Text("正在连接并同步邮件...")
                        } else {
                            Text(existingAccount == nil ? "连接 \(spec.name)" : "保存并立即同步")
                                .font(.headline)
                        }
                        Spacer()
                    }
                }
                .disabled(!canSubmit || isConnecting)
                .tint(NomiTheme.accent)

                if let existing = existingAccount {
                    Button(role: .destructive) {
                        Task {
                            await state.deleteEmailAccount(existing)
                            dismiss()
                        }
                    } label: {
                        HStack {
                            Spacer()
                            Text("断开连接")
                            Spacer()
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(existingAccount == nil ? "连接 \(spec.name)" : "\(spec.name) 设置")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private var canSubmit: Bool {
        let emailOK = !emailAddress.trimmingCharacters(in: .whitespaces).isEmpty
        if existingAccount != nil {
            return emailOK
        }
        return emailOK && !authCode.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private func connectAndSync() async {
        isConnecting = true
        statusMessage = nil
        isError = false
        defer { isConnecting = false }

        let cleanEmail = emailAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanCode = authCode.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanHost = imapHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanFolder = folder.trimmingCharacters(in: .whitespacesAndNewlines)

        let draft = EmailAccountDraft(
            name: spec.name,
            emailAddress: cleanEmail,
            imapHost: cleanHost.isEmpty ? spec.imapHost : cleanHost,
            imapPort: Int(imapPort.trimmingCharacters(in: .whitespaces)) ?? spec.imapPort,
            username: cleanEmail,
            password: cleanCode,
            useSSL: true,
            folder: cleanFolder.isEmpty ? "INBOX" : cleanFolder,
            isEnabled: true
        )

        let saved: EmailAccount?
        if let existing = existingAccount {
            saved = await state.updateEmailAccount(id: existing.id, draft: draft)
        } else {
            saved = await state.saveEmailAccount(draft)
        }

        guard let saved else {
            isError = true
            statusMessage = state.errorBanner ?? "保存失败，请检查网络连接。"
            return
        }

        let test = await state.testEmailAccount(id: saved.id)
        if !test.ok {
            isError = true
            statusMessage = "连接验证失败：\(test.message)"
            return
        }

        await state.syncEmailsNow(accountID: saved.id)
        isError = false
        statusMessage = test.message
        dismiss()
    }
}

private struct LocationIntegrationDetailView: View {
    @Bindable var state: NomiAppState
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var showConsentSheet: Bool = false
    @State private var pendingDraftAfterConnect: String?

    private var isConnected: Bool {
        state.locationAuthState == .authorized
    }

    private var displayTitle: String {
        #if os(iOS)
        return "iPhone Location"
        #else
        return "Mac Location"
        #endif
    }

    private var currentDeviceLabel: String {
        #if canImport(UIKit)
        return "\(UIDevice.current.name) (iOS \(UIDevice.current.systemVersion))"
        #else
        let v = ProcessInfo.processInfo.operatingSystemVersion
        let name = Host.current().localizedName ?? "Mac"
        return "\(name) (macOS \(v.majorVersion).\(v.minorVersion))"
        #endif
    }

    private var deviceIconName: String {
        #if os(iOS)
        return "iphone"
        #else
        return "laptopcomputer"
        #endif
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Hero Card
                VStack(spacing: 14) {
                    locationPinBadge(size: 62, cornerRadius: 16, pinSize: 28)

                    VStack(spacing: 6) {
                        Text(displayTitle)
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(NomiTheme.inkPrimary)

                        Text("获取当前位置，作为参考")
                            .font(.subheadline)
                            .foregroundStyle(NomiTheme.inkSecondary)
                    }

                    if isConnected {
                        Button {
                            state.openStreamWithDraft("我已经连接了 \(displayTitle)，教教我如何发挥它的价值？")
                        } label: {
                            Text("试试看")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(NomiTheme.inkPrimary)
                                .padding(.horizontal, 26)
                                .padding(.vertical, 10)
                                .background(NomiTheme.hairline.opacity(0.75), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 4)
                    } else {
                        Button {
                            showConsentSheet = true
                        } label: {
                            HStack(spacing: 8) {
                                if state.isSyncingLocation {
                                    ProgressView()
                                        .controlSize(.small)
                                        .tint(NomiTheme.canvas)
                                }
                                Text("连接")
                                    .font(.subheadline.weight(.semibold))
                            }
                            .foregroundStyle(NomiTheme.canvas)
                            .padding(.horizontal, 28)
                            .padding(.vertical, 10)
                            .background(NomiTheme.inkPrimary, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(state.isSyncingLocation)
                        .padding(.top, 4)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 30)
                .padding(.horizontal, 20)
                .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .stroke(NomiTheme.hairline.opacity(0.7), lineWidth: 0.6)
                )

                // Available Devices Section
                VStack(alignment: .leading, spacing: 10) {
                    Text("\(displayTitle) 可用于以下设备")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(NomiTheme.inkSecondary)
                        .padding(.leading, 6)

                    HStack(spacing: 14) {
                        Image(systemName: deviceIconName)
                            .font(.title3)
                            .foregroundStyle(NomiTheme.inkPrimary)
                            .frame(width: 28, height: 28)

                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text(currentDeviceLabel)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(NomiTheme.inkPrimary)
                                    .lineLimit(1)

                                Text("本机")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(NomiTheme.inkSecondary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(NomiTheme.hairline.opacity(0.65), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }

                            HStack(spacing: 6) {
                                Circle()
                                    .fill(state.isConnected ? Color.green : Color.orange)
                                    .frame(width: 6, height: 6)
                                Text(deviceStatusText)
                                    .font(.caption)
                                    .foregroundStyle(state.isConnected ? Color.green : NomiTheme.inkSecondary)
                                    .lineLimit(1)
                            }
                        }

                        Spacer(minLength: 4)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 16)
                    .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(NomiTheme.hairline.opacity(0.7), lineWidth: 0.6)
                    )
                }

                // Open System Settings Card
                Button {
                    openSystemLocationSettings()
                } label: {
                    HStack {
                        Text("打开系统设置")
                            .font(.body.weight(.medium))
                            .foregroundStyle(NomiTheme.inkPrimary)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(NomiTheme.inkSecondary)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 16)
                    .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(NomiTheme.hairline.opacity(0.7), lineWidth: 0.6)
                    )
                }
                .buttonStyle(.plain)

                if state.locationAuthState == .denied {
                    Text("系统定位权限当前已关闭，请点击上方「打开系统设置」允许 Nomi 访问位置信息。")
                        .font(.caption)
                        .foregroundStyle(NomiTheme.inkSecondary)
                        .padding(.horizontal, 6)
                }

                // "为你推荐" Prompt Cards Section
                VStack(alignment: .leading, spacing: 12) {
                    Text("为你推荐")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(NomiTheme.inkSecondary)
                        .padding(.leading, 6)

                    ForEach(Self.promptCards) { card in
                        integrationRecommendedCard(
                            appName: displayTitle,
                            card: card,
                            badge: { locationPinBadge(size: 22, cornerRadius: 6, pinSize: 12) }
                        ) {
                            if isConnected {
                                state.openStreamWithDraft(card.draftPrompt)
                            } else {
                                pendingDraftAfterConnect = card.draftPrompt
                                showConsentSheet = true
                            }
                        }
                    }
                }
            }
            .padding(16)
        }
        .background(NomiTheme.canvas)
        .integrationDetailHeader(title: displayTitle)
        .task {
            state.refreshLocationAuthState()
            await state.reloadLocationHistory()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                state.refreshLocationAuthState()
                if state.locationAuthState == .authorized && state.latestLocation == nil {
                    Task { await state.syncCurrentLocation(requestPermissionIfNeeded: false, silent: true) }
                }
            }
        }
        .sheet(isPresented: $showConsentSheet) {
            LocationConsentSheet(displayTitle: displayTitle) {
                showConsentSheet = false
                Task {
                    await state.syncCurrentLocation(requestPermissionIfNeeded: true, silent: false)
                    if state.locationAuthState == .authorized, let draft = pendingDraftAfterConnect {
                        pendingDraftAfterConnect = nil
                        state.openStreamWithDraft(draft)
                    }
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }

    private static let promptCards: [IntegrationPromptCard] = [
        IntegrationPromptCard(
            id: "loc-weather",
            title: "查我这里的天气与穿衣",
            description: "自动结合你的当前位置，获取所在地实时天气、降雨提醒与穿衣出行建议。",
            draftPrompt: "结合我当前的位置，帮我查一下这里的实时天气和今天出门需要注意什么。"
        ),
        IntegrationPromptCard(
            id: "loc-nearby",
            title: "发现附近好去处",
            description: "以当前位置为起点，快速推荐周边口碑不错的餐厅、咖啡馆或便利设施。",
            draftPrompt: "结合我当前的位置，推荐附近几家评价不错、适合吃饭或坐一会儿的地方。"
        ),
        IntegrationPromptCard(
            id: "loc-commute",
            title: "估算当前出发耗时",
            description: "基于你所在的位置，估算前往下一个日程地点或目的地的出行方式与时间。",
            draftPrompt: "结合我当前的位置，帮我估算一下现在出发去「」大概需要多久、哪种方式最方便？"
        ),
    ]

    private var deviceStatusText: String {
        guard state.isConnected else { return "离线" }
        if let latest = state.latestLocation, !latest.displayTitle.isEmpty {
            return "在线 · \(latest.displayTitle)"
        }
        return "在线"
    }

    private func openSystemLocationSettings() {
        #if canImport(UIKit)
        if let url = URL(string: UIApplication.openSettingsURLString) {
            openURL(url)
        }
        #elseif canImport(AppKit)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
            openURL(url)
        }
        #endif
    }
}

private func locationPinBadge(size: CGFloat, cornerRadius: CGFloat, pinSize: CGFloat) -> some View {
    ZStack {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Color.white)
            .frame(width: size, height: size)
            .shadow(color: Color.black.opacity(0.08), radius: 10, x: 0, y: 4)
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(Color.black.opacity(0.06), lineWidth: 0.5)
            )
        Image(systemName: "mappin.circle.fill")
            .symbolRenderingMode(.palette)
            .foregroundStyle(
                Color.white,
                LinearGradient(
                    colors: [Color(red: 0.25, green: 0.62, blue: 1.0), Color(red: 0.12, green: 0.44, blue: 0.96)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .font(.system(size: pinSize, weight: .semibold))
    }
}

private struct LocationConsentSheet: View {
    let displayTitle: String
    let onContinue: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 22) {
            VStack(spacing: 12) {
                locationPinBadge(size: 56, cornerRadius: 14, pinSize: 26)

                Text(displayTitle)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(NomiTheme.inkPrimary)

                Text("获取当前位置，作为参考")
                    .font(.subheadline)
                    .foregroundStyle(NomiTheme.inkSecondary)
            }
            .padding(.top, 24)

            VStack(alignment: .leading, spacing: 18) {
                consentRow(
                    icon: "sparkles",
                    title: "让 Nomi 更好地帮你",
                    desc: "授权位置后，Nomi 可以获取你当前的位置，帮你查找附近地点、估算出行时间，并提供更贴近所在地的天气与建议。"
                )
                consentRow(
                    icon: "lock",
                    title: "数据由你掌控",
                    desc: "你的数据仅保存在你自己的 Nomi 服务器，仅供你本人使用，绝不会与他人共享。你可以随时在「系统设置」中断开连接。"
                )
                consentRow(
                    icon: "eye",
                    title: "需要保持关注",
                    desc: "AI 可能会出错，请核实重要信息和操作。"
                )
            }
            .padding(.horizontal, 6)
            .padding(.top, 4)

            Spacer(minLength: 8)

            Button {
                onContinue()
            } label: {
                Text("继续")
                    .font(.headline)
                    .foregroundStyle(NomiTheme.canvas)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 15)
                    .background(NomiTheme.inkPrimary, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 24)
        .background(NomiTheme.canvas)
        .overlay(alignment: .topTrailing) {
            IntegrationSheetCloseButton { dismiss() }
                .padding(.top, 16)
                .padding(.trailing, 16)
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 500)
        #endif
    }

    private func consentRow(icon: String, title: String, desc: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.body.weight(.medium))
                .foregroundStyle(NomiTheme.inkPrimary)
                .frame(width: 24, height: 24)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                Text(desc)
                    .font(.footnote)
                    .foregroundStyle(NomiTheme.inkSecondary)
                    .lineSpacing(3)
            }
        }
    }
}

private struct QWeatherIntegrationFlowSheet: View {
    @Bindable var state: NomiAppState
    @Environment(\.dismiss) private var dismiss

    @State private var step: Int = 0
    @State private var isEnabled: Bool = true
    @State private var apiHost: String = ""
    @State private var apiKey: String = ""
    @State private var defaultCity: String = ""
    @State private var isTesting: Bool = false
    @State private var isSaving: Bool = false
    @State private var statusMessage: String?
    @State private var isError: Bool = false

    private var isAlreadyConfigured: Bool {
        state.qweatherConfig.isConfigured
    }

    var body: some View {
        Group {
            if step == 0 && !isAlreadyConfigured {
                introView
                    .overlay(alignment: .topTrailing) {
                        IntegrationSheetCloseButton { dismiss() }
                            .padding(.top, 16)
                            .padding(.trailing, 16)
                    }
            } else {
                NavigationStack {
                    configFormView
                        .toolbar {
                            #if os(iOS)
                            ToolbarItem(placement: .topBarTrailing) {
                                IntegrationSheetCloseButton { dismiss() }
                            }
                            #else
                            ToolbarItem(placement: .primaryAction) {
                                IntegrationSheetCloseButton { dismiss() }
                            }
                            #endif
                        }
                }
            }
        }
        .background(NomiTheme.canvas)
        .onAppear {
            let cfg = state.qweatherConfig
            isEnabled = cfg.isConfigured ? cfg.isEnabled : true
            apiHost = cfg.apiHost
            apiKey = ""
            defaultCity = cfg.defaultCity
            if cfg.isConfigured {
                step = 1
            }
        }
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 540)
        #endif
    }

    private var introView: some View {
        VStack(spacing: 24) {
            Spacer(minLength: 8)

            VStack(spacing: 12) {
                officialLogoBadge("LogoQWeather", size: 64, cornerRadius: 16)

                Text("和风天气")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(NomiTheme.inkPrimary)

                Text("查询天气，掌握预报和预警")
                    .font(.subheadline)
                    .foregroundStyle(NomiTheme.inkSecondary)
            }

            VStack(alignment: .leading, spacing: 18) {
                weatherTrustRow(
                    icon: "sparkles",
                    title: "对话与晨间简报按需调用",
                    desc: "开启后，当你在对话中问到天气、降雨带伞、穿衣、空气质量、灾害预警、日出日落或历史天气，以及生成每日晨间简报时，Nomi 会自动按需查询和风天气。"
                )
                weatherTrustRow(
                    icon: "location",
                    title: "优先定位，支持默认城市兜底",
                    desc: "未指明城市时优先结合设备当前定位查询，无定位时自动回退到你设置的默认城市。"
                )
                weatherTrustRow(
                    icon: "lock.shield",
                    title: "账号独立配置，安全隔离",
                    desc: "你的专属 API Host 与 API Key / JWT 仅保存在你自己的 Nomi 服务器中，随时可暂停开关或断开连接。"
                )
            }
            .padding(.horizontal, 8)

            Spacer()

            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    step = 1
                }
            } label: {
                Text("继续")
                    .font(.headline)
                    .foregroundStyle(NomiTheme.canvas)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 15)
                    .background(NomiTheme.inkPrimary, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(24)
    }

    private func weatherTrustRow(icon: String, title: String, desc: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(NomiTheme.inkPrimary)
                .frame(width: 24, height: 24)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                Text(desc)
                    .font(.caption)
                    .foregroundStyle(NomiTheme.inkSecondary)
                    .lineSpacing(3)
            }
        }
    }

    private var detectedAuthHint: String? {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let isJWT = trimmed.lowercased().hasPrefix("bearer ") || trimmed.split(separator: ".").count == 3
            return isJWT ? "自动识别鉴权方式：JWT Bearer" : "自动识别鉴权方式：X-QW-Api-Key"
        }
        if state.qweatherConfig.hasAPIKey {
            let modeLabel = state.qweatherConfig.authMode == "jwt" ? "JWT Bearer" : "X-QW-Api-Key"
            return "已保存凭据（\(state.qweatherConfig.apiKeyMasked) · \(modeLabel)）"
        }
        return nil
    }

    private var canSubmit: Bool {
        let hostOK = !apiHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if state.qweatherConfig.hasAPIKey {
            return hostOK
        }
        return hostOK && !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var configFormView: some View {
        Form {
            Section {
                Toggle("开启天气预报", isOn: $isEnabled)
                    .tint(NomiTheme.accent)
            } footer: {
                Text("开启后，对话涉及天气相关问题以及每日晨间简报都会自动查询和风天气；关闭后将暂停所有天气请求。")
                    .font(.caption)
            }

            Section {
                TextField("专属 API Host（如 xxx.re.qweatherapi.com）", text: $apiHost)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    #endif

                SecureField(
                    state.qweatherConfig.hasAPIKey
                        ? "API Key / JWT（留空保持原凭据不变）"
                        : "API Key 或 Ed25519 JWT",
                    text: $apiKey
                )

                if let hint = detectedAuthHint {
                    Text(hint)
                        .font(.caption2)
                        .foregroundStyle(NomiTheme.inkSecondary)
                }

                TextField("默认城市（可选，如 上海、北京）", text: $defaultCity)
                    .autocorrectionDisabled()
            } header: {
                Text("和风天气凭据与兜底")
            } footer: {
                Text("未指定城市时优先使用已上报的设备定位；若无定位记录，将使用此处设置的默认城市。")
                    .font(.caption)
            }

            Section("如何获取 API Host 与凭据") {
                guideStep(1, "登录和风天气开发控制台 → 「设置」复制你的专属 API Host（如 xxx.re.qweatherapi.com）")
                guideStep(2, "进入「项目管理」创建或打开项目，创建 API Key 或 Ed25519 JWT 凭据并粘贴到上方")
                guideStep(3, "支持和风全套免费能力：GeoAPI、实况、逐小时、7日预报、5分钟降水、预警、生活指数、AQI、天文与10日历史天气")
                if let url = URL(string: "https://console.qweather.com") {
                    Link("打开和风天气开发控制台", destination: url)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(NomiTheme.accent)
                }
            }

            if let msg = statusMessage {
                Section {
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(isError ? NomiTheme.accent : Color.green)
                }
            }

            Section {
                Button {
                    Task { await runConnectionTest() }
                } label: {
                    HStack {
                        Spacer()
                        if isTesting {
                            ProgressView().controlSize(.small)
                            Text("正在验证连接...")
                        } else {
                            Text("测试连接")
                        }
                        Spacer()
                    }
                }
                .disabled(!canSubmit || isTesting || isSaving)

                Button {
                    Task { await saveAndConnect() }
                } label: {
                    HStack {
                        Spacer()
                        if isSaving {
                            ProgressView().controlSize(.small)
                            Text("正在保存...")
                        } else {
                            Text(isAlreadyConfigured ? "保存设置" : "保存并连接和风天气")
                                .font(.headline)
                        }
                        Spacer()
                    }
                }
                .disabled(!canSubmit || isSaving || isTesting)
                .tint(NomiTheme.accent)

                if isAlreadyConfigured {
                    Button(role: .destructive) {
                        Task {
                            await state.deleteQWeatherConfig()
                            dismiss()
                        }
                    } label: {
                        HStack {
                            Spacer()
                            Text("断开连接")
                            Spacer()
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(isAlreadyConfigured ? "和风天气设置" : "连接和风天气")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func guideStep(_ index: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("\(index).")
                .font(.caption.weight(.bold))
                .foregroundStyle(NomiTheme.accent)
            Text(text)
                .font(.caption)
                .foregroundStyle(NomiTheme.inkSecondary)
        }
    }

    private func runConnectionTest() async {
        isTesting = true
        statusMessage = nil
        isError = false
        defer { isTesting = false }

        let result = await state.testQWeatherConnection(
            apiHost: apiHost.trimmingCharacters(in: .whitespacesAndNewlines),
            apiKey: apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        isError = !result.ok
        statusMessage = result.message
    }

    private func saveAndConnect() async {
        isSaving = true
        statusMessage = nil
        isError = false
        defer { isSaving = false }

        let cleanHost = apiHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanCity = defaultCity.trimmingCharacters(in: .whitespacesAndNewlines)

        let credentialsChanged = !isAlreadyConfigured
            || cleanHost != state.qweatherConfig.apiHost
            || !cleanKey.isEmpty
        if isEnabled && credentialsChanged {
            let test = await state.testQWeatherConnection(apiHost: cleanHost, apiKey: cleanKey)
            if !test.ok {
                isError = true
                statusMessage = "连接验证失败：\(test.message)"
                return
            }
        }

        let draft = QWeatherConfigDraft(
            isEnabled: isEnabled,
            apiHost: cleanHost,
            apiKey: cleanKey.isEmpty ? nil : cleanKey,
            defaultCity: cleanCity
        )
        guard await state.saveQWeatherConfig(draft) != nil else {
            isError = true
            statusMessage = state.errorBanner ?? "保存失败，请检查网络连接。"
            return
        }
        dismiss()
    }
}

struct AppleHealthIntegrationFlowSheet: View {
    @Bindable var state: NomiAppState
    @Environment(\.dismiss) private var dismiss

    @State private var step: Int = 0
    @State private var showClearConfirm: Bool = false

    private var hasConfiguredOrData: Bool {
        state.appleHealth.isEnabled || state.appleHealth.hasData
    }

    var body: some View {
        Group {
            if step == 0 && !hasConfiguredOrData {
                introView
                    .overlay(alignment: .topTrailing) {
                        IntegrationSheetCloseButton { dismiss() }
                            .padding(.top, 16)
                            .padding(.trailing, 16)
                    }
            } else {
                NavigationStack {
                    manageView
                        .toolbar {
                            #if os(iOS)
                            ToolbarItem(placement: .topBarTrailing) {
                                IntegrationSheetCloseButton { dismiss() }
                            }
                            #else
                            ToolbarItem(placement: .primaryAction) {
                                IntegrationSheetCloseButton { dismiss() }
                            }
                            #endif
                        }
                }
            }
        }
        .background(NomiTheme.canvas)
        .task {
            await state.refreshAppleHealthSummary()
            if hasConfiguredOrData {
                step = 1
            }
        }
        .confirmationDialog(
            "确认清空已同步的 Apple 健康数据？",
            isPresented: $showClearConfirm,
            titleVisibility: .visible
        ) {
            Button("清空云端健康数据", role: .destructive) {
                Task { await state.clearAppleHealthData() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("仅删除同步到你 Nomi 服务器中的副本，不会影响你手机「健康」App 中的原始记录。")
        }
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 540)
        #endif
    }

    private var introView: some View {
        VStack(spacing: 24) {
            Spacer(minLength: 8)

            VStack(spacing: 12) {
                officialLogoBadge("LogoAppleHealth", size: 64, cornerRadius: 16)

                Text("Apple 健康")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(NomiTheme.inkPrimary)

                Text("查看运动睡眠，关注日常健康")
                    .font(.subheadline)
                    .foregroundStyle(NomiTheme.inkSecondary)
            }

            VStack(alignment: .leading, spacing: 18) {
                healthTrustRow(
                    icon: "sparkles",
                    title: "全品类只读同步，融入对话与晨间简报",
                    desc: "覆盖步数、活动三环、体能训练、睡眠阶段、心率/静息心率/HRV、血氧、血压、血糖、身体测量、营养饮水等全项健康数据，App 启动与对话涉健康时自动刷新。"
                )
                healthTrustRow(
                    icon: "lock.shield",
                    title: "仅只读权限，数据归你掌控",
                    desc: "Nomi 仅申请只读权限，不会修改或写入你的 Apple 健康记录。同步数据仅保存在你自己的 Nomi 后端，随时可暂停或清空。"
                )
                healthTrustRow(
                    icon: "macbook.and.iphone",
                    title: "iPhone 采集，多端共享",
                    desc: "在 iPhone 授权同步后，你的 Mac 端 Nomi 也能在对话与晨间简报中直接参考最新健康摘要。"
                )
            }
            .padding(.horizontal, 8)

            Spacer()

            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    step = 1
                }
                Task {
                    await state.connectAndSyncAppleHealth()
                }
            } label: {
                Text(state.isHealthKitSupportedOnDevice ? "授权并同步 Apple 健康" : "进入管理页面")
                    .font(.headline)
                    .foregroundStyle(NomiTheme.canvas)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 15)
                    .background(NomiTheme.inkPrimary, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(24)
    }

    private func healthTrustRow(icon: String, title: String, desc: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(NomiTheme.inkPrimary)
                .frame(width: 24, height: 24)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                Text(desc)
                    .font(.caption)
                    .foregroundStyle(NomiTheme.inkSecondary)
                    .lineSpacing(3)
            }
        }
    }

    private var manageView: some View {
        Form {
            Section {
                Toggle(
                    "开启 Apple 健康",
                    isOn: Binding(
                        get: { state.appleHealth.isEnabled },
                        set: { newValue in
                            Task { await state.setAppleHealthEnabled(newValue) }
                        }
                    )
                )
                .tint(NomiTheme.accent)
            } footer: {
                Text("开启后，App 启动/切前台以及对话涉及睡眠、运动、心率或身体状态时将自动同步，并融入每日晨间简报。")
                    .font(.caption)
            }

            Section("最近健康摘要") {
                if state.appleHealth.hasData {
                    if let syncedAt = state.appleHealth.syncedAt {
                        HStack {
                            Text("最近同步")
                                .font(.subheadline)
                            Spacer()
                            Text("\(syncedAt.formatted(date: .abbreviated, time: .shortened))\(state.appleHealth.deviceName.isEmpty ? "" : " · \(state.appleHealth.deviceName)")")
                                .font(.caption)
                                .foregroundStyle(NomiTheme.inkSecondary)
                        }
                    }

                    if let today = state.appleHealth.today {
                        let summaryPairs = buildSummaryPairs(today: today, profile: state.appleHealth.profile)
                        if !summaryPairs.isEmpty {
                            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                                ForEach(summaryPairs, id: \.title) { item in
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(item.title)
                                            .font(.caption2)
                                            .foregroundStyle(NomiTheme.inkSecondary)
                                        Text(item.value)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(NomiTheme.inkPrimary)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(10)
                                    .background(NomiTheme.canvas, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }

                    HStack {
                        Text("已覆盖天数")
                            .font(.subheadline)
                        Spacer()
                        Text("近 \(state.appleHealth.daysCovered) 天 · \(state.appleHealth.latestMetrics.count) 项指标 · \(state.appleHealth.recentWorkouts.count) 次训练")
                            .font(.caption)
                            .foregroundStyle(NomiTheme.inkSecondary)
                    }
                } else if !state.isHealthKitSupportedOnDevice {
                    Text("macOS 暂不支持直接读取 Apple 健康。请在登录同一账号的 iPhone 端 Nomi 中打开「应用与集成中心 → Apple 健康」完成授权同步，此处会自动展示最新健康摘要。")
                        .font(.caption)
                        .foregroundStyle(NomiTheme.inkSecondary)
                } else {
                    Text("尚未同步到健康数据。点击下方按钮授权并同步（可在系统健康权限页点击「全部打开」以同步全项数据）。")
                        .font(.caption)
                        .foregroundStyle(NomiTheme.inkSecondary)
                }
            }

            if !state.appleHealth.recentWorkouts.isEmpty {
                Section("近期体能训练（\(state.appleHealth.recentWorkouts.count)）") {
                    ForEach(state.appleHealth.recentWorkouts.prefix(5)) { workout in
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(workout.activityType)
                                    .font(.subheadline.weight(.medium))
                                Text(workout.startAt.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption2)
                                    .foregroundStyle(NomiTheme.inkSecondary)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 3) {
                                Text("\(Int(workout.durationMinutes.rounded())) 分钟")
                                    .font(.subheadline.weight(.semibold))
                                if let kcal = workout.energyKcal {
                                    Text("\(Int(kcal.rounded())) 千卡")
                                        .font(.caption2)
                                        .foregroundStyle(NomiTheme.inkSecondary)
                                }
                            }
                        }
                    }
                }
            }

            Section {
                Button {
                    Task {
                        if state.isHealthKitSupportedOnDevice {
                            await state.syncAppleHealth(requestPermissionIfNeeded: true, silent: false)
                        } else {
                            await state.refreshAppleHealthSummary()
                        }
                    }
                } label: {
                    HStack {
                        Spacer()
                        if state.isSyncingHealth {
                            ProgressView().controlSize(.small)
                            Text("正在同步 Apple 健康...")
                        } else {
                            Label(
                                state.isHealthKitSupportedOnDevice ? "立即同步 Apple 健康" : "刷新云端健康摘要",
                                systemImage: "arrow.triangle.2.circlepath"
                            )
                            .font(.headline)
                        }
                        Spacer()
                    }
                }
                .disabled(state.isSyncingHealth)
                .tint(NomiTheme.accent)

                if state.appleHealth.hasData {
                    Button(role: .destructive) {
                        showClearConfirm = true
                    } label: {
                        HStack {
                            Spacer()
                            Text("清空已同步的健康数据")
                            Spacer()
                        }
                    }
                }
            } footer: {
                if state.isHealthKitSupportedOnDevice {
                    Text("若需要增减单项权限，可前往 iPhone「设置 → 健康 → 数据访问与设备 → Nomi」随时调整。")
                        .font(.caption)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Apple 健康")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func buildSummaryPairs(
        today: AppleHealthDailySummary,
        profile: AppleHealthProfile
    ) -> [(title: String, value: String)] {
        var items: [(title: String, value: String)] = []
        if let steps = today.steps {
            items.append(("今日步数", "\(steps) 步"))
        }
        if let kcal = today.activeEnergyKcal {
            items.append(("活动能量", "\(Int(kcal.rounded())) 千卡"))
        }
        if let sleep = today.sleepHours {
            items.append(("睡眠时长", String(format: "%.1f 小时", sleep)))
        }
        if let ex = today.exerciseMinutes {
            items.append(("锻炼时长", "\(Int(ex.rounded())) 分钟"))
        }
        if let rhr = today.restingHeartRate {
            items.append(("静息心率", "\(Int(rhr.rounded())) bpm"))
        } else if let hr = today.heartRateAvg {
            items.append(("平均心率", "\(Int(hr.rounded())) bpm"))
        }
        if let hrv = today.hrvMs {
            items.append(("心率变异性", "\(Int(hrv.rounded())) ms"))
        }
        if let spo2 = today.spo2Pct {
            items.append(("血氧饱和度", String(format: "%.1f%%", spo2)))
        }
        if let weight = profile.latestWeightKg {
            items.append(("最新体重", String(format: "%.1f kg", weight)))
        }
        return items
    }
}

// MARK: - Tencent Docs Connector (MCP)

private func tencentDocsBadge(size: CGFloat, cornerRadius: CGFloat) -> some View {
    officialLogoBadge("LogoTencentDocs", size: size, cornerRadius: cornerRadius)
}

private struct TencentDocsPromptCard: Identifiable {
    let id: String
    let title: String
    let description: String
    let draftPrompt: String

    static let presets: [TencentDocsPromptCard] = [
        TencentDocsPromptCard(
            id: "search",
            title: "查找文档",
            description: "根据你提供的名称或关键词查找有权访问的文档，列出匹配结果供你选择。",
            draftPrompt: "帮我在腾讯文档里查找关于「」的文档，列出匹配结果供我选择。"
        ),
        TencentDocsPromptCard(
            id: "summarize",
            title: "总结文档要点",
            description: "先确认文档，再根据实际读取的内容总结要点；无法读取的部分明确说明，不修改原文。",
            draftPrompt: "帮我先确认腾讯文档中的「」，再根据实际读取的内容总结要点；无法读取的部分明确说明，不修改原文。"
        ),
        TencentDocsPromptCard(
            id: "meeting-todos",
            title: "提取会议待办",
            description: "从你指定的会议文档中整理结论和待办；负责人、期限仅保留原文明确写出的信息。",
            draftPrompt: "帮我从腾讯文档的会议文档「」中整理结论和待办事项；负责人、期限仅保留原文明确写出的信息。"
        ),
        TencentDocsPromptCard(
            id: "organize-create",
            title: "整理并制作文档",
            description: "按你的要求整理资料与结构化数据，在腾讯文档中新建文档或更新指定内容。",
            draftPrompt: "帮我在腾讯文档中新建一份关于「」的文档，先整理清晰的大纲与核心内容。"
        ),
    ]
}

private enum TencentDocsConnectStep {
    case consent
    case token
}

private struct TencentDocsIntegrationDetailView: View {
    @Bindable var state: NomiAppState
    @State private var showConnectFlow: Bool = false
    @State private var initialFlowStep: TencentDocsConnectStep = .consent
    @State private var showManageSheet: Bool = false
    @State private var pendingDraftAfterConnect: String?

    private var config: TencentDocsConfig {
        state.tencentDocsConfig
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Hero Card (matching Today AI Tencent Docs detail card)
                VStack(spacing: 14) {
                    tencentDocsBadge(size: 64, cornerRadius: 16)

                    VStack(spacing: 6) {
                        Text("腾讯文档")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(NomiTheme.inkPrimary)

                        Text("查找文档，整理和更新内容")
                            .font(.subheadline)
                            .foregroundStyle(NomiTheme.inkSecondary)
                    }

                    if config.isConnected {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(config.isEnabled ? Color.green : Color.orange)
                                .frame(width: 7, height: 7)
                            Text(connectedBadgeText)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(NomiTheme.inkSecondary)
                        }

                        HStack(spacing: 10) {
                            Button {
                                showManageSheet = true
                            } label: {
                                Text("管理连接")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(NomiTheme.inkPrimary)
                                    .padding(.horizontal, 22)
                                    .padding(.vertical, 10)
                                    .background(NomiTheme.hairline.opacity(0.75), in: Capsule())
                            }
                            .buttonStyle(.plain)

                            Button {
                                initialFlowStep = .token
                                showConnectFlow = true
                            } label: {
                                Text("更新 Token")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(NomiTheme.canvas)
                                    .padding(.horizontal, 20)
                                    .padding(.vertical, 10)
                                    .background(NomiTheme.inkPrimary, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.top, 2)

                        if !config.lastError.isEmpty {
                            Text(config.lastError)
                                .font(.caption)
                                .foregroundStyle(NomiTheme.accent)
                                .multilineTextAlignment(.center)
                                .padding(.top, 2)
                        }
                    } else {
                        Button {
                            pendingDraftAfterConnect = nil
                            initialFlowStep = .consent
                            showConnectFlow = true
                        } label: {
                            HStack(spacing: 8) {
                                if showConnectFlow {
                                    ProgressView()
                                        .controlSize(.small)
                                        .tint(NomiTheme.canvas)
                                }
                                Text("连接")
                                    .font(.subheadline.weight(.semibold))
                            }
                            .foregroundStyle(NomiTheme.canvas)
                            .padding(.horizontal, 30)
                            .padding(.vertical, 10)
                            .background(NomiTheme.inkPrimary, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 4)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 30)
                .padding(.horizontal, 20)
                .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .stroke(NomiTheme.hairline.opacity(0.7), lineWidth: 0.6)
                )

                // "为你推荐" Prompt Cards Section
                VStack(alignment: .leading, spacing: 12) {
                    Text("为你推荐")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(NomiTheme.inkSecondary)
                        .padding(.leading, 6)

                    ForEach(TencentDocsPromptCard.presets) { card in
                        recommendedCardView(card)
                    }
                }
            }
            .padding(16)
        }
        .background(NomiTheme.canvas)
        .integrationDetailHeader(title: "腾讯文档")
        .task {
            await state.refreshTencentDocsConfig()
        }
        .sheet(isPresented: $showConnectFlow) {
            TencentDocsConnectFlowSheet(
                state: state,
                initialStep: initialFlowStep
            ) {
                if let draft = pendingDraftAfterConnect {
                    pendingDraftAfterConnect = nil
                    state.openStreamWithDraft(draft)
                }
            }
            .presentationDetents([.fraction(0.66), .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showManageSheet) {
            TencentDocsManageSheet(state: state) {
                showManageSheet = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    initialFlowStep = .token
                    showConnectFlow = true
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }

    private var connectedBadgeText: String {
        if !config.isEnabled {
            return "已暂停 · 对话中暂不调用"
        }
        if config.toolCount > 0 {
            return "已连接 · 可用 \(config.toolCount) 项文档能力"
        }
        return "已连接"
    }

    private func recommendedCardView(_ card: TencentDocsPromptCard) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                tencentDocsBadge(size: 22, cornerRadius: 6)
                Text("腾讯文档")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(NomiTheme.inkSecondary)
            }

            Text(card.title)
                .font(.headline.weight(.bold))
                .foregroundStyle(NomiTheme.inkPrimary)

            Text(card.description)
                .font(.subheadline)
                .foregroundStyle(NomiTheme.inkSecondary)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                if config.isConnected && config.isEnabled {
                    state.openStreamWithDraft(card.draftPrompt)
                } else if config.isConnected && !config.isEnabled {
                    showManageSheet = true
                } else {
                    pendingDraftAfterConnect = card.draftPrompt
                    initialFlowStep = .consent
                    showConnectFlow = true
                }
            } label: {
                Text("试试看")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(NomiTheme.canvas)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 9)
                    .background(NomiTheme.inkPrimary, in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(NomiTheme.hairline.opacity(0.7), lineWidth: 0.6)
        )
    }
}

private struct TencentDocsConnectFlowSheet: View {
    @Bindable var state: NomiAppState
    let initialStep: TencentDocsConnectStep
    var onConnected: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var step: TencentDocsConnectStep = .consent
    @State private var tokenInput: String = ""
    @State private var isTokenVisible: Bool = false
    @State private var isVerifying: Bool = false
    @State private var errorMessage: String?

    private var authURL: URL {
        URL(string: state.tencentDocsConfig.authURL)
            ?? URL(string: "https://docs.qq.com/scenario/open-claw.html?nlc=1")!
    }

    private var canSubmit: Bool {
        !tokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isVerifying
    }

    var body: some View {
        Group {
            switch step {
            case .consent:
                consentStepView
            case .token:
                tokenStepView
            }
        }
        .background(NomiTheme.canvas)
        .onAppear {
            step = initialStep
        }
        #if os(macOS)
        .frame(minWidth: 430, minHeight: 500)
        #endif
    }

    // MARK: Step 1 — Consent & Privacy Intro Sheet

    private var consentStepView: some View {
        VStack(spacing: 22) {
            VStack(spacing: 12) {
                tencentDocsBadge(size: 56, cornerRadius: 14)

                Text("腾讯文档")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(NomiTheme.inkPrimary)

                Text("查找文档，整理和更新内容")
                    .font(.subheadline)
                    .foregroundStyle(NomiTheme.inkSecondary)
            }
            .padding(.top, 24)

            VStack(alignment: .leading, spacing: 18) {
                consentRow(
                    icon: "sparkles",
                    title: "让 Nomi 更好地帮你",
                    desc: "连接腾讯文档后，Nomi 可以读取授权的文档、表格和演示文稿，帮你查找资料、总结重点，并按你的要求编辑内容、整理数据和制作文档。"
                )
                consentRow(
                    icon: "lock",
                    title: "数据由你掌控",
                    desc: "你的数据已加密，仅供你本人使用，绝不会与他人共享。你可以随时在“应用与集成”中断开连接。"
                )
                consentRow(
                    icon: "eye",
                    title: "需要保持关注",
                    desc: "AI 可能会出错，请核实重要信息和操作。"
                )
            }
            .padding(.horizontal, 6)
            .padding(.top, 4)

            Spacer(minLength: 10)

            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    step = .token
                }
            } label: {
                Text("继续")
                    .font(.headline)
                    .foregroundStyle(NomiTheme.canvas)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 15)
                    .background(NomiTheme.inkPrimary, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 24)
        .overlay(alignment: .topTrailing) {
            IntegrationSheetCloseButton { dismiss() }
                .padding(.top, 16)
                .padding(.trailing, 16)
        }
    }

    private func consentRow(icon: String, title: String, desc: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.body.weight(.medium))
                .foregroundStyle(NomiTheme.inkPrimary)
                .frame(width: 24, height: 24)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                Text(desc)
                    .font(.footnote)
                    .foregroundStyle(NomiTheme.inkSecondary)
                    .lineSpacing(3)
            }
        }
    }

    // MARK: Step 2 — Token Paste & Live Verification Sheet

    private var tokenStepView: some View {
        VStack(alignment: .leading, spacing: 18) {
            // Header bar with left circular X and centered title
            ZStack {
                Text("连接腾讯文档")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)

                HStack {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(NomiTheme.inkPrimary)
                            .frame(width: 34, height: 34)
                            .background(NomiTheme.surface, in: Circle())
                            .overlay(Circle().stroke(NomiTheme.hairline, lineWidth: 0.6))
                    }
                    .buttonStyle(.plain)
                    Spacer()
                }
            }
            .padding(.top, 12)

            Text(guideAttributedText)
                .font(.subheadline)
                .foregroundStyle(NomiTheme.inkSecondary)
                .lineSpacing(4)
                .tint(Color(red: 0.16, green: 0.48, blue: 0.96))

            Button {
                openURL(authURL)
            } label: {
                Text("前往腾讯文档获取 Token")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color(red: 0.16, green: 0.48, blue: 0.96))
            }
            .buttonStyle(.plain)

            // Token Input Box with Visibility Toggle
            HStack(spacing: 10) {
                Group {
                    if isTokenVisible {
                        TextField("粘贴腾讯文档 Token", text: $tokenInput)
                    } else {
                        SecureField("粘贴腾讯文档 Token", text: $tokenInput)
                    }
                }
                .textFieldStyle(.plain)
                .font(.body)
                .foregroundStyle(NomiTheme.inkPrimary)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif

                Button {
                    isTokenVisible.toggle()
                } label: {
                    Image(systemName: isTokenVisible ? "eye" : "eye.slash")
                        .font(.subheadline)
                        .foregroundStyle(NomiTheme.inkSecondary)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 13)
            .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(NomiTheme.hairline, lineWidth: 0.8)
            )

            Text("Token 会加密保存，仅用于访问腾讯文档，保存后不会再次显示。")
                .font(.caption)
                .foregroundStyle(NomiTheme.inkSecondary)

            if let errorMessage {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(NomiTheme.accent)
                        .padding(.top, 2)
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(NomiTheme.accent)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(NomiTheme.accentSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            Spacer(minLength: 10)

            Button {
                Task { await verifyAndConnect() }
            } label: {
                HStack(spacing: 8) {
                    if isVerifying {
                        ProgressView()
                            .controlSize(.small)
                            .tint(NomiTheme.canvas)
                    }
                    Text(isVerifying ? "正在验证并连接..." : "验证并连接")
                        .font(.headline)
                }
                .foregroundStyle(canSubmit ? NomiTheme.canvas : NomiTheme.inkSecondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 15)
                .background(
                    canSubmit ? NomiTheme.inkPrimary : NomiTheme.hairline.opacity(0.8),
                    in: Capsule()
                )
            }
            .buttonStyle(.plain)
            .disabled(!canSubmit)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 24)
    }

    private var guideAttributedText: AttributedString {
        var prefix = AttributedString("打开")
        var link = AttributedString("腾讯文档授权说明页")
        link.link = authURL
        let suffix = AttributedString("并登录，在「龙虾原生接入流程」的第 3 个框中复制 Token（不要复制前两个框中的安装或更新指令），然后粘贴到下方。Token 验证成功后才会完成连接。")
        prefix.append(link)
        prefix.append(suffix)
        return prefix
    }

    private func verifyAndConnect() async {
        let trimmed = tokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        isVerifying = true
        errorMessage = nil
        defer { isVerifying = false }

        let result = await state.connectTencentDocs(token: trimmed)
        if result.ok {
            dismiss()
            onConnected?()
        } else {
            errorMessage = result.message
        }
    }
}

private struct TencentDocsManageSheet: View {
    @Bindable var state: NomiAppState
    let onReplaceToken: () -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var isTesting: Bool = false
    @State private var testFeedback: String?
    @State private var testIsError: Bool = false
    @State private var showDisconnectConfirm: Bool = false

    private var config: TencentDocsConfig {
        state.tencentDocsConfig
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 12) {
                        tencentDocsBadge(size: 40, cornerRadius: 10)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("腾讯文档")
                                .font(.headline)
                            Text(config.serverName.isEmpty ? "MCP 协议已连接" : config.serverName)
                                .font(.caption)
                                .foregroundStyle(NomiTheme.inkSecondary)
                        }
                        Spacer()
                        Text(config.isEnabled ? "已开启" : "已暂停")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(config.isEnabled ? Color.green : Color.orange)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(
                                (config.isEnabled ? Color.green : Color.orange).opacity(0.14),
                                in: Capsule()
                            )
                    }
                    .padding(.vertical, 4)

                    Toggle("在对话中启用腾讯文档", isOn: Binding(
                        get: { config.isEnabled },
                        set: { newValue in
                            Task { await state.setTencentDocsEnabled(newValue) }
                        }
                    ))
                    .tint(NomiTheme.accent)
                } footer: {
                    Text("Token 已加密保存在你的 Nomi 服务器中且不会再次显示。暂停后对话将不再调用腾讯文档。")
                        .font(.caption)
                }

                if config.toolCount > 0 {
                    Section("已发现的文档能力（\(config.toolCount) 项）") {
                        Text(config.toolNames.prefix(12).joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(NomiTheme.inkSecondary)
                    }
                }

                if let testFeedback {
                    Section {
                        Text(testFeedback)
                            .font(.caption)
                            .foregroundStyle(testIsError ? NomiTheme.accent : Color.green)
                    }
                }

                Section {
                    Button {
                        Task { await runTest() }
                    } label: {
                        HStack {
                            Spacer()
                            if isTesting {
                                ProgressView().controlSize(.small)
                                Text("正在测试连接...")
                            } else {
                                Text("测试连接并刷新能力列表")
                            }
                            Spacer()
                        }
                    }
                    .disabled(isTesting)

                    Button {
                        onReplaceToken()
                    } label: {
                        HStack {
                            Spacer()
                            Text("更换腾讯文档 Token")
                            Spacer()
                        }
                    }

                    Button(role: .destructive) {
                        showDisconnectConfirm = true
                    } label: {
                        HStack {
                            Spacer()
                            Text("断开连接")
                            Spacer()
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("管理腾讯文档")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .confirmationDialog(
                "确认断开腾讯文档连接？",
                isPresented: $showDisconnectConfirm,
                titleVisibility: .visible
            ) {
                Button("断开连接", role: .destructive) {
                    Task {
                        await state.deleteTencentDocsConfig()
                        dismiss()
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("断开后将立即删除已加密保存的腾讯文档 Token，之后可随时重新授权连接。")
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 480)
        #endif
    }

    private func runTest() async {
        isTesting = true
        testFeedback = nil
        testIsError = false
        defer { isTesting = false }

        let result = await state.testTencentDocsConnection()
        testIsError = !result.ok
        testFeedback = result.message
    }
}

// MARK: - Tencent Map Connector (MCP)

private func tencentMapBadge(size: CGFloat, cornerRadius: CGFloat) -> some View {
    officialLogoBadge("LogoTencentMap", size: size, cornerRadius: cornerRadius)
}

private struct TencentMapPromptCard: Identifiable {
    let id: String
    let title: String
    let description: String
    let draftPrompt: String

    static let presets: [TencentMapPromptCard] = [
        TencentMapPromptCard(
            id: "nearby",
            title: "查找附近地点",
            description: "结合你当前位置或指定区域，快速搜索周边餐厅、咖啡馆、停车场或充电站。",
            draftPrompt: "帮我用腾讯地图查一下我附近评分不错、适合坐一会儿的咖啡馆，列出名称和地址。"
        ),
        TencentMapPromptCard(
            id: "routing",
            title: "规划出行路线",
            description: "支持驾车、公交地铁、步行与骑行多种路线规划，返回预估距离、耗时与换乘建议。",
            draftPrompt: "帮我用腾讯地图规划从我当前位置到「」的驾车和地铁方案，对比一下预计耗时和距离。"
        ),
        TencentMapPromptCard(
            id: "alongby",
            title: "沿途搜索补给",
            description: "先规划驾车路线，再沿途查找充电站、加油站、服务区或便利店，少绕远路。",
            draftPrompt: "帮我用腾讯地图规划从「」开车到「」的路线，并查找沿途顺路的充电站。"
        ),
        TencentMapPromptCard(
            id: "address-weather",
            title: "查位置与天气",
            description: "支持地址与经纬度互转、POI 详情查询，以及结合行政区划查询目的地天气。",
            draftPrompt: "帮我用腾讯地图查一下「」的详细地址、经纬度坐标和当地天气。"
        ),
    ]
}

private enum TencentMapConnectStep {
    case consent
    case apiKey
}

private struct TencentMapIntegrationDetailView: View {
    @Bindable var state: NomiAppState
    @State private var showConnectFlow: Bool = false
    @State private var initialFlowStep: TencentMapConnectStep = .consent
    @State private var showManageSheet: Bool = false
    @State private var pendingDraftAfterConnect: String?

    private var config: TencentMapConfig {
        state.tencentMapConfig
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Hero Card
                VStack(spacing: 14) {
                    tencentMapBadge(size: 64, cornerRadius: 16)

                    VStack(spacing: 6) {
                        Text("腾讯地图")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(NomiTheme.inkPrimary)

                        Text("查找地点，规划路线和出行")
                            .font(.subheadline)
                            .foregroundStyle(NomiTheme.inkSecondary)
                            .multilineTextAlignment(.center)
                    }

                    if config.isConnected {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(config.isEnabled ? Color.green : Color.orange)
                                .frame(width: 7, height: 7)
                            Text(connectedBadgeText)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(NomiTheme.inkSecondary)
                        }

                        HStack(spacing: 10) {
                            Button {
                                showManageSheet = true
                            } label: {
                                Text("管理连接")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(NomiTheme.inkPrimary)
                                    .padding(.horizontal, 22)
                                    .padding(.vertical, 10)
                                    .background(NomiTheme.hairline.opacity(0.75), in: Capsule())
                            }
                            .buttonStyle(.plain)

                            Button {
                                initialFlowStep = .apiKey
                                showConnectFlow = true
                            } label: {
                                Text("更新 Key")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(NomiTheme.canvas)
                                    .padding(.horizontal, 20)
                                    .padding(.vertical, 10)
                                    .background(NomiTheme.inkPrimary, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.top, 2)

                        if !config.lastError.isEmpty {
                            Text(config.lastError)
                                .font(.caption)
                                .foregroundStyle(NomiTheme.accent)
                                .multilineTextAlignment(.center)
                                .padding(.top, 2)
                        }
                    } else {
                        Button {
                            pendingDraftAfterConnect = nil
                            initialFlowStep = .consent
                            showConnectFlow = true
                        } label: {
                            Text("连接")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(NomiTheme.canvas)
                                .padding(.horizontal, 30)
                                .padding(.vertical, 10)
                                .background(NomiTheme.inkPrimary, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 4)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 30)
                .padding(.horizontal, 20)
                .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .stroke(NomiTheme.hairline.opacity(0.7), lineWidth: 0.6)
                )

                // "为你推荐" Prompt Cards Section
                VStack(alignment: .leading, spacing: 12) {
                    Text("为你推荐")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(NomiTheme.inkSecondary)
                        .padding(.leading, 6)

                    ForEach(TencentMapPromptCard.presets) { card in
                        recommendedCardView(card)
                    }
                }
            }
            .padding(16)
        }
        .background(NomiTheme.canvas)
        .integrationDetailHeader(title: "腾讯地图")
        .task {
            await state.refreshTencentMapConfig()
        }
        .sheet(isPresented: $showConnectFlow) {
            TencentMapConnectFlowSheet(
                state: state,
                initialStep: initialFlowStep
            ) {
                if let draft = pendingDraftAfterConnect {
                    pendingDraftAfterConnect = nil
                    state.openStreamWithDraft(draft)
                }
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showManageSheet) {
            TencentMapManageSheet(state: state) {
                showManageSheet = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    initialFlowStep = .apiKey
                    showConnectFlow = true
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }

    private var connectedBadgeText: String {
        if !config.isEnabled {
            return "已暂停 · 对话中暂不调用"
        }
        if config.toolCount > 0 {
            return "已连接 · 可用 \(config.toolCount) 项地图能力"
        }
        return "已连接"
    }

    private func recommendedCardView(_ card: TencentMapPromptCard) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                tencentMapBadge(size: 22, cornerRadius: 6)
                Text("腾讯地图")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(NomiTheme.inkSecondary)
            }

            Text(card.title)
                .font(.headline.weight(.bold))
                .foregroundStyle(NomiTheme.inkPrimary)

            Text(card.description)
                .font(.subheadline)
                .foregroundStyle(NomiTheme.inkSecondary)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                if config.isConnected && config.isEnabled {
                    state.openStreamWithDraft(card.draftPrompt)
                } else if config.isConnected && !config.isEnabled {
                    showManageSheet = true
                } else {
                    pendingDraftAfterConnect = card.draftPrompt
                    initialFlowStep = .consent
                    showConnectFlow = true
                }
            } label: {
                Text("试试看")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(NomiTheme.canvas)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 9)
                    .background(NomiTheme.inkPrimary, in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(NomiTheme.hairline.opacity(0.7), lineWidth: 0.6)
        )
    }
}

private struct TencentMapConnectFlowSheet: View {
    @Bindable var state: NomiAppState
    let initialStep: TencentMapConnectStep
    var onConnected: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var step: TencentMapConnectStep = .consent
    @State private var keyInput: String = ""
    @State private var isKeyVisible: Bool = false
    @State private var isVerifying: Bool = false
    @State private var errorMessage: String?

    private var guideURL: URL {
        URL(string: state.tencentMapConfig.guideURL)
            ?? URL(string: "https://lbs.qq.com/service/webService/webServiceGuide/webServiceOverview")!
    }

    private var quickKeyURL: URL {
        URL(string: state.tencentMapConfig.quickKeyURL)
            ?? URL(string: "https://lbs.qq.com/dev/console/key/add")!
    }

    private var faqURL: URL {
        URL(string: state.tencentMapConfig.faqURL)
            ?? URL(string: "https://lbs.qq.com/faq/accountQuota/faqKey")!
    }

    private var consoleURL: URL {
        URL(string: state.tencentMapConfig.consoleURL)
            ?? URL(string: "https://lbs.qq.com/dev/console/application/mine")!
    }

    private var canSubmit: Bool {
        !keyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isVerifying
    }

    var body: some View {
        Group {
            switch step {
            case .consent:
                consentStepView
            case .apiKey:
                apiKeyStepView
            }
        }
        .background(NomiTheme.canvas)
        .onAppear {
            step = initialStep
        }
        #if os(macOS)
        .frame(minWidth: 450, minHeight: 580)
        #endif
    }

    // MARK: Step 1 — Consent & Compliance Intro Sheet

    private var consentStepView: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 22) {
                    VStack(spacing: 12) {
                        tencentMapBadge(size: 60, cornerRadius: 16)

                        Text("腾讯地图")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(NomiTheme.inkPrimary)

                        Text("通过腾讯位置服务查询地点、路线、天气和位置信息。")
                            .font(.subheadline)
                            .foregroundStyle(NomiTheme.inkSecondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(.top, 28)

                    VStack(alignment: .leading, spacing: 18) {
                        consentRow(
                            icon: "sparkles",
                            title: "让 Nomi 更好地帮你",
                            desc: "需要你自己的腾讯位置服务开发者 Key，且须开启 WebServiceAPI。调用受官方权限与额度约束。个人测试额度不等于商业授权。使用你自己的开发者 Key 查询位置信息，实际可访问范围受官方接口权限和额度限制。连接不等于授权发布、支付、叫车或预订，也不会自动访问个人收藏或历史。个人测试 Key 适用于个人学习、非企业或组织使用；企业或组织正式商用须另行办理腾讯位置服务商业授权，本次连接不代表已获该许可。可用工具以发现结果和该 Key 的权限为准，本文案不承诺官方文档中的全部能力。"
                        )
                        consentRow(
                            icon: "lock",
                            title: "数据由你掌控",
                            desc: "你的数据已加密，仅供你本人使用，绝不会与他人共享。你可以随时在“应用与集成”中断开连接。"
                        )
                        consentRow(
                            icon: "eye",
                            title: "需要保持关注",
                            desc: "AI 可能会出错，请核实重要信息和操作。"
                        )
                    }
                    .padding(.horizontal, 4)
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 20)
            }

            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    step = .apiKey
                }
            } label: {
                Text("继续")
                    .font(.headline)
                    .foregroundStyle(NomiTheme.canvas)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 15)
                    .background(NomiTheme.inkPrimary, in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 24)
            .padding(.top, 10)
            .padding(.bottom, 24)
        }
        .overlay(alignment: .topTrailing) {
            IntegrationSheetCloseButton { dismiss() }
                .padding(.top, 16)
                .padding(.trailing, 16)
        }
    }

    private func consentRow(icon: String, title: String, desc: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.body.weight(.medium))
                .foregroundStyle(NomiTheme.inkPrimary)
                .frame(width: 24, height: 24)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                Text(desc)
                    .font(.footnote)
                    .foregroundStyle(NomiTheme.inkSecondary)
                    .lineSpacing(3.5)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Step 2 — Developer Key Paste & Live Verification Sheet

    private var apiKeyStepView: some View {
        VStack(spacing: 0) {
            // Header bar with left circular X and centered title
            ZStack {
                Text("连接腾讯地图")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)

                HStack {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(NomiTheme.inkPrimary)
                            .frame(width: 34, height: 34)
                            .background(NomiTheme.surface, in: Circle())
                            .overlay(Circle().stroke(NomiTheme.hairline, lineWidth: 0.6))
                    }
                    .buttonStyle(.plain)
                    Spacer()
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 14)
            .padding(.bottom, 12)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 12) {
                        numberedGuideRow(1, step1AttributedText)
                        numberedGuideRow(2, AttributedString("按官方页面登录或完成手机验证。为该 Key 开启 WebServiceAPI，并确认官方权限与额度。个人开发者额度适用于个人学习、非企业或组织使用。企业或其他非公益组织正式使用须另行办理腾讯位置服务商业授权，连接本服务不等于已获该许可。企业认证可能提供有限期测试额度，也不等于商业授权。"))
                        numberedGuideRow(3, AttributedString("返回这里仅把完整原始 Key 填入下方字段，不要加 Bearer 前缀或查询参数名。点击「验证并连接」，等待验证成功。不要在聊天中发送凭据。"))
                    }

                    Button {
                        openURL(quickKeyURL)
                    } label: {
                        Text("获取腾讯位置服务 Key")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(Color(red: 0.16, green: 0.48, blue: 0.96))
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 2)

                    // Key Input Box with Visibility Toggle
                    HStack(spacing: 10) {
                        Group {
                            if isKeyVisible {
                                TextField("粘贴完整的腾讯位置服务 Key", text: $keyInput)
                            } else {
                                SecureField("粘贴完整的腾讯位置服务 Key", text: $keyInput)
                            }
                        }
                        .textFieldStyle(.plain)
                        .font(.body)
                        .foregroundStyle(NomiTheme.inkPrimary)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif

                        Button {
                            isKeyVisible.toggle()
                        } label: {
                            Image(systemName: isKeyVisible ? "eye" : "eye.slash")
                                .font(.subheadline)
                                .foregroundStyle(NomiTheme.inkSecondary)
                                .frame(width: 28, height: 28)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 13)
                    .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(NomiTheme.hairline, lineWidth: 0.8)
                    )

                    Text("个人开发者额度适用于个人学习、非企业或组织使用。企业或其他非公益组织正式使用须另行办理腾讯位置服务商业授权，连接本服务不等于已获该许可。企业认证可能提供有限期测试额度，也不等于商业授权。不要在聊天中发送凭据。")
                        .font(.caption)
                        .foregroundStyle(NomiTheme.inkSecondary)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)

                    if let errorMessage {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(NomiTheme.accent)
                                .padding(.top, 2)
                            Text(errorMessage)
                                .font(.caption)
                                .foregroundStyle(NomiTheme.accent)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(NomiTheme.accentSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
                .padding(.horizontal, 24)
                .padding(.bottom, 16)
            }

            Button {
                Task { await verifyAndConnect() }
            } label: {
                HStack(spacing: 8) {
                    if isVerifying {
                        ProgressView()
                            .controlSize(.small)
                            .tint(NomiTheme.canvas)
                    }
                    Text(isVerifying ? "正在验证并连接..." : "验证并连接")
                        .font(.headline)
                }
                .foregroundStyle(canSubmit ? NomiTheme.canvas : NomiTheme.inkSecondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 15)
                .background(
                    canSubmit ? NomiTheme.inkPrimary : NomiTheme.hairline.opacity(0.8),
                    in: Capsule()
                )
            }
            .buttonStyle(.plain)
            .disabled(!canSubmit)
            .padding(.horizontal, 24)
            .padding(.top, 10)
            .padding(.bottom, 24)
        }
    }

    private func numberedGuideRow(_ index: Int, _ content: AttributedString) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("\(index).")
                .font(.subheadline)
                .foregroundStyle(NomiTheme.inkSecondary)
                .frame(width: 18, alignment: .leading)
            Text(content)
                .font(.subheadline)
                .foregroundStyle(NomiTheme.inkSecondary)
                .lineSpacing(4)
                .tint(Color(red: 0.16, green: 0.48, blue: 0.96))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var step1AttributedText: AttributedString {
        var result = AttributedString("打开")

        var guideLink = AttributedString("腾讯位置服务 WebService API 入门指南")
        guideLink.link = guideURL
        guideLink.underlineStyle = .single
        result.append(guideLink)

        result.append(AttributedString("，申请开发者 Key，开启 WebServiceAPI 并为该 Key 分配额度。首次可使用官方"))

        var quickLink = AttributedString("一键获取通道")
        quickLink.link = quickKeyURL
        quickLink.underlineStyle = .single
        result.append(quickLink)

        result.append(AttributedString("。若已有应用，可按"))

        var faqLink = AttributedString("Key 常见问题")
        faqLink.link = faqURL
        faqLink.underlineStyle = .single
        result.append(faqLink)

        result.append(AttributedString("在"))

        var consoleLink = AttributedString("控制台 - 应用管理 / 我的应用")
        consoleLink.link = consoleURL
        consoleLink.underlineStyle = .single
        result.append(consoleLink)

        result.append(AttributedString("中创建或复制 Key。"))
        return result
    }

    private func verifyAndConnect() async {
        let trimmed = keyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        isVerifying = true
        errorMessage = nil
        defer { isVerifying = false }

        let result = await state.connectTencentMap(apiKey: trimmed)
        if result.ok {
            dismiss()
            onConnected?()
        } else {
            errorMessage = result.message
        }
    }
}

private struct TencentMapManageSheet: View {
    @Bindable var state: NomiAppState
    let onReplaceKey: () -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var isTesting: Bool = false
    @State private var testFeedback: String?
    @State private var testIsError: Bool = false
    @State private var showDisconnectConfirm: Bool = false

    private var config: TencentMapConfig {
        state.tencentMapConfig
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 12) {
                        tencentMapBadge(size: 40, cornerRadius: 10)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("腾讯地图")
                                .font(.headline)
                            Text(config.serverName.isEmpty ? "腾讯位置服务 MCP 已连接" : config.serverName)
                                .font(.caption)
                                .foregroundStyle(NomiTheme.inkSecondary)
                        }
                        Spacer()
                        Text(config.isEnabled ? "已开启" : "已暂停")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(config.isEnabled ? Color.green : Color.orange)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(
                                (config.isEnabled ? Color.green : Color.orange).opacity(0.14),
                                in: Capsule()
                            )
                    }
                    .padding(.vertical, 4)

                    Toggle("在对话中启用腾讯地图", isOn: Binding(
                        get: { config.isEnabled },
                        set: { newValue in
                            Task { await state.setTencentMapEnabled(newValue) }
                        }
                    ))
                    .tint(NomiTheme.accent)
                } footer: {
                    Text("开发者 Key 已加密保存在你的 Nomi 服务器中且不会再次显示。暂停后对话将不再调用腾讯位置服务。")
                        .font(.caption)
                }

                if config.toolCount > 0 {
                    Section("已发现的地图能力（\(config.toolCount) 项）") {
                        Text(config.toolNames.prefix(16).joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(NomiTheme.inkSecondary)
                    }
                }

                if let testFeedback {
                    Section {
                        Text(testFeedback)
                            .font(.caption)
                            .foregroundStyle(testIsError ? NomiTheme.accent : Color.green)
                    }
                }

                Section {
                    Button {
                        Task { await runTest() }
                    } label: {
                        HStack {
                            Spacer()
                            if isTesting {
                                ProgressView().controlSize(.small)
                                Text("正在测试连接...")
                            } else {
                                Text("测试连接并刷新能力列表")
                            }
                            Spacer()
                        }
                    }
                    .disabled(isTesting)

                    Button {
                        onReplaceKey()
                    } label: {
                        HStack {
                            Spacer()
                            Text("更换腾讯位置服务 Key")
                            Spacer()
                        }
                    }

                    Button(role: .destructive) {
                        showDisconnectConfirm = true
                    } label: {
                        HStack {
                            Spacer()
                            Text("断开连接")
                            Spacer()
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("管理腾讯地图")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .confirmationDialog(
                "确认断开腾讯地图连接？",
                isPresented: $showDisconnectConfirm,
                titleVisibility: .visible
            ) {
                Button("断开连接", role: .destructive) {
                    Task {
                        await state.deleteTencentMapConfig()
                        dismiss()
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("断开后将立即删除已加密保存的腾讯位置服务 Key，之后可随时重新验证连接。")
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 480)
        #endif
    }

    private func runTest() async {
        isTesting = true
        testFeedback = nil
        testIsError = false
        defer { isTesting = false }

        let result = await state.testTencentMapConnection()
        testIsError = !result.ok
        testFeedback = result.message
    }
}

// MARK: - Shared Integration Detail Components

private struct IntegrationPromptCard: Identifiable {
    let id: String
    let title: String
    let description: String
    let draftPrompt: String
}

private func integrationGradientBadge(
    iconName: String,
    colors: [Color],
    size: CGFloat,
    cornerRadius: CGFloat,
    iconSize: CGFloat
) -> some View {
    ZStack {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: size, height: size)
        Image(systemName: iconName)
            .font(.system(size: iconSize, weight: .semibold))
            .foregroundStyle(Color.white)
    }
}

private func integrationRecommendedCard<Badge: View>(
    appName: String,
    card: IntegrationPromptCard,
    @ViewBuilder badge: () -> Badge,
    action: @escaping () -> Void
) -> some View {
    VStack(alignment: .leading, spacing: 12) {
        HStack(spacing: 8) {
            badge()
            Text(appName)
                .font(.caption.weight(.medium))
                .foregroundStyle(NomiTheme.inkSecondary)
        }

        Text(card.title)
            .font(.headline.weight(.bold))
            .foregroundStyle(NomiTheme.inkPrimary)

        Text(card.description)
            .font(.subheadline)
            .foregroundStyle(NomiTheme.inkSecondary)
            .lineSpacing(4)
            .fixedSize(horizontal: false, vertical: true)

        Button(action: action) {
            Text("试试看")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(NomiTheme.canvas)
                .padding(.horizontal, 22)
                .padding(.vertical, 9)
                .background(NomiTheme.inkPrimary, in: Capsule())
        }
        .buttonStyle(.plain)
        .padding(.top, 2)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(18)
    .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    .overlay(
        RoundedRectangle(cornerRadius: 20, style: .continuous)
            .stroke(NomiTheme.hairline.opacity(0.7), lineWidth: 0.6)
    )
}

// MARK: - Mail Integration Detail View

private struct MailIntegrationDetailView: View {
    @Bindable var state: NomiAppState
    let spec: MailIntegrationSpec
    @State private var showSetupSheet: Bool = false
    @State private var pendingDraftAfterConnect: String?

    private var existingAccount: EmailAccount? {
        state.emailAccounts.first {
            $0.imapHost.lowercased() == spec.imapHost.lowercased()
                || $0.name.localizedCaseInsensitiveContains(spec.name)
        }
    }

    private var isConnectedAndEnabled: Bool {
        if let account = existingAccount {
            return account.isEnabled
        }
        return false
    }

    private var syncedEmailCount: Int {
        guard let account = existingAccount else { return 0 }
        return state.recentEmails.filter { $0.accountID == account.id }.count
    }

    private var connectedBadgeText: String {
        guard let account = existingAccount else { return "未连接" }
        if !account.isEnabled {
            return "已暂停 · \(account.emailAddress)"
        }
        if syncedEmailCount > 0 {
            return "已连接 · \(account.emailAddress) · 近期 \(syncedEmailCount) 封"
        }
        return "已连接 · \(account.emailAddress)"
    }

    private var promptCards: [IntegrationPromptCard] {
        [
            IntegrationPromptCard(
                id: "mail-important-\(spec.id)",
                title: "梳理重要邮件",
                description: "快速浏览近期收件箱，筛选出需要关注的重点邮件、待回复事项和关键通知。",
                draftPrompt: "帮我查看\(spec.name)近期的重要邮件，列出需要优先处理或回复的内容。"
            ),
            IntegrationPromptCard(
                id: "mail-search-\(spec.id)",
                title: "查找指定邮件",
                description: "按发件人、主题或关键词检索已同步的邮件内容，快速定位所需信息。",
                draftPrompt: "帮我在\(spec.name)里查找关于「」的邮件，列出相关邮件的主题、发件人和要点。"
            ),
            IntegrationPromptCard(
                id: "mail-bills-\(spec.id)",
                title: "提取账单与行程",
                description: "自动汇总近期的账单、订阅续费、快递单号或航班酒店等行程确认邮件。",
                draftPrompt: "帮我整理\(spec.name)里近期的账单、订单、航班或行程确认类邮件。"
            ),
            IntegrationPromptCard(
                id: "mail-reply-\(spec.id)",
                title: "起草邮件回复",
                description: "结合原邮件上下文与你的意图，起草清晰得体、可直接发送的回复内容。",
                draftPrompt: "帮我根据\(spec.name)中关于「」的最新邮件，起草一封礼貌简洁的回复。"
            ),
        ]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Hero Card
                VStack(spacing: 14) {
                    officialLogoBadge(spec.logoAsset, size: 64, cornerRadius: 16)

                    VStack(spacing: 6) {
                        Text(spec.name)
                            .font(.title2.weight(.bold))
                            .foregroundStyle(NomiTheme.inkPrimary)

                        Text(spec.subtitle)
                            .font(.subheadline)
                            .foregroundStyle(NomiTheme.inkSecondary)
                            .multilineTextAlignment(.center)
                    }

                    if let account = existingAccount {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(account.isEnabled ? Color.green : Color.orange)
                                .frame(width: 7, height: 7)
                            Text(connectedBadgeText)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(NomiTheme.inkSecondary)
                                .lineLimit(1)
                        }

                        HStack(spacing: 10) {
                            Button {
                                showSetupSheet = true
                            } label: {
                                Text("管理连接")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(NomiTheme.inkPrimary)
                                    .padding(.horizontal, 22)
                                    .padding(.vertical, 10)
                                    .background(NomiTheme.hairline.opacity(0.75), in: Capsule())
                            }
                            .buttonStyle(.plain)

                            Button {
                                Task { await state.syncEmailsNow(accountID: account.id) }
                            } label: {
                                HStack(spacing: 6) {
                                    if state.isSyncingEmails {
                                        ProgressView()
                                            .controlSize(.small)
                                            .tint(NomiTheme.canvas)
                                    }
                                    Text(state.isSyncingEmails ? "同步中..." : "立即同步")
                                        .font(.subheadline.weight(.semibold))
                                }
                                .foregroundStyle(NomiTheme.canvas)
                                .padding(.horizontal, 20)
                                .padding(.vertical, 10)
                                .background(NomiTheme.inkPrimary, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .disabled(state.isSyncingEmails)
                        }
                        .padding(.top, 2)
                    } else {
                        Button {
                            pendingDraftAfterConnect = nil
                            showSetupSheet = true
                        } label: {
                            Text("连接")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(NomiTheme.canvas)
                                .padding(.horizontal, 30)
                                .padding(.vertical, 10)
                                .background(NomiTheme.inkPrimary, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 4)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 30)
                .padding(.horizontal, 20)
                .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .stroke(NomiTheme.hairline.opacity(0.7), lineWidth: 0.6)
                )

                // "为你推荐" Prompt Cards Section
                VStack(alignment: .leading, spacing: 12) {
                    Text("为你推荐")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(NomiTheme.inkSecondary)
                        .padding(.leading, 6)

                    ForEach(promptCards) { card in
                        integrationRecommendedCard(
                            appName: spec.name,
                            card: card,
                            badge: {
                                officialLogoBadge(spec.logoAsset, size: 22, cornerRadius: 6)
                            }
                        ) {
                            if isConnectedAndEnabled {
                                state.openStreamWithDraft(card.draftPrompt)
                            } else {
                                pendingDraftAfterConnect = card.draftPrompt
                                showSetupSheet = true
                            }
                        }
                    }
                }
            }
            .padding(16)
        }
        .background(NomiTheme.canvas)
        .integrationDetailHeader(title: spec.name)
        .sheet(isPresented: $showSetupSheet, onDismiss: {
            if isConnectedAndEnabled, let draft = pendingDraftAfterConnect {
                pendingDraftAfterConnect = nil
                state.openStreamWithDraft(draft)
            }
        }) {
            MailIntegrationFlowSheet(
                state: state,
                spec: spec,
                existingAccount: existingAccount
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }
}

// MARK: - QWeather Integration Detail View

private struct QWeatherIntegrationDetailView: View {
    @Bindable var state: NomiAppState
    @State private var showSetupSheet: Bool = false
    @State private var pendingDraftAfterConnect: String?
    @State private var isTesting: Bool = false
    @State private var testFeedback: String?
    @State private var testIsError: Bool = false

    private let iconColors: [Color] = [
        Color(red: 0.14, green: 0.62, blue: 0.96),
        Color(red: 0.08, green: 0.42, blue: 0.86),
    ]

    private var config: QWeatherConfig {
        state.qweatherConfig
    }

    private var connectedBadgeText: String {
        if !config.isEnabled {
            return "已暂停 · 对话中暂不调用"
        }
        if !config.defaultCity.isEmpty {
            return "已连接 · 默认 \(config.defaultCity)"
        }
        if !config.apiHost.isEmpty {
            return "已连接 · \(config.apiHost)"
        }
        return "已连接"
    }

    private static let promptCards: [IntegrationPromptCard] = [
        IntegrationPromptCard(
            id: "qw-now",
            title: "查询实时与今日天气",
            description: "结合当前位置或默认城市，查看实况温度、体感、风力与今天是否需要带伞。",
            draftPrompt: "查一下我这里现在的实时天气和今天全天的逐小时预报，出门需要带伞或添衣吗？"
        ),
        IntegrationPromptCard(
            id: "qw-week",
            title: "未来 7 天出行预报",
            description: "查看未来一周的降温、降雨趋势与温差变化，提前规划出差或周末行程。",
            draftPrompt: "帮我查一下未来 7 天的天气预报，重点提醒降温、下雨或大风天气。"
        ),
        IntegrationPromptCard(
            id: "qw-aqi",
            title: "空气质量与生活指数",
            description: "获取实时 AQI、PM2.5、紫外线与穿衣、运动、洗车等贴心生活建议。",
            draftPrompt: "查一下我当前所在地的空气质量、紫外线和今天的穿衣与户外运动建议。"
        ),
        IntegrationPromptCard(
            id: "qw-city",
            title: "目的地天气与预警",
            description: "查询任意城市的实时气象、灾害预警与日出日落时间，出行更有准备。",
            draftPrompt: "帮我查一下「」目前的天气预报、是否有气象预警，以及明天的日出日落时间。"
        ),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Hero Card
                VStack(spacing: 14) {
                    officialLogoBadge("LogoQWeather", size: 64, cornerRadius: 16)

                    VStack(spacing: 6) {
                        Text("和风天气")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(NomiTheme.inkPrimary)

                        Text("对话与晨间简报按需查询实时天气、预报与预警")
                            .font(.subheadline)
                            .foregroundStyle(NomiTheme.inkSecondary)
                            .multilineTextAlignment(.center)
                    }

                    if config.isConfigured {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(config.isEnabled ? Color.green : Color.orange)
                                .frame(width: 7, height: 7)
                            Text(connectedBadgeText)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(NomiTheme.inkSecondary)
                                .lineLimit(1)
                        }

                        HStack(spacing: 10) {
                            Button {
                                showSetupSheet = true
                            } label: {
                                Text("管理连接")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(NomiTheme.inkPrimary)
                                    .padding(.horizontal, 22)
                                    .padding(.vertical, 10)
                                    .background(NomiTheme.hairline.opacity(0.75), in: Capsule())
                            }
                            .buttonStyle(.plain)

                            if config.isEnabled {
                                Button {
                                    Task { await runQuickTest() }
                                } label: {
                                    HStack(spacing: 6) {
                                        if isTesting {
                                            ProgressView()
                                                .controlSize(.small)
                                                .tint(NomiTheme.canvas)
                                        }
                                        Text(isTesting ? "测试中..." : "测试连接")
                                            .font(.subheadline.weight(.semibold))
                                    }
                                    .foregroundStyle(NomiTheme.canvas)
                                    .padding(.horizontal, 20)
                                    .padding(.vertical, 10)
                                    .background(NomiTheme.inkPrimary, in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .disabled(isTesting)
                            } else {
                                Button {
                                    Task { await state.setQWeatherEnabled(true) }
                                } label: {
                                    Text("重新开启")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(NomiTheme.canvas)
                                        .padding(.horizontal, 20)
                                        .padding(.vertical, 10)
                                        .background(NomiTheme.inkPrimary, in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.top, 2)

                        if let testFeedback {
                            Text(testFeedback)
                                .font(.caption)
                                .foregroundStyle(testIsError ? NomiTheme.accent : Color.green)
                                .multilineTextAlignment(.center)
                                .padding(.top, 2)
                        }
                    } else {
                        Button {
                            pendingDraftAfterConnect = nil
                            showSetupSheet = true
                        } label: {
                            Text("连接")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(NomiTheme.canvas)
                                .padding(.horizontal, 30)
                                .padding(.vertical, 10)
                                .background(NomiTheme.inkPrimary, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 4)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 30)
                .padding(.horizontal, 20)
                .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .stroke(NomiTheme.hairline.opacity(0.7), lineWidth: 0.6)
                )

                // "为你推荐" Prompt Cards Section
                VStack(alignment: .leading, spacing: 12) {
                    Text("为你推荐")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(NomiTheme.inkSecondary)
                        .padding(.leading, 6)

                    ForEach(Self.promptCards) { card in
                        integrationRecommendedCard(
                            appName: "和风天气",
                            card: card,
                            badge: {
                                officialLogoBadge("LogoQWeather", size: 22, cornerRadius: 6)
                            }
                        ) {
                            if config.isConfigured && config.isEnabled {
                                state.openStreamWithDraft(card.draftPrompt)
                            } else {
                                pendingDraftAfterConnect = card.draftPrompt
                                showSetupSheet = true
                            }
                        }
                    }
                }
            }
            .padding(16)
        }
        .background(NomiTheme.canvas)
        .integrationDetailHeader(title: "和风天气")
        .sheet(isPresented: $showSetupSheet, onDismiss: {
            if state.qweatherConfig.isConfigured && state.qweatherConfig.isEnabled,
               let draft = pendingDraftAfterConnect {
                pendingDraftAfterConnect = nil
                state.openStreamWithDraft(draft)
            }
        }) {
            QWeatherIntegrationFlowSheet(state: state)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }

    private func runQuickTest() async {
        isTesting = true
        testFeedback = nil
        testIsError = false
        defer { isTesting = false }

        let result = await state.testQWeatherConnection(apiHost: config.apiHost, apiKey: "")
        testIsError = !result.ok
        testFeedback = result.message
    }
}

// MARK: - Apple Calendar Integration Detail View

private struct CalendarIntegrationDetailView: View {
    @Bindable var state: NomiAppState
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL

    private let iconColors: [Color] = [
        NomiTheme.accent,
        Color(red: 0.85, green: 0.34, blue: 0.24),
    ]

    private var isAuthorized: Bool {
        state.calendarAuthStatus.isAuthorized
    }

    private var isSharingEnabled: Bool {
        state.isLocalSharingEnabled(.calendar)
    }

    private var isConnected: Bool {
        isAuthorized && isSharingEnabled
    }

    private var statusBadgeText: String {
        if isConnected {
            let count = state.calendarEvents.count
            return count > 0 ? "已连接 · 已同步 \(count) 条近期日程" : "已连接 · 未来 7 天暂无日程"
        }
        if isAuthorized && !isSharingEnabled {
            return "已暂停 · 本机日程共享已关闭"
        }
        if state.calendarAuthStatus == .denied || state.calendarAuthStatus == .restricted {
            return "未授权 · 请在系统设置中开启日历权限"
        }
        return "未连接"
    }

    private static let promptCards: [IntegrationPromptCard] = [
        IntegrationPromptCard(
            id: "cal-today",
            title: "查看今日与明日日程",
            description: "按时间顺序梳理今天和明天的会议与安排，标出关键时间节点与空闲时段。",
            draftPrompt: "帮我看看今天和明天有哪些日历日程，按时间顺序列出来并标出空档时间。"
        ),
        IntegrationPromptCard(
            id: "cal-week",
            title: "梳理本周日程重点",
            description: "汇总未来 7 天的重要日程，提醒可能的时间冲突或需要提前准备的事项。",
            draftPrompt: "帮我整理一下未来 7 天的日程安排，看看有没有时间冲突或需要提前准备的会议。"
        ),
        IntegrationPromptCard(
            id: "cal-prep",
            title: "会前准备与清单",
            description: "结合即将到来的会议主题与相关记忆，帮你快速整理议程和准备清单。",
            draftPrompt: "看看我接下来最近的一场会议是什么，结合我的记忆帮我列一份会前准备清单。"
        ),
        IntegrationPromptCard(
            id: "cal-free",
            title: "寻找专注空闲时段",
            description: "根据你未来几天的日程安排，推荐最适合深度工作或约见他人的空档时间。",
            draftPrompt: "根据我这周的日历，帮我找几个连续 1 小时以上的空闲时段用来专注处理工作。"
        ),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Hero Card
                VStack(spacing: 14) {
                    officialLogoBadge("LogoAppleCalendar", size: 64, cornerRadius: 16)

                    VStack(spacing: 6) {
                        Text("Apple 日历")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(NomiTheme.inkPrimary)

                        Text("同步系统日程，融入对话与晨间简报")
                            .font(.subheadline)
                            .foregroundStyle(NomiTheme.inkSecondary)
                            .multilineTextAlignment(.center)
                    }

                    if isConnected {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(Color.green)
                                .frame(width: 7, height: 7)
                            Text(statusBadgeText)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(NomiTheme.inkSecondary)
                        }

                        HStack(spacing: 10) {
                            Button {
                                openSystemCalendarSettings()
                            } label: {
                                Text("系统设置")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(NomiTheme.inkPrimary)
                                    .padding(.horizontal, 22)
                                    .padding(.vertical, 10)
                                    .background(NomiTheme.hairline.opacity(0.75), in: Capsule())
                            }
                            .buttonStyle(.plain)

                            Button {
                                Task { await state.syncCalendarOnly(requestPermissionIfNeeded: false) }
                            } label: {
                                HStack(spacing: 6) {
                                    if state.isSyncingCalendar {
                                        ProgressView()
                                            .controlSize(.small)
                                            .tint(NomiTheme.canvas)
                                    }
                                    Text(state.isSyncingCalendar ? "同步中..." : "立即同步")
                                        .font(.subheadline.weight(.semibold))
                                }
                                .foregroundStyle(NomiTheme.canvas)
                                .padding(.horizontal, 20)
                                .padding(.vertical, 10)
                                .background(NomiTheme.inkPrimary, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .disabled(state.isSyncingCalendar)
                        }
                        .padding(.top, 2)
                    } else if isAuthorized && !isSharingEnabled {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(Color.orange)
                                .frame(width: 7, height: 7)
                            Text(statusBadgeText)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(NomiTheme.inkSecondary)
                        }

                        HStack(spacing: 10) {
                            Button {
                                openSystemCalendarSettings()
                            } label: {
                                Text("系统设置")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(NomiTheme.inkPrimary)
                                    .padding(.horizontal, 22)
                                    .padding(.vertical, 10)
                                    .background(NomiTheme.hairline.opacity(0.75), in: Capsule())
                            }
                            .buttonStyle(.plain)

                            Button {
                                Task {
                                    await state.setDevicePermissionSharing(
                                        deviceID: state.localDeviceID,
                                        key: .calendar,
                                        enabled: true
                                    )
                                }
                            } label: {
                                Text("重新开启")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(NomiTheme.canvas)
                                    .padding(.horizontal, 20)
                                    .padding(.vertical, 10)
                                    .background(NomiTheme.inkPrimary, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.top, 2)
                    } else if state.calendarAuthStatus == .denied || state.calendarAuthStatus == .restricted {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(Color.orange)
                                .frame(width: 7, height: 7)
                            Text(statusBadgeText)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(NomiTheme.inkSecondary)
                        }

                        Button {
                            openSystemCalendarSettings()
                        } label: {
                            Text("打开系统设置")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(NomiTheme.canvas)
                                .padding(.horizontal, 26)
                                .padding(.vertical, 10)
                                .background(NomiTheme.inkPrimary, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 4)
                    } else {
                        Button {
                            Task { await state.syncCalendarOnly(requestPermissionIfNeeded: true) }
                        } label: {
                            HStack(spacing: 6) {
                                if state.isSyncingCalendar {
                                    ProgressView()
                                        .controlSize(.small)
                                        .tint(NomiTheme.canvas)
                                }
                                Text(state.isSyncingCalendar ? "正在授权..." : "连接")
                                    .font(.subheadline.weight(.semibold))
                            }
                            .foregroundStyle(NomiTheme.canvas)
                            .padding(.horizontal, 30)
                            .padding(.vertical, 10)
                            .background(NomiTheme.inkPrimary, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(state.isSyncingCalendar)
                        .padding(.top, 4)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 30)
                .padding(.horizontal, 20)
                .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .stroke(NomiTheme.hairline.opacity(0.7), lineWidth: 0.6)
                )

                if isAuthorized && !state.writableSystemCalendars.isEmpty {
                    HStack(spacing: 12) {
                        Text("默认写入日历")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(NomiTheme.inkPrimary)

                        Spacer(minLength: 12)

                        Picker(
                            "默认写入日历",
                            selection: Binding(
                                get: { state.defaultWriteCalendarID },
                                set: { state.setDefaultWriteCalendar(id: $0) }
                            )
                        ) {
                            Text("跟随系统默认").tag("")
                            ForEach(state.writableSystemCalendars) { cal in
                                Text(cal.sourceTitle.isEmpty ? cal.title : "\(cal.title) · \(cal.sourceTitle)")
                                    .tag(cal.id)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .tint(NomiTheme.inkPrimary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(NomiTheme.hairline.opacity(0.7), lineWidth: 0.6)
                    )
                }

                // "为你推荐" Prompt Cards Section
                VStack(alignment: .leading, spacing: 12) {
                    Text("为你推荐")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(NomiTheme.inkSecondary)
                        .padding(.leading, 6)

                    ForEach(Self.promptCards) { card in
                        integrationRecommendedCard(
                            appName: "Apple 日历",
                            card: card,
                            badge: {
                                officialLogoBadge("LogoAppleCalendar", size: 22, cornerRadius: 6)
                            }
                        ) {
                            if isConnected {
                                state.openStreamWithDraft(card.draftPrompt)
                            } else if state.calendarAuthStatus == .denied || state.calendarAuthStatus == .restricted {
                                openSystemCalendarSettings()
                            } else {
                                Task {
                                    await state.syncCalendarOnly(requestPermissionIfNeeded: true)
                                    if state.calendarAuthStatus.isAuthorized && state.isLocalSharingEnabled(.calendar) {
                                        state.openStreamWithDraft(card.draftPrompt)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .padding(16)
        }
        .background(NomiTheme.canvas)
        .integrationDetailHeader(title: "Apple 日历")
        .task {
            await state.refreshEventKitAuthStatuses()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                Task { await state.refreshEventKitAuthStatuses() }
            }
        }
    }

    private func openSystemCalendarSettings() {
        #if canImport(UIKit)
        if let url = URL(string: UIApplication.openSettingsURLString) {
            openURL(url)
        }
        #elseif canImport(AppKit)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
            openURL(url)
        }
        #endif
    }
}

// MARK: - Apple Reminders Integration Detail View

private struct RemindersIntegrationDetailView: View {
    @Bindable var state: NomiAppState
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL

    private let iconColors: [Color] = [
        Color(red: 0.20, green: 0.56, blue: 0.98),
        Color(red: 0.28, green: 0.38, blue: 0.90),
    ]

    private var isAuthorized: Bool {
        state.remindersAuthStatus.isAuthorized
    }

    private var isSharingEnabled: Bool {
        state.isLocalSharingEnabled(.reminders)
    }

    private var isConnected: Bool {
        isAuthorized && isSharingEnabled
    }

    private var statusBadgeText: String {
        if isConnected {
            let count = state.reminderItems.count
            return count > 0 ? "已连接 · 已同步 \(count) 条待办提醒" : "已连接 · 暂无未完成提醒"
        }
        if isAuthorized && !isSharingEnabled {
            return "已暂停 · 本机提醒共享已关闭"
        }
        if state.remindersAuthStatus == .denied || state.remindersAuthStatus == .restricted {
            return "未授权 · 请在系统设置中开启提醒事项权限"
        }
        return "未连接"
    }

    private static let promptCards: [IntegrationPromptCard] = [
        IntegrationPromptCard(
            id: "rem-priority",
            title: "盘点今日待办清单",
            description: "列出所有未完成的提醒事项，按截止时间与紧急程度帮你排好优先级。",
            draftPrompt: "帮我看看提醒事项里现在有哪些未完成的待办，按紧急程度和截止时间排个优先级。"
        ),
        IntegrationPromptCard(
            id: "rem-due",
            title: "检查快到期的提醒",
            description: "找出即将到期或已逾期的提醒事项，避免遗漏重要琐事与截止节点。",
            draftPrompt: "帮我检查一下提醒事项里有没有快到期或者已经过期的任务，提醒我先处理哪几项。"
        ),
        IntegrationPromptCard(
            id: "rem-plan",
            title: "结合日程规划今天",
            description: "把待办提醒和今天的日历空档结合起来，生成一份可执行的今日时间表。",
            draftPrompt: "结合我今天的日历日程和未完成的提醒事项，帮我安排一份今天的时间推进计划。"
        ),
        IntegrationPromptCard(
            id: "rem-breakdown",
            title: "分类与拆解待办",
            description: "把堆积的待办按工作与生活归类，并将大任务拆解成更容易落地的第一步。",
            draftPrompt: "帮我把提醒事项里的待办按工作和生活分类，挑出最重要的一件事帮我拆解成执行步骤。"
        ),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Hero Card
                VStack(spacing: 14) {
                    officialLogoBadge("LogoAppleReminders", size: 64, cornerRadius: 16)

                    VStack(spacing: 6) {
                        Text("提醒事项")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(NomiTheme.inkPrimary)

                        Text("同步待办与提醒，生成晨间简报")
                            .font(.subheadline)
                            .foregroundStyle(NomiTheme.inkSecondary)
                            .multilineTextAlignment(.center)
                    }

                    if isConnected {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(Color.green)
                                .frame(width: 7, height: 7)
                            Text(statusBadgeText)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(NomiTheme.inkSecondary)
                        }

                        HStack(spacing: 10) {
                            Button {
                                openSystemRemindersSettings()
                            } label: {
                                Text("系统设置")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(NomiTheme.inkPrimary)
                                    .padding(.horizontal, 22)
                                    .padding(.vertical, 10)
                                    .background(NomiTheme.hairline.opacity(0.75), in: Capsule())
                            }
                            .buttonStyle(.plain)

                            Button {
                                Task { await state.syncRemindersOnly(requestPermissionIfNeeded: false) }
                            } label: {
                                HStack(spacing: 6) {
                                    if state.isSyncingCalendar {
                                        ProgressView()
                                            .controlSize(.small)
                                            .tint(NomiTheme.canvas)
                                    }
                                    Text(state.isSyncingCalendar ? "同步中..." : "立即同步")
                                        .font(.subheadline.weight(.semibold))
                                }
                                .foregroundStyle(NomiTheme.canvas)
                                .padding(.horizontal, 20)
                                .padding(.vertical, 10)
                                .background(NomiTheme.inkPrimary, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .disabled(state.isSyncingCalendar)
                        }
                        .padding(.top, 2)
                    } else if isAuthorized && !isSharingEnabled {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(Color.orange)
                                .frame(width: 7, height: 7)
                            Text(statusBadgeText)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(NomiTheme.inkSecondary)
                        }

                        HStack(spacing: 10) {
                            Button {
                                openSystemRemindersSettings()
                            } label: {
                                Text("系统设置")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(NomiTheme.inkPrimary)
                                    .padding(.horizontal, 22)
                                    .padding(.vertical, 10)
                                    .background(NomiTheme.hairline.opacity(0.75), in: Capsule())
                            }
                            .buttonStyle(.plain)

                            Button {
                                Task {
                                    await state.setDevicePermissionSharing(
                                        deviceID: state.localDeviceID,
                                        key: .reminders,
                                        enabled: true
                                    )
                                }
                            } label: {
                                Text("重新开启")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(NomiTheme.canvas)
                                    .padding(.horizontal, 20)
                                    .padding(.vertical, 10)
                                    .background(NomiTheme.inkPrimary, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.top, 2)
                    } else if state.remindersAuthStatus == .denied || state.remindersAuthStatus == .restricted {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(Color.orange)
                                .frame(width: 7, height: 7)
                            Text(statusBadgeText)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(NomiTheme.inkSecondary)
                        }

                        Button {
                            openSystemRemindersSettings()
                        } label: {
                            Text("打开系统设置")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(NomiTheme.canvas)
                                .padding(.horizontal, 26)
                                .padding(.vertical, 10)
                                .background(NomiTheme.inkPrimary, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 4)
                    } else {
                        Button {
                            Task { await state.syncRemindersOnly(requestPermissionIfNeeded: true) }
                        } label: {
                            HStack(spacing: 6) {
                                if state.isSyncingCalendar {
                                    ProgressView()
                                        .controlSize(.small)
                                        .tint(NomiTheme.canvas)
                                }
                                Text(state.isSyncingCalendar ? "正在授权..." : "连接")
                                    .font(.subheadline.weight(.semibold))
                            }
                            .foregroundStyle(NomiTheme.canvas)
                            .padding(.horizontal, 30)
                            .padding(.vertical, 10)
                            .background(NomiTheme.inkPrimary, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(state.isSyncingCalendar)
                        .padding(.top, 4)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 30)
                .padding(.horizontal, 20)
                .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .stroke(NomiTheme.hairline.opacity(0.7), lineWidth: 0.6)
                )

                // "为你推荐" Prompt Cards Section
                VStack(alignment: .leading, spacing: 12) {
                    Text("为你推荐")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(NomiTheme.inkSecondary)
                        .padding(.leading, 6)

                    ForEach(Self.promptCards) { card in
                        integrationRecommendedCard(
                            appName: "提醒事项",
                            card: card,
                            badge: {
                                officialLogoBadge("LogoAppleReminders", size: 22, cornerRadius: 6)
                            }
                        ) {
                            if isConnected {
                                state.openStreamWithDraft(card.draftPrompt)
                            } else if state.remindersAuthStatus == .denied || state.remindersAuthStatus == .restricted {
                                openSystemRemindersSettings()
                            } else {
                                Task {
                                    await state.syncRemindersOnly(requestPermissionIfNeeded: true)
                                    if state.remindersAuthStatus.isAuthorized && state.isLocalSharingEnabled(.reminders) {
                                        state.openStreamWithDraft(card.draftPrompt)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .padding(16)
        }
        .background(NomiTheme.canvas)
        .integrationDetailHeader(title: "提醒事项")
        .task {
            await state.refreshEventKitAuthStatuses()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                Task { await state.refreshEventKitAuthStatuses() }
            }
        }
    }

    private func openSystemRemindersSettings() {
        #if canImport(UIKit)
        if let url = URL(string: UIApplication.openSettingsURLString) {
            openURL(url)
        }
        #elseif canImport(AppKit)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders") {
            openURL(url)
        }
        #endif
    }
}

// MARK: - Apple Health Integration Detail View

struct AppleHealthIntegrationDetailView: View {
    @Bindable var state: NomiAppState
    @State private var showManageSheet: Bool = false
    @State private var pendingDraftAfterConnect: String?

    private let iconColors: [Color] = [
        Color(red: 1.0, green: 0.22, blue: 0.37),
        Color(red: 0.88, green: 0.10, blue: 0.30),
    ]

    private var health: AppleHealthState {
        state.appleHealth
    }

    private var hasConfiguredOrData: Bool {
        health.isEnabled || health.hasData
    }

    private var connectedBadgeText: String {
        if !health.isEnabled {
            return health.hasData ? "已暂停 · 已同步 \(health.daysCovered) 天数据" : "已暂停"
        }
        if health.hasData {
            var bits: [String] = ["已连接"]
            if let today = health.today {
                if let steps = today.steps {
                    bits.append("\(steps) 步")
                }
                if let sleep = today.sleepHours {
                    bits.append(String(format: "睡眠 %.1fh", sleep))
                }
                if let rhr = today.restingHeartRate {
                    bits.append("静息心率 \(Int(rhr.rounded()))")
                }
            }
            if bits.count == 1 {
                bits.append("近 \(health.daysCovered) 天数据")
            }
            return bits.joined(separator: " · ")
        }
        return "已开启 · 等待同步健康数据"
    }

    private static let promptCards: [IntegrationPromptCard] = [
        IntegrationPromptCard(
            id: "health-sleep",
            title: "回顾昨晚睡眠质量",
            description: "分析昨晚的睡眠时长、深睡与 REM 阶段分布，并对比近期作息给出改善建议。",
            draftPrompt: "结合我的 Apple 健康数据，帮我分析一下昨晚的睡眠时长和质量，对比最近几天怎么样？"
        ),
        IntegrationPromptCard(
            id: "health-activity",
            title: "总结今日活动与步数",
            description: "查看今天的步数、活动能量消耗与锻炼时长，评估日常运动目标完成情况。",
            draftPrompt: "看看我今天的步数、活动能量和锻炼时长，帮我总结一下今天的运动完成情况。"
        ),
        IntegrationPromptCard(
            id: "health-recovery",
            title: "分析心率与恢复状态",
            description: "结合静息心率、HRV 心率变异性与血氧数据，评估近期身体疲劳度与恢复情况。",
            draftPrompt: "根据我最近的静息心率、HRV 和睡眠数据，帮我评估一下最近的身体恢复和疲劳状态。"
        ),
        IntegrationPromptCard(
            id: "health-workouts",
            title: "复盘近期体能训练",
            description: "汇总近期的跑步、力量或其他训练记录，给出下一阶段的运动节奏与恢复建议。",
            draftPrompt: "帮我复盘一下我最近的体能训练记录，看看运动频率和强度是否合适，给点下周的训练建议。"
        ),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Hero Card
                VStack(spacing: 14) {
                    officialLogoBadge("LogoAppleHealth", size: 64, cornerRadius: 16)

                    VStack(spacing: 6) {
                        Text("Apple 健康")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(NomiTheme.inkPrimary)

                        Text(
                            state.isHealthKitSupportedOnDevice
                                ? "只读同步步数、睡眠、心率、运动与全项健康数据"
                                : "共享查看 iPhone 同步的 Apple 健康摘要"
                        )
                        .font(.subheadline)
                        .foregroundStyle(NomiTheme.inkSecondary)
                        .multilineTextAlignment(.center)
                    }

                    if hasConfiguredOrData {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(health.isEnabled ? Color.green : Color.orange)
                                .frame(width: 7, height: 7)
                            Text(connectedBadgeText)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(NomiTheme.inkSecondary)
                                .lineLimit(1)
                        }

                        HStack(spacing: 10) {
                            Button {
                                showManageSheet = true
                            } label: {
                                Text("管理连接")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(NomiTheme.inkPrimary)
                                    .padding(.horizontal, 22)
                                    .padding(.vertical, 10)
                                    .background(NomiTheme.hairline.opacity(0.75), in: Capsule())
                            }
                            .buttonStyle(.plain)

                            if health.isEnabled {
                                Button {
                                    Task {
                                        if state.isHealthKitSupportedOnDevice {
                                            await state.syncAppleHealth(requestPermissionIfNeeded: true, silent: false)
                                        } else {
                                            await state.refreshAppleHealthSummary()
                                        }
                                    }
                                } label: {
                                    HStack(spacing: 6) {
                                        if state.isSyncingHealth {
                                            ProgressView()
                                                .controlSize(.small)
                                                .tint(NomiTheme.canvas)
                                        }
                                        Text(
                                            state.isSyncingHealth
                                                ? "同步中..."
                                                : (state.isHealthKitSupportedOnDevice ? "立即同步" : "刷新摘要")
                                        )
                                        .font(.subheadline.weight(.semibold))
                                    }
                                    .foregroundStyle(NomiTheme.canvas)
                                    .padding(.horizontal, 20)
                                    .padding(.vertical, 10)
                                    .background(NomiTheme.inkPrimary, in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .disabled(state.isSyncingHealth)
                            } else {
                                Button {
                                    Task { await state.setAppleHealthEnabled(true) }
                                } label: {
                                    Text("重新开启")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(NomiTheme.canvas)
                                        .padding(.horizontal, 20)
                                        .padding(.vertical, 10)
                                        .background(NomiTheme.inkPrimary, in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.top, 2)
                    } else {
                        Button {
                            pendingDraftAfterConnect = nil
                            showManageSheet = true
                        } label: {
                            Text("连接")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(NomiTheme.canvas)
                                .padding(.horizontal, 30)
                                .padding(.vertical, 10)
                                .background(NomiTheme.inkPrimary, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 4)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 30)
                .padding(.horizontal, 20)
                .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .stroke(NomiTheme.hairline.opacity(0.7), lineWidth: 0.6)
                )

                // "为你推荐" Prompt Cards Section
                VStack(alignment: .leading, spacing: 12) {
                    Text("为你推荐")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(NomiTheme.inkSecondary)
                        .padding(.leading, 6)

                    ForEach(Self.promptCards) { card in
                        integrationRecommendedCard(
                            appName: "Apple 健康",
                            card: card,
                            badge: {
                                officialLogoBadge("LogoAppleHealth", size: 22, cornerRadius: 6)
                            }
                        ) {
                            if health.isEnabled {
                                state.openStreamWithDraft(card.draftPrompt)
                            } else {
                                pendingDraftAfterConnect = card.draftPrompt
                                showManageSheet = true
                            }
                        }
                    }
                }
            }
            .padding(16)
        }
        .background(NomiTheme.canvas)
        .integrationDetailHeader(title: "Apple 健康")
        .task {
            await state.refreshAppleHealthSummary()
        }
        .sheet(isPresented: $showManageSheet, onDismiss: {
            if state.appleHealth.isEnabled, let draft = pendingDraftAfterConnect {
                pendingDraftAfterConnect = nil
                state.openStreamWithDraft(draft)
            }
        }) {
            AppleHealthIntegrationFlowSheet(state: state)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }
}

// MARK: - Apple Photos (iPhone-only) Integration Detail & Consent Flow

struct PhotosIntegrationDetailView: View {
    @Bindable var state: NomiAppState
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var showConsentSheet: Bool = false
    @State private var pendingDraftAfterConnect: String?

    private var isConnectedOnThisIPhone: Bool {
        state.isPhotosConnectedOnCurrentDevice
    }

    private var connectedIPhoneDevices: [ConnectedDevice] {
        state.connectedDevices.filter { dev in
            dev.deviceType == .iphone
                && (dev.permission(for: .photos)?.sharingEnabled == true
                    || (state.photosState.isEnabled && !state.photosState.deviceID.isEmpty && dev.deviceID == state.photosState.deviceID))
        }
    }

    private var currentIPhoneLabel: String {
        #if canImport(UIKit)
        return "\(UIDevice.current.name) (iOS \(UIDevice.current.systemVersion))"
        #else
        if !state.photosState.deviceName.isEmpty {
            if !state.photosState.osVersion.isEmpty {
                return "\(state.photosState.deviceName) (iOS \(state.photosState.osVersion))"
            }
            return state.photosState.deviceName
        }
        return "iPhone"
        #endif
    }

    private static let promptCards: [IntegrationPromptCard] = [
        IntegrationPromptCard(
            id: "photos-recent",
            title: "查找最近拍的照片",
            description: "按时间范围筛选近期拍摄的照片与视频，直接预览或发给 Nomi 进一步识别分析。",
            draftPrompt: "帮我找一下最近一周在 iPhone 上拍的照片。"
        ),
        IntegrationPromptCard(
            id: "photos-album",
            title: "按相册快速找图",
            description: "指定某个相册名称或截屏记录，快速列出对应照片与视频。",
            draftPrompt: "看看我已授权的相册列表，帮我找一下最近收藏的照片。"
        ),
        IntegrationPromptCard(
            id: "photos-video",
            title: "筛选录制的视频",
            description: "按日期和媒体类型查找拍摄过的视频片段，方便回顾精彩瞬间。",
            draftPrompt: "帮我找一下最近一个月拍的视频。"
        ),
        IntegrationPromptCard(
            id: "photos-save",
            title: "把图片保存至相册",
            description: "在对话中随时让 Nomi 把图片或生成的视觉内容一键保存到 iPhone 系统相册。",
            draftPrompt: "如何让你帮我把对话里的图片保存到 iPhone 相册？"
        ),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Hero Card
                VStack(spacing: 14) {
                    officialLogoBadge("LogoApplePhotos", size: 64, cornerRadius: 16)

                    VStack(spacing: 6) {
                        Text("Photos")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(NomiTheme.inkPrimary)

                        Text("找到你想看的照片")
                            .font(.subheadline)
                            .foregroundStyle(NomiTheme.inkSecondary)
                    }

                    #if os(iOS)
                    if isConnectedOnThisIPhone {
                        if let summaryLine = syncedCountLine {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(Color.green)
                                    .frame(width: 7, height: 7)
                                Text(summaryLine)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(NomiTheme.inkSecondary)
                                    .lineLimit(1)
                            }
                        }

                        Button {
                            state.openStreamWithDraft("我已经连接了 Photos，教教我如何用它找照片或保存图片？")
                        } label: {
                            Text("试试看")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(NomiTheme.inkPrimary)
                                .padding(.horizontal, 26)
                                .padding(.vertical, 10)
                                .background(NomiTheme.hairline.opacity(0.75), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 2)
                    } else {
                        Button {
                            pendingDraftAfterConnect = nil
                            showConsentSheet = true
                        } label: {
                            HStack(spacing: 8) {
                                if state.isSyncingPhotos {
                                    ProgressView()
                                        .controlSize(.small)
                                        .tint(NomiTheme.canvas)
                                }
                                Text("连接")
                                    .font(.subheadline.weight(.semibold))
                            }
                            .foregroundStyle(NomiTheme.canvas)
                            .padding(.horizontal, 30)
                            .padding(.vertical, 10)
                            .background(NomiTheme.inkPrimary, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(state.isSyncingPhotos)
                        .padding(.top, 4)
                    }
                    #else
                    // macOS: strictly cannot initiate Photos connection
                    HStack(spacing: 6) {
                        Image(systemName: "iphone")
                            .font(.caption.weight(.semibold))
                        Text("仅支持在 iPhone 上连接")
                            .font(.caption.weight(.medium))
                    }
                    .foregroundStyle(NomiTheme.inkSecondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(NomiTheme.hairline.opacity(0.6), in: Capsule())
                    .padding(.top, 2)
                    #endif
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 30)
                .padding(.horizontal, 20)
                .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .stroke(NomiTheme.hairline.opacity(0.7), lineWidth: 0.6)
                )

                // Available Devices Section
                VStack(alignment: .leading, spacing: 10) {
                    Text("Photos 可用于以下设备")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(NomiTheme.inkSecondary)
                        .padding(.leading, 6)

                    #if os(iOS)
                    photosDeviceCard(
                        title: currentIPhoneLabel,
                        isCurrent: true,
                        isOnline: state.isConnected,
                        statusText: iPhoneDeviceStatusText
                    )
                    #else
                    if !connectedIPhoneDevices.isEmpty {
                        VStack(spacing: 10) {
                            ForEach(connectedIPhoneDevices) { dev in
                                photosDeviceCard(
                                    title: dev.listTitle,
                                    isCurrent: false,
                                    isOnline: dev.isOnline,
                                    statusText: dev.isOnline ? "在线" : "离线"
                                )
                            }
                        }
                    } else if state.photosState.isEnabled && state.photosState.hasData {
                        photosDeviceCard(
                            title: currentIPhoneLabel,
                            isCurrent: false,
                            isOnline: true,
                            statusText: syncedCountLine ?? "已在 iPhone 连接"
                        )
                    } else {
                        HStack(spacing: 14) {
                            Image(systemName: "iphone")
                                .font(.title3)
                                .foregroundStyle(NomiTheme.inkSecondary)
                                .frame(width: 28, height: 28)

                            Text("尚未在 iPhone 连接 Photos")
                                .font(.subheadline)
                                .foregroundStyle(NomiTheme.inkSecondary)

                            Spacer()
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 16)
                        .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .stroke(NomiTheme.hairline.opacity(0.7), lineWidth: 0.6)
                        )
                    }
                    #endif
                }

                #if os(iOS)
                // Limited library picker entry when user chose "选择照片"
                if state.photosAuthState == .limited {
                    Button {
                        presentLimitedPhotoLibraryPicker()
                    } label: {
                        HStack {
                            Text("管理已选照片")
                                .font(.body.weight(.medium))
                                .foregroundStyle(NomiTheme.inkPrimary)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(NomiTheme.inkSecondary)
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 16)
                        .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .stroke(NomiTheme.hairline.opacity(0.7), lineWidth: 0.6)
                        )
                    }
                    .buttonStyle(.plain)
                }

                // Open System Settings Card
                Button {
                    openSystemPhotosSettings()
                } label: {
                    HStack {
                        Text("打开系统设置")
                            .font(.body.weight(.medium))
                            .foregroundStyle(NomiTheme.inkPrimary)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(NomiTheme.inkSecondary)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 16)
                    .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(NomiTheme.hairline.opacity(0.7), lineWidth: 0.6)
                    )
                }
                .buttonStyle(.plain)

                if state.photosAuthState == .denied || state.photosAuthState == .restricted {
                    Text("系统照片权限当前已关闭，请点击上方「打开系统设置」允许 Nomi 访问照片。")
                        .font(.caption)
                        .foregroundStyle(NomiTheme.inkSecondary)
                        .padding(.horizontal, 6)
                }
                #endif

                // "为你推荐" Prompt Cards Section
                VStack(alignment: .leading, spacing: 12) {
                    Text("为你推荐")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(NomiTheme.inkSecondary)
                        .padding(.leading, 6)

                    ForEach(Self.promptCards) { card in
                        integrationRecommendedCard(
                            appName: "Photos",
                            card: card,
                            badge: {
                                officialLogoBadge("LogoApplePhotos", size: 22, cornerRadius: 6)
                            }
                        ) {
                            #if os(iOS)
                            if isConnectedOnThisIPhone {
                                state.openStreamWithDraft(card.draftPrompt)
                            } else {
                                pendingDraftAfterConnect = card.draftPrompt
                                showConsentSheet = true
                            }
                            #else
                            if state.isPhotosAvailableInAccount {
                                state.openStreamWithDraft(card.draftPrompt)
                            } else {
                                state.showToast("请先在 iPhone 端连接 Photos")
                            }
                            #endif
                        }
                    }
                }
            }
            .padding(16)
        }
        .background(NomiTheme.canvas)
        .integrationDetailHeader(title: "Photos")
        .task {
            await state.refreshPhotosSummary()
            await state.refreshConnectedDevices(sendHeartbeatFirst: false)
        }
        #if os(iOS)
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                state.refreshPhotosAuthState()
                if state.photosAuthState.isConnected && state.isLocalSharingEnabled(.photos) {
                    Task { await state.syncPhotosSummary(silent: true) }
                }
            }
        }
        .sheet(isPresented: $showConsentSheet) {
            PhotosConsentSheet {
                showConsentSheet = false
                Task {
                    let ok = await state.connectAndSyncPhotos()
                    if ok, let draft = pendingDraftAfterConnect {
                        pendingDraftAfterConnect = nil
                        state.openStreamWithDraft(draft)
                    }
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        #endif
    }

    private var syncedCountLine: String? {
        guard state.photosState.hasData else {
            return state.photosAuthState == .limited ? "部分照片访问" : nil
        }
        var bits: [String] = []
        if state.photosAuthState == .limited || state.photosState.authorizationScope == "limited" {
            bits.append("已选照片")
        }
        bits.append("\(state.photosState.totalPhotos) 张照片")
        if state.photosState.totalVideos > 0 {
            bits.append("\(state.photosState.totalVideos) 个视频")
        }
        return bits.joined(separator: " · ")
    }

    private var iPhoneDeviceStatusText: String {
        guard state.isConnected else { return "离线" }
        if state.photosAuthState == .limited {
            return "在线 · 部分照片访问"
        }
        return "在线"
    }

    private func photosDeviceCard(
        title: String,
        isCurrent: Bool,
        isOnline: Bool,
        statusText: String
    ) -> some View {
        HStack(spacing: 14) {
            Image(systemName: "iphone")
                .font(.title3)
                .foregroundStyle(NomiTheme.inkPrimary)
                .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(NomiTheme.inkPrimary)
                        .lineLimit(1)

                    if isCurrent {
                        Text("本机")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(NomiTheme.inkSecondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(NomiTheme.hairline.opacity(0.65), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                }

                HStack(spacing: 6) {
                    Circle()
                        .fill(isOnline ? Color.green : Color.gray.opacity(0.45))
                        .frame(width: 6, height: 6)
                    Text(statusText)
                        .font(.caption)
                        .foregroundStyle(isOnline ? Color.green : NomiTheme.inkSecondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(NomiTheme.hairline.opacity(0.7), lineWidth: 0.6)
        )
    }

    #if os(iOS)
    private func openSystemPhotosSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            openURL(url)
        }
    }

    private func presentLimitedPhotoLibraryPicker() {
        guard let scene = UIApplication.shared.connectedScenes.first(where: { $0.activationState == .foregroundActive }) as? UIWindowScene,
              let rootVC = scene.windows.first(where: \.isKeyWindow)?.rootViewController
        else { return }
        var topVC = rootVC
        while let presented = topVC.presentedViewController {
            topVC = presented
        }
        PHPhotoLibrary.shared().presentLimitedLibraryPicker(from: topVC) { _ in
            Task { @MainActor in
                await state.syncPhotosSummary(silent: true)
            }
        }
    }
    #endif
}

#if os(iOS)
private struct PhotosConsentSheet: View {
    let onContinue: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                VStack(spacing: 12) {
                    officialLogoBadge("LogoApplePhotos", size: 56, cornerRadius: 14)

                    Text("Photos")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(NomiTheme.inkPrimary)

                    Text("找到你想看的照片")
                        .font(.subheadline)
                        .foregroundStyle(NomiTheme.inkSecondary)
                }
                .padding(.top, 24)

                VStack(alignment: .leading, spacing: 18) {
                    photosConsentRow(
                        icon: "sparkles",
                        title: "让 Nomi 更好地帮你",
                        desc: "你可以选定 Nomi 可以访问的照片，且 Nomi 仅会在你的指示下进行访问和操作。连接照片后，Nomi 可以根据你的指示按日期、相册和媒体类型查找授权的照片与视频，也可以帮你把图片保存至相册。"
                    )
                    photosConsentRow(
                        icon: "lock",
                        title: "数据由你掌控",
                        desc: "原始照片仅保留在你的 iPhone 本地，不会私自上传，仅同步轻量的相册与数量摘要到你自己的 Nomi 服务器。你可以随时在「设置」中断开连接。"
                    )
                    photosConsentRow(
                        icon: "eye",
                        title: "需要保持关注",
                        desc: "AI 可能会出错，请核实重要信息和操作。"
                    )
                }
                .padding(.horizontal, 6)
                .padding(.top, 4)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 16)
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 0) {
                Button {
                    onContinue()
                } label: {
                    Text("继续")
                        .font(.headline)
                        .foregroundStyle(NomiTheme.canvas)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 15)
                        .background(NomiTheme.inkPrimary, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 24)
                .padding(.top, 10)
                .padding(.bottom, 16)
            }
            .background(NomiTheme.canvas)
        }
        .background(NomiTheme.canvas)
        .overlay(alignment: .topTrailing) {
            IntegrationSheetCloseButton { dismiss() }
                .padding(.top, 16)
                .padding(.trailing, 16)
        }
    }

    private func photosConsentRow(icon: String, title: String, desc: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.body.weight(.medium))
                .foregroundStyle(NomiTheme.inkPrimary)
                .frame(width: 24, height: 24)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                Text(desc)
                    .font(.footnote)
                    .foregroundStyle(NomiTheme.inkSecondary)
                    .lineSpacing(3)
            }
        }
    }
}
#endif

// MARK: - WeCom (企业微信) Integration Detail & QR Connect Flow

private func wecomBadge(size: CGFloat, cornerRadius: CGFloat) -> some View {
    officialLogoBadge("LogoWeCom", size: size, cornerRadius: cornerRadius)
}

private struct WeComPromptCard: Identifiable {
    let id: String
    let title: String
    let description: String
    let draftPrompt: String

    static let presets: [WeComPromptCard] = [
        WeComPromptCard(
            id: "week-schedule",
            title: "查看本周日程",
            description: "查看企业微信本周的日程，按时间整理安排、地点和参与人，帮你提前准备。",
            draftPrompt: "帮我查看企业微信本周的日程，按时间整理安排、地点和参与人，提醒我需要提前准备的事项。"
        ),
        WeComPromptCard(
            id: "unfinished-todos",
            title: "梳理未完成待办",
            description: "整理企业微信中未完成的待办，列出已逾期、即将到期和未设截止时间的事项。",
            draftPrompt: "帮我整理企业微信中未完成的待办，按已逾期、即将到期和未设截止时间分类列出。"
        ),
        WeComPromptCard(
            id: "meeting-highlights",
            title: "提炼会议重点",
            description: "找到你指定的企业微信会议，根据可获取的纪要或转写，整理关键结论和待跟进事项。",
            draftPrompt: "帮我查找最近的企业微信会议，根据可获取的纪要或转写，整理关键结论和待跟进事项。"
        ),
        WeComPromptCard(
            id: "work-messages",
            title: "整理工作消息与邮件",
            description: "查找企业微信聊天消息、邮件或微盘文档，提炼关键信息并协助跟进。",
            draftPrompt: "帮我查看企业微信最近的重要工作消息和邮件，梳理需要优先回复或跟进的事项。"
        ),
    ]
}

private enum WeComConnectStep {
    case consent
    case qr
    case manual
}

private struct WeComQRCodeView: View {
    let content: String
    let size: CGFloat

    private static let sharedCIContext = CIContext()
    @State private var renderedImage: Image?

    var body: some View {
        Group {
            if let renderedImage {
                renderedImage
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size, height: size)
            } else {
                ProgressView()
                    .frame(width: size, height: size)
            }
        }
        .padding(14)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.black.opacity(0.08), lineWidth: 0.8)
        )
        .task(id: content) {
            renderedImage = generateQRCodeImage(from: content)
        }
    }

    private func generateQRCodeImage(from text: String) -> Image? {
        guard !text.isEmpty, let data = text.data(using: .utf8) else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let outputImage = filter.outputImage else { return nil }
        let scaled = outputImage.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        guard let cgImage = Self.sharedCIContext.createCGImage(scaled, from: scaled.extent) else { return nil }
        #if canImport(UIKit)
        return Image(uiImage: UIImage(cgImage: cgImage))
        #elseif canImport(AppKit)
        return Image(nsImage: NSImage(cgImage: cgImage, size: NSSize(width: size, height: size)))
        #else
        return nil
        #endif
    }
}

private struct WeComIntegrationDetailView: View {
    @Bindable var state: NomiAppState
    @State private var showConnectFlow: Bool = false
    @State private var initialFlowStep: WeComConnectStep = .consent
    @State private var showManageSheet: Bool = false
    @State private var pendingDraftAfterConnect: String?

    private var config: WeComConfig {
        state.wecomConfig
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Hero Card
                VStack(spacing: 14) {
                    wecomBadge(size: 64, cornerRadius: 16)

                    VStack(spacing: 6) {
                        Text("企业微信")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(NomiTheme.inkPrimary)

                        Text("梳理工作消息，安排日程")
                            .font(.subheadline)
                            .foregroundStyle(NomiTheme.inkSecondary)
                    }

                    if config.isConnected {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(config.isEnabled ? Color.green : Color.orange)
                                .frame(width: 7, height: 7)
                            Text(connectedBadgeText)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(NomiTheme.inkSecondary)
                        }

                        HStack(spacing: 10) {
                            Button {
                                showManageSheet = true
                            } label: {
                                Text("管理连接")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(NomiTheme.inkPrimary)
                                    .padding(.horizontal, 22)
                                    .padding(.vertical, 10)
                                    .background(NomiTheme.hairline.opacity(0.75), in: Capsule())
                            }
                            .buttonStyle(.plain)

                            Button {
                                initialFlowStep = .qr
                                showConnectFlow = true
                            } label: {
                                Text("重新扫码")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(NomiTheme.canvas)
                                    .padding(.horizontal, 20)
                                    .padding(.vertical, 10)
                                    .background(NomiTheme.inkPrimary, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.top, 2)

                        if !config.lastError.isEmpty {
                            Text(config.lastError)
                                .font(.caption)
                                .foregroundStyle(NomiTheme.accent)
                                .multilineTextAlignment(.center)
                                .padding(.top, 2)
                        }
                    } else {
                        Button {
                            pendingDraftAfterConnect = nil
                            initialFlowStep = .consent
                            showConnectFlow = true
                        } label: {
                            Text("连接")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(NomiTheme.canvas)
                                .padding(.horizontal, 30)
                                .padding(.vertical, 10)
                                .background(NomiTheme.inkPrimary, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 4)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 30)
                .padding(.horizontal, 20)
                .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .stroke(NomiTheme.hairline.opacity(0.7), lineWidth: 0.6)
                )

                // "推荐玩法" Prompt Cards Section
                VStack(alignment: .leading, spacing: 12) {
                    Text("推荐玩法")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(NomiTheme.inkSecondary)
                        .padding(.leading, 6)

                    ForEach(WeComPromptCard.presets) { card in
                        recommendedCardView(card)
                    }
                }
            }
            .padding(16)
        }
        .background(NomiTheme.canvas)
        .integrationDetailHeader(title: "企业微信")
        .task {
            await state.refreshWeComConfig()
        }
        .sheet(isPresented: $showConnectFlow) {
            WeComConnectFlowSheet(
                state: state,
                initialStep: initialFlowStep
            ) {
                if let draft = pendingDraftAfterConnect {
                    pendingDraftAfterConnect = nil
                    state.openStreamWithDraft(draft)
                }
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showManageSheet) {
            WeComManageSheet(state: state) {
                showManageSheet = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    initialFlowStep = .qr
                    showConnectFlow = true
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }

    private var connectedBadgeText: String {
        if !config.isEnabled {
            return "已暂停 · 对话中暂不调用"
        }
        if config.serviceCount > 0 {
            return "已连接 · 可用 \(config.serviceCount) 项企业微信服务"
        }
        return "已连接"
    }

    private func recommendedCardView(_ card: WeComPromptCard) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                wecomBadge(size: 22, cornerRadius: 6)
                Text(card.title)
                    .font(.headline.weight(.bold))
                    .foregroundStyle(NomiTheme.inkPrimary)
            }

            Text(card.description)
                .font(.subheadline)
                .foregroundStyle(NomiTheme.inkSecondary)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                if config.isConnected && config.isEnabled {
                    state.openStreamWithDraft(card.draftPrompt)
                } else if config.isConnected && !config.isEnabled {
                    showManageSheet = true
                } else {
                    pendingDraftAfterConnect = card.draftPrompt
                    initialFlowStep = .consent
                    showConnectFlow = true
                }
            } label: {
                Text("试试看")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(NomiTheme.canvas)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 9)
                    .background(NomiTheme.inkPrimary, in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(NomiTheme.hairline.opacity(0.7), lineWidth: 0.6)
        )
    }
}

private struct WeComConnectFlowSheet: View {
    @Bindable var state: NomiAppState
    let initialStep: WeComConnectStep
    var onConnected: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var step: WeComConnectStep = .consent
    @State private var qrSession: WeComQrStartResult?
    @State private var isLoadingQR: Bool = false
    @State private var pollStatusText: String = "正在生成企业微信授权二维码…"
    @State private var errorMessage: String?

    @State private var botIdInput: String = ""
    @State private var secretInput: String = ""
    @State private var isSecretVisible: Bool = false
    @State private var isVerifyingManual: Bool = false

    var body: some View {
        Group {
            switch step {
            case .consent:
                consentStepView
            case .qr:
                qrStepView
            case .manual:
                manualStepView
            }
        }
        .background(NomiTheme.canvas)
        .onAppear {
            step = initialStep
        }
        #if os(macOS)
        .frame(minWidth: 450, minHeight: 560)
        #endif
    }

    // MARK: Step 1 — Consent Card

    private var consentStepView: some View {
        VStack(spacing: 22) {
            HStack {
                Spacer()
                IntegrationSheetCloseButton { dismiss() }
            }
            .padding(.horizontal, 18)
            .padding(.top, 16)

            ScrollView {
                VStack(spacing: 24) {
                    VStack(spacing: 12) {
                        wecomBadge(size: 62, cornerRadius: 16)
                        Text("企业微信")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(NomiTheme.inkPrimary)
                        Text("梳理工作消息，安排日程")
                            .font(.subheadline)
                            .foregroundStyle(NomiTheme.inkSecondary)
                    }

                    VStack(alignment: .leading, spacing: 20) {
                        consentRow(
                            icon: "sparkles",
                            title: "让 Nomi 更好地帮你",
                            desc: "连接企业微信后，Nomi 可以查看授权的日程、待办、会议、邮件和文档，帮你整理工作信息与待办，并按你的要求安排日程、更新文档和发送消息。"
                        )
                        consentRow(
                            icon: "lock",
                            title: "数据由你掌控",
                            desc: "你的机器人凭据已加密保存在你自己的 Nomi 服务器中，仅供你本人使用，绝不会与他人共享。你可以随时在设置中断开连接。"
                        )
                        consentRow(
                            icon: "eye",
                            title: "需要保持关注",
                            desc: "AI 可能会出错，涉及日程变更、对外发送消息或修改文档前请核实重要信息。"
                        )
                    }
                    .padding(.horizontal, 22)
                }
                .padding(.bottom, 12)
            }

            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    step = .qr
                }
            } label: {
                Text("继续")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(NomiTheme.canvas)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(NomiTheme.inkPrimary, in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 22)
            .padding(.bottom, 22)
        }
    }

    private func consentRow(icon: String, title: String, desc: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.body.weight(.medium))
                .foregroundStyle(NomiTheme.inkPrimary)
                .frame(width: 24, height: 24)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                Text(desc)
                    .font(.footnote)
                    .foregroundStyle(NomiTheme.inkSecondary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Step 2 — QR Scan View (Native CoreImage QR + Browser Fallback)

    private var qrStepView: some View {
        VStack(spacing: 0) {
            HStack {
                Text("扫码接入企业微信智能机器人")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                Spacer()
                IntegrationSheetCloseButton { dismiss() }
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 12)

            ScrollView {
                VStack(spacing: 18) {
                    if isLoadingQR {
                        VStack(spacing: 12) {
                            ProgressView()
                            Text("正在生成企业微信授权二维码…")
                                .font(.footnote)
                                .foregroundStyle(NomiTheme.inkSecondary)
                        }
                        .frame(height: 220)
                    } else if let qr = qrSession, qr.ok, !qr.authURL.isEmpty {
                        WeComQRCodeView(content: qr.authURL, size: 196)
                            .padding(.top, 4)

                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text(pollStatusText)
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(NomiTheme.inkSecondary)
                        }

                        Text("打开手机「企业微信」扫一扫上方二维码，按提示一键创建并授权智能机器人即可自动完成连接。")
                            .font(.caption)
                            .foregroundStyle(NomiTheme.inkSecondary)
                            .multilineTextAlignment(.center)
                            .lineSpacing(3)
                            .padding(.horizontal, 16)

                        VStack(spacing: 10) {
                            if let pageURL = URL(string: qr.pageURL), !qr.pageURL.isEmpty {
                                Button {
                                    openURL(pageURL)
                                } label: {
                                    Label("在浏览器中打开扫码页", systemImage: "safari")
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(NomiTheme.inkPrimary)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 11)
                                        .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                .stroke(NomiTheme.hairline, lineWidth: 0.7)
                                        )
                                }
                                .buttonStyle(.plain)
                            }

                            Button {
                                Task { await loadNewQR() }
                            } label: {
                                Label("刷新二维码", systemImage: "arrow.clockwise")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(NomiTheme.inkSecondary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 20)
                    } else {
                        VStack(spacing: 12) {
                            Image(systemName: "qrcode")
                                .font(.system(size: 38))
                                .foregroundStyle(NomiTheme.inkSecondary)
                            Text(errorMessage ?? "无法生成二维码，请点击重试或改用手动配置。")
                                .font(.footnote)
                                .foregroundStyle(NomiTheme.accent)
                                .multilineTextAlignment(.center)
                            Button("重新获取二维码") {
                                Task { await loadNewQR() }
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .padding(.vertical, 32)
                        .padding(.horizontal, 20)
                    }

                    if let err = errorMessage, qrSession?.ok == true {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(NomiTheme.accent)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 20)
                    }

                    Divider()
                        .padding(.horizontal, 20)

                    Button {
                        errorMessage = nil
                        withAnimation(.easeInOut(duration: 0.2)) {
                            step = .manual
                        }
                    } label: {
                        Text("已有 Bot ID 和 Secret？改用手动配置")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(NomiTheme.inkSecondary)
                    }
                    .buttonStyle(.plain)
                    .padding(.bottom, 16)
                }
                .padding(.top, 8)
            }
        }
        .task {
            if qrSession == nil {
                await loadNewQR()
            }
        }
        .task(id: qrSession?.scode) {
            guard let scode = qrSession?.scode, !scode.isEmpty else { return }
            await pollLoop(scode: scode)
        }
    }

    private func loadNewQR() async {
        isLoadingQR = true
        errorMessage = nil
        pollStatusText = "等待企业微信扫码确认…"
        let res = await state.startWeComQr()
        isLoadingQR = false
        qrSession = res
        if !res.ok {
            errorMessage = res.message
        }
    }

    private func pollLoop(scode: String) async {
        let deadline = Date().addingTimeInterval(300)
        while !Task.isCancelled && step == .qr && Date() < deadline {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled && step == .qr else { break }
            let result = await state.pollWeComQr(scode: scode)
            switch result.status {
            case "success":
                dismiss()
                onConnected?()
                return
            case "expired":
                errorMessage = result.message.isEmpty ? "二维码已过期，请点击刷新二维码。" : result.message
                pollStatusText = "二维码已过期"
                return
            case "error":
                errorMessage = result.message
                pollStatusText = "授权遇到问题"
                return
            default:
                pollStatusText = result.message.isEmpty ? "等待企业微信扫码确认…" : result.message
            }
        }
    }

    // MARK: Step 3 — Manual Bot ID & Secret Fallback

    private var manualStepView: some View {
        VStack(spacing: 0) {
            HStack {
                Text("手动配置企业微信机器人")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                Spacer()
                IntegrationSheetCloseButton { dismiss() }
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 12)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("如果你已在企业微信管理后台创建了 API 模式智能机器人，可直接粘贴 Bot ID 和 Secret 完成验证。")
                        .font(.footnote)
                        .foregroundStyle(NomiTheme.inkSecondary)
                        .lineSpacing(3)

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Bot ID")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(NomiTheme.inkSecondary)
                        TextField("输入智能机器人 Bot ID", text: $botIdInput)
                            .textFieldStyle(.plain)
                            .padding(12)
                            .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(NomiTheme.hairline, lineWidth: 0.7)
                            )
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Secret")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(NomiTheme.inkSecondary)
                        HStack {
                            if isSecretVisible {
                                TextField("输入智能机器人 Secret", text: $secretInput)
                                    .textFieldStyle(.plain)
                            } else {
                                SecureField("输入智能机器人 Secret", text: $secretInput)
                                    .textFieldStyle(.plain)
                            }
                            Button {
                                isSecretVisible.toggle()
                            } label: {
                                Image(systemName: isSecretVisible ? "eye.slash" : "eye")
                                    .font(.caption)
                                    .foregroundStyle(NomiTheme.inkSecondary)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(12)
                        .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(NomiTheme.hairline, lineWidth: 0.7)
                        )
                    }

                    if let err = errorMessage, !err.isEmpty {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(NomiTheme.accent)
                    }

                    Button {
                        Task { await submitManual() }
                    } label: {
                        HStack(spacing: 8) {
                            if isVerifyingManual {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(NomiTheme.canvas)
                            }
                            Text(isVerifyingManual ? "正在验证…" : "验证并连接")
                                .font(.body.weight(.semibold))
                        }
                        .foregroundStyle(NomiTheme.canvas)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(
                            (botIdInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                             || secretInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                             || isVerifyingManual)
                                ? NomiTheme.inkSecondary.opacity(0.4)
                                : NomiTheme.inkPrimary,
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(
                        botIdInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || secretInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || isVerifyingManual
                    )

                    Button {
                        errorMessage = nil
                        withAnimation(.easeInOut(duration: 0.2)) {
                            step = .qr
                        }
                    } label: {
                        Text("返回企业微信扫码接入")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(NomiTheme.inkSecondary)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 4)
                }
                .padding(20)
            }
        }
    }

    private func submitManual() async {
        isVerifyingManual = true
        errorMessage = nil
        let res = await state.connectWeComManual(
            botId: botIdInput.trimmingCharacters(in: .whitespacesAndNewlines),
            secret: secretInput.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        isVerifyingManual = false
        if res.ok {
            dismiss()
            onConnected?()
        } else {
            errorMessage = res.message
        }
    }
}

private struct WeComManageSheet: View {
    @Bindable var state: NomiAppState
    let onReauthorize: () -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var isTesting: Bool = false
    @State private var testFeedback: String?
    @State private var testOk: Bool = true
    @State private var showDisconnectConfirm: Bool = false

    private var config: WeComConfig {
        state.wecomConfig
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle(
                        "在对话中启用企业微信",
                        isOn: Binding(
                            get: { config.isEnabled },
                            set: { newVal in
                                Task { await state.setWeComEnabled(newVal) }
                            }
                        )
                    )
                } footer: {
                    Text("开启后，当你在对话中提到企业微信的日程、待办、会议、消息、邮件、文档或微盘时，Nomi 会自动按需调用对应接口。")
                }

                Section("连接信息") {
                    if !config.botIdMasked.isEmpty {
                        LabeledContent("Bot ID", value: config.botIdMasked)
                    }
                    LabeledContent(
                        "授权方式",
                        value: config.bindSource == "qrcode" ? "企业微信扫码授权" : "手动配置"
                    )
                    LabeledContent("可用服务", value: "\(config.serviceCount) 项")
                    if !config.serviceNames.isEmpty {
                        Text(config.serviceNames.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(NomiTheme.inkSecondary)
                    }
                }

                Section {
                    Button {
                        Task {
                            isTesting = true
                            testFeedback = nil
                            let res = await state.testWeComConnection()
                            isTesting = false
                            testOk = res.ok
                            testFeedback = res.message
                        }
                    } label: {
                        HStack {
                            Text("测试连接并刷新令牌")
                            Spacer()
                            if isTesting {
                                ProgressView().controlSize(.small)
                            }
                        }
                    }
                    .disabled(isTesting)

                    if let feedback = testFeedback {
                        Text(feedback)
                            .font(.caption)
                            .foregroundStyle(testOk ? Color.green : NomiTheme.accent)
                    }

                    Button("重新扫码授权") {
                        onReauthorize()
                    }
                }

                Section {
                    Button("断开企业微信连接", role: .destructive) {
                        showDisconnectConfirm = true
                    }
                }
            }
            .navigationTitle("管理企业微信")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .confirmationDialog(
                "确定断开企业微信连接吗？",
                isPresented: $showDisconnectConfirm,
                titleVisibility: .visible
            ) {
                Button("断开连接", role: .destructive) {
                    Task {
                        await state.deleteWeComConfig()
                        dismiss()
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("断开后将删除服务器中保存的加密凭据，之后可随时重新扫码连接。")
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 460)
        #endif
    }
}

// MARK: - McDonald's China (麦当劳中国 MCP)

private enum McDonaldsConnectStep {
    case consent
    case token
}

private struct McDonaldsPromptCard: Identifiable {
    let id: String
    let title: String
    let description: String
    let draftPrompt: String

    static let presets: [McDonaldsPromptCard] = [
        McDonaldsPromptCard(
            id: "nearby-pickup",
            title: "找附近可以自取的门店",
            description: "先确认你提供的位置，再查询附近可自取门店。",
            draftPrompt: "帮我找附近可以到店自取的麦当劳门店，如果有我当前位置就直接查，没有的话先向我确认位置。"
        ),
        McDonaldsPromptCard(
            id: "under-30",
            title: "30 元内怎么吃",
            description: "先确认门店和取餐方式，再查菜单、搭配餐品并试算价格，不直接下单。",
            draftPrompt: "帮我规划一下麦当劳 30 元内怎么吃：先确认门店和取餐方式，再查菜单、结合我的优惠券搭配餐品并试算价格，不要直接下单。"
        ),
        McDonaldsPromptCard(
            id: "my-coupons",
            title: "看看我有哪些优惠券",
            description: "查询卡包已有优惠券，汇总有效期和使用条件。",
            draftPrompt: "帮我查一下我麦当劳卡包里有哪些优惠券，汇总有效期和使用条件。"
        )
    ]
}

private func mcdonaldsBadge(size: CGFloat, cornerRadius: CGFloat) -> some View {
    officialLogoBadge("LogoMcDonalds", size: size, cornerRadius: cornerRadius)
}

private struct McDonaldsIntegrationDetailView: View {
    @Bindable var state: NomiAppState
    @State private var showConnectFlow: Bool = false
    @State private var initialFlowStep: McDonaldsConnectStep = .consent
    @State private var showManageSheet: Bool = false
    @State private var pendingDraftAfterConnect: String?

    private var config: McDonaldsConfig {
        state.mcdonaldsConfig
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Hero Card
                VStack(spacing: 14) {
                    mcdonaldsBadge(size: 64, cornerRadius: 16)

                    VStack(spacing: 6) {
                        Text("麦当劳")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(NomiTheme.inkPrimary)

                        Text("查积分和优惠券，点餐下单")
                            .font(.subheadline)
                            .foregroundStyle(NomiTheme.inkSecondary)
                    }

                    if config.isConnected {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(config.isEnabled ? Color.green : Color.orange)
                                .frame(width: 7, height: 7)
                            Text(connectedBadgeText)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(NomiTheme.inkSecondary)
                        }

                        HStack(spacing: 10) {
                            Button {
                                showManageSheet = true
                            } label: {
                                Text("管理连接")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(NomiTheme.inkPrimary)
                                    .padding(.horizontal, 22)
                                    .padding(.vertical, 10)
                                    .background(NomiTheme.hairline.opacity(0.75), in: Capsule())
                            }
                            .buttonStyle(.plain)

                            Button {
                                initialFlowStep = .token
                                showConnectFlow = true
                            } label: {
                                Text("更新 Token")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(NomiTheme.canvas)
                                    .padding(.horizontal, 20)
                                    .padding(.vertical, 10)
                                    .background(NomiTheme.inkPrimary, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.top, 2)

                        if !config.lastError.isEmpty {
                            Text(config.lastError)
                                .font(.caption)
                                .foregroundStyle(NomiTheme.accent)
                                .multilineTextAlignment(.center)
                                .padding(.top, 2)
                        }
                    } else {
                        Button {
                            pendingDraftAfterConnect = nil
                            initialFlowStep = .consent
                            showConnectFlow = true
                        } label: {
                            HStack(spacing: 8) {
                                if showConnectFlow {
                                    ProgressView()
                                        .controlSize(.small)
                                        .tint(NomiTheme.canvas)
                                }
                                Text("连接")
                                    .font(.subheadline.weight(.semibold))
                            }
                            .foregroundStyle(NomiTheme.canvas)
                            .padding(.horizontal, 30)
                            .padding(.vertical, 10)
                            .background(NomiTheme.inkPrimary, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 4)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 30)
                .padding(.horizontal, 20)
                .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .stroke(NomiTheme.hairline.opacity(0.7), lineWidth: 0.6)
                )

                // "推荐玩法" Prompt Cards Section
                VStack(alignment: .leading, spacing: 12) {
                    Text("推荐玩法")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(NomiTheme.inkSecondary)
                        .padding(.leading, 6)

                    ForEach(McDonaldsPromptCard.presets) { card in
                        recommendedCardView(card)
                    }
                }
            }
            .padding(16)
        }
        .background(NomiTheme.canvas)
        .integrationDetailHeader(title: "麦当劳")
        .task {
            await state.refreshMcDonaldsConfig()
        }
        .sheet(isPresented: $showConnectFlow) {
            McDonaldsConnectFlowSheet(
                state: state,
                initialStep: initialFlowStep
            ) {
                if let draft = pendingDraftAfterConnect {
                    pendingDraftAfterConnect = nil
                    state.openStreamWithDraft(draft)
                }
            }
            .presentationDetents([.fraction(0.66), .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showManageSheet) {
            McDonaldsManageSheet(state: state) {
                showManageSheet = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    initialFlowStep = .token
                    showConnectFlow = true
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }

    private var connectedBadgeText: String {
        if !config.isEnabled {
            return "已暂停 · 对话中暂不调用"
        }
        if config.toolCount > 0 {
            return "已连接 · 可用 \(config.toolCount) 项麦当劳服务能力"
        }
        return "已连接"
    }

    private func recommendedCardView(_ card: McDonaldsPromptCard) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                mcdonaldsBadge(size: 24, cornerRadius: 6)
                Text(card.title)
                    .font(.headline.weight(.bold))
                    .foregroundStyle(NomiTheme.inkPrimary)
            }

            Text(card.description)
                .font(.subheadline)
                .foregroundStyle(NomiTheme.inkSecondary)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                if config.isConnected && config.isEnabled {
                    state.openStreamWithDraft(card.draftPrompt)
                } else if config.isConnected && !config.isEnabled {
                    showManageSheet = true
                } else {
                    pendingDraftAfterConnect = card.draftPrompt
                    initialFlowStep = .consent
                    showConnectFlow = true
                }
            } label: {
                Text("试试看")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(NomiTheme.canvas)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 9)
                    .background(NomiTheme.inkPrimary, in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(NomiTheme.hairline.opacity(0.7), lineWidth: 0.6)
        )
    }
}

private struct McDonaldsConnectFlowSheet: View {
    @Bindable var state: NomiAppState
    let initialStep: McDonaldsConnectStep
    var onConnected: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var step: McDonaldsConnectStep = .consent
    @State private var tokenInput: String = ""
    @State private var isTokenVisible: Bool = false
    @State private var isVerifying: Bool = false
    @State private var errorMessage: String?

    private var authURL: URL {
        URL(string: state.mcdonaldsConfig.authURL)
            ?? URL(string: "https://open.mcd.cn/mcp")!
    }

    private var canSubmit: Bool {
        !tokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isVerifying
    }

    var body: some View {
        Group {
            switch step {
            case .consent:
                consentStepView
            case .token:
                tokenStepView
            }
        }
        .background(NomiTheme.canvas)
        .onAppear {
            step = initialStep
        }
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 540)
        #endif
    }

    // MARK: Step 1 — Consent & Risk Disclosure Sheet

    private var consentStepView: some View {
        ScrollView {
            VStack(spacing: 20) {
                VStack(spacing: 10) {
                    mcdonaldsBadge(size: 56, cornerRadius: 14)

                    Text("麦当劳")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(NomiTheme.inkPrimary)

                    Text("查积分和优惠券，点餐下单")
                        .font(.subheadline)
                        .foregroundStyle(NomiTheme.inkSecondary)
                }
                .padding(.top, 22)

                VStack(alignment: .leading, spacing: 18) {
                    consentRow(
                        icon: "sparkles",
                        title: "让 Nomi 更好地帮你",
                        desc: "Nomi 将使用你的 MCP Token 访问授权范围内的麦当劳中国优惠券、积分、订单、配送地址等服务数据，并可按你的要求调用已发布的领券、下单、取消订单、建地址、商城兑换或积分消费工具。这些操作可能修改账号数据、消耗积分或产生费用；下单前请确认商品、数量、取餐方式或配送地址及价格。可用范围、优惠资格和价格以麦当劳实际返回为准。可在 Nomi 断开连接；如需撤销 Token，请前往提供方平台管理。不要把 Token 发到聊天中。"
                    )
                    consentRow(
                        icon: "lock",
                        title: "数据由你掌控",
                        desc: "你的数据已加密，仅供你本人使用，绝不会与他人共享。你可以随时在“应用与集成”中断开连接。"
                    )
                    consentRow(
                        icon: "eye",
                        title: "需要保持关注",
                        desc: "AI 可能会出错，请核实重要信息和操作。"
                    )
                }
                .padding(.horizontal, 6)

                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        step = .token
                    }
                } label: {
                    Text("继续")
                        .font(.headline)
                        .foregroundStyle(NomiTheme.canvas)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 15)
                        .background(NomiTheme.inkPrimary, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.top, 8)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
        .overlay(alignment: .topTrailing) {
            IntegrationSheetCloseButton { dismiss() }
                .padding(.top, 16)
                .padding(.trailing, 16)
        }
    }

    private func consentRow(icon: String, title: String, desc: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.body.weight(.medium))
                .foregroundStyle(NomiTheme.inkPrimary)
                .frame(width: 24, height: 24)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                Text(desc)
                    .font(.footnote)
                    .foregroundStyle(NomiTheme.inkSecondary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Step 2 — Token Paste & Live Verification Sheet

    private var tokenStepView: some View {
        VStack(alignment: .leading, spacing: 18) {
            ZStack {
                Text("连接麦当劳中国")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)

                HStack {
                    Spacer()
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(NomiTheme.inkPrimary)
                            .frame(width: 34, height: 34)
                            .background(NomiTheme.surface, in: Circle())
                            .overlay(Circle().stroke(NomiTheme.hairline, lineWidth: 0.6))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 12)

            VStack(alignment: .leading, spacing: 10) {
                Text(stepOneAttributedText)
                    .font(.subheadline)
                    .foregroundStyle(NomiTheme.inkSecondary)
                    .lineSpacing(4)
                    .tint(Color(red: 0.16, green: 0.48, blue: 0.96))

                Text("2. 返回这里，填写完整的 MCP Token。")
                    .font(.subheadline)
                    .foregroundStyle(NomiTheme.inkSecondary)

                Text("3. 点击「验证并连接」，验证成功后即可使用。")
                    .font(.subheadline)
                    .foregroundStyle(NomiTheme.inkSecondary)
            }

            Button {
                openURL(authURL)
            } label: {
                Text("前往麦当劳中国 MCP 平台")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color(red: 0.16, green: 0.48, blue: 0.96))
            }
            .buttonStyle(.plain)

            // Token Input Box with Visibility Toggle
            HStack(spacing: 10) {
                Group {
                    if isTokenVisible {
                        TextField("粘贴你的 MCP Token", text: $tokenInput)
                    } else {
                        SecureField("粘贴你的 MCP Token", text: $tokenInput)
                    }
                }
                .textFieldStyle(.plain)
                .font(.body)
                .foregroundStyle(NomiTheme.inkPrimary)
                .autocorrectionDisabled()
                #if os(iOS)
                .textInputAutocapitalization(.never)
                #endif

                Button {
                    isTokenVisible.toggle()
                } label: {
                    Image(systemName: isTokenVisible ? "eye" : "eye.slash")
                        .font(.subheadline)
                        .foregroundStyle(NomiTheme.inkSecondary)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 13)
            .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(NomiTheme.hairline, lineWidth: 0.8)
            )

            Text("Token 会加密保存，仅用于访问麦当劳中国 MCP 服务，保存后不会再次显示。")
                .font(.caption)
                .foregroundStyle(NomiTheme.inkSecondary)

            if let errorMessage {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(NomiTheme.accent)
                        .padding(.top, 2)
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(NomiTheme.accent)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(NomiTheme.accentSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            Spacer(minLength: 10)

            Button {
                Task { await verifyAndConnect() }
            } label: {
                HStack(spacing: 8) {
                    if isVerifying {
                        ProgressView()
                            .controlSize(.small)
                            .tint(NomiTheme.canvas)
                    }
                    Text(isVerifying ? "正在验证并连接..." : "验证并连接")
                        .font(.headline)
                }
                .foregroundStyle(canSubmit ? NomiTheme.canvas : NomiTheme.inkSecondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 15)
                .background(
                    canSubmit ? NomiTheme.inkPrimary : NomiTheme.hairline.opacity(0.8),
                    in: Capsule()
                )
            }
            .buttonStyle(.plain)
            .disabled(!canSubmit)
        }
        .padding(.horizontal, 24)
        .padding(.bottom, 24)
    }

    private var stepOneAttributedText: AttributedString {
        var prefix = AttributedString("1. 打开")
        var link = AttributedString("麦当劳中国 MCP 平台（获取 MCP Token）")
        link.link = authURL
        let suffix = AttributedString("，登录自己的麦当劳中国账号，进入「控制台」，按官方页面激活并获取 MCP Token。")
        prefix.append(link)
        prefix.append(suffix)
        return prefix
    }

    private func verifyAndConnect() async {
        let trimmed = tokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        isVerifying = true
        errorMessage = nil
        defer { isVerifying = false }

        let result = await state.connectMcDonalds(token: trimmed)
        if result.ok {
            dismiss()
            onConnected?()
        } else {
            errorMessage = result.message
        }
    }
}

private struct McDonaldsManageSheet: View {
    @Bindable var state: NomiAppState
    let onReplaceToken: () -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var isTesting: Bool = false
    @State private var testFeedback: String?
    @State private var testIsError: Bool = false
    @State private var showDisconnectConfirm: Bool = false

    private var config: McDonaldsConfig {
        state.mcdonaldsConfig
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 12) {
                        mcdonaldsBadge(size: 40, cornerRadius: 10)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("麦当劳")
                                .font(.headline)
                            Text(config.serverName.isEmpty ? "麦当劳中国 MCP 已连接" : config.serverName)
                                .font(.caption)
                                .foregroundStyle(NomiTheme.inkSecondary)
                        }
                        Spacer()
                        Text(config.isEnabled ? "已开启" : "已暂停")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(config.isEnabled ? Color.green : Color.orange)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(
                                (config.isEnabled ? Color.green : Color.orange).opacity(0.14),
                                in: Capsule()
                            )
                    }
                    .padding(.vertical, 4)

                    Toggle("在对话中启用麦当劳", isOn: Binding(
                        get: { config.isEnabled },
                        set: { newValue in
                            Task { await state.setMcDonaldsEnabled(newValue) }
                        }
                    ))
                    .tint(NomiTheme.accent)
                } footer: {
                    Text("MCP Token 已加密保存在你的 Nomi 服务器中且不会再次显示。暂停后对话将不再调用麦当劳服务。")
                        .font(.caption)
                }

                if config.toolCount > 0 {
                    Section("已发现的服务能力（\(config.toolCount) 项）") {
                        Text(config.toolNames.prefix(16).joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(NomiTheme.inkSecondary)
                    }
                }

                if let testFeedback {
                    Section {
                        Text(testFeedback)
                            .font(.caption)
                            .foregroundStyle(testIsError ? NomiTheme.accent : Color.green)
                    }
                }

                Section {
                    Button {
                        Task { await runTest() }
                    } label: {
                        HStack {
                            Spacer()
                            if isTesting {
                                ProgressView().controlSize(.small)
                                Text("正在测试连接...")
                            } else {
                                Text("测试连接并刷新能力列表")
                            }
                            Spacer()
                        }
                    }
                    .disabled(isTesting)

                    Button {
                        onReplaceToken()
                    } label: {
                        HStack {
                            Spacer()
                            Text("更新 MCP Token")
                            Spacer()
                        }
                    }
                }

                Section {
                    Button(role: .destructive) {
                        showDisconnectConfirm = true
                    } label: {
                        HStack {
                            Spacer()
                            Text("断开麦当劳连接")
                            Spacer()
                        }
                    }
                }
            }
            .navigationTitle("管理麦当劳连接")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .confirmationDialog(
                "确定断开麦当劳连接吗？",
                isPresented: $showDisconnectConfirm,
                titleVisibility: .visible
            ) {
                Button("断开连接", role: .destructive) {
                    Task {
                        await state.deleteMcDonaldsConfig()
                        dismiss()
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("断开后将删除服务器中保存的加密 MCP Token；如需彻底撤销 Token，请前往麦当劳中国 MCP 平台管理。")
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 460)
        #endif
    }

    private func runTest() async {
        isTesting = true
        testFeedback = nil
        defer { isTesting = false }

        let result = await state.testMcDonaldsConnection()
        testFeedback = result.message
        testIsError = !result.ok
    }
}

// MARK: - iCost Bookkeeping Integration (Read-Only Sync)

private func officialLogoBadge(_ assetName: String, size: CGFloat, cornerRadius: CGFloat) -> some View {
    Image(assetName)
        .resizable()
        .interpolation(.high)
        .scaledToFill()
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .stroke(Color.black.opacity(0.08), lineWidth: 0.6)
        )
        .shadow(color: Color.black.opacity(0.08), radius: 3, y: 1.5)
}

private func icostBadge(size: CGFloat, cornerRadius: CGFloat) -> some View {
    officialLogoBadge("ICostLogo", size: size, cornerRadius: cornerRadius)
}

private struct ICostIntegrationDetailView: View {
    @Bindable var state: NomiAppState
    @State private var showConnectFlow: Bool = false
    @State private var showIOSConnectAlert: Bool = false
    @State private var showManageSheet: Bool = false
    @State private var pendingDraftAfterConnect: String?

    private var icost: ICostState {
        state.icostState
    }

    private var hasConfiguredOrData: Bool {
        icost.isEnabled || icost.hasData
    }

    private var connectedBadgeText: String {
        icost.isEnabled ? "已连接" : "已暂停"
    }

    private static let promptCards: [IntegrationPromptCard] = [
        IntegrationPromptCard(
            id: "icost-month-summary",
            title: "汇总本月开销与分类排行",
            description: "统计本月总支出、总收入与结余，并按消费分类列出金额与占比排行。",
            draftPrompt: "帮我查一下我这个月 iCost 一共花了多少钱，按分类列出排行和占比。"
        ),
        IntegrationPromptCard(
            id: "icost-month-compare",
            title: "对比本月与上月消费变化",
            description: "横向对比近两个月的收支结构，找出开销增减最明显的分类和主要账单。",
            draftPrompt: "对比一下我本月和上月的 iCost 收支情况，指出变化最大的分类和几笔主要消费。"
        ),
        IntegrationPromptCard(
            id: "icost-assets",
            title: "查看净资产与账户余额",
            description: "汇总当前各储蓄卡、信用账户及钱包余额，快速盘点最新净资产。",
            draftPrompt: "帮我查一下我 iCost 里目前的净资产和主要账户余额。"
        ),
        IntegrationPromptCard(
            id: "icost-large-expenses",
            title: "检索近期大额消费明细",
            description: "快速找出近 30 天内单笔金额最高的支出记录，方便每周对账复盘。",
            draftPrompt: "帮我查一下我最近 30 天 iCost 里金额最大的几笔支出明细。"
        ),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Hero Card
                VStack(spacing: 14) {
                    icostBadge(size: 64, cornerRadius: 16)

                    VStack(spacing: 6) {
                        Text("iCost")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(NomiTheme.inkPrimary)

                        Text("只读同步 Mac 账单，对话随时查账与统计")
                            .font(.subheadline)
                            .foregroundStyle(NomiTheme.inkSecondary)
                            .multilineTextAlignment(.center)
                    }

                    if hasConfiguredOrData {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(icost.isEnabled ? Color.green : Color.orange)
                                .frame(width: 7, height: 7)
                            Text(connectedBadgeText)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(NomiTheme.inkSecondary)
                                .lineLimit(1)
                        }

                        HStack(spacing: 10) {
                            Button {
                                showManageSheet = true
                            } label: {
                                Text("管理连接")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(NomiTheme.inkPrimary)
                                    .padding(.horizontal, 22)
                                    .padding(.vertical, 10)
                                    .background(NomiTheme.hairline.opacity(0.75), in: Capsule())
                            }
                            .buttonStyle(.plain)

                            if icost.isEnabled {
                                Button {
                                    Task { await state.requestICostSync() }
                                } label: {
                                    HStack(spacing: 6) {
                                        if state.isSyncingICost {
                                            ProgressView()
                                                .controlSize(.small)
                                                .tint(NomiTheme.canvas)
                                        }
                                        Text(
                                            state.isSyncingICost
                                                ? "同步中..."
                                                : ((state.isICostLocalSyncSupported || icost.agentOnline) ? "立即同步" : "刷新状态")
                                        )
                                        .font(.subheadline.weight(.semibold))
                                    }
                                    .foregroundStyle(NomiTheme.canvas)
                                    .padding(.horizontal, 20)
                                    .padding(.vertical, 10)
                                    .background(NomiTheme.inkPrimary, in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .disabled(state.isSyncingICost)
                            } else {
                                Button {
                                    Task { await state.setICostEnabled(true) }
                                } label: {
                                    Text("重新开启")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(NomiTheme.canvas)
                                        .padding(.horizontal, 20)
                                        .padding(.vertical, 10)
                                        .background(NomiTheme.inkPrimary, in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.top, 2)
                    } else {
                        Button {
                            pendingDraftAfterConnect = nil
                            triggerConnectAction()
                        } label: {
                            Text("连接")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(NomiTheme.canvas)
                                .padding(.horizontal, 30)
                                .padding(.vertical, 10)
                                .background(NomiTheme.inkPrimary, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 4)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 30)
                .padding(.horizontal, 20)
                .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .stroke(NomiTheme.hairline.opacity(0.7), lineWidth: 0.6)
                )

                // "为你推荐" Prompt Cards Section
                VStack(alignment: .leading, spacing: 12) {
                    Text("为你推荐")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(NomiTheme.inkSecondary)
                        .padding(.leading, 6)

                    ForEach(Self.promptCards) { card in
                        integrationRecommendedCard(
                            appName: "iCost",
                            card: card,
                            badge: {
                                icostBadge(size: 22, cornerRadius: 6)
                            }
                        ) {
                            if icost.isEnabled && icost.hasData {
                                state.openStreamWithDraft(card.draftPrompt)
                            } else if hasConfiguredOrData {
                                showManageSheet = true
                            } else {
                                pendingDraftAfterConnect = card.draftPrompt
                                triggerConnectAction()
                            }
                        }
                    }
                }
            }
            .padding(16)
        }
        .background(NomiTheme.canvas)
        .integrationDetailHeader(title: "iCost")
        .task {
            await state.refreshICostSummary()
        }
        .alert("请前往 macOS 端连接 iCost", isPresented: $showIOSConnectAlert) {
            Button("我知道了", role: .cancel) {}
        } message: {
            Text("由于 iCost 账单需要从 Mac 本地只读同步，请在登录同一账号的 macOS 端 Nomi 中打开「应用与集成 → iCost」点击连接。连接完成后，iPhone 端即可随时在对话中查账与统计。")
        }
        .sheet(isPresented: $showConnectFlow) {
            ICostConnectFlowSheet(state: state) {
                if let draft = pendingDraftAfterConnect {
                    pendingDraftAfterConnect = nil
                    state.openStreamWithDraft(draft)
                }
            }
            .presentationDetents([.fraction(0.66), .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showManageSheet) {
            ICostManageSheet(state: state) {
                showManageSheet = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    triggerConnectAction()
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }

    private func triggerConnectAction() {
        if state.isICostLocalSyncSupported {
            showConnectFlow = true
        } else {
            showIOSConnectAlert = true
        }
    }
}

private struct ICostConnectFlowSheet: View {
    @Bindable var state: NomiAppState
    var onConnected: (() -> Void)?
    @Environment(\.dismiss) private var dismiss

    @State private var errorMessage: String?

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                VStack(spacing: 10) {
                    icostBadge(size: 56, cornerRadius: 14)

                    Text("iCost")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(NomiTheme.inkPrimary)

                    Text("自动连接本机 iCost 账本并开启只读同步")
                        .font(.subheadline)
                        .foregroundStyle(NomiTheme.inkSecondary)
                }
                .padding(.top, 28)

                VStack(alignment: .leading, spacing: 16) {
                    consentRow(
                        icon: "sparkles",
                        title: "仅在对话需要时查账与统计",
                        desc: "接入后，你可以随时在 iPhone 或 Mac 对话中查询历史账单、分类排行、月度对比与净资产，不打扰每日简报。"
                    )
                    consentRow(
                        icon: "lock.shield",
                        title: "严格只读，绝不改动原库",
                        desc: "同步时仅复制 iCost 本地数据库副本做只读解析，不修改或锁定原文件。数据仅保存在你的 Nomi 服务端，随时可暂停或清空。"
                    )
                    consentRow(
                        icon: "bolt",
                        title: "一键自动配置，支持实时唤醒",
                        desc: "点击下方按钮后，Nomi 将自动完成首次全量同步并在本机开启轻量后台服务；Mac 在线时对话查账会自动唤醒校验新账单。"
                    )
                }
                .padding(.horizontal, 6)

                if let errorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(NomiTheme.accent)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(NomiTheme.accent.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 20)
        }
        .background(NomiTheme.canvas)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 8) {
                if state.isConnectingICost && !state.icostConnectProgress.isEmpty {
                    Text(state.icostConnectProgress)
                        .font(.caption)
                        .foregroundStyle(NomiTheme.inkSecondary)
                }

                Button {
                    Task {
                        errorMessage = nil
                        if let err = await state.connectICostAutomatically() {
                            errorMessage = err
                        } else {
                            dismiss()
                            onConnected?()
                        }
                    }
                } label: {
                    HStack(spacing: 8) {
                        if state.isConnectingICost {
                            ProgressView()
                                .controlSize(.small)
                                .tint(NomiTheme.canvas)
                        }
                        Text(state.isConnectingICost ? "正在自动连接..." : "自动连接并同步")
                            .font(.headline)
                    }
                    .foregroundStyle(NomiTheme.canvas)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 15)
                    .background(NomiTheme.inkPrimary, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(state.isConnectingICost)
            }
            .padding(.horizontal, 24)
            .padding(.top, 10)
            .padding(.bottom, 16)
            .background(NomiTheme.canvas)
        }
        .overlay(alignment: .topTrailing) {
            if !state.isConnectingICost {
                IntegrationSheetCloseButton { dismiss() }
                    .padding(.top, 16)
                    .padding(.trailing, 16)
            }
        }
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 520)
        #endif
    }

    private func consentRow(icon: String, title: String, desc: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.body.weight(.medium))
                .foregroundStyle(NomiTheme.inkPrimary)
                .frame(width: 24, height: 24)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                Text(desc)
                    .font(.footnote)
                    .foregroundStyle(NomiTheme.inkSecondary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct ICostManageSheet: View {
    @Bindable var state: NomiAppState
    var onReconnect: () -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var showClearConfirm: Bool = false

    private var icost: ICostState {
        state.icostState
    }

    private func formattedCurrency(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value = Double(trimmed) else {
            return "¥\(trimmed)"
        }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 2
        formatter.maximumFractionDigits = 2
        let absFormatted = formatter.string(from: NSNumber(value: abs(value))) ?? trimmed
        return value < 0 ? "-¥\(absFormatted)" : "¥\(absFormatted)"
    }

    private func formattedCount(_ count: Int) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return formatter.string(from: NSNumber(value: count)) ?? "\(count)"
    }

    var body: some View {
        VStack(spacing: 0) {
            // Custom Product Header
            HStack(spacing: 12) {
                icostBadge(size: 38, cornerRadius: 10)

                VStack(alignment: .leading, spacing: 3) {
                    Text("iCost 连接管理")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(NomiTheme.inkPrimary)

                    HStack(spacing: 5) {
                        Circle()
                            .fill(icost.agentOnline ? Color.green : Color.secondary.opacity(0.75))
                            .frame(width: 6, height: 6)
                        Text(icost.agentOnline ? "Mac 在线 · 支持对话实时唤醒" : "Mac 离线 · 使用云端缓存")
                            .font(.caption)
                            .foregroundStyle(NomiTheme.inkSecondary)
                    }
                }

                Spacer()

                IntegrationSheetCloseButton { dismiss() }
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 14)

            Divider()
                .overlay(NomiTheme.hairline.opacity(0.6))

            ScrollView {
                VStack(spacing: 14) {
                    connectionControlCard

                    if icost.hasData {
                        monthlyOverviewCard

                        if !icost.topCategoriesCurrentMonth.isEmpty {
                            categoryRankingCard
                        }
                    }

                    if !state.isICostLocalSyncSupported {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "info.circle")
                                .font(.subheadline)
                                .foregroundStyle(NomiTheme.inkSecondary)
                                .padding(.top, 1)
                            Text("iCost 账单由登录同一账号的 macOS 端 Nomi 自动只读同步。如 Mac 在线，对话查账时会自动唤醒校验最新账单。")
                                .font(.caption)
                                .foregroundStyle(NomiTheme.inkSecondary)
                                .lineSpacing(3)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .stroke(NomiTheme.hairline.opacity(0.6), lineWidth: 0.6)
                        )
                    }

                    if icost.hasData {
                        Button {
                            showClearConfirm = true
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "trash")
                                    .font(.subheadline.weight(.medium))
                                Text(state.isICostLocalSyncSupported ? "断开连接并清空云端账单" : "清空云端已同步账单")
                                    .font(.subheadline.weight(.semibold))
                            }
                            .foregroundStyle(Color.red)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .background(Color.red.opacity(0.09), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .stroke(Color.red.opacity(0.22), lineWidth: 0.6)
                            )
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 2)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
            }
        }
        .background(NomiTheme.canvas)
        .confirmationDialog(
            "确定清空云端已同步的 iCost 账单吗？",
            isPresented: $showClearConfirm,
            titleVisibility: .visible
        ) {
            Button("清空数据", role: .destructive) {
                Task {
                    await state.clearICostData()
                    dismiss()
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(
                state.isICostLocalSyncSupported
                    ? "这将停止本机后台同步服务并删除 Nomi 云端的只读副本，不会影响你 iCost 中的原始账单。"
                    : "这只会删除 Nomi 服务端保存的只读副本，不会影响你 Mac 或 iPhone 上的原始 iCost 数据。"
            )
        }
        #if os(macOS)
        .frame(minWidth: 460, idealWidth: 480, minHeight: 580, idealHeight: 640)
        #endif
    }

    // MARK: - Card 1: Connection & Sync Control

    private var connectionControlCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("在对话中启用 iCost 读取")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(NomiTheme.inkPrimary)
                    Text("仅在对话查账或统计时读取，不写入每日简报")
                        .font(.caption)
                        .foregroundStyle(NomiTheme.inkSecondary)
                }

                Spacer()

                Toggle(
                    "",
                    isOn: Binding(
                        get: { icost.isEnabled },
                        set: { newVal in
                            Task { await state.setICostEnabled(newVal) }
                        }
                    )
                )
                .labelsHidden()
                .toggleStyle(.switch)
                .tint(NomiTheme.accent)
            }

            if icost.syncedAt != nil || !icost.deviceName.isEmpty || icost.hasData {
                Divider()
                    .overlay(NomiTheme.hairline.opacity(0.6))

                VStack(spacing: 8) {
                    if let syncedAt = icost.syncedAt {
                        metaInfoRow(
                            icon: "clock",
                            label: "上次同步",
                            value: syncedAt.formatted(date: .abbreviated, time: .shortened)
                        )
                    }
                    if !icost.deviceName.isEmpty {
                        metaInfoRow(
                            icon: "laptopcomputer",
                            label: "同步来源",
                            value: icost.icostVersion.isEmpty ? icost.deviceName : "\(icost.deviceName) · iCost \(icost.icostVersion)"
                        )
                    }
                    if icost.hasData {
                        let rangePart = (!icost.dateRangeStart.isEmpty && !icost.dateRangeEnd.isEmpty)
                            ? "（\(icost.dateRangeStart) ~ \(icost.dateRangeEnd)）"
                            : ""
                        metaInfoRow(
                            icon: "tray.full",
                            label: "账单规模",
                            value: "\(formattedCount(icost.recordCount)) 笔\(rangePart)"
                        )
                    }
                }
            }

            HStack(spacing: 10) {
                Button {
                    Task { await state.requestICostSync() }
                } label: {
                    HStack(spacing: 6) {
                        if state.isSyncingICost {
                            ProgressView()
                                .controlSize(.small)
                                .tint(NomiTheme.canvas)
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.caption.weight(.semibold))
                        }
                        Text(
                            state.isSyncingICost
                                ? "同步中..."
                                : ((state.isICostLocalSyncSupported || icost.agentOnline) ? "立即同步账单" : "刷新云端状态")
                        )
                        .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(NomiTheme.canvas)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(NomiTheme.inkPrimary, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(state.isSyncingICost)

                if state.isICostLocalSyncSupported {
                    Button {
                        onReconnect()
                    } label: {
                        Text("重新配置后台")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(NomiTheme.inkPrimary)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(NomiTheme.hairline.opacity(0.65), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.top, 2)
        }
        .padding(16)
        .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(NomiTheme.hairline.opacity(0.7), lineWidth: 0.6)
        )
    }

    private func metaInfoRow(icon: String, label: String, value: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundStyle(NomiTheme.inkSecondary)
                .frame(width: 14)
            Text(label)
                .font(.caption)
                .foregroundStyle(NomiTheme.inkSecondary)
            Spacer()
            Text(value)
                .font(.caption.weight(.medium))
                .foregroundStyle(NomiTheme.inkPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    // MARK: - Card 2: Monthly Financial Overview

    private var monthlyOverviewCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(icost.currentMonthLabel.isEmpty ? "财务概览" : "\(icost.currentMonthLabel)概览")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                Spacer()
                Text("\(icost.bookCount) 个账本 · \(icost.accountCount) 个账户")
                    .font(.caption)
                    .foregroundStyle(NomiTheme.inkSecondary)
            }

            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)],
                spacing: 10
            ) {
                metricTile(
                    title: "本月支出",
                    value: formattedCurrency(icost.currentMonthExpense),
                    accentColor: Color(red: 0.96, green: 0.66, blue: 0.16)
                )
                metricTile(
                    title: "本月收入",
                    value: formattedCurrency(icost.currentMonthIncome),
                    accentColor: Color(red: 0.22, green: 0.72, blue: 0.48)
                )
                metricTile(
                    title: "上月支出",
                    value: formattedCurrency(icost.lastMonthExpense),
                    accentColor: NomiTheme.inkSecondary
                )
                metricTile(
                    title: "净资产",
                    value: formattedCurrency(icost.netAssets),
                    accentColor: NomiTheme.inkPrimary
                )
            }
        }
        .padding(16)
        .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(NomiTheme.hairline.opacity(0.7), lineWidth: 0.6)
        )
    }

    private func metricTile(title: String, value: String, accentColor: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Circle()
                    .fill(accentColor)
                    .frame(width: 6, height: 6)
                Text(title)
                    .font(.caption)
                    .foregroundStyle(NomiTheme.inkSecondary)
            }
            Text(value)
                .font(.system(.title3, design: .rounded).weight(.bold).monospacedDigit())
                .foregroundStyle(NomiTheme.inkPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(NomiTheme.canvas, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(NomiTheme.hairline.opacity(0.5), lineWidth: 0.5)
        )
    }

    // MARK: - Card 3: Top Spending Categories

    private var categoryRankingCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("本月支出排行")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                Spacer()
                Text("Top \(min(5, icost.topCategoriesCurrentMonth.count))")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(NomiTheme.inkSecondary)
            }

            VStack(spacing: 12) {
                ForEach(Array(icost.topCategoriesCurrentMonth.prefix(5).enumerated()), id: \.element.id) { idx, cat in
                    VStack(spacing: 6) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("\(idx + 1)")
                                .font(.caption2.weight(.bold).monospacedDigit())
                                .foregroundStyle(idx == 0 ? Color(red: 0.96, green: 0.66, blue: 0.16) : NomiTheme.inkSecondary)
                                .frame(width: 16, alignment: .leading)

                            Text(cat.categoryTitle)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(NomiTheme.inkPrimary)
                                .lineLimit(1)

                            Spacer()

                            Text(formattedCurrency(cat.totalAmount))
                                .font(.subheadline.weight(.semibold).monospacedDigit())
                                .foregroundStyle(NomiTheme.inkPrimary)

                            Text(String(format: "%.1f%%", cat.sharePct))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(NomiTheme.inkSecondary)
                                .frame(width: 44, alignment: .trailing)
                        }

                        GeometryReader { geo in
                            let ratio = max(0.03, min(1.0, cat.sharePct / 100.0))
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(NomiTheme.hairline.opacity(0.45))
                                Capsule()
                                    .fill(
                                        LinearGradient(
                                            colors: [
                                                Color(red: 0.98, green: 0.75, blue: 0.24),
                                                Color(red: 0.95, green: 0.56, blue: 0.18),
                                            ],
                                            startPoint: .leading,
                                            endPoint: .trailing
                                        )
                                    )
                                    .frame(width: geo.size.width * ratio)
                            }
                        }
                        .frame(height: 5)
                    }
                }
            }
        }
        .padding(16)
        .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(NomiTheme.hairline.opacity(0.7), lineWidth: 0.6)
        )
    }
}

// MARK: - Baidu Netdisk (百度网盘 MCP)

private enum BaiduNetdiskConnectStep {
    case consent
    case token
}

private struct BaiduNetdiskPromptCard: Identifiable {
    let id: String
    let title: String
    let description: String
    let draftPrompt: String

    static let presets: [BaiduNetdiskPromptCard] = [
        BaiduNetdiskPromptCard(
            id: "semantic-search",
            title: "按语义找资料并看摘要",
            description: "直接用自然语言搜网盘里的文档、图片或视频，快速查看文件内容摘要与路径。",
            draftPrompt: "帮我在百度网盘里搜一下最近和工作方案或会议纪要相关的文档，并列出路径和摘要。"
        ),
        BaiduNetdiskPromptCard(
            id: "quota-and-recent",
            title: "查看网盘容量与目录",
            description: "一眼查看剩余存储空间，快速浏览指定目录下的最新文件。",
            draftPrompt: "帮我查一下百度网盘剩余容量，并看看根目录最近修改的文件有哪些。"
        ),
        BaiduNetdiskPromptCard(
            id: "organize-files",
            title: "新建目录与整理归档",
            description: "按主题创建文件夹并整理文件；删除文件或创建外链分享前会先向你确认。",
            draftPrompt: "帮我在百度网盘根目录看看有哪些散落的文档，给我一份整理归档建议（先不要删除任何文件）。"
        ),
    ]
}

private func baiduNetdiskBadge(size: CGFloat, cornerRadius: CGFloat) -> some View {
    officialLogoBadge("LogoBaiduNetdisk", size: size, cornerRadius: cornerRadius)
}

private struct BaiduNetdiskIntegrationDetailView: View {
    @Bindable var state: NomiAppState
    @State private var showConnectFlow: Bool = false
    @State private var initialFlowStep: BaiduNetdiskConnectStep = .consent
    @State private var showManageSheet: Bool = false
    @State private var pendingDraftAfterConnect: String?

    private var config: BaiduNetdiskConfig {
        state.baiduNetdiskConfig
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(spacing: 14) {
                    baiduNetdiskBadge(size: 64, cornerRadius: 16)

                    VStack(spacing: 6) {
                        Text("百度网盘")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(NomiTheme.inkPrimary)

                        Text("搜索文件、查摘要与管理网盘")
                            .font(.subheadline)
                            .foregroundStyle(NomiTheme.inkSecondary)
                    }

                    if config.isConnected {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(config.isEnabled ? Color.green : Color.orange)
                                .frame(width: 7, height: 7)
                            Text(connectedBadgeText)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(NomiTheme.inkSecondary)
                        }

                        HStack(spacing: 10) {
                            Button {
                                showManageSheet = true
                            } label: {
                                Text("管理连接")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(NomiTheme.inkPrimary)
                                    .padding(.horizontal, 22)
                                    .padding(.vertical, 10)
                                    .background(NomiTheme.hairline.opacity(0.75), in: Capsule())
                            }
                            .buttonStyle(.plain)

                            Button {
                                initialFlowStep = .token
                                showConnectFlow = true
                            } label: {
                                Text("更新 Token")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(NomiTheme.canvas)
                                    .padding(.horizontal, 20)
                                    .padding(.vertical, 10)
                                    .background(NomiTheme.inkPrimary, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.top, 2)

                        if !config.lastError.isEmpty {
                            Text(config.lastError)
                                .font(.caption)
                                .foregroundStyle(NomiTheme.accent)
                                .multilineTextAlignment(.center)
                                .padding(.top, 2)
                        }
                    } else {
                        Button {
                            pendingDraftAfterConnect = nil
                            initialFlowStep = .consent
                            showConnectFlow = true
                        } label: {
                            Text("连接")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(NomiTheme.canvas)
                                .padding(.horizontal, 30)
                                .padding(.vertical, 10)
                                .background(NomiTheme.inkPrimary, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 4)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 30)
                .padding(.horizontal, 20)
                .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .stroke(NomiTheme.hairline.opacity(0.7), lineWidth: 0.6)
                )

                VStack(alignment: .leading, spacing: 12) {
                    Text("为你推荐")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(NomiTheme.inkSecondary)
                        .padding(.leading, 6)

                    ForEach(BaiduNetdiskPromptCard.presets) { card in
                        recommendedCardView(card)
                    }
                }
            }
            .padding(16)
        }
        .background(NomiTheme.canvas)
        .integrationDetailHeader(title: "百度网盘")
        .task {
            await state.refreshBaiduNetdiskConfig()
        }
        .sheet(isPresented: $showConnectFlow) {
            BaiduNetdiskConnectFlowSheet(
                state: state,
                initialStep: initialFlowStep
            ) {
                if let draft = pendingDraftAfterConnect {
                    pendingDraftAfterConnect = nil
                    state.openStreamWithDraft(draft)
                }
            }
            .presentationDetents([.fraction(0.68), .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showManageSheet) {
            BaiduNetdiskManageSheet(state: state) {
                showManageSheet = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    initialFlowStep = .token
                    showConnectFlow = true
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }

    private var connectedBadgeText: String {
        if !config.isEnabled {
            return "已暂停"
        }
        if config.toolCount > 0 {
            return "已连接 · \(config.toolCount) 项能力"
        }
        return "已连接"
    }

    private func recommendedCardView(_ card: BaiduNetdiskPromptCard) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                baiduNetdiskBadge(size: 24, cornerRadius: 6)
                Text(card.title)
                    .font(.headline.weight(.bold))
                    .foregroundStyle(NomiTheme.inkPrimary)
            }

            Text(card.description)
                .font(.subheadline)
                .foregroundStyle(NomiTheme.inkSecondary)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                if config.isConnected && config.isEnabled {
                    state.openStreamWithDraft(card.draftPrompt)
                } else if config.isConnected && !config.isEnabled {
                    showManageSheet = true
                } else {
                    pendingDraftAfterConnect = card.draftPrompt
                    initialFlowStep = .consent
                    showConnectFlow = true
                }
            } label: {
                Text("试试看")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(NomiTheme.canvas)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 9)
                    .background(NomiTheme.inkPrimary, in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(NomiTheme.hairline.opacity(0.7), lineWidth: 0.6)
        )
    }
}

private struct BaiduNetdiskConnectFlowSheet: View {
    @Bindable var state: NomiAppState
    let initialStep: BaiduNetdiskConnectStep
    var onConnected: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var step: BaiduNetdiskConnectStep = .consent
    @State private var tokenInput: String = ""
    @State private var isTokenVisible: Bool = false
    @State private var isVerifying: Bool = false
    @State private var errorMessage: String?

    private var authURL: URL {
        URL(string: state.baiduNetdiskConfig.authURL)
            ?? URL(string: "https://openapi.baidu.com/oauth/2.0/authorize?response_type=token&client_id=QHOuRXiepJBMjtk0esLhrPoNlQyYd0mF&redirect_uri=oob&scope=basic,netdisk")!
    }

    private var canSubmit: Bool {
        !tokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isVerifying
    }

    var body: some View {
        Group {
            switch step {
            case .consent:
                consentStepView
            case .token:
                tokenStepView
            }
        }
        .background(NomiTheme.canvas)
        .onAppear {
            step = initialStep
        }
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 520)
        #endif
    }

    private var consentStepView: some View {
        ScrollView {
            VStack(spacing: 20) {
                VStack(spacing: 10) {
                    baiduNetdiskBadge(size: 56, cornerRadius: 14)

                    Text("百度网盘")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(NomiTheme.inkPrimary)
                }
                .padding(.top, 22)

                VStack(alignment: .leading, spacing: 18) {
                    consentRow(
                        icon: "folder.badge.magnifyingglass",
                        title: "权限范围与安全护栏",
                        desc: "Nomi 可检索网盘文件、查看摘要与容量，并按你的要求新建文件夹、移动或重命名。删除文件与创建外链分享前会先请用户确认。"
                    )
                    consentRow(
                        icon: "clock",
                        title: "个人体验授权说明",
                        desc: "使用百度网盘官方个人体验 OAuth 通道获取 Access Token（约 30 天有效），到期后重新授权粘贴即可。"
                    )
                    consentRow(
                        icon: "lock",
                        title: "加密存储",
                        desc: "Token 加密保存在你的 Nomi 服务器中，可随时断开或在百度授权管理中撤销。"
                    )
                }
                .padding(.horizontal, 6)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 16)
        }
        .safeAreaInset(edge: .bottom) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    step = .token
                }
            } label: {
                Text("继续")
                    .font(.headline)
                    .foregroundStyle(NomiTheme.canvas)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 15)
                    .background(NomiTheme.inkPrimary, in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 24)
            .padding(.top, 8)
            .padding(.bottom, 16)
            .background(NomiTheme.canvas)
        }
        .overlay(alignment: .topTrailing) {
            IntegrationSheetCloseButton { dismiss() }
                .padding(.top, 16)
                .padding(.trailing, 16)
        }
    }

    private func consentRow(icon: String, title: String, desc: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.body.weight(.medium))
                .foregroundStyle(NomiTheme.inkPrimary)
                .frame(width: 24, height: 24)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                Text(desc)
                    .font(.footnote)
                    .foregroundStyle(NomiTheme.inkSecondary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var tokenStepView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ZStack {
                    Text("连接百度网盘")
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(NomiTheme.inkPrimary)

                    HStack {
                        Spacer()
                        IntegrationSheetCloseButton { dismiss() }
                    }
                }
                .padding(.top, 12)

                VStack(alignment: .leading, spacing: 8) {
                    Text("1. 打开百度网盘授权页并点击「授权」。")
                    Text("2. 复制跳转后的完整地址栏链接（或其中的 access_token）。")
                    Text("3. 粘贴到下方并验证连接。")
                }
                .font(.subheadline)
                .foregroundStyle(NomiTheme.inkSecondary)

                Button {
                    openURL(authURL)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.up.right.square")
                        Text("打开百度网盘授权页")
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color(red: 0.16, green: 0.48, blue: 0.96))
                }
                .buttonStyle(.plain)

                HStack(spacing: 10) {
                    Group {
                        if isTokenVisible {
                            TextField("粘贴跳转链接或 Access Token", text: $tokenInput)
                        } else {
                            SecureField("粘贴跳转链接或 Access Token", text: $tokenInput)
                        }
                    }
                    .textFieldStyle(.plain)
                    .font(.body)
                    .foregroundStyle(NomiTheme.inkPrimary)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif

                    Button {
                        isTokenVisible.toggle()
                    } label: {
                        Image(systemName: isTokenVisible ? "eye" : "eye.slash")
                            .font(.subheadline)
                            .foregroundStyle(NomiTheme.inkSecondary)
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 13)
                .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(NomiTheme.hairline, lineWidth: 0.8)
                )

                if let errorMessage {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(NomiTheme.accent)
                            .padding(.top, 2)
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(NomiTheme.accent)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(NomiTheme.accentSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 16)
        }
        .safeAreaInset(edge: .bottom) {
            Button {
                Task { await verifyAndConnect() }
            } label: {
                HStack(spacing: 8) {
                    if isVerifying {
                        ProgressView()
                            .controlSize(.small)
                            .tint(NomiTheme.canvas)
                    }
                    Text(isVerifying ? "正在验证..." : "验证并连接")
                        .font(.headline)
                }
                .foregroundStyle(canSubmit ? NomiTheme.canvas : NomiTheme.inkSecondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 15)
                .background(
                    canSubmit ? NomiTheme.inkPrimary : NomiTheme.hairline.opacity(0.8),
                    in: Capsule()
                )
            }
            .buttonStyle(.plain)
            .disabled(!canSubmit)
            .padding(.horizontal, 24)
            .padding(.top, 8)
            .padding(.bottom, 16)
            .background(NomiTheme.canvas)
        }
    }

    private func verifyAndConnect() async {
        let trimmed = tokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        isVerifying = true
        errorMessage = nil
        defer { isVerifying = false }

        let result = await state.connectBaiduNetdisk(token: trimmed)
        if result.ok {
            dismiss()
            onConnected?()
        } else {
            errorMessage = result.message
        }
    }
}

private struct BaiduNetdiskManageSheet: View {
    @Bindable var state: NomiAppState
    let onReplaceToken: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var isTesting: Bool = false
    @State private var testFeedback: String?
    @State private var testIsError: Bool = false
    @State private var showTools: Bool = false
    @State private var showDisconnectConfirm: Bool = false

    private var config: BaiduNetdiskConfig {
        state.baiduNetdiskConfig
    }

    private var statusSummary: String {
        if !config.isEnabled {
            return "已暂停"
        }
        if config.toolCount > 0 {
            return "已开启 · \(config.toolCount) 项能力"
        }
        return "已开启"
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Text("管理百度网盘")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)

                HStack {
                    Spacer()
                    IntegrationSheetCloseButton { dismiss() }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 14)

            ScrollView {
                VStack(spacing: 14) {
                    // Status & Switch Card
                    VStack(spacing: 0) {
                        HStack(spacing: 14) {
                            baiduNetdiskBadge(size: 44, cornerRadius: 12)

                            VStack(alignment: .leading, spacing: 4) {
                                Text("百度网盘")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(NomiTheme.inkPrimary)

                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(config.isEnabled ? Color.green : Color.orange)
                                        .frame(width: 7, height: 7)
                                    Text(statusSummary)
                                        .font(.caption)
                                        .foregroundStyle(NomiTheme.inkSecondary)
                                }
                            }

                            Spacer()

                            Toggle("", isOn: Binding(
                                get: { config.isEnabled },
                                set: { newValue in
                                    Task { await state.setBaiduNetdiskEnabled(newValue) }
                                }
                            ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .tint(NomiTheme.accent)
                        }
                        .padding(16)

                        if let testFeedback {
                            Divider()
                                .overlay(NomiTheme.hairline.opacity(0.7))
                                .padding(.horizontal, 16)

                            HStack(spacing: 8) {
                                Image(systemName: testIsError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(testIsError ? NomiTheme.accent : Color.green)
                                Text(testFeedback)
                                    .font(.caption)
                                    .foregroundStyle(testIsError ? NomiTheme.accent : NomiTheme.inkSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 11)
                        }
                    }
                    .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(NomiTheme.hairline.opacity(0.75), lineWidth: 0.7)
                    )

                    // Collapsible Capabilities Card
                    if config.toolCount > 0 {
                        VStack(spacing: 0) {
                            Button {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    showTools.toggle()
                                }
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "square.grid.2x2")
                                        .font(.subheadline)
                                        .foregroundStyle(NomiTheme.inkSecondary)
                                        .frame(width: 20)

                                    Text("可用能力")
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(NomiTheme.inkPrimary)

                                    Spacer()

                                    Text("\(config.toolCount) 项")
                                        .font(.caption)
                                        .foregroundStyle(NomiTheme.inkSecondary)

                                    Image(systemName: showTools ? "chevron.up" : "chevron.down")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(NomiTheme.inkSecondary)
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 14)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if showTools {
                                Divider()
                                    .overlay(NomiTheme.hairline.opacity(0.7))
                                    .padding(.horizontal, 16)

                                LazyVGrid(
                                    columns: [GridItem(.adaptive(minimum: 100), spacing: 8)],
                                    alignment: .leading,
                                    spacing: 8
                                ) {
                                    ForEach(config.toolNames, id: \.self) { tool in
                                        Text(Self.displayName(for: tool))
                                            .font(.caption)
                                            .foregroundStyle(NomiTheme.inkSecondary)
                                            .lineLimit(1)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 6)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .background(
                                                NomiTheme.elevated,
                                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            )
                                    }
                                }
                                .padding(14)
                            }
                        }
                        .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .stroke(NomiTheme.hairline.opacity(0.75), lineWidth: 0.7)
                        )
                    }

                    // Actions Group Card
                    VStack(spacing: 0) {
                        actionRow(
                            icon: "arrow.clockwise",
                            title: isTesting ? "正在测试连接..." : "测试连接",
                            trailing: isTesting ? .spinner : .chevron,
                            isDisabled: isTesting
                        ) {
                            Task { await runTest() }
                        }

                        Divider()
                            .overlay(NomiTheme.hairline.opacity(0.7))
                            .padding(.leading, 48)

                        actionRow(
                            icon: "key",
                            title: "更新 Token",
                            trailing: .chevron
                        ) {
                            onReplaceToken()
                        }

                        if let revokeURL = URL(string: config.revokeURL) {
                            Divider()
                                .overlay(NomiTheme.hairline.opacity(0.7))
                                .padding(.leading, 48)

                            actionRow(
                                icon: "person.badge.shield.checkmark",
                                title: "百度授权管理",
                                trailing: .external
                            ) {
                                openURL(revokeURL)
                            }
                        }
                    }
                    .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(NomiTheme.hairline.opacity(0.75), lineWidth: 0.7)
                    )

                    // Destructive Action
                    Button {
                        showDisconnectConfirm = true
                    } label: {
                        Text("断开连接")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.red)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(
                                Color.red.opacity(0.10),
                                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .stroke(Color.red.opacity(0.22), lineWidth: 0.7)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 4)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
        }
        .background(NomiTheme.canvas)
        .confirmationDialog(
            "断开百度网盘连接？",
            isPresented: $showDisconnectConfirm,
            titleVisibility: .visible
        ) {
            Button("断开连接", role: .destructive) {
                Task {
                    await state.deleteBaiduNetdiskConfig()
                    dismiss()
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将清除服务器上加密保存的 Access Token，不会影响你网盘中的文件。")
        }
        #if os(macOS)
        .frame(width: 420)
        .frame(minHeight: 410, maxHeight: 560)
        #endif
    }

    private enum ActionRowTrailing {
        case chevron
        case external
        case spinner
    }

    private func actionRow(
        icon: String,
        title: String,
        trailing: ActionRowTrailing,
        isDisabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.subheadline)
                    .foregroundStyle(NomiTheme.inkSecondary)
                    .frame(width: 20)

                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(NomiTheme.inkPrimary)

                Spacer()

                switch trailing {
                case .chevron:
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(NomiTheme.inkSecondary.opacity(0.7))
                case .external:
                    Image(systemName: "arrow.up.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(NomiTheme.inkSecondary.opacity(0.7))
                case .spinner:
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
    }

    private static func displayName(for tool: String) -> String {
        switch tool {
        case "file_list": return "目录列表"
        case "file_doc_list": return "文档列表"
        case "file_image_list": return "图片列表"
        case "file_video_list": return "视频列表"
        case "file_meta": return "文件详情"
        case "file_keyword_search": return "关键词搜索"
        case "file_semantics_search": return "语义搜索"
        case "make_dir": return "新建文件夹"
        case "file_copy": return "复制文件"
        case "file_move": return "移动文件"
        case "file_rename": return "重命名"
        case "file_del": return "删除（需确认）"
        case "file_sharelink_set": return "外链分享（需确认）"
        case "file_sharelink_list": return "分享列表"
        case "file_sharelink_download": return "分享下载"
        case "file_sharelink_transfer": return "分享转存"
        case "file_sharelink_verify": return "提取码校验"
        case "file_sharelink_taskquery": return "转存任务查询"
        case "file_content_get": return "读取文件内容"
        case "file_content_create": return "文本上传"
        case "file_upload", "file_upload_by_url": return "文件上传"
        case "file_download": return "文件下载"
        case "get_quota": return "网盘容量"
        case "user_info": return "账户信息"
        default: return tool
        }
    }

    private func runTest() async {
        isTesting = true
        testFeedback = nil
        defer { isTesting = false }
        let res = await state.testBaiduNetdiskConnection()
        testIsError = !res.ok
        testFeedback = res.message
    }
}

// MARK: - Music Connectors (网易云音乐 / QQ 音乐 / 酷狗音乐 / 酷我音乐)

private struct MusicPromptCard: Identifiable, Hashable {
    let id: String
    let title: String
    let description: String
    let draftPrompt: String
}

private struct MusicIntegrationSpec: Identifiable, Hashable {
    let platform: MusicPlatform
    let name: String
    let subtitle: String
    let logoAsset: String
    let accentColors: [Color]
    let webURL: String
    let searchTokens: String
    let cookiePlaceholder: String
    let cookieSteps: [String]
    let promptCards: [MusicPromptCard]

    var id: String { platform.rawValue }

    func matchesSearch(_ q: String) -> Bool {
        name.lowercased().contains(q)
            || subtitle.lowercased().contains(q)
            || searchTokens.contains(q)
            || "影音娱乐音乐听歌搜歌歌词歌单试听musicmeting".contains(q)
    }

    static let presets: [MusicIntegrationSpec] = [
        MusicIntegrationSpec(
            platform: .netease,
            name: "网易云音乐",
            subtitle: "搜歌查词，内嵌试听与歌单",
            logoAsset: "LogoNeteaseMusic",
            accentColors: [Color(red: 0.94, green: 0.16, blue: 0.20), Color(red: 0.78, green: 0.08, blue: 0.14)],
            webURL: "https://music.163.com",
            searchTokens: "网易云音乐云音乐netease163",
            cookiePlaceholder: "粘贴 Cookie（含 MUSIC_U=...）",
            cookieSteps: [
                "浏览器登录 music.163.com，按 F12 打开「网络 (Network)」。",
                "刷新页面并点开任一请求，复制请求头中的完整 Cookie。",
                "粘贴到下方验证保存。"
            ],
            promptCards: [
                MusicPromptCard(
                    id: "netease-play",
                    title: "搜歌并直接试听同步歌词",
                    description: "查找单曲并在对话内生成试听卡片，边听边看滚动高亮歌词。",
                    draftPrompt: "帮我在网易云音乐搜一下孙燕姿的《我怀念的》，我想试听并看歌词。"
                ),
                MusicPromptCard(
                    id: "netease-lyric-lookup",
                    title: "只记得一句歌词反查歌名",
                    description: "按印象中的歌词片段检索匹配曲目与原唱信息。",
                    draftPrompt: "帮我在网易云音乐按歌词搜一下「故事的小黄花 从出生那年就飘着」是什么歌。"
                ),
                MusicPromptCard(
                    id: "netease-artist",
                    title: "查看歌手热门代表作",
                    description: "快速列出歌手或专辑曲目清单，挑选喜欢的单曲立即试听。",
                    draftPrompt: "帮我在网易云音乐查一下陶喆的热门代表作，挑 3 首给我试听。"
                )
            ]
        ),
        MusicIntegrationSpec(
            platform: .tencent,
            name: "QQ 音乐",
            subtitle: "搜歌查词，内嵌试听与歌单",
            logoAsset: "LogoQQMusic",
            accentColors: [Color(red: 0.12, green: 0.80, blue: 0.48), Color(red: 0.98, green: 0.82, blue: 0.12)],
            webURL: "https://y.qq.com",
            searchTokens: "qq音乐腾讯音乐tencentqqmusic",
            cookiePlaceholder: "粘贴 Cookie（含 uin / qm_keyst 等）",
            cookieSteps: [
                "浏览器登录 y.qq.com，按 F12 打开「网络 (Network)」。",
                "刷新页面并点开 musicu.fcg 请求，复制请求头中的完整 Cookie。",
                "粘贴到下方验证保存。"
            ],
            promptCards: [
                MusicPromptCard(
                    id: "qq-play",
                    title: "搜索曲库并内嵌试听",
                    description: "在 QQ 音乐检索歌曲，直接在聊天卡片中播放并展开双语同步歌词。",
                    draftPrompt: "帮我在 QQ 音乐找一下周杰伦的《晴天》，附上试听卡片。"
                ),
                MusicPromptCard(
                    id: "qq-bilingual-lyric",
                    title: "查询外语歌曲双语歌词",
                    description: "读取原文时间轴与中文翻译歌词，支持点击任意一句跳转播放。",
                    draftPrompt: "帮我在 QQ 音乐查一下宇多田光《First Love》的歌词并给我试听。"
                ),
                MusicPromptCard(
                    id: "qq-album",
                    title: "浏览专辑完整曲目",
                    description: "按歌手或专辑名整理曲目列表与核心主打歌。",
                    draftPrompt: "帮我在 QQ 音乐查一下陈奕迅《认了吧》这张专辑里有哪些歌。"
                )
            ]
        ),
        MusicIntegrationSpec(
            platform: .kugou,
            name: "酷狗音乐",
            subtitle: "搜歌查词，内嵌试听与歌单",
            logoAsset: "LogoKugouMusic",
            accentColors: [Color(red: 0.08, green: 0.50, blue: 0.98), Color(red: 0.04, green: 0.36, blue: 0.86)],
            webURL: "https://www.kugou.com",
            searchTokens: "酷狗音乐kugou",
            cookiePlaceholder: "粘贴 Cookie（含 t / KugooID 等）",
            cookieSteps: [
                "浏览器登录 www.kugou.com，按 F12 打开「网络 (Network)」。",
                "刷新页面并点开任一请求，复制请求头中的完整 Cookie。",
                "粘贴到下方验证保存。"
            ],
            promptCards: [
                MusicPromptCard(
                    id: "kugou-play",
                    title: "搜索经典老歌与翻唱版本",
                    description: "检索原唱、现场或翻唱版本，一键试听对比。",
                    draftPrompt: "帮我在酷狗音乐搜一下 Beyond 的《海阔天空》，放出来听听。"
                ),
                MusicPromptCard(
                    id: "kugou-lyric",
                    title: "提取完整 LRC 时间轴歌词",
                    description: "查看完整歌词内容并在试听卡片中跟随进度同步滚动。",
                    draftPrompt: "帮我在酷狗音乐查一下王菲《红豆》的歌词并附上试听。"
                ),
                MusicPromptCard(
                    id: "kugou-recommend",
                    title: "按心情找歌试听",
                    description: "告诉 Nomi 你现在的场景或心情，从酷狗曲库挑选合适曲目。",
                    draftPrompt: "深夜写代码想听点安静的粤语慢歌，帮我在酷狗音乐挑 3 首给我试听。"
                )
            ]
        ),
        MusicIntegrationSpec(
            platform: .kuwo,
            name: "酷我音乐",
            subtitle: "搜歌查词，内嵌试听与歌单",
            logoAsset: "LogoKuwoMusic",
            accentColors: [Color(red: 0.98, green: 0.76, blue: 0.12), Color(red: 0.94, green: 0.46, blue: 0.10)],
            webURL: "https://www.kuwo.cn",
            searchTokens: "酷我音乐kuwo",
            cookiePlaceholder: "粘贴 Cookie（可选）",
            cookieSteps: [
                "浏览器登录 www.kuwo.cn，按 F12 打开「网络 (Network)」。",
                "刷新页面并点开任一请求，复制请求头中的完整 Cookie。",
                "粘贴到下方验证保存。"
            ],
            promptCards: [
                MusicPromptCard(
                    id: "kuwo-play",
                    title: "公开曲库快速搜歌试听",
                    description: "查找热门华语与影视 OST 曲目，在聊天内直接播放。",
                    draftPrompt: "帮我在酷我音乐搜一下林俊杰的《江南》，附上试听卡片。"
                ),
                MusicPromptCard(
                    id: "kuwo-ost",
                    title: "查找影视动漫主题曲与插曲",
                    description: "检索电影或剧集原声曲目并查看同步歌词。",
                    draftPrompt: "帮我在酷我音乐找一下电影《星际穿越》或久石让的纯音乐给我试听。"
                ),
                MusicPromptCard(
                    id: "kuwo-lyric",
                    title: "核对完整歌词与歌手信息",
                    description: "按歌名定位原唱版本并整理关键歌词段落。",
                    draftPrompt: "帮我在酷我音乐查一下朴树《平凡之路》的完整歌词并生成试听卡片。"
                )
            ]
        )
    ]
}

private enum MusicConnectMode: String, CaseIterable, Identifiable {
    case publicCatalog = "公开曲库"
    case cookie = "填写 Cookie"

    var id: String { rawValue }
}

private struct MusicPlatformIntegrationDetailView: View {
    @Bindable var state: NomiAppState
    let spec: MusicIntegrationSpec

    @State private var showConnectSheet: Bool = false
    @State private var initialConnectMode: MusicConnectMode = .publicCatalog
    @State private var showManageSheet: Bool = false
    @State private var pendingDraftAfterConnect: String?

    private var config: MusicPlatformConfig {
        state.musicConfig(for: spec.platform)
    }

    private var statusBadgeText: String {
        if !config.isEnabled {
            return "已暂停"
        }
        return config.hasCookie ? "已连接 · Cookie 已配置" : "已连接 · 公开曲库"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(spacing: 14) {
                    officialLogoBadge(spec.logoAsset, size: 64, cornerRadius: 16)

                    VStack(spacing: 6) {
                        Text(spec.name)
                            .font(.title2.weight(.bold))
                            .foregroundStyle(NomiTheme.inkPrimary)

                        Text(spec.subtitle)
                            .font(.subheadline)
                            .foregroundStyle(NomiTheme.inkSecondary)
                    }

                    if config.isConnected {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(config.isEnabled ? Color.green : Color.orange)
                                .frame(width: 7, height: 7)
                            Text(statusBadgeText)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(NomiTheme.inkSecondary)
                        }

                        HStack(spacing: 10) {
                            Button {
                                showManageSheet = true
                            } label: {
                                Text("管理连接")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(NomiTheme.inkPrimary)
                                    .padding(.horizontal, 22)
                                    .padding(.vertical, 10)
                                    .background(NomiTheme.hairline.opacity(0.75), in: Capsule())
                            }
                            .buttonStyle(.plain)

                            Button {
                                initialConnectMode = .cookie
                                showConnectSheet = true
                            } label: {
                                Text(config.hasCookie ? "更新 Cookie" : "配置 Cookie")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(NomiTheme.canvas)
                                    .padding(.horizontal, 20)
                                    .padding(.vertical, 10)
                                    .background(NomiTheme.inkPrimary, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.top, 2)

                        if !config.lastError.isEmpty {
                            Text(config.lastError)
                                .font(.caption)
                                .foregroundStyle(NomiTheme.accent)
                                .multilineTextAlignment(.center)
                                .padding(.top, 2)
                        }
                    } else {
                        Button {
                            pendingDraftAfterConnect = nil
                            initialConnectMode = .publicCatalog
                            showConnectSheet = true
                        } label: {
                            Text("连接")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(NomiTheme.canvas)
                                .padding(.horizontal, 30)
                                .padding(.vertical, 10)
                                .background(NomiTheme.inkPrimary, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 4)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 30)
                .padding(.horizontal, 20)
                .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .stroke(NomiTheme.hairline.opacity(0.7), lineWidth: 0.6)
                )

                VStack(alignment: .leading, spacing: 12) {
                    Text("为你推荐")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(NomiTheme.inkSecondary)
                        .padding(.leading, 6)

                    ForEach(spec.promptCards) { card in
                        recommendedCardView(card)
                    }
                }
            }
            .padding(16)
        }
        .background(NomiTheme.canvas)
        .integrationDetailHeader(title: spec.name)
        .task {
            await state.refreshMusicPlatformConfig(spec.platform)
        }
        .sheet(isPresented: $showConnectSheet) {
            MusicPlatformConnectSheet(
                state: state,
                spec: spec,
                initialMode: initialConnectMode
            ) {
                if let draft = pendingDraftAfterConnect {
                    pendingDraftAfterConnect = nil
                    state.openStreamWithDraft(draft)
                }
            }
            .presentationDetents([.fraction(0.68), .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showManageSheet) {
            MusicPlatformManageSheet(state: state, spec: spec) {
                showManageSheet = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    initialConnectMode = .cookie
                    showConnectSheet = true
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }

    private func recommendedCardView(_ card: MusicPromptCard) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                officialLogoBadge(spec.logoAsset, size: 24, cornerRadius: 6)
                Text(card.title)
                    .font(.headline.weight(.bold))
                    .foregroundStyle(NomiTheme.inkPrimary)
            }

            Text(card.description)
                .font(.subheadline)
                .foregroundStyle(NomiTheme.inkSecondary)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                if config.isConnected && config.isEnabled {
                    state.openStreamWithDraft(card.draftPrompt)
                } else if config.isConnected && !config.isEnabled {
                    showManageSheet = true
                } else {
                    pendingDraftAfterConnect = card.draftPrompt
                    initialConnectMode = .publicCatalog
                    showConnectSheet = true
                }
            } label: {
                Text("试试看")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(NomiTheme.canvas)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 9)
                    .background(NomiTheme.inkPrimary, in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(NomiTheme.hairline.opacity(0.7), lineWidth: 0.6)
        )
    }
}

private struct MusicPlatformConnectSheet: View {
    @Bindable var state: NomiAppState
    let spec: MusicIntegrationSpec
    let initialMode: MusicConnectMode
    var onConnected: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var mode: MusicConnectMode = .publicCatalog
    @State private var cookieInput: String = ""
    @State private var isCookieVisible: Bool = false
    @State private var isVerifying: Bool = false
    @State private var errorMessage: String?

    private var canSubmit: Bool {
        if isVerifying { return false }
        switch mode {
        case .publicCatalog:
            return true
        case .cookie:
            return !cookieInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private var submitTitle: String {
        if isVerifying { return "正在验证..." }
        return mode == .publicCatalog ? "连接公开曲库" : "验证并保存 Cookie"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                ZStack {
                    HStack(spacing: 8) {
                        officialLogoBadge(spec.logoAsset, size: 24, cornerRadius: 6)
                        Text(spec.name)
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(NomiTheme.inkPrimary)
                    }

                    HStack {
                        Spacer()
                        IntegrationSheetCloseButton { dismiss() }
                    }
                }
                .padding(.top, 14)

                Picker("连接方式", selection: $mode) {
                    ForEach(MusicConnectMode.allCases) { item in
                        Text(item.rawValue).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: mode) { _, _ in
                    errorMessage = nil
                }

                if mode == .publicCatalog {
                    VStack(alignment: .leading, spacing: 16) {
                        infoRow(
                            icon: "music.quarternote.3",
                            title: "免登录即刻可用",
                            desc: "支持关键词搜歌、查专辑与歌单、读取同步 LRC 歌词及播放公开曲目。"
                        )
                        infoRow(
                            icon: "key",
                            title: "VIP 曲目按需补充 Cookie",
                            desc: "会员专属曲目受平台版权保护；连接后可随时补充个人 Cookie 解锁高音质与 VIP 曲库。"
                        )
                        infoRow(
                            icon: "checkmark.shield",
                            title: "按连接状态严格调用",
                            desc: "Nomi 仅在你已连接并开启该平台时才会检索其曲库。"
                        )
                    }
                    .padding(.top, 4)
                } else {
                    VStack(alignment: .leading, spacing: 14) {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(Array(spec.cookieSteps.enumerated()), id: \.offset) { idx, line in
                                Text("\(idx + 1). \(line)")
                            }
                        }
                        .font(.subheadline)
                        .foregroundStyle(NomiTheme.inkSecondary)

                        if let url = URL(string: spec.webURL) {
                            Button {
                                openURL(url)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "arrow.up.right.square")
                                    Text("打开\(spec.name)网页版")
                                }
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(Color(red: 0.16, green: 0.48, blue: 0.96))
                            }
                            .buttonStyle(.plain)
                        }

                        HStack(spacing: 10) {
                            Group {
                                if isCookieVisible {
                                    TextField(spec.cookiePlaceholder, text: $cookieInput)
                                } else {
                                    SecureField(spec.cookiePlaceholder, text: $cookieInput)
                                }
                            }
                            .textFieldStyle(.plain)
                            .font(.body)
                            .foregroundStyle(NomiTheme.inkPrimary)
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            #endif

                            Button {
                                isCookieVisible.toggle()
                            } label: {
                                Image(systemName: isCookieVisible ? "eye" : "eye.slash")
                                    .font(.subheadline)
                                    .foregroundStyle(NomiTheme.inkSecondary)
                                    .frame(width: 28, height: 28)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(isCookieVisible ? "隐藏 Cookie" : "显示 Cookie")
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 13)
                        .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(NomiTheme.hairline, lineWidth: 0.8)
                        )
                    }
                }

                if let errorMessage {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(NomiTheme.accent)
                            .padding(.top, 2)
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(NomiTheme.accent)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(NomiTheme.accentSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 16)
        }
        .background(NomiTheme.canvas)
        .safeAreaInset(edge: .bottom) {
            Button {
                Task { await submitConnect() }
            } label: {
                HStack(spacing: 8) {
                    if isVerifying {
                        ProgressView()
                            .controlSize(.small)
                            .tint(NomiTheme.canvas)
                    }
                    Text(submitTitle)
                        .font(.headline)
                }
                .foregroundStyle(canSubmit ? NomiTheme.canvas : NomiTheme.inkSecondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 15)
                .background(
                    canSubmit ? NomiTheme.inkPrimary : NomiTheme.hairline.opacity(0.8),
                    in: Capsule()
                )
            }
            .buttonStyle(.plain)
            .disabled(!canSubmit)
            .padding(.horizontal, 24)
            .padding(.top, 8)
            .padding(.bottom, 16)
            .background(NomiTheme.canvas)
        }
        .onAppear {
            mode = initialMode
        }
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 480)
        #endif
    }

    private func infoRow(icon: String, title: String, desc: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.body.weight(.medium))
                .foregroundStyle(NomiTheme.inkPrimary)
                .frame(width: 24, height: 24)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                Text(desc)
                    .font(.footnote)
                    .foregroundStyle(NomiTheme.inkSecondary)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func submitConnect() async {
        let cookieToSend = mode == .publicCatalog
            ? ""
            : cookieInput.trimmingCharacters(in: .whitespacesAndNewlines)

        isVerifying = true
        errorMessage = nil
        defer { isVerifying = false }

        let result = await state.connectMusicPlatform(spec.platform, cookie: cookieToSend)
        if result.ok {
            dismiss()
            onConnected?()
        } else {
            errorMessage = result.message
        }
    }
}

private struct MusicPlatformManageSheet: View {
    @Bindable var state: NomiAppState
    let spec: MusicIntegrationSpec
    let onEditCookie: () -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var isTesting: Bool = false
    @State private var testFeedback: String?
    @State private var testIsError: Bool = false
    @State private var showTools: Bool = false
    @State private var showDisconnectConfirm: Bool = false

    private var config: MusicPlatformConfig {
        state.musicConfig(for: spec.platform)
    }

    private var statusSummary: String {
        if !config.isEnabled {
            return "已暂停"
        }
        return config.hasCookie ? "已开启 · Cookie 已加密保存" : "已开启 · 公开曲库"
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Text("管理\(spec.name)")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)

                HStack {
                    Spacer()
                    IntegrationSheetCloseButton { dismiss() }
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 14)

            ScrollView {
                VStack(spacing: 14) {
                    VStack(spacing: 0) {
                        HStack(spacing: 14) {
                            officialLogoBadge(spec.logoAsset, size: 44, cornerRadius: 12)

                            VStack(alignment: .leading, spacing: 4) {
                                Text(spec.name)
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(NomiTheme.inkPrimary)

                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(config.isEnabled ? Color.green : Color.orange)
                                        .frame(width: 7, height: 7)
                                    Text(statusSummary)
                                        .font(.caption)
                                        .foregroundStyle(NomiTheme.inkSecondary)
                                }
                            }

                            Spacer()

                            Toggle("", isOn: Binding(
                                get: { config.isEnabled },
                                set: { newValue in
                                    Task { await state.setMusicPlatformEnabled(spec.platform, enabled: newValue) }
                                }
                            ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .tint(NomiTheme.accent)
                        }
                        .padding(16)

                        if let testFeedback {
                            Divider()
                                .overlay(NomiTheme.hairline.opacity(0.7))
                                .padding(.horizontal, 16)

                            HStack(spacing: 8) {
                                Image(systemName: testIsError ? "exclamationmark.circle.fill" : "checkmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(testIsError ? NomiTheme.accent : Color.green)
                                Text(testFeedback)
                                    .font(.caption)
                                    .foregroundStyle(testIsError ? NomiTheme.accent : NomiTheme.inkSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 11)
                        }
                    }
                    .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(NomiTheme.hairline.opacity(0.75), lineWidth: 0.7)
                    )

                    if config.toolCount > 0 {
                        VStack(spacing: 0) {
                            Button {
                                withAnimation(.easeInOut(duration: 0.2)) {
                                    showTools.toggle()
                                }
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "square.grid.2x2")
                                        .font(.subheadline)
                                        .foregroundStyle(NomiTheme.inkSecondary)
                                        .frame(width: 20)

                                    Text("可用能力")
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(NomiTheme.inkPrimary)

                                    Spacer()

                                    Text("\(config.toolCount) 项")
                                        .font(.caption)
                                        .foregroundStyle(NomiTheme.inkSecondary)

                                    Image(systemName: showTools ? "chevron.up" : "chevron.down")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(NomiTheme.inkSecondary)
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 14)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if showTools {
                                Divider()
                                    .overlay(NomiTheme.hairline.opacity(0.7))
                                    .padding(.horizontal, 16)

                                LazyVGrid(
                                    columns: [GridItem(.adaptive(minimum: 100), spacing: 8)],
                                    alignment: .leading,
                                    spacing: 8
                                ) {
                                    ForEach(config.toolNames, id: \.self) { tool in
                                        Text(Self.displayName(for: tool))
                                            .font(.caption)
                                            .foregroundStyle(NomiTheme.inkSecondary)
                                            .lineLimit(1)
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 6)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .background(
                                                NomiTheme.elevated,
                                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            )
                                    }
                                }
                                .padding(14)
                            }
                        }
                        .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .stroke(NomiTheme.hairline.opacity(0.75), lineWidth: 0.7)
                        )
                    }

                    VStack(spacing: 0) {
                        actionRow(
                            icon: "arrow.clockwise",
                            title: isTesting ? "正在测试连接..." : "测试连接",
                            trailing: isTesting ? .spinner : .chevron,
                            isDisabled: isTesting
                        ) {
                            Task { await runTest() }
                        }

                        Divider()
                            .overlay(NomiTheme.hairline.opacity(0.7))
                            .padding(.leading, 48)

                        actionRow(
                            icon: "key",
                            title: config.hasCookie ? "更新 Cookie" : "配置 Cookie",
                            trailing: .chevron
                        ) {
                            onEditCookie()
                        }

                        if config.hasCookie {
                            Divider()
                                .overlay(NomiTheme.hairline.opacity(0.7))
                                .padding(.leading, 48)

                            actionRow(
                                icon: "eraser",
                                title: "清除 Cookie（切回公开曲库）",
                                trailing: .chevron
                            ) {
                                Task { await state.clearMusicPlatformCookie(spec.platform) }
                            }
                        }
                    }
                    .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(NomiTheme.hairline.opacity(0.75), lineWidth: 0.7)
                    )

                    Button {
                        showDisconnectConfirm = true
                    } label: {
                        Text("断开连接")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.red)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(
                                Color.red.opacity(0.10),
                                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .stroke(Color.red.opacity(0.22), lineWidth: 0.7)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 4)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 24)
            }
        }
        .background(NomiTheme.canvas)
        .confirmationDialog(
            "断开\(spec.name)连接？",
            isPresented: $showDisconnectConfirm,
            titleVisibility: .visible
        ) {
            Button("断开连接", role: .destructive) {
                Task {
                    await state.deleteMusicPlatformConfig(spec.platform)
                    dismiss()
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(config.hasCookie ? "将断开连接并清除服务器上加密保存的 Cookie。" : "断开后 Nomi 将不再检索该平台曲库。")
        }
        #if os(macOS)
        .frame(width: 420)
        .frame(minHeight: 400, maxHeight: 560)
        #endif
    }

    private enum ActionRowTrailing {
        case chevron
        case spinner
    }

    private func actionRow(
        icon: String,
        title: String,
        trailing: ActionRowTrailing,
        isDisabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.subheadline)
                    .foregroundStyle(NomiTheme.inkSecondary)
                    .frame(width: 20)

                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(NomiTheme.inkPrimary)

                Spacer()

                switch trailing {
                case .chevron:
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(NomiTheme.inkSecondary.opacity(0.7))
                case .spinner:
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
    }

    private static func displayName(for tool: String) -> String {
        switch tool {
        case "search": return "关键词搜歌"
        case "song": return "单曲详情"
        case "album": return "专辑曲目"
        case "artist": return "歌手热歌"
        case "playlist": return "歌单曲目"
        case "lyric": return "同步歌词"
        case "url": return "播放直链"
        case "pic": return "专辑封面"
        default: return tool
        }
    }

    private func runTest() async {
        isTesting = true
        testFeedback = nil
        defer { isTesting = false }
        let res = await state.testMusicPlatformConnection(spec.platform)
        testIsError = !res.ok
        testFeedback = res.message
    }
}

// MARK: - SF Express Integration

private func sfExpressBadge(size: CGFloat, cornerRadius: CGFloat) -> some View {
    officialLogoBadge("LogoSFExpress", size: size, cornerRadius: cornerRadius)
}

private struct SFExpressPromptCard: Identifiable {
    let id: String
    let title: String
    let description: String
    let draftPrompt: String

    static let presets: [SFExpressPromptCard] = [
        SFExpressPromptCard(
            id: "routes",
            title: "查询物流轨迹",
            description: "输入顺丰运单号查看最新中转、派送节点，并自动加入追踪列表。",
            draftPrompt: "帮我查一下顺丰单号 SF 的最新物流进度。"
        ),
        SFExpressPromptCard(
            id: "promise",
            title: "查询预计派送时间",
            description: "获取顺丰系统承诺的预计派送时段，安排收件时间。",
            draftPrompt: "帮我查一下顺丰单号 SF 预计什么时候派送。"
        ),
        SFExpressPromptCard(
            id: "freight",
            title: "估算运费与时效",
            description: "对比顺丰特快、标快等不同产品的预估价格与送达时间。",
            draftPrompt: "帮我算一下从深圳寄 2kg 包裹到北京，顺丰特快和标快分别多少钱、几天能到。"
        ),
        SFExpressPromptCard(
            id: "tracked",
            title: "刷新在途快递",
            description: "批量刷新已记录的未签收顺丰包裹，一次掌握全部最新状态。",
            draftPrompt: "帮我刷新一下我最近追踪的所有顺丰快递状态。"
        ),
    ]
}

private struct SFExpressIntegrationDetailView: View {
    @Bindable var state: NomiAppState
    @State private var showConnectSheet: Bool = false
    @State private var connectInitialEnv: SFExpressEnvironment = .production
    @State private var showManageSheet: Bool = false
    @State private var isRefreshingParcels: Bool = false
    @State private var pendingDraftAfterConnect: String?

    private var config: SFExpressConfig {
        state.sfExpressConfig
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Hero Card
                VStack(spacing: 14) {
                    sfExpressBadge(size: 64, cornerRadius: 16)

                    VStack(spacing: 6) {
                        Text("顺丰速运")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(NomiTheme.inkPrimary)

                        Text("查物流轨迹、预计派送与运费时效")
                            .font(.subheadline)
                            .foregroundStyle(NomiTheme.inkSecondary)
                            .multilineTextAlignment(.center)
                    }

                    if config.anyConnected {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(statusDotColor)
                                .frame(width: 7, height: 7)
                            Text(connectedBadgeText)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(NomiTheme.inkSecondary)
                        }

                        Picker("当前环境", selection: Binding(
                            get: { config.environment },
                            set: { newEnv in
                                Task { await state.updateSFExpressEnvironment(newEnv) }
                            }
                        )) {
                            ForEach(SFExpressEnvironment.allCases) { env in
                                let ready = config.profile(for: env).isConnected
                                Text(ready ? env.displayName : "\(env.displayName) · 未配置")
                                    .tag(env)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .frame(maxWidth: 280)

                        HStack(spacing: 10) {
                            Button {
                                showManageSheet = true
                            } label: {
                                Text("管理连接")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(NomiTheme.inkPrimary)
                                    .padding(.horizontal, 22)
                                    .padding(.vertical, 10)
                                    .background(NomiTheme.hairline.opacity(0.75), in: Capsule())
                            }
                            .buttonStyle(.plain)

                            Button {
                                connectInitialEnv = config.environment
                                showConnectSheet = true
                            } label: {
                                Text(config.isConnected ? "编辑配置" : "配置\(config.environment.displayName)")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(NomiTheme.canvas)
                                    .padding(.horizontal, 20)
                                    .padding(.vertical, 10)
                                    .background(NomiTheme.inkPrimary, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.top, 2)

                        if !config.lastError.isEmpty {
                            Text(config.lastError)
                                .font(.caption)
                                .foregroundStyle(NomiTheme.accent)
                                .multilineTextAlignment(.center)
                                .padding(.top, 2)
                        }
                    } else {
                        Button {
                            pendingDraftAfterConnect = nil
                            connectInitialEnv = config.environment
                            showConnectSheet = true
                        } label: {
                            Text("连接")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(NomiTheme.canvas)
                                .padding(.horizontal, 30)
                                .padding(.vertical, 10)
                                .background(NomiTheme.inkPrimary, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 4)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 30)
                .padding(.horizontal, 20)
                .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .stroke(NomiTheme.hairline.opacity(0.7), lineWidth: 0.6)
                )

                // Tracked Parcels Section
                if config.anyConnected && !state.sfExpressParcels.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("追踪包裹（\(state.sfExpressParcels.count)）")
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(NomiTheme.inkSecondary)
                                .padding(.leading, 6)

                            Spacer()

                            if config.isConnected {
                                Button {
                                    Task {
                                        isRefreshingParcels = true
                                        defer { isRefreshingParcels = false }
                                        _ = await state.refreshActiveSFExpressParcels()
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        if isRefreshingParcels {
                                            ProgressView().controlSize(.mini)
                                        } else {
                                            Image(systemName: "arrow.clockwise")
                                                .font(.caption.weight(.semibold))
                                        }
                                        Text("刷新在途")
                                            .font(.caption.weight(.semibold))
                                    }
                                    .foregroundStyle(NomiTheme.inkPrimary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(NomiTheme.hairline.opacity(0.6), in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .disabled(isRefreshingParcels)
                            }
                        }

                        VStack(spacing: 10) {
                            ForEach(state.sfExpressParcels) { parcel in
                                trackedParcelRow(parcel)
                            }
                        }
                    }
                }

                // "为你推荐" Prompt Cards Section
                VStack(alignment: .leading, spacing: 12) {
                    Text("为你推荐")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(NomiTheme.inkSecondary)
                        .padding(.leading, 6)

                    ForEach(SFExpressPromptCard.presets) { card in
                        recommendedCardView(card)
                    }
                }
            }
            .padding(16)
        }
        .background(NomiTheme.canvas)
        .integrationDetailHeader(title: "顺丰速运")
        .task {
            await state.refreshSFExpressConfig()
            if state.sfExpressConfig.anyConnected {
                await state.refreshSFExpressParcelList()
            }
        }
        .sheet(isPresented: $showConnectSheet) {
            SFExpressConnectSheet(state: state, initialEnvironment: connectInitialEnv) {
                if let draft = pendingDraftAfterConnect {
                    pendingDraftAfterConnect = nil
                    state.openStreamWithDraft(draft)
                }
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showManageSheet) {
            SFExpressManageSheet(state: state) { targetEnv in
                showManageSheet = false
                connectInitialEnv = targetEnv
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    showConnectSheet = true
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }

    private var statusDotColor: Color {
        if !config.isConnected { return .orange }
        return config.isEnabled ? .green : .orange
    }

    private var connectedBadgeText: String {
        if !config.isConnected {
            return "\(config.environment.displayName) · 未配置"
        }
        if !config.isEnabled {
            return "\(config.environment.displayName) · 已暂停"
        }
        return "\(config.environment.displayName) · 已连接"
    }

    private func parcelStatusColor(_ parcel: SFExpressParcel) -> Color {
        if parcel.isDelivered { return .green }
        if parcel.statusText == "派送中" || parcel.statusText == "待取件" { return .orange }
        return NomiTheme.accent
    }

    private func trackedParcelRow(_ parcel: SFExpressParcel) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(parcel.label.isEmpty ? parcel.waybillNo : parcel.label)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(NomiTheme.inkPrimary)
                    if !parcel.label.isEmpty {
                        Text(parcel.waybillNo)
                            .font(.caption.monospaced())
                            .foregroundStyle(NomiTheme.inkSecondary)
                    }
                }

                Spacer()

                Text(parcel.statusText)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(parcelStatusColor(parcel))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(parcelStatusColor(parcel).opacity(0.14), in: Capsule())

                Button {
                    Task { await state.deleteSFExpressParcel(waybillNo: parcel.waybillNo) }
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(NomiTheme.inkSecondary)
                        .frame(width: 24, height: 24)
                        .background(NomiTheme.hairline.opacity(0.5), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("移除追踪 \(parcel.waybillNo)")
            }

            if !parcel.lastRemark.isEmpty {
                Text(parcel.lastRemark)
                    .font(.caption)
                    .foregroundStyle(NomiTheme.inkSecondary)
                    .lineLimit(2)
            }

            HStack(spacing: 12) {
                if !parcel.lastAcceptTime.isEmpty {
                    Text(parcel.lastAcceptTime)
                        .font(.caption2)
                        .foregroundStyle(NomiTheme.inkSecondary.opacity(0.85))
                }
                if !parcel.promiseTime.isEmpty && !parcel.isDelivered {
                    Text("预计派送 \(parcel.promiseTime)")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(NomiTheme.accent)
                }
                Spacer()
                Button {
                    state.openStreamWithDraft("帮我查一下顺丰单号 \(parcel.waybillNo) 的最新物流和预计派送时间。")
                } label: {
                    Text("追问")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(NomiTheme.inkPrimary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(NomiTheme.hairline.opacity(0.7), lineWidth: 0.6)
        )
    }

    private func recommendedCardView(_ card: SFExpressPromptCard) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                sfExpressBadge(size: 22, cornerRadius: 6)
                Text("顺丰速运")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(NomiTheme.inkSecondary)
            }

            Text(card.title)
                .font(.headline.weight(.bold))
                .foregroundStyle(NomiTheme.inkPrimary)

            Text(card.description)
                .font(.subheadline)
                .foregroundStyle(NomiTheme.inkSecondary)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                if config.isConnected && config.isEnabled {
                    state.openStreamWithDraft(card.draftPrompt)
                } else if config.isConnected && !config.isEnabled {
                    showManageSheet = true
                } else {
                    pendingDraftAfterConnect = card.draftPrompt
                    connectInitialEnv = config.environment
                    showConnectSheet = true
                }
            } label: {
                Text("试试看")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(NomiTheme.canvas)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 9)
                    .background(NomiTheme.inkPrimary, in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(NomiTheme.hairline.opacity(0.7), lineWidth: 0.6)
        )
    }
}

private struct SFExpressEnvDraft: Equatable {
    var partnerId: String = ""
    var checkWord: String = ""
    var defaultCheckPhone: String = ""
    var monthlyCard: String = ""
}

private struct SFExpressConnectSheet: View {
    @Bindable var state: NomiAppState
    let initialEnvironment: SFExpressEnvironment
    var onConnected: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    @State private var environment: SFExpressEnvironment = .production
    @State private var drafts: [SFExpressEnvironment: SFExpressEnvDraft] = [:]
    @State private var isSecretVisible: Bool = false
    @State private var isSubmitting: Bool = false
    @State private var isTesting: Bool = false
    @State private var feedbackMessage: String?
    @State private var feedbackIsError: Bool = false

    private var activeSavedProfile: SFExpressEnvProfile {
        state.sfExpressConfig.profile(for: environment)
    }

    private var currentDraft: SFExpressEnvDraft {
        drafts[environment] ?? SFExpressEnvDraft()
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<SFExpressEnvDraft, Value>) -> Binding<Value> {
        Binding(
            get: { (drafts[environment] ?? SFExpressEnvDraft())[keyPath: keyPath] },
            set: { newValue in
                var draft = drafts[environment] ?? SFExpressEnvDraft()
                draft[keyPath: keyPath] = newValue
                drafts[environment] = draft
            }
        )
    }

    private var canSubmit: Bool {
        let hasPartner = !currentDraft.partnerId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasWord = !currentDraft.checkWord.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || activeSavedProfile.isConnected
        return hasPartner && hasWord && !isSubmitting && !isTesting
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // Header
                HStack(alignment: .center) {
                    IntegrationSheetCloseButton { dismiss() }

                    Spacer()

                    if let url = URL(string: state.sfExpressConfig.consoleURL) {
                        Button {
                            openURL(url)
                        } label: {
                            HStack(spacing: 4) {
                                Text("丰桥控制台")
                                    .font(.caption.weight(.semibold))
                                Image(systemName: "arrow.up.right")
                                    .font(.caption2.weight(.semibold))
                            }
                            .foregroundStyle(NomiTheme.inkPrimary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(NomiTheme.elevated, in: Capsule())
                            .overlay(Capsule().stroke(NomiTheme.hairline.opacity(0.6), lineWidth: 0.6))
                        }
                        .buttonStyle(.plain)
                    }
                }

                HStack(spacing: 12) {
                    sfExpressBadge(size: 44, cornerRadius: 12)
                    Text(activeSavedProfile.isConnected ? "编辑顺丰\(environment.displayName)" : "配置顺丰\(environment.displayName)")
                        .font(.title3.weight(.bold))
                        .foregroundStyle(NomiTheme.inkPrimary)
                }

                // Environment Picker (production & sandbox stored separately)
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("接口环境")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(NomiTheme.inkSecondary)

                        Spacer()

                        Text(activeSavedProfile.isConnected ? "已保存" : "未配置")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(activeSavedProfile.isConnected ? Color.green : NomiTheme.inkSecondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(
                                (activeSavedProfile.isConnected ? Color.green : NomiTheme.hairline).opacity(0.16),
                                in: Capsule()
                            )
                    }

                    Picker("接口环境", selection: $environment) {
                        ForEach(SFExpressEnvironment.allCases) { env in
                            let saved = state.sfExpressConfig.profile(for: env).isConnected
                            Text(saved ? "\(env.displayName) · 已保存" : env.displayName).tag(env)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .onChange(of: environment) { _, _ in
                        feedbackMessage = nil
                    }
                }

                // Required Credentials
                VStack(alignment: .leading, spacing: 14) {
                    fieldGroup(label: "顾客编码（Partner ID）") {
                        TextField("例如 YXKJ_TEST", text: binding(\.partnerId))
                            .textFieldStyle(.plain)
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            #endif
                    }

                    fieldGroup(label: "校验码（CheckWord）") {
                        HStack(spacing: 8) {
                            Group {
                                if isSecretVisible {
                                    TextField(
                                        activeSavedProfile.isConnected ? "留空保持该环境当前校验码" : "输入开放平台 CheckWord",
                                        text: binding(\.checkWord)
                                    )
                                } else {
                                    SecureField(
                                        activeSavedProfile.isConnected ? "留空保持该环境当前校验码" : "输入开放平台 CheckWord",
                                        text: binding(\.checkWord)
                                    )
                                }
                            }
                            .textFieldStyle(.plain)
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            #endif

                            Button {
                                isSecretVisible.toggle()
                            } label: {
                                Image(systemName: isSecretVisible ? "eye.slash" : "eye")
                                    .font(.caption)
                                    .foregroundStyle(NomiTheme.inkSecondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(isSecretVisible ? "隐藏校验码" : "显示校验码")
                        }
                    }
                }

                // Optional Defaults
                VStack(alignment: .leading, spacing: 14) {
                    fieldGroup(label: "默认手机号（选填，多个逗号分隔）") {
                        TextField("例如 13800138000", text: binding(\.defaultCheckPhone))
                            .textFieldStyle(.plain)
                            #if os(iOS)
                            .keyboardType(.numbersAndPunctuation)
                            .autocorrectionDisabled()
                            #endif
                    }

                    fieldGroup(label: "月结卡号（选填）") {
                        TextField(
                            activeSavedProfile.hasMonthlyCard
                                ? "已配置 \(activeSavedProfile.monthlyCardMasked)，重新填写将覆盖"
                                : "无月结卡号可留空",
                            text: binding(\.monthlyCard)
                        )
                        .textFieldStyle(.plain)
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        #endif
                    }
                }

                if let feedbackMessage {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: feedbackIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(feedbackIsError ? NomiTheme.accent : Color.green)
                            .padding(.top, 2)
                        Text(feedbackMessage)
                            .font(.caption)
                            .foregroundStyle(feedbackIsError ? NomiTheme.accent : Color.green)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        (feedbackIsError ? NomiTheme.accent : Color.green).opacity(0.1),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
                }
            }
            .padding(20)
        }
        .background(NomiTheme.canvas)
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 10) {
                Button {
                    Task { await runTest() }
                } label: {
                    HStack(spacing: 6) {
                        if isTesting {
                            ProgressView().controlSize(.small)
                        }
                        Text("测试连接")
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(NomiTheme.inkPrimary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(NomiTheme.hairline.opacity(0.7), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!canSubmit)

                Button {
                    Task { await submitConnect() }
                } label: {
                    HStack(spacing: 6) {
                        if isSubmitting {
                            ProgressView().controlSize(.small)
                                .tint(NomiTheme.canvas)
                        }
                        Text("保存\(environment.displayName)")
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(NomiTheme.canvas)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(
                        canSubmit ? NomiTheme.inkPrimary : NomiTheme.inkSecondary.opacity(0.35),
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
                .disabled(!canSubmit)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .background(NomiTheme.canvas.opacity(0.96))
        }
        .onAppear {
            environment = initialEnvironment
            var loaded: [SFExpressEnvironment: SFExpressEnvDraft] = [:]
            for env in SFExpressEnvironment.allCases {
                let p = state.sfExpressConfig.profile(for: env)
                loaded[env] = SFExpressEnvDraft(
                    partnerId: p.partnerId,
                    checkWord: "",
                    defaultCheckPhone: p.defaultCheckPhone,
                    monthlyCard: ""
                )
            }
            drafts = loaded
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 540)
        #endif
    }

    private func fieldGroup<Content: View>(label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(NomiTheme.inkSecondary)

            content()
                .font(.body)
                .foregroundStyle(NomiTheme.inkPrimary)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(NomiTheme.hairline.opacity(0.8), lineWidth: 0.7)
                )
        }
    }

    private func runTest() async {
        isTesting = true
        feedbackMessage = nil
        defer { isTesting = false }
        let draft = currentDraft
        let res = await state.testSFExpressConnection(
            partnerId: draft.partnerId.trimmingCharacters(in: .whitespacesAndNewlines),
            checkWord: draft.checkWord.trimmingCharacters(in: .whitespacesAndNewlines),
            environment: environment
        )
        feedbackIsError = !res.ok
        feedbackMessage = res.message
    }

    private func submitConnect() async {
        isSubmitting = true
        feedbackMessage = nil
        defer { isSubmitting = false }
        let draft = currentDraft
        let res = await state.connectSFExpress(
            partnerId: draft.partnerId.trimmingCharacters(in: .whitespacesAndNewlines),
            checkWord: draft.checkWord.trimmingCharacters(in: .whitespacesAndNewlines),
            environment: environment,
            defaultCheckPhone: draft.defaultCheckPhone.trimmingCharacters(in: .whitespacesAndNewlines),
            monthlyCard: draft.monthlyCard.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        if res.ok {
            dismiss()
            onConnected?()
        } else {
            feedbackIsError = true
            feedbackMessage = res.message
        }
    }
}

private struct SFExpressManageSheet: View {
    @Bindable var state: NomiAppState
    var onEditConfig: (SFExpressEnvironment) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var isTesting: Bool = false
    @State private var testFeedback: String?
    @State private var testIsError: Bool = false
    @State private var showDisconnectConfirm: Bool = false

    private var config: SFExpressConfig {
        state.sfExpressConfig
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 12) {
                        sfExpressBadge(size: 40, cornerRadius: 10)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("顺丰速运")
                                .font(.headline)
                            Text(config.partnerId.isEmpty ? "\(config.environment.displayName)未配置" : config.partnerId)
                                .font(.caption.monospaced())
                                .foregroundStyle(NomiTheme.inkSecondary)
                        }
                        Spacer()
                        Text(config.isConnected ? (config.isEnabled ? "已开启" : "已暂停") : "未配置")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(config.isConnected && config.isEnabled ? Color.green : Color.orange)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(
                                (config.isConnected && config.isEnabled ? Color.green : Color.orange).opacity(0.14),
                                in: Capsule()
                            )
                    }
                    .padding(.vertical, 4)

                    Toggle("在对话中启用顺丰速运", isOn: Binding(
                        get: { config.isEnabled },
                        set: { newValue in
                            Task { await state.setSFExpressEnabled(newValue) }
                        }
                    ))
                    .tint(NomiTheme.accent)
                    .disabled(!config.isConnected)

                    Picker("当前环境", selection: Binding(
                        get: { config.environment },
                        set: { newEnv in
                            testFeedback = nil
                            Task { await state.updateSFExpressEnvironment(newEnv) }
                        }
                    )) {
                        ForEach(SFExpressEnvironment.allCases) { env in
                            let ready = config.profile(for: env).isConnected
                            Text(ready ? "\(env.displayName)（已配置）" : "\(env.displayName)（未配置）").tag(env)
                        }
                    }
                }

                Section("\(config.environment.displayName)配置") {
                    LabeledContent("顾客编码", value: config.partnerId.isEmpty ? "未配置" : config.partnerId)
                    LabeledContent("默认手机号", value: config.defaultCheckPhone.isEmpty ? "未设置" : config.defaultCheckPhone)
                    LabeledContent("月结卡号", value: config.hasMonthlyCard ? config.monthlyCardMasked : "未设置")
                    LabeledContent("追踪包裹", value: "\(config.trackedParcelCount) 件（在途 \(config.activeParcelCount)）")
                }

                if let testFeedback {
                    Section {
                        Text(testFeedback)
                            .font(.caption)
                            .foregroundStyle(testIsError ? NomiTheme.accent : Color.green)
                    }
                }

                Section {
                    if config.isConnected {
                        Button {
                            Task { await runTest() }
                        } label: {
                            HStack {
                                Spacer()
                                if isTesting {
                                    ProgressView().controlSize(.small)
                                    Text("正在测试连接...")
                                } else {
                                    Text("测试\(config.environment.displayName)连接")
                                }
                                Spacer()
                            }
                        }
                        .disabled(isTesting)
                    }

                    Button {
                        onEditConfig(config.environment)
                    } label: {
                        HStack {
                            Spacer()
                            Text(config.isConnected ? "编辑\(config.environment.displayName)配置" : "配置\(config.environment.displayName)")
                            Spacer()
                        }
                    }

                    Button(role: .destructive) {
                        showDisconnectConfirm = true
                    } label: {
                        HStack {
                            Spacer()
                            Text("断开连接")
                            Spacer()
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("管理顺丰速运")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .confirmationDialog(
                "确认断开顺丰速运连接？",
                isPresented: $showDisconnectConfirm,
                titleVisibility: .visible
            ) {
                if config.connectedEnvironmentCount > 1 && config.isConnected {
                    Button("仅断开\(config.environment.displayName)", role: .destructive) {
                        Task {
                            await state.deleteSFExpressConfig(environment: config.environment)
                        }
                    }
                    Button("断开全部环境", role: .destructive) {
                        Task {
                            await state.deleteSFExpressConfig(environment: nil)
                            dismiss()
                        }
                    }
                } else {
                    Button("断开连接", role: .destructive) {
                        Task {
                            await state.deleteSFExpressConfig(environment: nil)
                            dismiss()
                        }
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("断开后将立即删除对应环境已加密保存的校验码与月结卡号。")
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 480)
        #endif
    }

    private func runTest() async {
        isTesting = true
        testFeedback = nil
        defer { isTesting = false }
        let res = await state.testSFExpressConnection(environment: config.environment)
        testIsError = !res.ok
        testFeedback = res.message
    }
}
