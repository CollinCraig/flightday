import SwiftUI
import FlightDayCore

public extension AppModel {
    var houseBoardQuiet: Bool {
        comfortScreenNight || GoodnightPolicy.night(sleeping: home.sleepMode, personal: false,
            bedroom: RolesStore.current.isBedroomScreen(screen.wakeScreenID), now: DisplayClock.now)
    }
}

public struct HouseAppliances: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @FocusState private var modeFocus: String?
    public init() {}
    public var body: some View {
        VStack(spacing: 12) {
            ForEach(model.home.entities.values.filter { $0.entityID == RolesStore.current.roles.thermostat && !model.comfortQuiet }.sorted { $0.entityID < $1.entityID }) { thermostat in
                Tile(model.home.sleepMode ? "Climate" : ThemeCopy.text("house.climate.heading"), fill: false, accessibilityTitle: ThemeCopy.text("house.climate.heading.a11y")) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(RolesStore.current.modules.smart_comfort ? "Smart Comfort · " + model.home.smartComfort.statusLine : "Thermostat").ofont(.secondary).accessibilityLabel("Climate")
                        Text(thermostat.name).ofont(.body).foregroundStyle(theme.fg2)
                        Text("Room " + (thermostat["current_temperature"].double.map { "\(Int($0))\(thermostat["temperature_unit"].string ?? "°")" } ?? "unavailable") + " · \(thermostat["hvac_action"].string ?? thermostat.state)").ofont(.body).foregroundStyle(theme.fg)
                        #if os(iOS) || os(macOS)
                        Picker("Mode", selection: Binding(get: {
                            thermostat.entityID == RolesStore.current.roles.thermostat && model.home.smartComfort.state == "auto" ? "auto" : thermostat.state
                        }, set: { mode in
                            if mode == "auto" { Task { await model.home.comfortAction(.resume, by: ScreenPrefs.deviceID) } }
                            else { send(HouseCommand.mode(mode, entity: thermostat)) }
                        })) {
                            if thermostat.entityID == RolesStore.current.roles.thermostat {
                                Text("Auto").tag("auto").disabled(SmartComfort.command(.resume, by: ScreenPrefs.deviceID, entities: model.home.entities, connected: model.home.status.isConnected) == nil)
                            }
                            ForEach(thermostat["hvac_modes"].array.compactMap(\.string).filter { ["off", "heat", "cool"].contains($0) }, id: \.self) { mode in Text(mode.capitalized).tag(mode) }
                        }.pickerStyle(.segmented).disabled(model.home.comfortPending)
                        #else
                        FlowLayout(spacing: 6) {
                            if thermostat.entityID == RolesStore.current.roles.thermostat {
                                Button("Auto") { Task { await model.home.comfortAction(.resume, by: ScreenPrefs.deviceID) } }
                                    .buttonStyle(OButtonStyle(prominent: model.home.smartComfort.state == "auto", padded: true))
                                    .focused($modeFocus, equals: "auto")
                                    .disabled(model.home.comfortPending || SmartComfort.command(.resume, by: ScreenPrefs.deviceID, entities: model.home.entities, connected: model.home.status.isConnected) == nil)
                            }
                            ForEach(thermostat["hvac_modes"].array.compactMap(\.string).filter { ["off", "heat", "cool"].contains($0) }, id: \.self) { mode in
                                Button(mode.capitalized) { send(HouseCommand.mode(mode, entity: thermostat)) }
                                    .buttonStyle(OButtonStyle(prominent: thermostat.state == mode && (thermostat.entityID != RolesStore.current.roles.thermostat || model.home.smartComfort.state != "auto")))
                                    .focused($modeFocus, equals: mode)
                            }
                        }
                        #endif
                        HStack {
                            Button { adjust(thermostat, by: -1) } label: { Image(systemName: "minus").padding(10) }.buttonStyle(OButtonStyle())
                            Text(thermostat["temperature"].double.map { "Target \(String(format: "%.1f", $0))°" } ?? "Setpoint unavailable").ofont(.body).foregroundStyle(theme.fg2)
                            Button { adjust(thermostat, by: 1) } label: { Image(systemName: "plus").padding(10) }.buttonStyle(OButtonStyle())
                        }.disabled(thermostat.state == "off" || thermostat["temperature"].double == nil)
                        if thermostat.entityID == RolesStore.current.roles.thermostat {
                            ComfortPanel()
                            ComfortEntry()
                        }
                    }
                }.disabled(!model.home.status.isConnected || thermostat.isUnavailable)
                #if os(tvOS)
                .defaultFocus($modeFocus, model.home.smartComfort.state == "auto" ? "auto" : thermostat.state)
                #endif
            }
            if RolesStore.current.roles.thermostat == nil { AddIntegrationOffer("Add a thermostat") }
            if let error = model.home.lastError { Text(error).ofont(.secondary).foregroundStyle(theme.red) }
            if model.home.entities[Roborock.entityID] != nil { RoborockView() }
        }
    }
    private func battery(_ vacuum: HAEntity) -> String {
        let sensor = vacuum.entityID.replacingOccurrences(of: "vacuum.", with: "sensor.") + "_battery"
        let value = vacuum["battery_level"].double ?? model.home.entities[sensor].flatMap { Double($0.state) }
        return value.map { "Battery \(Int($0))%" } ?? "Battery unavailable"
    }
    private func adjust(_ entity: HAEntity, by direction: Double) {
        guard let current = entity["temperature"].double else { return }
        send(HouseCommand.temperature(current + direction * (entity["target_temp_step"].double ?? 1), entity: entity))
    }
    private func send(_ command: HAServiceCall?) {
        guard let command else { return }
        Task { await model.home.perform(command, personTap: true) }
    }
}

