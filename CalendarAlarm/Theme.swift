import SwiftUI
import UIKit

enum AppTheme {
    static let paper = adaptive(0xFAFBF9, 0x191D1A)
    static let ink = adaptive(0x222622, 0xF0F3EE)
    static let muted = adaptive(0x565E57, 0xB3BDB3)
    static let line = adaptive(0xD6DBD5, 0x3B463D)
    static let surface = adaptive(0xFFFFFF, 0x202622)
    static let low = adaptive(0xEFF1EE, 0x29312B)
    static let accent = adaptive(0x355339, 0xB5D1B0)
    static let onAccent = adaptive(0xFFFFFF, 0x202E21)
    static let ringingSurface = adaptive(0xE8EEE7, 0x273529)
    static let controlOutline = adaptive(0x798179, 0x89988C)
    static let attention = adaptive(0x734711, 0xF1CA91)
    static let attentionSurface = adaptive(0xFBEFDA, 0x3B2E1E)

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

struct FlatPanel<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 12))
    }
}

struct AppButton: View {
    let title: String
    var secondary = false
    var enabled = true
    var outlined = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(AppTheme.font(17, weight: .semibold))
                .frame(maxWidth: .infinity)
                .padding(.horizontal, outlined ? 18 : 0)
                .padding(.vertical, 14)
                .foregroundStyle(secondary || outlined ? AppTheme.ink : AppTheme.onAccent)
                .background(outlined ? Color.clear : secondary ? AppTheme.low : AppTheme.accent,
                            in: RoundedRectangle(cornerRadius: 8))
                .overlay {
                    if outlined { RoundedRectangle(cornerRadius: 8).strokeBorder(AppTheme.controlOutline) }
                }
                .contentShape(Rectangle())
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

struct SectionHeading: View {
    let title: String
    var body: some View {
        Text(title).font(AppTheme.font(17, weight: .semibold))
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
    var closeWithIcon = false
    @ViewBuilder let content: Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            AppPage { content }
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        if closeWithIcon {
                            Button { dismiss() } label: { Image(systemName: "xmark") }
                                .accessibilityLabel("Close")
                        } else {
                            Button("Done") { dismiss() }
                        }
                    }
                }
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
        VStack(alignment: .leading, spacing: 8) {
            SectionHeading(title: title)
            VStack(spacing: 0) {
                Divider().overlay(AppTheme.line)
                content
            }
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
        .padding(.vertical, 10)
        .frame(minHeight: 48).contentShape(Rectangle())
    }

    @ViewBuilder private var detail: some View {
        if let value { Text(value).font(AppTheme.font(14)).foregroundStyle(AppTheme.muted) }
    }
}

struct AlarmDetailRow: View {
    let title: String
    let value: String

    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let stacked = size.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                             : AnyLayout(HStackLayout(alignment: .top, spacing: 18))
        layout {
            Text(title).frame(maxWidth: .infinity, alignment: .leading)
            Text(value).font(AppTheme.font(14)).foregroundStyle(AppTheme.muted)
                .multilineTextAlignment(stacked ? .leading : .trailing)
                .frame(maxWidth: .infinity, alignment: stacked ? .leading : .trailing)
        }
        .accessibilityElement(children: .combine)
    }
}
