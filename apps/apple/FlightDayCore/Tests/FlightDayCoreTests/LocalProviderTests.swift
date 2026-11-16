import Foundation
import Testing
@testable import FlightDayCore

@Suite @MainActor struct LocalProviderTests {
    private func preferences() -> UserDefaults { UserDefaults(suiteName: "local-provider-tests-" + UUID().uuidString)! }
    @Test func configuredCorruptAndDemoInstallationsCannotActivateLocalMode() {
        #expect(LocalProvider.mayActivate(optedIn: true, hasConnection: false, connectionItemAbsent: true, demo: false))
        #expect(!LocalProvider.mayActivate(optedIn: true, hasConnection: true, connectionItemAbsent: false, demo: false))
        #expect(!LocalProvider.mayActivate(optedIn: true, hasConnection: false, connectionItemAbsent: false, demo: false))
        #expect(!LocalProvider.mayActivate(optedIn: true, hasConnection: false, connectionItemAbsent: true, demo: true))
        #expect(!LocalProvider.mayActivate(optedIn: false, hasConnection: false, connectionItemAbsent: true, demo: false))
    }
    @Test func scheduleSurvivesProviderRecreationWithoutSharedOrCredentialStorage() {
        let defaults = preferences(), value = OnboardingDeviceSchedule(minutes: [390, 540, 600], enabled: [true, false, true])
        let first = LocalProvider(defaults: defaults)
        #expect(first.save(value))
        #expect(LocalProvider(defaults: defaults).schedule == value)
        #expect(defaults.data(forKey: "connection.v1") == nil)
        #expect(defaults.data(forKey: "roles.v1") == nil)
    }
    @Test func sevenWeeklyRequestsFollowGroupsAndRemainStable() {
        let schedule = OnboardingDeviceSchedule(minutes: [405, 510, 555], enabled: [true, true, true])
        let requests = LocalProvider.requests(for: schedule)
        #expect(requests.count == 7)
        #expect(Set(requests.map(\.identifier)).count == 7)
        #expect(requests.first?.weekday == 1 && requests.first?.hour == 9 && requests.first?.minute == 15)
        #expect(requests.last?.weekday == 7 && requests.last?.hour == 8 && requests.last?.minute == 30)
        #expect(requests.filter { (2...6).contains($0.weekday) }.allSatisfy { $0.hour == 6 && $0.minute == 45 })
        #expect(LocalProvider.requests(for: schedule) == requests)
    }
    @Test func disabledAndCorruptSchedulesNeverProduceAlarmRequests() {
        #expect(LocalProvider.requests(for: .init(minutes: [420, 510, 510], enabled: [false, false, false])).isEmpty)
        #expect(LocalProvider.requests(for: .init(minutes: [9999], enabled: [true])).isEmpty)
        let defaults = preferences()
        defaults.set(Data("broken".utf8), forKey: OnboardingDeviceSchedule.key)
        let provider = LocalProvider(defaults: defaults)
        #expect(LocalProvider.requests(for: provider.schedule).isEmpty)
        #expect(!provider.save(.init(minutes: [-1, 510, 510], enabled: [true, true, true])))
        #expect(defaults.data(forKey: OnboardingDeviceSchedule.key) == Data("broken".utf8))
    }
    @Test func localImportPrefillsS7AndRequiresSaveBeforeHouseWrites() async {
        let defaults = preferences(), schedule = OnboardingDeviceSchedule(minutes: [375, 525, 570], enabled: [true, true, false])
        _ = schedule.save(defaults: defaults); defaults.set(true, forKey: LocalProvider.enabledKey)
        let flow = FlightDayOnboarding(device: .phone, defaults: defaults)
        let client = OnboardingRecordedClient(scenario: "second")
        await flow.connect(client, clientID: "synthetic-import")
        #expect(flow.step == .wake)
        #expect(flow.wake == schedule.minutes && flow.alarms == schedule.enabled)
        #expect(await client.requests.allSatisfy { $0["type"].string != "flightday/action" })
        await flow.saveWake(skip: false)
        #expect(flow.step == .done)
        let writes = await client.requests.filter { $0["type"].string == "flightday/action" }
        #expect(writes.count == 21)
        #expect(writes.first?["data"]["value"].string == "06:15:00")
        #expect(OnboardingDeviceSchedule.load(defaults: defaults) == schedule)
    }
    @Test func nonAdminCannotImportLocalScheduleIntoHouse() async {
        let defaults = preferences()
        _ = OnboardingDeviceSchedule(minutes: [375, 525, 570], enabled: [true, true, false]).save(defaults: defaults)
        defaults.set(true, forKey: LocalProvider.enabledKey)
        let flow = FlightDayOnboarding(device: .phone, defaults: defaults), client = OnboardingRecordedClient(scenario: "non-admin")
        await flow.connect(client, clientID: "synthetic-non-admin")
        await flow.saveWake(skip: false)
        #expect(await client.requests.allSatisfy { $0["type"].string != "flightday/action" })
    }
    @Test func weatherUsesSelectedCityAndPersistsOnlyThatDeviceChoice() async {
        let defaults = preferences(), point = GeoPoint(latitude: 45.42, longitude: -75.7)
        let result = Weather(temperature: 61, unit: "°F", condition: "Clear", symbol: "sun.max", high: nil, low: nil, isDay: true, sunrise: nil, sunset: nil, source: "Open-Meteo")
        let provider = LocalProvider(defaults: defaults, weatherFetch: { requested in
            #expect(requested == point)
            return result
        })
        await provider.setPlace(.init(name: "Test city", point: point))
        #expect(provider.weather == result)
        #expect(LocalProvider(defaults: defaults).place?.point == point)
    }
    @Test func invalidWeatherLocationDoesNotBecomeARequest() async {
        let provider = LocalProvider(defaults: preferences(), weatherFetch: { _ in throw HAError.notConfigured })
        await provider.setPlace(.init(name: "Invalid", point: GeoPoint(latitude: .nan, longitude: 0)))
        #expect(provider.place == nil)
        #expect(provider.weather == nil)
        #expect(provider.error != nil)
        #expect(!LocalProvider.valid(GeoPoint(latitude: 0, longitude: 181)))
    }
    @Test func invalidWeatherReadingIsNotDisplayed() async {
        let invalid = Weather(temperature: .nan, unit: "°F", condition: "Clear", symbol: "sun.max", high: nil, low: nil, isDay: true, sunrise: nil, sunset: nil, source: "Open-Meteo")
        let provider = LocalProvider(defaults: preferences(), weatherFetch: { _ in invalid })
        await provider.setPlace(.init(name: "Test city", point: GeoPoint(latitude: 1, longitude: 1)))
        #expect(provider.weather == nil)
        #expect(provider.error != nil)
    }
    @Test func earlierCityFailureCannotReplaceLatestCitySuccess() async {
        let old = GeoPoint(latitude: 1, longitude: 1), current = GeoPoint(latitude: 2, longitude: 2)
        let deferred = DeferredLocalWeather()
        let result = Weather(temperature: 61, unit: "°F", condition: "Clear", symbol: "sun.max", high: nil, low: nil, isDay: true, sunrise: nil, sunset: nil, source: "Open-Meteo")
        let provider = LocalProvider(defaults: preferences(), weatherFetch: { point in
            if point == old { return try await deferred.load() }
            return result
        })
        let first = Task { await provider.setPlace(.init(name: "Earlier city", point: old)) }
        await deferred.waitForRequest()
        await provider.setPlace(.init(name: "Latest city", point: current))
        await deferred.fail()
        await first.value
        #expect(provider.place?.point == current)
        #expect(provider.weather == result)
        #expect(provider.error == nil)
    }
}

private actor DeferredLocalWeather {
    private var pending: CheckedContinuation<Weather, Error>?
    private var ready: CheckedContinuation<Void, Never>?
    func load() async throws -> Weather {
        try await withCheckedThrowingContinuation { continuation in
            pending = continuation; ready?.resume(); ready = nil
        }
    }
    func waitForRequest() async {
        if pending != nil { return }
        await withCheckedContinuation { ready = $0 }
    }
    func fail() { pending?.resume(throwing: HAError.notConfigured); pending = nil }
}
