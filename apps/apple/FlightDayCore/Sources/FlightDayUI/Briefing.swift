import SwiftUI
import FlightDayCore

/// The morning briefing: weather (with any severe alerts), today's events, what is due next, the next launch, three
/// headlines, the astronomy picture of the day and what is left of the plans. Everything shown is live; a section with
/// nothing to show is left out. The wake briefing stays until Done or the house's shared deadline.
public struct BriefingView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    @FocusState private var doneFocused: Bool
    @State private var openedAt = Date.now
    private var expiry: Date { model.home.briefingDuration.expiry(wakeDeadline: until, openedAt: openedAt) }
    var onSnooze: (() -> Void)?
    var onUp: (() -> Void)?
    var until: Date?
    var onDone: () -> Void

    public init(onSnooze: (() -> Void)? = nil, onUp: (() -> Void)? = nil, until: Date? = nil, onDone: @escaping () -> Void) {
        self.onSnooze = onSnooze; self.until = until; self.onDone = onDone
        self.onUp = onUp
    }

    public var body: some View {
        GeometryReader { geo in
            let wide = geo.size.width > 760 * u
            ScrollView {
                VStack(alignment: .leading, spacing: 14 * u) {
                    GoNoGoLine()
                    header
                    if !model.comfortQuiet, let line = model.home.smartComfort.briefingLine { TimeText(ClockPreferences.inline(line)).ofont(.secondary) }
                    TrainingView(surface: "briefing")
                    IntegrationLines(surface: "briefing")
                    IntegrationChecksBriefingLine(close: onDone)
                    if wide {
                        HStack(alignment: .top, spacing: 14 * u) {
                            VStack(spacing: 12 * u) { weather; HouseCheckBriefingLine(close: onDone); SleepTile(); today; due }.frame(maxWidth: .infinity)
                            VStack(spacing: 12 * u) { launch; headlines; picture }.frame(maxWidth: .infinity)
                        }
                    } else {
                        weather; HouseCheckBriefingLine(close: onDone); SleepTile(); today; due; launch; headlines; picture
                    }
                }
                .padding(22 * u)
                .frame(maxWidth: 1100 * u)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
            // Plan limits stay pinned under the scrolling content, so they are in view on every screen without scrolling.
            .safeAreaInset(edge: .bottom, spacing: 0) { limits }
        }
        .background(t.bg4.opacity(0.94).ignoresSafeArea())
        // Apple TV: start on Done at the top, not on the first row further down (which would scroll the header away).
        .defaultFocus($doneFocused, true)
        .onAppear { model.onBriefing?(expiry) }
        .onDisappear { model.onBriefingEnd?() }
        .onChange(of: expiry) { _, end in model.onBriefing?(end) }
        .task(id: expiry) {
            let wait = expiry.timeIntervalSinceNow
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            if !Task.isCancelled { onDone() }
        }
    }

    private var showsBuilderDesk: Bool { model.personalContext.showsBuilderDesk }
    private func filtered(_ events: [AgendaEvent]) -> [AgendaEvent] { model.personalContext.visible(events) }

    private var header: some View {
        let hour = Calendar.current.component(.hour, from: .now)
        let date = Text(Date.now.formatted(.dateTime.weekday(.wide).month(.wide).day())).ofont(.body).foregroundStyle(t.fg).lineLimit(1)
        return VStack(alignment: .leading, spacing: 2 * u) {
            if until != nil, let alarm = model.home.alarmContext {
                TimeText(model.home.alarmIsUp ? "Up · \(alarm.snoozes ?? 0) snoozes" : "LIFTOFF \(alarm.launchAt.map(Fmt.time) ?? "—") · UP BY \(alarm.deadline.map(Fmt.time) ?? "—") · \(ClockPreferences.inline(alarm.deadlineReason ?? ""))")
                    .ofont(.secondary).foregroundStyle(t.org).lineLimit(2)
            }
            Text((hour < 4 ? "Good evening" : hour < 12 ? "Good morning" : hour < 18 ? "Good afternoon" : "Good evening").uppercased())
                .ofont(.eyebrow, .semibold).tracking(1.15 * u).foregroundStyle(t.org)
            ForEach(Array(model.briefingWeatherLines.enumerated()), id: \.offset) { _, line in
                TimeText(line.text).ofont(.secondary)
            }
            if let source = model.briefingWeatherLines.first?.source {
                if source != "Apple Weather" { Text(source).ofont(.eyebrow) }
            }
            if let rain = model.rainHint { TimeText(ClockPreferences.inline(rain)).ofont(.secondary).foregroundStyle(t.org) }
            RainAttribution()
            // One line where it fits (iPad, Mac, TV); on a phone the date drops under the clock and the buttons shorten.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 10 * u) {
                    HStack(alignment: .firstTextBaseline, spacing: 12 * u) {
                        ClockText().ofont(.count, .bold, mono: true).foregroundStyle(t.fg2).fixedSize()
                        date.fixedSize()
                    }
                    .accessibilityElement(children: .combine)
                    Spacer(minLength: 8 * u)
                    actions(compact: false)
                }
                VStack(alignment: .leading, spacing: 2 * u) {
                    HStack(alignment: .center, spacing: 8 * u) {
                        ClockText().ofont(.count, .bold, mono: true).foregroundStyle(t.fg2).fixedSize()
                        Spacer(minLength: 4 * u)
                        actions(compact: true)
                    }
                    date
                }
            }
        }
    }

    @ViewBuilder private func actions(compact: Bool) -> some View {
        BackToBedButton()
        if let onSnooze {
            Button(action: onSnooze) { Label(compact ? "Snooze" : model.home.snoozeLabel, systemImage: "zzz").ofont(.secondary, .semibold).labelStyle(.titleAndIcon).obuttonLabel(u) }
                .buttonStyle(OButtonStyle()).accessibilityLabel(model.home.snoozeLabel)
        }
        if until != nil, model.home.alarmContext?.final == true, !model.home.alarmIsUp {
            AlarmHoldButton("I'm up", symbol: "checkmark", action: onUp ?? onDone).focused($doneFocused)
        } else {
            let needsUp = onUp != nil && !model.home.alarmIsUp
            Button(action: needsUp ? (onUp ?? onDone) : onDone) { Label(needsUp ? "I'm up" : "Done", systemImage: "checkmark").ofont(.secondary, .bold).labelStyle(.titleAndIcon).obuttonLabel(u) }
                .buttonStyle(OButtonStyle(prominent: true))
                .focused($doneFocused)
        }
    }

    @ViewBuilder private var weather: some View {
        ForEach(model.alerts.prefix(2)) { a in
            HStack(alignment: .firstTextBaseline, spacing: 8 * u) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 13 * u)).foregroundStyle(a.isSevere ? t.red : t.org)
                VStack(alignment: .leading, spacing: 2 * u) {
                    Text(a.event).ofont(.body, .semibold).foregroundStyle(t.fg2)
                    TimeText(a.ends.map { "until \($0.formatted(.dateTime.weekday(.abbreviated))) \(Fmt.time($0))" } ?? a.headline).ofont(.chip).foregroundStyle(t.fg).lineLimit(2)
                }
                Spacer(minLength: 0)
            }
            .padding(12 * u)
            .background((a.isSevere ? t.red : t.org).opacity(0.14), in: RoundedRectangle(cornerRadius: t.radius * min(u, 1.6), style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: t.radius * min(u, 1.6), style: .continuous).strokeBorder((a.isSevere ? t.red : t.org).opacity(0.45), lineWidth: 1))
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Weather alert: \(a.event)")
        }
        WeatherTile()
    }

    #if FLIGHTDAY_HOUSE
    /// Plan limits as one quiet strip (the full tile lives in Status): one row where it fits, short names on a phone.
    @ViewBuilder private var limits: some View {
        if showsBuilderDesk && !model.limits.isEmpty {
            VStack(spacing: 0) {
                Hairline()
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 18 * u) {
                        Text("PLAN LIMITS").ofont(.eyebrow, .semibold).tracking(1.1 * u).foregroundStyle(t.mut).fixedSize()
                        ForEach(model.limits) { limitRow($0, short: false) }
                        Spacer(minLength: 0)
                    }
                    HStack(spacing: 14 * u) {
                        ForEach(model.limits) { limitRow($0, short: true) }
                        Spacer(minLength: 0)
                    }
                    VStack(alignment: .leading, spacing: 6 * u) {
                        ForEach(model.limits) { limitRow($0, short: false) }
                    }
                }
                .padding(.horizontal, 26 * u).padding(.vertical, 9 * u)
                .frame(maxWidth: 1100 * u, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .background(t.bg4)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Plan limits")
        }
    }

    /// "Claude" when every limit covers the same window, otherwise "Claude wk" / "Claude 5h".
    private func shortName(_ l: Hub.PlanLimit) -> String {
        if Set(model.limits.map(\.window)).count <= 1 { return l.label }
        return "\(l.label) \(l.window == "seven_day" ? "wk" : l.window == "five_hour" ? "5h" : l.windowLabel)"
    }

    private func limitRow(_ l: Hub.PlanLimit, short: Bool) -> some View {
        HStack(spacing: 8 * u) {
            Text(short ? shortName(l) : "\(l.label) \(l.windowLabel)").ofont(.secondary, .medium).foregroundStyle(t.fg2).lineLimit(1).fixedSize()
            Meter(l.usedPercent / 100, color: l.usedPercent >= 90 ? t.red : l.label.localizedCaseInsensitiveContains("codex") ? t.cyn : t.yel).frame(width: (short ? 64 : 90) * u)
            Text("\(Int(l.usedPercent.rounded()))%").ofont(.chip, .semibold, mono: true).foregroundStyle(t.fg2).fixedSize()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(l.label) \(l.windowLabel): \(Int(l.usedPercent.rounded())) percent used")
    }

    #else
    private var limits: some View { EmptyView() }
    #endif

    private var today: some View {
        let now = DisplayClock.now
        let tomorrow = ParityRules.tomorrowLeads(model.visibleAgendaEvents, now: now)
        let list = ParityRules.agenda(filtered(model.agenda.events), now: now)
        let connected = model.agenda.source == .eventKit || model.agenda.source == .homeAssistant || model.agenda.source == .phone
        return Group {
            if connected {
                Tile(tomorrow ? "Tomorrow" : "Today", fill: false) {
                    Text(list.isEmpty ? "" : "\(list.count) event\(list.count == 1 ? "" : "s")").ofont(.eyebrow, .regular, mono: true).foregroundStyle(t.mut)
                } content: {
                    if list.isEmpty { Standby("calendar", "Nothing on the calendar today") }
                    else { VStack(spacing: 0) { ForEach(list.prefix(5)) { AgendaRow($0) } } }
                }
            }
        }
    }

    @ViewBuilder private var due: some View { DueNextTile() }

    /// Space today: the lead mission, the next two launches inside two days, and the next ISS pass over home.
    @ViewBuilder private var launch: some View {
        let lead = model.space.selection.headline
        let rest = model.space.upcoming.filter { $0.id != lead?.id && $0.precise && $0.net.timeIntervalSinceNow < 48 * 3600 && $0.net.timeIntervalSinceNow > -3600 }.prefix(2)
        if lead != nil || model.nextPass != nil {
            Tile("Space", fill: false) {
                VStack(spacing: 0) {
                    if let l = lead { spaceRow(l.isInFlight ? "IN FLIGHT" : l.isLive() ? "LIVE" : "NEXT", "\(l.rocket) · \(l.mission)", l.isLive() ? l.statusName : Fmt.when(l.net, precise: l.precise), live: l.isLive()) }
                    ForEach(Array(rest)) { l in
                        Hairline()
                        spaceRow(Calendar.current.isDateInToday(l.net) ? "TODAY" : "SOON", "\(l.rocket) · \(l.mission)", Fmt.when(l.net), live: false)
                    }
                    if let p = model.nextPass {
                        if lead != nil { Hairline() }
                        spaceRow("ISS", "Overhead \(Fmt.when(p.rise))", p.summary, live: false)
                    }
                }
            }
        }
    }

    private func spaceRow(_ tag: String, _ title: String, _ sub: String, live: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10 * u) {
            Text(tag).ofont(.eyebrow, .semibold).tracking(1 * u).foregroundStyle(live ? t.red : t.org).frame(width: 62 * u, alignment: .leading)
            VStack(alignment: .leading, spacing: 2 * u) {
                TimeText(title).ofont(.secondary, .semibold).foregroundStyle(t.fg2).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                TimeText(ClockPreferences.inline(sub)).ofont(.chip).foregroundStyle(t.fg).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 8 * u)
        .accessibilityElement(children: .combine)
    }

    /// Three headlines: the top space story plus general news when wallhub provides it.
    @ViewBuilder private var headlines: some View {
        let general = Array(model.headlines.prefix(2))
        let list = Array(model.space.news.prefix(general.isEmpty ? 3 : 1)) + general
        if !list.isEmpty {
            Tile("News", fill: false) {
                if model.hubIsStale { AsOf(model.hubAt, stale: true) }
            } content: {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(list) { n in
                        Button { if let url = n.url { openURL(url) } } label: {
                            VStack(alignment: .leading, spacing: 2 * u) {
                                Text(n.title).ofont(.secondary, .medium).foregroundStyle(t.fg2).lineLimit(2).multilineTextAlignment(.leading)
                                Text(n.site).ofont(.eyebrow).foregroundStyle(t.fg)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 7 * u)
                        }
                        .buttonStyle(RowButtonStyle())
                        if n.id != list.last?.id || model.aiBrief != nil { Hairline() }
                    }
                    // One line from the day's AI brief.
                    if RolesStore.current.modules.ai_brief, showsBuilderDesk, let b = model.aiBrief?.bullets.first {
                        Button { if let url = b.url { openURL(url) } } label: {
                            VStack(alignment: .leading, spacing: 2 * u) {
                                Text(b.text).ofont(.secondary, .medium).foregroundStyle(t.fg2).lineLimit(3).multilineTextAlignment(.leading)
                                Text("AI brief" + (b.sourceTitle.isEmpty ? "" : " · \(b.sourceTitle)")).ofont(.eyebrow).foregroundStyle(t.fg).lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 7 * u)
                        }
                        .buttonStyle(RowButtonStyle())
                    }
                }
            }
        }
    }

    @ViewBuilder private var picture: some View {
        if let apod = model.backgrounds.apod {
            Tile("Picture of the day", fill: false) {
                VStack(alignment: .leading, spacing: 8 * u) {
                    RemoteImage(apod.url, maxPixel: 900) { t.bg3 }
                        .frame(maxWidth: .infinity).frame(height: 170 * u)
                        .clipShape(RoundedRectangle(cornerRadius: 8 * min(u, 1.6), style: .continuous))
                    Text(apod.title).ofont(.secondary, .semibold).foregroundStyle(t.fg2).lineLimit(2)
                    Text(apod.credit).ofont(.eyebrow).foregroundStyle(t.mut).lineLimit(1)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// Due items from a school calendar in Home Assistant. A tap uses the Continue training destination
/// when installed; otherwise it opens the item's own Canvas URL when present.
public struct DueNextTile: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    var limit: Int
    var crew: Set<String>?
    public init(limit: Int = 5, crew: Set<String>? = nil) { self.limit = limit; self.crew = crew }

    public var body: some View {
        let hidden = crew.map { RolesStore.current.privateSources(excluding: $0) } ?? []
        let visible = model.visibleDueItems.filter { !hidden.contains($0.calendar) }
        let list = Array(visible.prefix(limit))
        switch model.dueState {
        case .hidden: EmptyView()
        case .loading:
            Tile("Due next", fill: false) { Text("loading").ofont(.eyebrow, .regular, mono: true).foregroundStyle(t.mut) } content: { DueSkeleton() }
        case .failed:
            Tile("Due next", fill: false) {
                Text("The due sources did not answer. Trying again.").ofont(.secondary).foregroundStyle(t.fg).fixedSize(horizontal: false, vertical: true)
            }
        case .loaded:
            Tile("Due next", fill: false) {
                if model.dueIsStale { AsOf(model.dueLoadedAt, stale: true) }
                else if !list.isEmpty { Text("\(visible.count) in 10 days").ofont(.eyebrow, .regular, mono: true).foregroundStyle(t.mut) }
            } content: {
                if list.isEmpty {
                    Text("Nothing due in the next 10 days.").ofont(.secondary).foregroundStyle(t.fg)
                } else {
                    rows(list).dimmedWhenStale(model.dueIsStale)
                }
            }
        }
    }

    private func rows(_ list: [AgendaEvent]) -> some View {
        VStack(spacing: 0) {
            ForEach(list) { e in
                Button { open(e) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 10 * u) {
                        VStack(alignment: .leading, spacing: 3 * u) {
                            Text(e.plainTitle).ofont(.secondary, .medium).foregroundStyle(t.fg2).lineLimit(2).multilineTextAlignment(.leading)
                            if let c = e.course { Text(c).ofont(.eyebrow, .semibold, mono: true).foregroundStyle(t.fg) }
                        }
                        Spacer(minLength: 6 * u)
                        TimeText(e.dueLabel()).ofont(.chip, .regular, mono: true)
                            .foregroundStyle(Calendar.current.isDateInToday(e.start) || Calendar.current.isDateInTomorrow(e.start) ? t.org : t.fg).fixedSize()
                    }
                    .padding(.vertical, 8 * u)
                    .contentShape(Rectangle())
                }
                .buttonStyle(RowButtonStyle())
                .accessibilityLabel("\(e.plainTitle), \(e.course ?? ""), due \(e.dueLabel())")
                .accessibilityHint("Opens the due item")
                if e.id != list.last?.id { Hairline() }
            }
        }
    }

    private func open(_ e: AgendaEvent) {
        guard let destination = Training.dueURL(itemURL: e.url, installed: Training.isInstalled) else { return }
        #if os(watchOS)
        openURL(destination)
        #else
        openURL(destination) { handled in
            if !handled, Training.allows(destination), let fallback = Training.dueURL(itemURL: e.url, installed: false) { openURL(fallback) }
        }
        #endif
    }
}

/// Placeholder rows while a school calendar in Home Assistant is being read, keeping the tile in place.
struct DueSkeleton: View {
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    @Environment(\.calm) private var reduceMotion
    @State private var dim = false
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(0..<3, id: \.self) { i in
                HStack(spacing: 10 * u) {
                    VStack(alignment: .leading, spacing: 6 * u) {
                        Capsule().fill(t.sel).frame(width: [190, 150, 220][i] * u, height: 9 * u)
                        Capsule().fill(t.sel).frame(width: 64 * u, height: 7 * u)
                    }
                    Spacer(minLength: 6 * u)
                    Capsule().fill(t.sel).frame(width: 56 * u, height: 8 * u)
                }
                .padding(.vertical, 9 * u)
                if i < 2 { Hairline() }
            }
        }
        .opacity(dim ? 0.45 : 1)
        .onAppear { if !reduceMotion { withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { dim = true } } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading due items")
    }
}
