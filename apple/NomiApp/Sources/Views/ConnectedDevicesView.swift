import SwiftUI
import NomiCore
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

// MARK: - 连接设备列表页

struct ConnectedDevicesView: View {
    @Bindable var state: NomiAppState
    var isMacSettingsPane: Bool = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.macRightPaneTopInset) private var macRightPaneTopInset

    @State private var confirmLogoutDevice: ConnectedDevice?
    @State private var confirmRemoveDevice: ConnectedDevice?

    private var isEmbeddedInMacRightPane: Bool {
        macRightPaneTopInset > 0 && !isMacSettingsPane
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if isMacSettingsPane {
                    Text("连接设备")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(NomiTheme.inkPrimary)
                        .padding(.bottom, 6)
                } else if isEmbeddedInMacRightPane {
                    HStack(spacing: 10) {
                        MacRightPaneBackButton()
                        Text("连接设备")
                            .font(.system(size: 24, weight: .bold))
                            .foregroundStyle(NomiTheme.inkPrimary)
                        Spacer()
                    }
                    .padding(.bottom, 4)
                }

                HStack {
                    Text("已连接的设备")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(NomiTheme.inkSecondary)
                    Spacer()
                    if state.isLoadingDevices && !state.connectedDevices.isEmpty {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
                .padding(.horizontal, 2)

                if state.connectedDevices.isEmpty {
                    emptyDevicesCard
                } else {
                    VStack(spacing: 12) {
                        ForEach(state.connectedDevices) { device in
                            deviceCard(device)
                        }
                    }
                }
            }
            .padding(.horizontal, isMacSettingsPane ? 28 : 16)
            .padding(.top, isMacSettingsPane ? 22 : (isEmbeddedInMacRightPane ? 8 + macRightPaneTopInset : 16))
            .padding(.bottom, 28)
        }
        .background(isMacSettingsPane ? macSettingsCanvasColor : NomiTheme.canvas)
        .navigationTitle((isMacSettingsPane || isEmbeddedInMacRightPane) ? "" : "连接设备")
        .navigationBarBackButtonHidden(isEmbeddedInMacRightPane)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .refreshable {
            await state.refreshConnectedDevices(sendHeartbeatFirst: true)
        }
        .task {
            await state.refreshConnectedDevices(sendHeartbeatFirst: true)
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled else { break }
                await state.refreshConnectedDevices(sendHeartbeatFirst: true)
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                Task { await state.refreshConnectedDevices(sendHeartbeatFirst: true) }
            }
        }
        .overlay(alignment: .bottom) {
            if let toast = state.toastMessage {
                toastCapsule(toast)
                    .padding(.bottom, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .confirmationDialog(
            "退出该设备登录？",
            isPresented: Binding(
                get: { confirmLogoutDevice != nil },
                set: { if !$0 { confirmLogoutDevice = nil } }
            ),
            titleVisibility: .visible,
            presenting: confirmLogoutDevice
        ) { device in
            Button("退出该设备登录", role: .destructive) {
                Task { await state.logoutRemoteDevice(device) }
            }
            Button("取消", role: .cancel) {}
        } message: { device in
            Text("将立即使「\(device.detailTitle)」的登录凭据失效，该设备将变为离线状态。")
        }
        .confirmationDialog(
            "移除设备「\(confirmRemoveDevice?.detailTitle ?? "")」？",
            isPresented: Binding(
                get: { confirmRemoveDevice != nil },
                set: { if !$0 { confirmRemoveDevice = nil } }
            ),
            titleVisibility: .visible,
            presenting: confirmRemoveDevice
        ) { device in
            Button("移除设备", role: .destructive) {
                Task { await state.removeDevice(device) }
            }
            Button("取消", role: .cancel) {}
        } message: { device in
            Text("移除后将同时退出该设备上的登录状态，并从已连接设备列表中删除。")
        }
    }

    private var emptyDevicesCard: some View {
        VStack(spacing: 12) {
            if state.isLoadingDevices {
                ProgressView()
                    .tint(NomiTheme.accent)
                Text("正在获取已连接设备...")
                    .font(.subheadline)
                    .foregroundStyle(NomiTheme.inkSecondary)
            } else {
                Image(systemName: "laptopcomputer.and.iphone")
                    .font(.system(size: 30))
                    .foregroundStyle(NomiTheme.inkSecondary)
                Text("暂未检测到已连接设备")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(NomiTheme.inkPrimary)
                Button("重新检测") {
                    Task { await state.refreshConnectedDevices(sendHeartbeatFirst: true) }
                }
                .font(.caption.weight(.medium))
                .tint(NomiTheme.accent)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 36)
        .background(NomiTheme.elevated, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(NomiTheme.hairline, lineWidth: 0.7)
        )
    }

    private func deviceCard(_ device: ConnectedDevice) -> some View {
        HStack(spacing: 14) {
            NavigationLink {
                DeviceDetailView(state: state, deviceID: device.deviceID, fallbackDevice: device)
            } label: {
                HStack(spacing: 14) {
                    DeviceThumbnailView(deviceType: device.deviceType)

                    VStack(alignment: .leading, spacing: 5) {
                        Text(device.listTitle)
                            .font(.body.weight(.semibold))
                            .foregroundStyle(NomiTheme.inkPrimary)
                            .lineLimit(1)

                        HStack(spacing: 6) {
                            Circle()
                                .fill(device.isOnline ? Color.green : Color.gray.opacity(0.45))
                                .frame(width: 8, height: 8)
                                .shadow(
                                    color: device.isOnline ? Color.green.opacity(0.45) : .clear,
                                    radius: 3
                                )

                            Text(device.statusDisplayText)
                                .font(.caption)
                                .foregroundStyle(NomiTheme.inkSecondary)
                        }
                    }

                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if !device.isCurrent {
                Menu {
                    if device.isLoggedIn {
                        Button {
                            confirmLogoutDevice = device
                        } label: {
                            Label("退出该设备登录", systemImage: "rectangle.portrait.and.arrow.right")
                        }
                    }
                    Button(role: .destructive) {
                        confirmRemoveDevice = device
                    } label: {
                        Label("移除设备", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(NomiTheme.inkPrimary)
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .background(
            isMacSettingsPane ? macSettingsCardColor : NomiTheme.elevated,
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(
                    isMacSettingsPane ? macSettingsCardBorder : NomiTheme.hairline,
                    lineWidth: 0.7
                )
        )
    }

    private var macSettingsCanvasColor: Color {
        colorScheme == .dark
            ? Color(red: 0.086, green: 0.090, blue: 0.102)
            : Color(red: 0.969, green: 0.969, blue: 0.973)
    }

    private var macSettingsCardColor: Color {
        colorScheme == .dark
            ? Color(red: 0.137, green: 0.145, blue: 0.165)
            : Color.white
    }

    private var macSettingsCardBorder: Color {
        colorScheme == .dark ? Color.white.opacity(0.07) : Color.black.opacity(0.04)
    }

    private func toastCapsule(_ text: String) -> some View {
        Text(text)
            .font(.caption.weight(.medium))
            .foregroundStyle(NomiTheme.canvas)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(NomiTheme.inkPrimary.opacity(0.92), in: Capsule())
            .shadow(color: .black.opacity(0.15), radius: 8, y: 3)
    }
}

// MARK: - 设备系统授权详情页

struct DeviceDetailView: View {
    @Bindable var state: NomiAppState
    let deviceID: String
    let fallbackDevice: ConnectedDevice

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL

    private var device: ConnectedDevice {
        state.connectedDevices.first(where: { $0.deviceID == deviceID }) ?? fallbackDevice
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 22) {
                // Hero header
                VStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [
                                        Color(red: 0.24, green: 0.54, blue: 0.98),
                                        Color(red: 0.14, green: 0.40, blue: 0.92),
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: 68, height: 68)
                        Image(systemName: device.deviceType == .iphone ? "iphone" : "laptopcomputer")
                            .font(.system(size: 30, weight: .medium))
                            .foregroundStyle(Color.white)
                    }
                    .shadow(color: Color.blue.opacity(0.22), radius: 10, y: 4)

                    Text(device.detailTitle)
                        .font(.title2.weight(.bold))
                        .foregroundStyle(NomiTheme.inkPrimary)
                        .multilineTextAlignment(.center)

                    HStack(spacing: 6) {
                        Circle()
                            .fill(device.isOnline ? Color.green : Color.gray.opacity(0.45))
                            .frame(width: 7, height: 7)
                        Text(device.statusDisplayText)
                            .font(.subheadline)
                            .foregroundStyle(NomiTheme.inkSecondary)
                        Text("·")
                            .foregroundStyle(NomiTheme.inkSecondary)
                        Text(device.osDisplayLabel)
                            .font(.subheadline)
                            .foregroundStyle(NomiTheme.inkSecondary)
                    }
                }
                .padding(.top, 12)

                // Permissions section
                VStack(alignment: .leading, spacing: 10) {
                    Text("共享给伙伴的数据")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(NomiTheme.inkSecondary)
                        .padding(.leading, 4)

                    VStack(spacing: 0) {
                        ForEach(Array(device.permissions.enumerated()), id: \.element.id) { index, item in
                            permissionRow(item)
                            if index < device.permissions.count - 1 {
                                Divider()
                                    .padding(.leading, 68)
                            }
                        }
                    }
                    .background(NomiTheme.elevated, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .stroke(NomiTheme.hairline, lineWidth: 0.7)
                    )
                }

                // Bottom action (current device) or remote device note
                if device.isCurrent {
                    Button {
                        openSystemPermissionsSettings()
                    } label: {
                        Text("管理系统授权")
                            .font(.body.weight(.medium))
                            .foregroundStyle(NomiTheme.accent)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 16)
                            .background(NomiTheme.elevated, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .stroke(NomiTheme.hairline, lineWidth: 0.7)
                            )
                    }
                    .buttonStyle(.plain)
                } else {
                    Text("你可以随时在此远程开启或暂停该设备的数据共享；系统级权限需在「\(device.detailTitle)」的系统设置中管理。")
                        .font(.caption)
                        .foregroundStyle(NomiTheme.inkSecondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                }
            }
            .padding(16)
        }
        .background(NomiTheme.canvas)
        .integrationDetailHeader(title: device.detailTitle)
        .task {
            await state.refreshConnectedDevices(sendHeartbeatFirst: true)
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                Task { await state.refreshConnectedDevices(sendHeartbeatFirst: true) }
            }
        }
        .overlay(alignment: .bottom) {
            if let toast = state.toastMessage {
                Text(toast)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(NomiTheme.canvas)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(NomiTheme.inkPrimary.opacity(0.92), in: Capsule())
                    .shadow(color: .black.opacity(0.15), radius: 8, y: 3)
                    .padding(.bottom, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    private func permissionRow(_ item: DevicePermissionItem) -> some View {
        let busyKey = "\(device.deviceID):\(item.key.rawValue)"
        let isUpdating = state.updatingDevicePermissionKeys.contains(busyKey)

        return HStack(spacing: 14) {
            PermissionIconBadge(key: item.key)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(item.key.displayTitle)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(NomiTheme.inkPrimary)

                    systemAuthBadge(item.systemStatus)
                }

                Text(uploadSubtitle(for: item))
                    .font(.caption)
                    .foregroundStyle(NomiTheme.inkSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if isUpdating {
                ProgressView()
                    .controlSize(.small)
                    .padding(.trailing, 8)
            }

            Toggle(
                "",
                isOn: Binding(
                    get: { item.sharingEnabled },
                    set: { newValue in
                        Task {
                            await state.setDevicePermissionSharing(
                                deviceID: device.deviceID,
                                key: item.key,
                                enabled: newValue
                            )
                        }
                    }
                )
            )
            .labelsHidden()
            .toggleStyle(.switch)
            .tint(NomiTheme.accent)
            .disabled(isUpdating)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    private func systemAuthBadge(_ status: DeviceSystemAuthStatus) -> some View {
        let fg: Color
        let bg: Color
        switch status {
        case .authorized:
            fg = Color.green
            bg = Color.green.opacity(0.13)
        case .denied, .restricted:
            fg = Color.orange
            bg = Color.orange.opacity(0.14)
        case .notDetermined, .unsupported:
            fg = NomiTheme.inkSecondary
            bg = NomiTheme.surface
        }

        return Text(status.displayName)
            .font(.caption2.weight(.medium))
            .foregroundStyle(fg)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(bg, in: Capsule())
    }

    private func uploadSubtitle(for item: DevicePermissionItem) -> String {
        if let date = item.lastUploadedAt {
            return "最近上传：\(Self.uploadDateFormatter.string(from: date))"
        }
        return "最近上传：尚未上传"
    }

    private func openSystemPermissionsSettings() {
        #if canImport(UIKit)
        if let url = URL(string: UIApplication.openSettingsURLString) {
            openURL(url)
        }
        #elseif canImport(AppKit)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy") {
            NSWorkspace.shared.open(url)
        }
        #endif
    }

    private static let uploadDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM/dd HH:mm"
        f.locale = Locale(identifier: "zh_CN")
        return f
    }()
}

// MARK: - Device & Permission Visual Badges

private struct DeviceThumbnailView: View {
    let deviceType: ConnectedDeviceType

    var body: some View {
        ZStack {
            if deviceType == .iphone {
                // Sleek iPhone miniature silhouette
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color(red: 0.12, green: 0.13, blue: 0.16))
                    .frame(width: 24, height: 42)
                    .overlay(
                        RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [
                                        Color(red: 0.08, green: 0.25, blue: 0.48),
                                        Color(red: 0.16, green: 0.52, blue: 0.78),
                                        Color(red: 0.06, green: 0.14, blue: 0.28),
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .padding(2)
                    )
                    .overlay(alignment: .top) {
                        Capsule()
                            .fill(Color.black)
                            .frame(width: 8, height: 2.5)
                            .padding(.top, 3.5)
                    }
            } else {
                // Sleek MacBook miniature silhouette
                VStack(spacing: 1) {
                    RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                        .fill(Color(red: 0.13, green: 0.13, blue: 0.15))
                        .frame(width: 38, height: 24)
                        .overlay(
                            RoundedRectangle(cornerRadius: 2.2, style: .continuous)
                                .fill(
                                    LinearGradient(
                                        colors: [
                                            Color(red: 0.96, green: 0.34, blue: 0.42),
                                            Color(red: 0.88, green: 0.24, blue: 0.56),
                                            Color(red: 0.28, green: 0.24, blue: 0.72),
                                        ],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                                .padding(2)
                        )
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [Color.gray.opacity(0.65), Color.gray.opacity(0.35)],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: 44, height: 2.8)
                }
            }
        }
        .frame(width: 46, height: 44)
    }
}

private struct PermissionIconBadge: View {
    let key: DevicePermissionKey

    private var weekdayAbbrev: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE"
        return f.string(from: Date())
    }

    private var dayNumber: String {
        String(Calendar.current.component(.day, from: Date()))
    }

    var body: some View {
        switch key {
        case .location:
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.42, green: 0.57, blue: 0.79),
                                Color(red: 0.28, green: 0.42, blue: 0.68),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                Image(systemName: "mappin.and.ellipse")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Color.white)
            }
            .frame(width: 42, height: 42)

        case .appleHealth:
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Color.white)
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .stroke(NomiTheme.hairline, lineWidth: 0.6)
                    )
                Image(systemName: "heart.fill")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(
                        LinearGradient(
                            colors: [Color(red: 1.0, green: 0.25, blue: 0.42), Color(red: 0.90, green: 0.12, blue: 0.30)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .offset(x: 3, y: -3)
            }
            .frame(width: 42, height: 42)

        case .photos:
            Image("LogoApplePhotos")
                .resizable()
                .interpolation(.high)
                .scaledToFill()
                .frame(width: 42, height: 42)
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .stroke(NomiTheme.hairline, lineWidth: 0.6)
                )

        case .calendar:
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Color.white)
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .stroke(NomiTheme.hairline, lineWidth: 0.6)
                    )
                VStack(spacing: -1) {
                    Text(weekdayAbbrev)
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Color.red)
                    Text(dayNumber)
                        .font(.system(size: 19, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.black.opacity(0.88))
                }
            }
            .frame(width: 42, height: 42)

        case .reminders:
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Color.white)
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .stroke(NomiTheme.hairline, lineWidth: 0.6)
                    )
                VStack(spacing: 4.5) {
                    reminderMiniLine(color: .blue)
                    reminderMiniLine(color: .red)
                    reminderMiniLine(color: .orange)
                }
                .padding(.horizontal, 8)
            }
            .frame(width: 42, height: 42)
        }
    }

    private func reminderMiniLine(color: Color) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 5, height: 5)
            Capsule()
                .fill(Color.gray.opacity(0.32))
                .frame(height: 2.5)
        }
    }
}
