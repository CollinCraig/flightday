#if os(iOS) || os(macOS)
import SwiftUI
import CoreLocation
#if os(iOS)
import UIKit
import AVFAudio
#endif
import UserNotifications
import FlightDayCore

/// Alarm, Today, weather and Space. No house routes, shared preferences or HA services.
public struct StandaloneHome: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var phase
    @State private var provider: LocalProvider
    @State private var editor = false
    @State private var connect = false
    @State private var night = false
    @State private var briefing = false
    @State private var alarmAt: Date?
    @State private var preview = false
    @State private var lastHandled: Date?
    @State private var city = ""
    @State private var placeError: String?
    @State private var deliveryBusy = false
    @State private var deliveryQueued = false
    @State private var showingMissionLog = false
    @State private var todayTarget: Date?
    @State private var delayToday = false
    @State private var confirmToday = false
    @State private var todayMessage: String?
    private let isolated: Bool
    public init(isolated: Bool = false) {
        self.isolated = isolated
        _provider = State(initialValue: LocalProvider(defaults: isolated ? UserDefaults(suiteName: "flightday.standalone.capture")! : .standard))
    }
    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    alarmCard
                    calendarCard
                    weatherCard
                    spaceCard
                    Button("Connect Home Assistant") {
                        if Keychain.get("flightday.onboarding.pending") == nil {
                            UserDefaults.standard.removeObject(forKey: "flightday.onboarding.draft")
                            UserDefaults.standard.set("find", forKey: "flightday.onboarding.step")
                        }
                        connect = true
                    }.accessibilityIdentifier("standalone-connect")
                    SoloFlightLabel()
                    NoticeSoundSettings()
                    Button("What's new") { showingMissionLog = true }
                }.padding(24).frame(maxWidth: 800, alignment: .leading).frame(maxWidth: .infinity)
            }
            .navigationTitle("Your alarm clock and day")
            .accessibilityIdentifier("standalone-home")
        }
        .sheet(isPresented: $showingMissionLog) {
            VStack { Button("Done") { showingMissionLog = false }; MissionLogView() }
        }
        .sheet(isPresented: $editor) { scheduleEditor }
        .sheet(isPresented: $connect) {
            FlightDayOnboardingView { connect = false }.environment(model)
        }
        .standaloneCover(isPresented: Binding(get: { briefing || night || alarmAt != nil }, set: { if !$0 { briefing = false; night = false; alarmAt = nil } })) {
            if let at = alarmAt {
                StandaloneAlarmView(at: at, preview: preview, isolated: isolated, onSnooze: {
                    if !isolated { UserDefaults.standard.set(at, forKey: "flightday.local.dismissed") }
                    alarmAt = nil; night = false
                }) {
                    if !preview, !isolated, at <= .now {
                        UserDefaults.standard.set(at, forKey: "flightday.local.dismissed")
                        Task { await StandaloneAlarmDelivery.dismiss(target: at) }
                    }
                    briefing = LocalAlarmState.showsBriefing(preview: preview, target: at)
                    alarmAt = nil; night = false
                }
            } else if briefing {
                BriefingView(standaloneContent: AnyView(VStack(alignment: .leading, spacing: 24) {
                    weatherCard; calendarCard; spaceCard
                })) { briefing = false }
                    .accessibilityIdentifier("standalone-briefing")
            } else if night { StandaloneNight(isolated: isolated) { night = false } }
        }
        .task { await syncDelivery() }
        .task {
            while !Task.isCancelled {
                let snooze = isolated ? nil : StandaloneAlarmPlan.pendingSnooze()
                let dismissed = isolated ? nil : StandaloneAlarmPlan.pendingDismissal()
                if phase == .active, let next = LocalAlarmState.candidate(schedule: provider.schedule, snooze: snooze, dismissed: dismissed),
                   alarmAt == nil || preview && next <= .now, next != lastHandled || next <= .now {
                    preview = false; lastHandled = next; editor = false; alarmAt = next
                }
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
        .task(id: phase) {
            guard phase == .active, !isolated else { return }
            await model.agenda.refresh()
            while !Task.isCancelled {
                await provider.refreshWeather()
                do { try await Task.sleep(for: .seconds(900)) } catch { return }
            }
        }
        .onChange(of: phase) { _, state in
            if state == .active { consumeNotification(); Task { await syncDelivery() } }
        }
        .onAppear {
            consumeNotification()
            if isolated && ProcessInfo.processInfo.arguments.contains("-FDStandaloneWakeNow") { preview = false; alarmAt = .now }
        }
        .onReceive(NotificationCenter.default.publisher(for: .flightDayLocalAlarmOpened)) { _ in consumeNotification() }
        .onReceive(NotificationCenter.default.publisher(for: .flightDayLocalAlarmDismissed)) { _ in
            briefing = UserDefaults.standard.bool(forKey: "flightday.local.briefing.pending")
            UserDefaults.standard.removeObject(forKey: "flightday.local.briefing.pending")
            alarmAt = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in
            Task { await syncDelivery() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            Task { await syncDelivery() }
        }
        .confirmationDialog("Change today's wake?", isPresented: $confirmToday, titleVisibility: .visible) {
            Button(delayToday ? "Delay today 10 minutes" : "Skip today") {
                guard let target = todayTarget else { return }
                let delay: TimeInterval? = delayToday ? 600 : nil
                Task {
                    todayMessage = await StandaloneAlarmDelivery.changeToday(target: target, delay: delay)
                        ?? StandaloneAlarmDelivery.exceptionMessage()
                    await syncDelivery()
                }
            }
            Button("Keep my alarm", role: .cancel) {}
        } message: { Text(StandaloneAlarmPlan.exceptionConfirmation) }
        .onOpenURL { url in
            if url.host == "local-alarm" { preview = false; alarmAt = .now }
        }
    }
    private var displayedNext: Date? {
        guard !isolated else { return provider.schedule.next() }
        let now = Date.now
        let dismissed = StandaloneAlarmPlan.pendingDismissal()
        var next = provider.schedule.next()
        if let dismissed, let scheduled = next, LocalAlarmState.sameAlarm(dismissed, scheduled) {
            next = provider.schedule.next(after: max(now, dismissed))
        }
        if let snooze = StandaloneAlarmPlan.pendingSnooze(), snooze > now {
            next = next.map { min($0, snooze) } ?? snooze
        }
        return next
    }
    private var alarmCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Your alarm clock").font(.title2.bold())
            if let next = displayedNext {
                Text("Next liftoff " + next.formatted(.dateTime.weekday(.abbreviated).locale(Locale(identifier: "en_US"))) + " " + next.formatted(.dateTime.hour().minute().locale(Locale(identifier: "en_US"))))
                    .font(.title3).accessibilityIdentifier("standalone-next")
            } else { Text("Alarm off · choose wake times") }
            Text(provider.alarmDelivery).font(.callout).accessibilityIdentifier("standalone-delivery-status")
            Button("Wake times") { editor = true }.accessibilityIdentifier("standalone-schedule")
            Button("Allow alarms") {
                Task {
                    if !isolated { await StandaloneAlarmDelivery.requestAuthorization() }
                    await syncDelivery()
                }
            }
            if let next = provider.schedule.next(), Calendar.current.isDateInToday(next) {
                Button("Delay today 10 minutes") { todayTarget = next; delayToday = true; confirmToday = true }.disabled(isolated)
                Button("Skip today") { todayTarget = next; delayToday = false; confirmToday = true }.disabled(isolated)
            }
            if let todayMessage { Text(todayMessage).font(.callout) }
            Button("Preview the launch alarm") { preview = true; alarmAt = .now.addingTimeInterval(50) }
                .accessibilityIdentifier("standalone-preview")
            Text("60 seconds · dawn and sound on this device").font(.caption)
            Button("Goodnight") { night = true; Task { await syncDelivery() } }.accessibilityIdentifier("standalone-goodnight")
        }.padding().frame(maxWidth: .infinity, alignment: .leading).background(.quaternary, in: RoundedRectangle(cornerRadius: 16))
    }
    private var calendarCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Today").font(.title2.bold())
            if !isolated, model.agenda.source == .eventKit {
                let start = Calendar.current.startOfDay(for: .now)
                let end = Calendar.current.date(byAdding: .day, value: 1, to: start) ?? start.addingTimeInterval(86400)
                let today = model.agenda.events.filter { $0.start < end && $0.end > start }
                if today.isEmpty { Text("No events today") }
                ForEach(today) { event in
                    HStack { Text(event.title); Spacer(); Text(event.allDay ? "All day" : event.start.formatted(date: .omitted, time: .shortened)) }
                }
            } else {
                Text("Your device calendar stays on this device.")
                if model.agenda.source == .denied {
                    Text("Calendar access is off. You can change it in Settings.").font(.callout)
                    #if os(iOS)
                    Link("Open Settings", destination: URL(string: UIApplication.openSettingsURLString)!)
                    #endif
                } else {
                    Button("Show your calendar on Today") { if !isolated { Task { await model.agenda.requestAccess() } } }
                }
            }
        }
    }
    private var weatherCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Weather").font(.title2.bold())
            if let weather = provider.weather {
                Label("\(Int(weather.temperature.rounded()))\(weather.unit) · \(weather.condition)", systemImage: weather.symbol)
                Text((provider.place?.name ?? "") + " · Open-Meteo").font(.caption)
            } else { Text("Choose a city for the forecast") }
            HStack {
                TextField("City for weather", text: $city).textContentType(.addressCity)
                Button("Use city") { Task { await chooseCity() } }.disabled(city.trimmingCharacters(in: .whitespaces).isEmpty || isolated)
            }
            if provider.place != nil {
                Button("Refresh weather") { if !isolated { Task { await provider.refreshWeather() } } }
            }
            if let error = placeError ?? provider.error { Text(error).font(.callout) }
        }
    }
    private var spaceCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Space").font(.title2.bold())
            if isolated || model.space.upcoming.isEmpty { Text("No launches downloaded yet") }
            ForEach(Array((isolated ? [] : model.space.upcoming).prefix(5))) { launch in
                VStack(alignment: .leading) {
                    Text(launch.mission).font(.headline)
                    Text(launch.rocket + " · " + launch.net.formatted(date: .abbreviated, time: .shortened)).font(.callout)
                }
            }
            Button("Refresh Space") { if !isolated { Task { await model.space.refreshLaunches() } } }
        }
    }
    private var scheduleEditor: some View {
        StandaloneScheduleEditor(schedule: provider.schedule) { value in
            if provider.save(value) { editor = false; Task { await syncDelivery() } }
        }
    }
    private func syncDelivery() async {
        guard isolated || model.config.ha == nil && !model.isDemo else { return }
        if deliveryBusy { deliveryQueued = true; return }
        deliveryBusy = true
        defer { deliveryBusy = false }
        repeat {
            deliveryQueued = false
            let schedule = provider.schedule
            let text = await StandaloneAlarmDelivery.schedule(schedule, isolated: isolated)
            if !isolated && model.config.ha != nil { await StandaloneAlarmDelivery.clear(); return }
            if schedule != provider.schedule { deliveryQueued = true; continue }
            provider.setAlarmDelivery(text)
            if !isolated { model.home.localAlarm = schedule.alarm() }
        } while deliveryQueued && !Task.isCancelled
    }
    private func consumeNotification() {
        if !isolated && UserDefaults.standard.bool(forKey: "flightday.local.briefing.pending") {
            UserDefaults.standard.removeObject(forKey: "flightday.local.briefing.pending")
            briefing = true; alarmAt = nil
        }
        guard !isolated, let at = UserDefaults.standard.object(forKey: "flightday.local.pending.open") as? Date else { return }
        UserDefaults.standard.removeObject(forKey: "flightday.local.pending.open")
        guard LocalAlarmState.currentOpen(at) else { return }
        preview = false; editor = false; alarmAt = at
    }
    private func chooseCity() async {
        placeError = nil
        let result: LocalProvider.Place? = await withCheckedContinuation { continuation in
            CLGeocoder().geocodeAddressString(city) { places, _ in
                guard let place = places?.first, let coordinate = place.location?.coordinate else { continuation.resume(returning: nil); return }
                let name = [place.locality ?? place.name, place.country].compactMap { $0 }.joined(separator: ", ")
                continuation.resume(returning: .init(name: name, point: GeoPoint(latitude: coordinate.latitude, longitude: coordinate.longitude)))
            }
        }
        if let result { await provider.setPlace(result) }
        else { placeError = "Couldn't find that city. Try a city and country." }
    }
}