public struct ThermostatGlance: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    public init() {}
    public var body: some View {
        if model.home.status.isConnected,
           let thermostat = model.home.entities[role: RolesStore.current.roles.thermostat], !thermostat.isUnavailable {
            let temperature = thermostat["current_temperature"].double
                ?? model.home.entities[role: RolesStore.current.roles.thermostat_sensor].flatMap { Double($0.state) }
            Text("Inside " + (temperature.map { "\(Int($0.rounded()))°" } ?? "unavailable")
                 + " · \(thermostat.state.capitalized)"
                 + (thermostat["hvac_action"].string.map { " · \($0.capitalized)" } ?? ""))
                .ofont(.secondary).foregroundStyle(theme.fg)
        }
    }
}

public struct ComfortEntry: View {
    @State private var showing = false
    public init() {}
    public var body: some View {
        if RolesStore.current.roles.thermostat != nil && RolesStore.current.modules.comfort_schedule {
            Button { showing = true } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Comfort schedule").ofont(.body)
                    ComfortSummary()
                }
            }.buttonStyle(OButtonStyle(padded: true))
                .sheet(isPresented: $showing) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                                ClimatePreferencesView()
                                if RolesStore.current.modules.smart_comfort { SmartComfortSettings() }
                            Button("Done") { showing = false }.buttonStyle(OButtonStyle(padded: true))
                        }.padding(20).frame(maxWidth: 640, alignment: .leading).frame(maxWidth: .infinity)
                    }
                }

        }
    }
}

public struct ComfortSummary: View {
    @Environment(AppModel.self) private var model
    public init() {}
    public var body: some View {
        TimeText(model.home.status.isConnected ? ComfortSchedule.summary(entities: model.home.entities) ?? "Comfort settings unavailable" : "Comfort settings unavailable")
            .ofont(.chip).fixedSize(horizontal: false, vertical: true)
    }
}

