import SwiftUI
import UIKit

enum AppTheme {
    static let paper = adaptive(0xEEEDE9, 0x242522)
    static let ink = adaptive(0x292A27, 0xEEEDE7)
    static let muted = adaptive(0x64665F, 0xB5B6AC)
    static let line = adaptive(0xD4D3CD, 0x42443D)
    static let surface = adaptive(0xF7F6F2, 0x2E302B)
    static let raised = adaptive(0xFFFEFA, 0x383A34)
    static let low = adaptive(0xE2E1DB, 0x1D1F1B)
    static let accent = adaptive(0x51554B, 0xD4D7C8)
    static let onAccent = adaptive(0xFFFEFA, 0x25281F)
    static let calendarBadge = adaptive(0xDEDDD6, 0x42443B)
    static let alarmTop = adaptive(0xF6F5EF, 0x35392F)
    static let alarmBottom = adaptive(0xDFDDD5, 0x24271F)
    static let alarmLine = adaptive(0xCBC9C0, 0x4C5143)
    static let alarmInk = adaptive(0x292A27, 0xF0F0E7)
    static let alarmMuted = adaptive(0x62645B, 0xBFC4B2)
    static let alarmAccent = adaptive(0x53594A, 0xD2DAC0)
    static let attention = adaptive(0x75603F, 0xD4C19E)
    static let attentionSurface = adaptive(0xE9E3D8, 0x3A352B)

    static func font(_ size: CGFloat = 16, weight: Font.Weight = .regular) -> Font {
        // The variable font registers this PostScript name; SwiftUI applies its weight axis.
        .custom("SourceSans3VF-ExtraLight", size: size, relativeTo: .body).weight(weight)
    }

    private static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            let value = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(
                red: Double((value >> 16) & 255) / 255,
                green: Double((value >> 8) & 255) / 255,
                blue: Double(value & 255) / 255, alpha: 1
            )
        })
    }
}

struct RaisedPanel<Content: View>: View {
    var cornerRadius: CGFloat = 22
    var padding: CGFloat = 20
    var spacing: CGFloat = 14
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(padding)
            .background(
                LinearGradient(colors: [AppTheme.raised, AppTheme.surface], startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: cornerRadius)
            )
            .overlay(RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(AppTheme.line.opacity(0.7)))
            .shadow(color: .black.opacity(0.055), radius: 8, x: 3, y: 5)
    }
}

struct AppButton: View {
    let title: String
    var secondary = false
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(AppTheme.font(17, weight: .semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .foregroundStyle(secondary ? AppTheme.ink : AppTheme.onAccent)
                .background(secondary ? AppTheme.low : AppTheme.accent, in: RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.45)
    }
}

struct PageTitle: View {
    let title: String
    var subtitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(AppTheme.font(32, weight: .semibold)).tracking(-0.6)
                .accessibilityAddTraits(.isHeader)
            if let subtitle { Text(subtitle).foregroundStyle(AppTheme.muted) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct Eyebrow: View {
    let title: String
    var body: some View {
        Text(title).font(AppTheme.font(13, weight: .medium))
            .foregroundStyle(AppTheme.muted)
            .accessibilityAddTraits(.isHeader)
    }
}

struct SettingRow: View {
    let title: String
    var detail: String?
    var symbol: String?
    var action: (() -> Void)?

    var body: some View {
        if let action {
            Button(action: action) { row }
                .buttonStyle(.plain)
        } else { row }
    }

    private var row: some View {
        HStack(spacing: 12) {
            if let symbol { Image(systemName: symbol).frame(width: 22).foregroundStyle(AppTheme.muted) }
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(AppTheme.font(17, weight: .medium))
                if let detail { Text(detail).font(AppTheme.font(14)).foregroundStyle(AppTheme.muted) }
            }
            Spacer(minLength: 8)
            if action != nil { Image(systemName: "chevron.right").font(.caption).foregroundStyle(AppTheme.muted) }
        }
        .contentShape(Rectangle())
        .padding(.vertical, 5)
    }
}

struct SignalDial: View {
    var color: Color = AppTheme.accent

