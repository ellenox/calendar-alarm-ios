import AppIntents
import EventKit
import SwiftUI
import UIKit

@main
@MainActor
struct CalendarAlarmApp: App {
    @StateObject private var model: AlarmAppModel

    init() {
        let model = AlarmAppModel()
        _model = StateObject(wrappedValue: model)
        AppDependencyManager.shared.add(dependency: model)
    }
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
                .task {
                    if #available(iOS 26.0, *) {
                        await model.observeSystemAlarms()
                    }
                }
                .onAppear { model.setForeground(scenePhase == .active) }
                .onChange(of: scenePhase) { _, phase in model.setForeground(phase == .active) }
                .onReceive(NotificationCenter.default.publisher(for: .EKEventStoreChanged)) { _ in
                    guard scenePhase == .active else { return }
                    Task { await model.refresh() }
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
                    guard scenePhase == .active else { return }
                    Task { await model.refresh() }
                }
                .onDisappear { model.setForeground(false) }
        }
        .backgroundTask(.appRefresh(DeviceCalendarRefresh.identifier)) {
            await model.refreshInBackground()
        }
    }
}
