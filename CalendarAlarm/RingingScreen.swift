import SwiftUI

@MainActor
struct RingingScreen: View {
    @ObservedObject var model: AlarmAppModel

    var body: some View {
        if let delivery = model.ringing.first {
            ScrollView {
                VStack(spacing: 24) {
                    BrandHeader()
                    Eyebrow(title: delivery.isTest ? "Test alarm" : "Meeting alarm")
                    SignalDial().frame(width: 156, height: 156).padding(.vertical, 12)
                    Text(Date.now.formatted(date: .omitted, time: .shortened))
                        .font(AppTheme.font(56, weight: .medium)).monospacedDigit()
                    Text(delivery.alert.map { $0.event.title.isEmpty ? "Calendar meeting" : $0.event.title } ?? "Ready when you are")
                        .font(AppTheme.font(32, weight: .semibold)).multilineTextAlignment(.center)
                    if let alert = delivery.alert {
                        Text("Meeting at \(dateFromMillis(alert.event.beginMillis).formatted(date: .omitted, time: .shortened))")
                            .foregroundStyle(AppTheme.muted)
                    }
                    if model.ringing.count > 1 {
                        Text("\(model.ringing.count - 1) more alerts").foregroundStyle(AppTheme.muted)
                    }
                    Text("System alarm · use Snooze or Dismiss to stop it")
                        .font(AppTheme.font(14)).foregroundStyle(AppTheme.muted).multilineTextAlignment(.center)
                }
                .frame(maxWidth: 600).padding(28).frame(maxWidth: .infinity)
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 12) {
                    AppButton(title: "Snooze for 1 minute") { model.finish(delivery.id, snooze: true) }
                    AppButton(title: "Dismiss", secondary: true) { model.finish(delivery.id, snooze: false) }
                }
                .frame(maxWidth: 600).padding(24).frame(maxWidth: .infinity).background(AppTheme.paper)
            }
            .background(AppTheme.paper.ignoresSafeArea())
            .accessibilityIdentifier("ringing-screen")
        }
    }
}