private struct StandaloneScheduleEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var schedule: OnboardingDeviceSchedule
    let save: (OnboardingDeviceSchedule) -> Void
    var body: some View {
        NavigationStack {
            Form {
                ForEach(0..<3) { index in
                    Section(["Mon–Fri", "Saturday", "Sunday"][index]) {
                        DatePicker("Wake time", selection: Binding(get: { Calendar.current.startOfDay(for: .now).addingTimeInterval(Double(schedule.minutes[index] * 60)) }, set: { date in
                            schedule.minutes[index] = Calendar.current.component(.hour, from: date) * 60 + Calendar.current.component(.minute, from: date)
                        }), displayedComponents: .hourAndMinute).environment(\.locale, Locale(identifier: "en_US"))
                        Toggle("Alarm, " + ["Monday to Friday", "Saturday", "Sunday"][index], isOn: $schedule.enabled[index])
                    }
                }
            }.navigationTitle("Wake times")
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }; ToolbarItem(placement: .confirmationAction) { Button("Save") { save(schedule) }.accessibilityIdentifier("standalone-save") } }
        }
    }
}

private struct StandaloneNight: View {
    @Environment(\.scenePhase) private var phase
    @State private var player = LoopPlayer()
    @State private var rain = false
    var isolated = false
    let done: () -> Void
    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            VStack(spacing: 24) {
                Text("Goodnight").font(.largeTitle)
                Toggle("Rain while Flight Day is open", isOn: $rain).tint(.red)
                Button("Wake screen", action: done).accessibilityIdentifier("standalone-night-stop")
            }.padding(32).foregroundStyle(Color(red: 0.85, green: 0.38, blue: 0.26))
        }
        .onChange(of: rain) { wasPlaying, enabled in
            if enabled && !isolated { player.play(ScreenAudioAssets.demoSleep, volume: 0.25) }
            else { stopRain(wasPlaying: wasPlaying) }
        }
        .onChange(of: phase) { _, value in if value != .active { stopRain(wasPlaying: rain); rain = false } }
        .onDisappear { stopRain(wasPlaying: rain) }
        .accessibilityIdentifier("standalone-night")
    }
    private func stopRain(wasPlaying: Bool) {
        player.stop()
        #if os(iOS)
        if wasPlaying && !isolated && !StandaloneAlarmDelivery.foregroundSoundActive {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        #endif
    }

}
private extension View {
    @ViewBuilder func standaloneCover<Content: View>(isPresented: Binding<Bool>, @ViewBuilder content: @escaping () -> Content) -> some View {
        #if os(iOS)
        self.fullScreenCover(isPresented: isPresented, content: content)
        #else
        self.sheet(isPresented: isPresented, content: content)
        #endif
    }
}
#endif