    var body: some View {
        GeometryReader { geometry in
            let size = min(geometry.size.width, geometry.size.height)
            ZStack {
                Circle().fill(RadialGradient(colors: [AppTheme.raised, AppTheme.low], center: .center, startRadius: 0, endRadius: size / 2))
                    .overlay(Circle().strokeBorder(AppTheme.line, lineWidth: 1))
                ForEach(0..<36) { tick in
                    Capsule().fill(color.opacity(tick < 27 ? 1 : 0.18))
                        .frame(width: 2, height: size * (tick % 3 == 0 ? 0.10 : 0.05))
                        .offset(y: -size * 0.43)
                        .rotationEffect(.degrees(Double(tick) * 10))
                }
                Capsule().fill(color).frame(width: 3, height: size * 0.28)
                    .offset(y: -size * 0.14)
                Capsule().fill(color).frame(width: size * 0.22, height: 3)
                    .rotationEffect(.degrees(25)).offset(x: size * 0.10, y: size * 0.047)
                Circle().fill(color).frame(width: 6, height: 6)
            }
            .frame(width: size, height: size)
        }
        .accessibilityHidden(true)
    }
}

struct AppToastMessage: Identifiable {
    let id = UUID()
    let text: String
    let isIssue: Bool
    var undo: String?
}

struct AppToast: View {
    let message: AppToastMessage
    let dismiss: () -> Void
    let undo: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: message.isIssue ? "exclamationmark.circle" : "checkmark.circle")
                .padding(.top, 12).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(message.text)
                    .font(AppTheme.font(16, weight: .medium))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(message.isIssue ? "app-issue" : "app-notice")
                if message.undo != nil {
                    Button("Undo", action: undo)
                        .font(AppTheme.font(16, weight: .semibold))
                        .frame(minHeight: 44)
                }
            }
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: dismiss) {
                Image(systemName: "xmark").frame(width: 44, height: 44)
            }
            .accessibilityLabel("Dismiss message")
        }
        .buttonStyle(.plain)
        .foregroundStyle(AppTheme.paper)
        .padding(.leading, 16).padding(.trailing, 6).padding(.vertical, 4)
        .background(AppTheme.ink, in: RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
        .accessibilityElement(children: .contain)
    }
}

struct AppPage<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) { content }
                .frame(maxWidth: 600)
                .padding(24)
                .frame(maxWidth: .infinity)
        }
        .background(AppTheme.paper)
    }
}

struct AppSheet<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            AppPage { content }
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
                .toolbarBackground(AppTheme.paper, for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
        }
        .font(AppTheme.font()).foregroundStyle(AppTheme.ink).tint(AppTheme.accent)
        .presentationDragIndicator(.visible)
    }
}

struct SettingsGroup<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(AppTheme.font(14, weight: .semibold))
                .foregroundStyle(AppTheme.muted).accessibilityAddTraits(.isHeader)
            RaisedPanel(cornerRadius: 16, padding: 0, spacing: 0) { content }
        }
    }
}

struct SettingsOptionRow: View {
    let title: String
    var value: String?
    var symbol: String?
    var showChevron = true
    var action: (() -> Void)?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if let action {
            Button(action: action) { row }.buttonStyle(.plain)
        } else { row }
    }

    private var row: some View {
        HStack(spacing: 12) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 20, weight: .regular))
                    .frame(width: 22).accessibilityHidden(true)
            }
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(AppTheme.font(15))
                    detail
                }.frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(title).font(AppTheme.font(15)).frame(maxWidth: .infinity, alignment: .leading)
                detail.multilineTextAlignment(.trailing)
            }
            if action != nil && showChevron {
                Image(systemName: "chevron.right").font(.system(size: 14))
                    .foregroundStyle(AppTheme.muted).accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 17)
        .frame(minHeight: 58).contentShape(Rectangle())
    }

    @ViewBuilder private var detail: some View {
        if let value { Text(value).font(AppTheme.font(14)).foregroundStyle(AppTheme.muted) }
    }
}

struct AlarmDetailRow: View {
    let title: String
    let value: String

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            Text(title).frame(maxWidth: .infinity, alignment: .leading)
            Text(value).font(AppTheme.font(14)).foregroundStyle(AppTheme.muted)
                .multilineTextAlignment(.trailing).frame(maxWidth: .infinity, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
    }
}
