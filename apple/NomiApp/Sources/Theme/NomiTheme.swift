import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

enum NomiAppearanceMode: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    static let storageKey = "nomi.appearanceMode"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }

    var iconName: String {
        switch self {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max"
        case .dark: return "moon"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    @MainActor
    func applyToPlatformWindows() {
        #if canImport(UIKit)
        let style: UIUserInterfaceStyle
        switch self {
        case .system: style = .unspecified
        case .light: style = .light
        case .dark: style = .dark
        }
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                window.overrideUserInterfaceStyle = style
            }
        }
        #elseif canImport(AppKit)
        let appearance: NSAppearance?
        switch self {
        case .system: appearance = nil
        case .light: appearance = NSAppearance(named: .aqua)
        case .dark: appearance = NSAppearance(named: .darkAqua)
        }
        NSApp?.appearance = appearance
        #endif
    }
}

enum NomiTheme {
    // Warm Minimalist Paper Palette (Light / Dark adaptive)
    static let canvas = adaptiveColor(light: (0.980, 0.973, 0.961), dark: (0.086, 0.082, 0.078))       // #FAF8F5 / #161514
    static let surface = adaptiveColor(light: (0.953, 0.937, 0.918), dark: (0.129, 0.122, 0.114))      // #F3EFEA / #211F1D
    static let elevated = adaptiveColor(light: (1.000, 0.996, 0.988), dark: (0.165, 0.157, 0.145))     // #FFFEFC / #2A2825
    static let inkPrimary = adaptiveColor(light: (0.122, 0.114, 0.102), dark: (0.937, 0.925, 0.902))   // #1F1D1A / #EFECE6
    static let inkSecondary = adaptiveColor(light: (0.471, 0.447, 0.416), dark: (0.620, 0.592, 0.557)) // #78726A / #9E978E
    static let hairline = adaptiveColor(light: (0.894, 0.871, 0.843), dark: (0.220, 0.208, 0.192))     // #E4DDD7 / #383531
    static let accent = adaptiveColor(light: (0.761, 0.427, 0.290), dark: (0.835, 0.506, 0.369))       // #C26D4A / #D5815E
    static let accentSoft = adaptiveColor(light: (0.961, 0.910, 0.882), dark: (0.247, 0.173, 0.141))
    static let userPill = adaptiveColor(light: (0.929, 0.906, 0.878), dark: (0.192, 0.180, 0.169))

    static let cornerRadiusCard: CGFloat = 16
    static let cornerRadiusInput: CGFloat = 22

    private static func adaptiveColor(
        light: (Double, Double, Double),
        dark: (Double, Double, Double)
    ) -> Color {
        #if canImport(UIKit)
        return Color(UIColor { traits in
            let c = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: c.0, green: c.1, blue: c.2, alpha: 1.0)
        })
        #elseif canImport(AppKit)
        return Color(NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let c = isDark ? dark : light
            return NSColor(red: c.0, green: c.1, blue: c.2, alpha: 1.0)
        })
        #else
        return Color(red: light.0, green: light.1, blue: light.2)
        #endif
    }
}

// MARK: - macOS Right-Pane Embedded Navigation Helpers

private struct MacRightPaneTopInsetKey: EnvironmentKey {
    static let defaultValue: CGFloat = 0
}

extension EnvironmentValues {
    /// Non-zero when a view is hosted inside the macOS dual-pane right stage beneath the floating tab pill.
    var macRightPaneTopInset: CGFloat {
        get { self[MacRightPaneTopInsetKey.self] }
        set { self[MacRightPaneTopInsetKey.self] = newValue }
    }
}

struct MacRightPaneBackButton: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Button {
            dismiss()
        } label: {
            Image(systemName: "chevron.left")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(NomiTheme.inkPrimary)
                .frame(width: 34, height: 34)
                .background(NomiTheme.elevated, in: Circle())
                .overlay(Circle().stroke(NomiTheme.hairline.opacity(0.75), lineWidth: 0.7))
                .shadow(color: Color.black.opacity(0.05), radius: 5, y: 2)
        }
        .buttonStyle(.plain)
        .help("返回")
    }
}

private struct ConditionalSearchableViewModifier: ViewModifier {
    let enabled: Bool
    @Binding var text: String
    let prompt: String

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content.searchable(text: $text, prompt: prompt)
        } else {
            content
        }
    }
}

extension View {
    func conditionalSearchable(enabled: Bool, text: Binding<String>, prompt: String) -> some View {
        modifier(ConditionalSearchableViewModifier(enabled: enabled, text: text, prompt: prompt))
    }
}