public struct ClimatePreferencesView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @State private var pending: HAServiceCall?
    @State private var confirming = false
    @State private var saving = false
    @State private var result: String?
    @State private var editingDay = false
    public init() {}
    public var body: some View {
        let helpers = model.home.entities
        let enabled = helpers[ComfortSchedule.switchID]
        VStack(alignment: .leading, spacing: 12) {
            Text("Comfort schedule").ofont(.body, .semibold)
            ComfortSummary()
            Button(enabled?.isOn == true ? "On" : "Off") {
                confirm(ComfortSchedule.enabled(enabled?.isOn != true, entities: helpers))
            }.buttonStyle(OButtonStyle(prominent: enabled?.isOn == true, padded: true))
                .disabled(enabled == nil || enabled?.isUnavailable == true)
            ForEach(ComfortSchedule.periods, id: \.self) { period in
                let helper = helpers["input_number.\(period)_temperature"]
                let value = helper.flatMap { Double($0.state) }
                let step = helper?["step"].double
                VStack(alignment: .leading, spacing: 8) {
                    Text(period.capitalized + " temperature").ofont(.secondary)
                    HStack {
                        Button { if let value, let step { confirm(ComfortSchedule.target(value - step, period: period, entities: helpers)) } } label: { Image(systemName: "minus").padding(10) }
                            .accessibilityLabel(period.capitalized + " temperature lower")
                        Text(value.map { "\(Int($0.rounded()))°F" } ?? "Unavailable").ofont(.body)
                        Button { if let value, let step { confirm(ComfortSchedule.target(value + step, period: period, entities: helpers)) } } label: { Image(systemName: "plus").padding(10) }
                            .accessibilityLabel(period.capitalized + " temperature higher")
                    }.buttonStyle(OButtonStyle(padded: true)).disabled(value == nil || step == nil || helper?.isUnavailable == true)
                }
            }
            if let time = helpers["input_datetime.day_temperature_time"].flatMap({ ScheduleTime($0.state) }) {
                Button { editingDay = true } label: { TimeText("Day starts · \(time.label)") }.buttonStyle(OButtonStyle(padded: true))
                    .sheet(isPresented: $editingDay, onDismiss: { if pending != nil { confirming = true } }) {
                        ExactTimeEditor(title: "Day starts", time: time) { pending = ComfortSchedule.dayStarts($0, entities: model.home.entities) }
                    }
            } else { Text("Day starts · unavailable").ofont(.secondary) }
            if let period = helpers["input_select.comfort_period"]?.state, ComfortSchedule.periods.contains(period) {
                Text("Current period · \(period.capitalized)").ofont(.secondary)
            }
            Text("Changing the active period’s temperature may adjust the thermostat now. The house controls its mode and timing. Turning the schedule off keeps its current setpoint; turning it on resumes at the next trigger. Day starts takes effect at its next occurrence.")
                .ofont(.chip)
            if saving { ProgressView("Saving") }
            if let result { Text(result).ofont(.secondary).foregroundStyle(theme.org) }
        }.foregroundStyle(theme.fg2).disabled(!model.home.status.isConnected || saving)
        .confirmationDialog("Save comfort setting?", isPresented: $confirming, titleVisibility: .visible) {
            Button("Save setting") {
                guard let command = pending, model.home.status.isConnected else { return }
                saving = true
                Task {
                    let ok = await model.home.saveComfort(command)
                    result = ok ? "Request sent · values update from the house" : model.home.lastError ?? "Could not save"
                    saving = false; pending = nil
                }
            }
            Button("Cancel", role: .cancel) { pending = nil }
        } message: { Text("Temperature changes for the active period can adjust the thermostat immediately. Other targets apply when their period begins.") }
    }
    private func confirm(_ command: HAServiceCall?) {
        guard let command else { result = "Setting unavailable or outside its supported range"; return }
        pending = command; confirming = true
    }
}

