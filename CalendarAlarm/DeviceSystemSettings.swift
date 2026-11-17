import BackgroundTasks
import UIKit

func calendarDateURL(beginMillis: Int64) -> URL? {
    URL(string: "calshow:\(dateFromMillis(beginMillis).timeIntervalSinceReferenceDate)")
}

@MainActor
enum DeviceCalendarOpening {
    static func open(beginMillis: Int64) async -> Bool {
        // Calendar's date handoff does not guarantee opening a specific event's details.
        guard let url = calendarDateURL(beginMillis: beginMillis) else { return false }
        return await UIApplication.shared.open(url)
    }
}

@MainActor
enum DeviceSystemSettings {
    static func open() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        UIApplication.shared.open(url)
    }
}

@MainActor
enum DeviceCalendarRefresh {
    static let identifier = "dev.calendaralarm.ios.calendar-refresh"

    static func schedule(enabled: Bool) throws {
        guard enabled else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        // This is an earliest start, not a polling interval or delivery guarantee.
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try BGTaskScheduler.shared.submit(request)
    }
}
