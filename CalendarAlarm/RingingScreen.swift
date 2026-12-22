import SwiftUI

@MainActor
struct RingingScreen: View {
    @ObservedObject var model: AlarmAppModel
    let openCalendar: (Int64) async -> Void

    var body: some View {
        if let delivery = model.ringing.first {
            ScrollView {
                VStack(spacing: 16) {
                    Image("RingingBell").resizable().frame(width: 56, height: 56)
                        .foregroundStyle(AppTheme.accent)
                        .accessibilityHidden(true)
                    Text(delivery.title)
                        .font(AppTheme.font(32, weight: .semibold)).tracking(-0.6)
                        .accessibilityAddTraits(.isHeader)
                    if let alert = delivery.alert {
                        Text("Meeting starts at \(dateFromMillis(alert.event.beginMillis).formatted(date: .omitted, time: .shortened))")
                            .foregroundStyle(AppTheme.muted)
                        AppButton(title: "Open in calendar", outlined: true) {
                            Task { await openCalendar(alert.event.beginMillis) }
                        }
                    }
                    if model.ringing.count > 1 {
                        Text("\(model.ringing.count - 1) more alerts").foregroundStyle(AppTheme.muted)
                    }
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: 600)
                .padding(.horizontal, 24).padding(.top, 44).padding(.bottom, 24)
                .frame(maxWidth: .infinity)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 12) {
                    AppButton(title: "Snooze · 1 minute") { model.finish(delivery.id, snooze: true) }
                    AppButton(title: "Dismiss", outlined: true) { model.finish(delivery.id, snooze: false) }
                    Button("Pause all alarms") { Task { await model.setMasterPaused(true) } }
                        .frame(minHeight: 44).tint(AppTheme.accent)
                }
                .frame(maxWidth: 600).padding(.horizontal, 24).padding(.top, 20).padding(.bottom, 24)
                .frame(maxWidth: .infinity).background(AppTheme.ringingSurface)
            }
            .background(AppTheme.ringingSurface.ignoresSafeArea())
            .accessibilityIdentifier("ringing-screen")
        }
    }
}