/// Native room board; each TV card enters a sheet before any device gesture is possible.
public struct HouseRoomBoard: View {
    let wide: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var boardWidth: CGFloat = 0
    @State private var selected: String?
    @FocusState private var focusedRoom: String?
    public init(wide: Bool) { self.wide = wide }
    private var projection: HouseRooms { HouseRooms(model: model.home.flightDayModel, states: model.home.entities) }
    private var quiet: Bool { model.houseBoardQuiet }
    private var ink: Color { quiet ? Color(hex: "e06a3c") : t.fg2 }
    private var television: Bool {
        #if os(tvOS)
        true
        #else
        false
        #endif
    }
    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12 * u) {
                vitals
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12 * u, alignment: .top), count: wide && !typeSize.isAccessibilitySize ? (boardWidth > 900 ? 3 : 2) : 1), spacing: 12 * u) {
                    ForEach(projection.rooms) { room in
                        if wide {
                            Button { selected = room.id } label: { roomCard(room) }
                                .buttonStyle(OButtonStyle()).focused($focusedRoom, equals: room.id)
                                .accessibilityIdentifier("house-room-" + room.id)
                        } else {
                            VStack(alignment: .leading, spacing: 10) {
                                Button { selected = room.id } label: { roomCard(room) }.buttonStyle(.plain).accessibilityIdentifier("house-room-open-" + room.id)
                                ForEach(room.lights) { device in light(device) }
                            }.accessibilityIdentifier("house-room-" + room.id)
                        }
                    }
                }
                #if os(iOS)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 240 : 160), alignment: .leading)], alignment: .leading, spacing: 10) {
                    boardActions
                }.accessibilityIdentifier("house-action-rail")
                #else
                HStack {
                    if quiet { Text("Climate · " + climateSummary(model.home.entities[role: RolesStore.current.roles.thermostat])).ofont(.body).foregroundStyle(ink) }
                    else { detailButton("Cabin climate", "climate") }
                    detailButton("Cameras", "cameras")
                    detailButton("All controls", "controls")
                    #if os(tvOS)
                    if !model.home.scenes.isEmpty { detailButton("Scenes", "scenes") }
                    if model.home.nowPlaying != nil && !quiet { detailButton("Now playing", "controls") }
                    #endif
                }
                #if !os(tvOS)
                if !model.home.scenes.isEmpty { detailButton("Scenes", "scenes") }
                if model.home.nowPlaying != nil && !quiet { detailButton("Now playing", "controls") }
                #endif
                #endif
                if projection.rooms.isEmpty { LightsTile(limit: Int.max); MediaGroups() }
            }.padding(.bottom, 20).foregroundStyle(ink)
        }.background(quiet ? Color.black : Color.clear).accessibilityIdentifier("house-room-board")
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { boardWidth = $0 }
        .sheet(isPresented: Binding(get: { selected != nil }, set: { if !$0 { selected = nil } })) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let room = projection.rooms.first(where: { $0.id == selected }) {
                        Text(room.name).ofont(.title, .semibold)
                        ForEach(room.lights) { device in light(device) }
                        ForEach(room.devices.filter { !["light", "switch"].contains($0.kind) }) { device in
                            Text(device.shortName + " · " + (device.state ?? "Unavailable")).ofont(.body)
                        }
                        // Existing complete device controls remain available from every room.
                        LightsTile(limit: Int.max); MediaGroups()
                    } else if selected == "checks" { houseChecks }
                    else if selected == "cameras" { CamerasTile() }
                    else if selected == "climate" { HouseAppliances(); ComfortRooms() }
                    else if selected == "scenes" {
                        let thermostat = model.home.entities[role: RolesStore.current.roles.thermostat]
                        if thermostat?.state == "off" { Text("Thermostat is Off · scenes paused").ofont(.body) }
                        HouseScenesTile().disabled(thermostat?.state == "off")
                    }
                    else { LightsTile(limit: Int.max); MediaGroups(); CamerasTile() }
                    Button("Done") { selected = nil }.buttonStyle(OButtonStyle(padded: true))
                }.padding(24)
            }
        }
        #if os(tvOS)
        .defaultFocus($focusedRoom, projection.rooms.first?.id)
        .task(id: projection.rooms.first?.id) {
            guard let first = projection.rooms.first?.id else { return }
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { focusedRoom = first }
        }
        #endif
    }
    @ViewBuilder private var boardActions: some View {
        if quiet { Text("Climate · " + climateSummary(model.home.entities[role: RolesStore.current.roles.thermostat])).ofont(.body).foregroundStyle(ink) }
        else { detailButton("Cabin climate", "climate") }
        detailButton("Cameras", "cameras")
        detailButton("All controls", "controls")
        if !model.home.scenes.isEmpty { detailButton("Scenes", "scenes") }
        if model.home.nowPlaying != nil && !quiet { detailButton("Now playing", "controls") }
    }
    private func detailButton(_ title: String, _ id: String) -> some View {
        Button(title) { selected = id }.ofont(.body).buttonStyle(OButtonStyle(padded: true))
            .accessibilityIdentifier("house-detail-" + id)
    }
    @ViewBuilder private func vital(_ title: String, _ value: String, _ caption: String, _ destination: String) -> some View {
        let content = VStack(alignment: .leading, spacing: 5) {
            Text(title).ofont(.secondary, .semibold)
            Text(value).ofont(.title, .bold, mono: title != "Security")
            Text(caption).ofont(.secondary).lineLimit(3).frame(maxWidth: .infinity, alignment: .leading)
        }.frame(maxWidth: .infinity, minHeight: wide ? 135 : 125, alignment: .topLeading).padding(12).foregroundStyle(ink).background(quiet ? Color.black : t.bg)
        if quiet && destination == "climate" {
            content.accessibilityIdentifier("house-vital-" + destination)
        } else {
            Button { selected = destination } label: { content }
                .buttonStyle(OButtonStyle()).accessibilityIdentifier("house-vital-" + destination)
        }
    }
    private func climateSummary(_ entity: HAEntity?) -> String {
        guard let entity, !entity.isUnavailable else { return "Thermostat unavailable" }
        return [entity.state.capitalized, entity["hvac_action"].string,
                entity["temperature"].double.map { "Set \(Int($0.rounded()))°" }].compactMap { $0 }.joined(separator: " · ")
    }
    private var vitals: some View {
        let roles = model.home.flightDayModel["config"]["roles"]
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .top), count: wide && !typeSize.isAccessibilitySize ? 4 : 2), alignment: .leading, spacing: 10) {
            if let id = roles["thermostat"].string {
                let entity = model.home.entities[id]
                vital("Inside", entity?.isUnavailable == false ? entity?["current_temperature"].double.map { "\(Int($0.rounded()))°" } ?? "—" : "—", climateSummary(entity), "climate")
            }
            let lights = projection.rooms.flatMap(\.lights)
            if !lights.isEmpty { vital("Lights", "\(lights.filter(\.on).count)", "of \(lights.count) on", "controls") }
            if let id = roles["security"].string {
                vital("Security", model.home.entities[id]?.state.replacingOccurrences(of: "_", with: " ").capitalized ?? "Unavailable", "Home alarm", "controls")
            }
            if !model.home.flightDayModel["checks"].isNull {
                vital(quiet ? "House check" : "Systems check", "\(model.home.checks.count)", model.home.checks.first.map { "Needs attention · " + $0.title } ?? "Nothing needs you", "checks")
            }
        }
    }
    private func roomCard(_ room: HouseRooms.Room) -> some View {
        VStack(alignment: .leading, spacing: 6 * u) {
            HStack { Text(room.name).ofont(.body, .semibold).lineLimit(2); Spacer(); if room.outdoor { Text("Outdoor").ofont(.secondary) } }
            ForEach(Array(room.boardReadings.enumerated()), id: \.offset) { _, reading in
                if let id = reading.temperature, let e = model.home.entities[id], !e.isUnavailable,
                   let value = reading.atThermostat ? e["current_temperature"].double : Double(e.state) {
                    Text("\(Int(value.rounded()))°" + (reading.humidity.flatMap { model.home.entities[$0] }.flatMap { Double($0.state) }.map { " · \(Int($0))%" } ?? "") + (reading.atThermostat ? " · at thermostat" : "")).ofont(.body, .bold)
                    if let at = e.lastUpdated { Text("as of " + Fmt.time(at)).ofont(.secondary) }
                }
            }
            Text(room.lights.contains(where: \.on) ? "\(room.lights.filter(\.on).count) of \(room.lights.count) \(room.lights.count == 1 ? "light" : "lights") on" : "Off").ofont(.secondary)
            if wide { ForEach(room.cardLights.prefix(television ? 2 : 3)) { d in
                HStack { Text(d.shortName); Spacer(); Text(d.on ? d.kind == "switch" || quiet ? "On" : "\(Int(d.level.rounded()))%" : "Off").bold() }
                    .ofont(.secondary).padding(6).foregroundStyle(d.on && !quiet ? t.onLit : ink)
                    .background(d.on && !quiet ? t.lit : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            } }
            ForEach(room.boardDevices.prefix(television ? 0 : 2)) { d in Text(d.shortName + " · " + (d.state ?? "Unavailable")).ofont(.secondary).lineLimit(2) }
            let more = max(0, room.lights.count - (television ? 2 : 3)) + max(0, room.boardDevices.count - (television ? 0 : 2))
            if more > 0 { Text("+ \(more) more ›").ofont(.secondary) }
        }.foregroundStyle(ink).frame(maxWidth: .infinity, minHeight: wide ? (television ? 240 : 210) : 0, alignment: .topLeading).padding(television ? 10 : 14 * u)
            .background {
                RoundedRectangle(cornerRadius: t.radius).fill(quiet ? Color.black : t.bg)
                if room.lit && !quiet {
                    RoundedRectangle(cornerRadius: t.radius).fill(LinearGradient(stops: [.init(color: t.lit.opacity(0.05 + 0.13 * Double(room.strength) / 100), location: 0), .init(color: .clear, location: 0.58)], startPoint: .top, endPoint: .bottom))
                }
            }
            .overlay(alignment: .top) { if room.lit && !quiet { Rectangle().fill(t.lit).frame(height: 4) } }
            .accessibilityElement(children: .combine)
    }
    @ViewBuilder private func light(_ device: HouseRooms.Device) -> some View {
        if let entity = model.home.entities[device.id] {
            if model.home.canControl(device.id) {
                if quiet {
                    Button(device.shortName + " · " + (device.on ? "On" : "Off")) { Task { await model.home.toggle(entity) } }
                        .ofont(.body).buttonStyle(OButtonStyle(padded: true)).frame(minHeight: 44)
                        .accessibilityLabel(entity.name + ", " + (device.on ? "On" : "Off"))
                        .accessibilityHint(device.on ? "Turn off" : "Turn on")
                } else { LightRow(entity).frame(minHeight: 44) }
            }
            else { Text(device.shortName + " · " + (device.on ? "On" : "Off")).ofont(.body) }
        }
    }
    private var houseChecks: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(quiet ? "House check" : "Systems check").ofont(.title).accessibilityLabel("House check")
            ForEach(model.home.checks) { check in
                Text("Needs attention · " + check.title).ofont(.body, .semibold)
                Text(check.detail).ofont(.secondary)
                if !quiet, HouseRooms.safeFix(check.action), let action = check.allowedAction, model.home.canControl(action.entityID) {
                    Button(action.label) { Task { await model.home.runIntegrationCheck(check) } }
                        .buttonStyle(OButtonStyle(padded: true)).disabled(!model.home.canRunIntegrationCheck(check))
                }
            }
        }
    }
}

public struct HouseWatchVitals: View {
    @Environment(AppModel.self) private var model
    public init() {}
    public var body: some View {
        let roles = model.home.flightDayModel["config"]["roles"]
        VStack(alignment: .leading, spacing: 4) {
            if let id = roles["thermostat"].string, let e = model.home.entities[id] {
                Text("Inside · " + (e.isUnavailable ? "Unavailable" : e["current_temperature"].double.map { "\(Int($0.rounded()))°" } ?? "Unavailable"))
            }
            if !model.home.lights.isEmpty { Text("Lights · \(model.home.lightsOn) of \(model.home.lights.count) on") }
            if let id = roles["security"].string, let e = model.home.entities[id] { Text("Security · " + e.state.replacingOccurrences(of: "_", with: " ").capitalized) }
            if !model.home.flightDayModel["checks"].isNull { Text("House check · \(model.home.checks.count)") }
        }.ofont(.secondary).accessibilityIdentifier("house-watch-vitals")
    }
}
