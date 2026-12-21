import Foundation

protocol SettingsPersisting {
    func load() throws -> AppSettings
    func save(_ settings: AppSettings) throws
}

struct DeviceSettings: SettingsPersisting {
    static let storageKey = "calendar-alarm-settings-v1"
    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func load() throws -> AppSettings {
        guard let stored = defaults.object(forKey: Self.storageKey) else { return AppSettings() }
        guard let data = stored as? Data else { throw AppIssue.storageUnavailable }
        do {
            let settings = try PropertyListDecoder().decode(AppSettings.self, from: data)
            try validate(settings)
            return settings
        } catch {
            throw AppIssue.storageUnavailable
        }
    }

    func save(_ settings: AppSettings) throws {
        do {
            try validate(settings)
            defaults.set(try PropertyListEncoder().encode(settings), forKey: Self.storageKey)
        } catch {
            throw AppIssue.storageUnavailable
        }
    }

    private func validate(_ settings: AppSettings) throws {
        let choices = [settings.leadMinutes] + settings.calendars.values.compactMap(\.customLeadMinutes)
        let quick = settings.quickAlarms ?? []
        let quickIDs = Set(quick.map(\.id))
        let filtersAreValid = settings.calendars.values.allSatisfy { preference in
            preference.eventFilters.map { validateEventFilters($0) == nil } ?? true
        }
        guard quickIDs.count == quick.count,
              filtersAreValid,
              (settings.occurrenceMutes ?? [:]).allSatisfy({ !$0.key.isEmpty && $0.value > 0 }),
              (settings.seriesMutes ?? []).allSatisfy({ !$0.isEmpty }),
              quick.allSatisfy({ $0.id.hasPrefix("quick-") && $0.label.count <= 100 && $0.atMillis <= Int64.max - 3_600_000 }),
              choices.allSatisfy({ !$0.isEmpty && $0.allSatisfy(alarmTimeOptions.contains) }),
              settings.snoozes.values.allSatisfy({ alarmTimeOptions.contains($0.checkpoint.leadMinutes) }),
              (settings.systemAlarms ?? [:]).allSatisfy({ key, record in
                  UUID(uuidString: key) != nil && record.expiresMillis > record.atMillis
                      && (record.quickID.map { quickIDs.contains($0) && record.checkpoint == nil } ?? true)
                      && (record.checkpoint.map { alarmTimeOptions.contains($0.leadMinutes) } ?? true)
              }) else {
            throw AppIssue.storageUnavailable
        }
    }
}
