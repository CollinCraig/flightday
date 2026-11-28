import SwiftUI
import AVKit
import AVFoundation
import FlightDayCore
#if canImport(WebKit) && (os(iOS) || os(macOS))
import WebKit
#endif

// MARK: - Webcast on this device

public enum Webcast {
    public static func youTubeID(_ url: URL) -> String? {
        guard let host = url.host?.lowercased() else { return nil }
        if host.contains("youtu.be") { return url.pathComponents.dropFirst().first }
        guard host.contains("youtube.com") else { return nil }
        if let v = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "v" })?.value { return v }
        let parts = url.pathComponents
        if let i = parts.firstIndex(where: { ["live", "embed", "shorts"].contains($0) }), parts.indices.contains(i + 1) { return parts[i + 1] }
        return nil
    }
    public static func isHLS(_ url: URL) -> Bool { url.pathExtension.lowercased() == "m3u8" }

    /// How a webcast address may be shown.
    public enum Presentation: Equatable, Sendable {
        /// HLS, played in place by AVPlayer.
        case stream(URL)
        /// The inline YouTube player for this video id.
        case youTube(id: String)
        /// Public builds: a plain "Open webcast" link to the system browser. Never loaded inside the app.
        case browser(URL)
        /// House builds only: the provider's page inside the app, as before.
        case page(URL)
        /// Public builds: not an https address, so nothing is loaded or offered.
        case unavailable
    }

    /// Public builds embed only a checked YouTube id on a YouTube host, send every other https webcast to the browser,
    /// and load nothing that is not https. House builds keep their earlier behaviour.
    public static func presentation(for url: URL) -> Presentation {
        guard url.scheme?.lowercased() == "https", url.host?.isEmpty == false else { return .unavailable }
        if isHLS(url) { return .stream(url) }
        if let id = embeddableYouTubeID(url) { return .youTube(id: id) }
        return .browser(url)
    }

    /// The video id only when the host is YouTube's own and the id matches `^[A-Za-z0-9_-]{11}$`.
    public static func embeddableYouTubeID(_ url: URL) -> String? {
        guard isYouTubeHost(url), let id = youTubeID(url), isYouTubeVideoID(id) else { return nil }
        return id
    }
    /// Exactly 11 characters from A-Z, a-z, 0-9, `_` and `-`. A trailing newline does not pass.
    public static func isYouTubeVideoID(_ id: String) -> Bool {
        id.unicodeScalars.count == 11 && id.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "_" || $0 == "-") }
    }
    /// youtube.com, any subdomain of it, or youtu.be. A host that only contains those words does not count.
    public static func isYouTubeHost(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "youtube.com" || host.hasSuffix(".youtube.com") || host == "youtu.be"
    }

    /// What the muted ambient background may play for the wall hub's live stream.
    public enum AmbientStream: Equatable, Sendable {
        /// HLS, played muted by AVPlayer.
        case native(URL)
        /// The muted YouTube embed for this video id.
        case youTube(id: String)
    }

    /// Public builds give the ambient stream the same policy as the Flight Director webcast (`presentation(for:)`):
    /// https HLS plays natively, a checked YouTube id on a YouTube host plays in the embed, and anything else (a provider
    /// page included) shows nothing (nil). House builds keep their earlier ambient behaviour. (Ported from SEC-05, f9d2e73.)
    public static func ambientStream(for url: URL) -> AmbientStream? {
        switch presentation(for: url) {
        case .stream(let stream): return .native(stream)
        case .youTube(let id): return .youTube(id: id)
        case .browser, .page, .unavailable: return nil
        }
    }
}

/// Plays the webcast in place: AVPlayer for HLS, an inline YouTube embed on iPhone / iPad / Mac.
/// Public builds offer every other https webcast as a link to the browser (see `Webcast.presentation(for:)`).
/// tvOS has no web view, so a YouTube-only webcast hands off to the YouTube app there.
public struct WebcastPlayer: View {
    let url: URL
    var muted: Bool
    @Environment(\.openURL) private var openURL
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    @State private var player: AVPlayer?
    public init(url: URL, muted: Bool = false) { self.url = url; self.muted = muted }

    public var body: some View {
        Group {
            switch Webcast.presentation(for: url) {
            case .stream(let stream):
                VideoPlayer(player: player)
                    .onAppear { player = AVPlayer(url: stream); player?.isMuted = muted; player?.play() }
                    .onDisappear { player?.pause(); player = nil }
            case .youTube(let id):
                #if canImport(WebKit) && (os(iOS) || os(macOS))
                WebcastWebView(content: .youTube(id), chromeless: muted)
                #else
                handOff(url, youTubeID: id)
                #endif
            case .page(let page):
                #if canImport(WebKit) && (os(iOS) || os(macOS))
                if !muted { browserLink(page) }
                #else
                handOff(page, youTubeID: nil)
                #endif
            case .browser(let link):
                // A muted ambient stream has no controls, so it shows nothing rather than a link.
                if !muted {
                    #if canImport(WebKit) && (os(iOS) || os(macOS))
                    browserLink(link)
                    #else
                    handOff(link, youTubeID: nil)
                    #endif
                }
            case .unavailable:
                if !muted {
                    Text("Flight Day opens only secure (https) webcast links.").ofont(.secondary).foregroundStyle(t.fg)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .background(Color.black)
    }

    private var hostName: String { url.host?.replacingOccurrences(of: "www.", with: "") ?? "the web" }

    /// A plain link to the system browser. The page never loads inside Flight Day.
    private func browserLink(_ link: URL) -> some View {
        VStack(spacing: 14 * u) {
            Text("This webcast is on \(hostName)").ofont(.title, .semibold).foregroundStyle(t.fg2)
            Text("It opens in your browser.").ofont(.secondary).foregroundStyle(t.fg)
            Button { openURL(link) } label: { Label("Open webcast", systemImage: "arrow.up.right.square").ofont(.body, .semibold).obuttonLabel(u) }
                .buttonStyle(OButtonStyle(prominent: true))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Apple TV and Apple Watch have no web view: the webcast opens in its own app.
    private func handOff(_ link: URL, youTubeID id: String?) -> some View {
        VStack(spacing: 14 * u) {
            Text("This webcast is on \(hostName)").ofont(.title, .semibold).foregroundStyle(t.fg2)
            Text("Apple TV apps cannot embed it — it opens in its own app.").ofont(.secondary).foregroundStyle(t.fg)
            Button {
                #if os(tvOS)
                if let id, let app = URL(string: "youtube://www.youtube.com/watch?v=\(id)") { openURL(app) { ok in if !ok { openURL(link) } } }
                else { openURL(link) }
                #else
                openURL(link)
                #endif
            } label: { Label("Open webcast", systemImage: "play.fill").ofont(.body, .semibold).obuttonLabel(u) }
                .buttonStyle(OButtonStyle(prominent: true))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

#if canImport(WebKit) && (os(iOS) || os(macOS))
/// What the in-app web view may load: the generated YouTube embed, or (House builds only) the provider's page.
enum WebcastWebContent: Equatable {
    case youTube(String)
}

private func makeWebcastView(_ content: WebcastWebContent, chromeless: Bool) -> WKWebView {
    let cfg = WKWebViewConfiguration()
    #if os(iOS)
    cfg.allowsInlineMediaPlayback = true
    #endif
    cfg.mediaTypesRequiringUserActionForPlayback = []
    let view = WKWebView(frame: .zero, configuration: cfg)
    #if os(iOS)
    view.isOpaque = false
    view.backgroundColor = .black
    view.scrollView.isScrollEnabled = false
    #endif
    switch content {
    case .youTube(let id):
        // Muted autoplay; one tap un-mutes. The base URL gives the embed a referrer, which YouTube requires.
        let html = """
        <html><head><meta name="viewport" content="width=device-width,initial-scale=1"><style>html,body{margin:0;height:100%;background:#000}iframe{border:0;width:100%;height:100%}</style></head>
        <body><iframe src="https://www.youtube.com/embed/\(id)?autoplay=1&mute=1&playsinline=1&rel=0&modestbranding=1\(chromeless ? "&controls=0&disablekb=1&iv_load_policy=3" : "")" allow="autoplay; encrypted-media; picture-in-picture; fullscreen" allowfullscreen></iframe></body></html>
        """
        view.loadHTMLString(html, baseURL: URL(string: "https://flightday.app"))
    }
    return view
}
#if os(iOS)
struct WebcastWebView: UIViewRepresentable {
    let content: WebcastWebContent
    var chromeless = false
    func makeUIView(context: Context) -> WKWebView { makeWebcastView(content, chromeless: chromeless) }
    func updateUIView(_ view: WKWebView, context: Context) {}
}
#else
struct WebcastWebView: NSViewRepresentable {
    let content: WebcastWebContent
    var chromeless = false
    func makeNSView(context: Context) -> WKWebView { makeWebcastView(content, chromeless: chromeless) }
    func updateNSView(_ view: WKWebView, context: Context) {}
}
#endif
#endif

// MARK: - Flight Director

/// Pre-launch board (T-, NET, stage diagram, milestone rail, globe at the pad, weather, objective) that hands over to the
/// webcast only once the launch is live — the stream is not mounted before that unless forced.
public struct FlightDirectorView: View {
    let initial: Launch
    var onClose: () -> Void
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    @State private var forceStream = false
    @State private var padWeather: SpaceAPI.PadWeather?

    public init(_ launch: Launch, onClose: @escaping () -> Void) { self.initial = launch; self.onClose = onClose }

    private var launch: Launch { model.space.launches.first { $0.id == initial.id } ?? initial }

    struct Milestone: Identifiable { let id: String; let offset: TimeInterval }
    /// Typical ascent timeline — shown as a guide, not vehicle telemetry.
    static let milestones: [Milestone] = [
        .init(id: "Range open", offset: -3600), .init(id: "Propellant load", offset: -2100), .init(id: "Auto-sequence", offset: -60),
        .init(id: "Liftoff", offset: 0), .init(id: "Max-Q", offset: 72), .init(id: "MECO", offset: 150), .init(id: "SECO", offset: 520),
    ]

    public var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let l = launch
            let streaming = (l.isLive(now: ctx.date) || forceStream) && l.webcastURL != nil
            ZStack {
                t.bg4.ignoresSafeArea()
                if streaming, let url = l.webcastURL {
                    VStack(spacing: 0) {
                        header(l, now: ctx.date, compact: true).padding(.horizontal, 18 * u).padding(.vertical, 10 * u)
                        WebcastPlayer(url: url).id(url)
                    }
                } else {
                    GeometryReader { geo in
                        let wide = geo.size.width > geo.size.height * 1.15 && geo.size.width > 700
                        ScrollView {
                            VStack(alignment: .leading, spacing: 16 * u) {
                                header(l, now: ctx.date, compact: false)
                                if wide {
                                    HStack(alignment: .top, spacing: 18 * u) {
                                        left(l, now: ctx.date).frame(width: geo.size.width * 0.4)
                                        right(l, now: ctx.date, globeHeight: max(240 * u, geo.size.height * 0.46))
                                    }
                                } else {
                                    left(l, now: ctx.date)
                                    right(l, now: ctx.date, globeHeight: 260 * u)
                                }
                            }
                            .padding(22 * u)
                            .frame(minHeight: geo.size.height, alignment: .top)
                        }
                        .scrollIndicators(.hidden)
                    }
                }
            }
        }
        .onAppear { router.selectedLaunchID = initial.id }
        .task(id: initial.id) {
            if let la = initial.padLatitude, let lo = initial.padLongitude { padWeather = await SpaceAPI.padWeather(latitude: la, longitude: lo, at: launch.net) }
        }
    }

    private func header(_ l: Launch, now: Date, compact: Bool) -> some View {
        HStack(alignment: .center, spacing: 12 * u) {
            VStack(alignment: .leading, spacing: 3 * u) {
                Text(compact ? (l.isInFlight ? "IN FLIGHT" : "LIVE") : (l.net > .now ? "FLIGHT DIRECTOR · PRE-LAUNCH" : "FLIGHT DIRECTOR")).ofont(.eyebrow, .semibold).tracking(1.15 * u).foregroundStyle(compact ? t.red : t.mut)
                Text("\(l.rocket) · \(l.mission)").ofont(compact ? 15 : 20, .semibold).foregroundStyle(t.fg2).lineLimit(2)
            }
            Spacer(minLength: 8 * u)
            if compact { CountdownText(to: l.net).ofont(.title, .semibold, mono: true).foregroundStyle(t.fg2) }
            TrackButton(l)
            Button(action: onClose) { Label("Close", systemImage: "xmark").ofont(.chip, .semibold).labelStyle(.titleAndIcon).padding(.horizontal, 10 * u).padding(.vertical, 5 * u) }
                .buttonStyle(OButtonStyle()).clipShape(Capsule())
                #if os(iOS) || os(macOS)
                .keyboardShortcut(.cancelAction)
                #endif
        }
    }

    private func left(_ l: Launch, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 14 * u) {
            if l.precise {
                CountdownText(to: l.net).ofont(.clockHero, .bold, mono: true).foregroundStyle(t.countdownColor(l.net, now: now)).minimumScaleFactor(0.5).lineLimit(1)
            } else {
                TimeText("NET \(Fmt.when(l.net, precise: false))").ofont(.count, .bold, mono: true).foregroundStyle(t.fg2)
            }
            VStack(alignment: .leading, spacing: 3 * u) {
                TimeText("NET \(l.net.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())) \(Fmt.time(l.net)) \(TimeZone.current.abbreviation(for: l.net) ?? "")").ofont(.secondary, .regular, mono: true).foregroundStyle(t.fg2)
                Text([l.pad, l.location].filter { !$0.isEmpty }.joined(separator: " · ")).ofont(.secondary).foregroundStyle(t.fg).fixedSize(horizontal: false, vertical: true)
                LaunchChips(l).padding(.top, 3 * u)
            }
            Hairline()
            HStack(alignment: .top, spacing: 18 * u) {
                stageDiagram(l)
                milestoneRail(l, now: now)
            }
        }
    }

    private func stageDiagram(_ l: Launch) -> some View {
        let labels: [String] = switch Vehicle(l) {
        case .starship: ["Ship", "Super Heavy"]
        case .falconHeavy: ["Fairing", "Stage 2", "Core + side boosters"]
        case .sls: ["Orion", "Core stage", "Boosters"]
        case .vulcan: ["Fairing", "Centaur", "Booster"]
        default: ["Payload", "Stage 2", "Stage 1"]
        }
        return HStack(alignment: .top, spacing: 8 * u) {
            VehicleBay(l, width: 62, height: 170)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(labels.enumerated()), id: \.offset) { i, s in
                    Text(s).ofont(.eyebrow).foregroundStyle(t.fg).frame(maxHeight: .infinity, alignment: i == 0 ? .top : i == labels.count - 1 ? .bottom : .center)
                }
            }
            .frame(height: 150 * u)
            .padding(.top, 12 * u)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Vehicle: \(l.rocket)")
    }

    private func milestoneRail(_ l: Launch, now: Date) -> some View {
        // Nothing after T-0 is marked done until Launch Library confirms the vehicle is flying.
        let confirmed = l.isInFlight || l.isDone
        // The provider's own timeline when Launch Library has it; otherwise a typical one, labelled as such.
        let published = !l.timeline.isEmpty
        let steps: [Milestone] = published ? l.timeline.prefix(12).map { Milestone(id: $0.label, offset: $0.offset) } : Self.milestones
        let reached: (Milestone) -> Bool = { m in now >= l.net.addingTimeInterval(m.offset) && (m.offset < 0 || confirmed) }
        let current = steps.first { !reached($0) }?.id
        return VStack(alignment: .leading, spacing: 0) {
            Text(published ? "TIMELINE" : "TYPICAL TIMELINE").ofont(.eyebrow, .semibold).tracking(1 * u).foregroundStyle(t.mut).padding(.bottom, 6 * u)
            ForEach(steps) { m in
                let done = reached(m), isCurrent = m.id == current
                HStack(spacing: 8 * u) {
                    Image(systemName: done ? "checkmark.circle.fill" : isCurrent ? "circle.inset.filled" : "circle")
                        .font(.system(size: 11 * u)).foregroundStyle(done ? t.grn : isCurrent ? t.acc : t.dim)
                    Text(m.id).ofont(.secondary, isCurrent ? .semibold : .regular).foregroundStyle(done || isCurrent ? t.fg2 : t.fg)
                    Spacer(minLength: 6 * u)
                    Text((m.offset < 0 ? "T-" : "T+") + Countdown.clock(abs(m.offset))).ofont(.eyebrow, .regular, mono: true).foregroundStyle(t.mut)
                }
                .padding(.vertical, 4.5 * u)
                .accessibilityElement(children: .combine)
                .accessibilityValue(done ? "done" : isCurrent ? "next" : "pending")
            }
            if now > l.net, !confirmed, l.precise {
                Text("Awaiting liftoff confirmation").ofont(.eyebrow).foregroundStyle(t.org).padding(.top, 4 * u)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func right(_ l: Launch, now: Date, globeHeight: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 12 * u) {
            EarthView()
                .frame(height: globeHeight)
                .frame(maxWidth: .infinity)
                .background(t.bg.opacity(0.5), in: RoundedRectangle(cornerRadius: t.radius * min(u, 1.6), style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: t.radius * min(u, 1.6), style: .continuous).strokeBorder(t.line, lineWidth: 1))
                .clipShape(RoundedRectangle(cornerRadius: t.radius * min(u, 1.6), style: .continuous))
            estimates(l, now: now)
            if let w = padWeather {
                row(w.forLaunchHour ? "Pad weather" : "Pad now", w.line + (w.forLaunchHour ? " · forecast for \(Fmt.time(w.at))" : ""))
            }
            if let p = l.probability {
                row("Weather", "\(p)% go", color: p >= 60 ? t.grn : t.org)
            }
            if let v = model.visibility(of: l) {
                row("From home", "\(v.summary) · \(v.skyNote)\(v.sonicBoom ? " · possible sonic boom" : "")", color: t.grn)
            }
            if !l.orbit.isEmpty || !l.type.isEmpty { row("Mission", [l.type, l.orbit.isEmpty ? "" : "orbit \(l.orbit)"].filter { !$0.isEmpty }.joined(separator: " · ")) }
            if !l.about.isEmpty { row("Objective", l.about) }
            Hairline()
            HStack(spacing: 10 * u) {
                if l.webcastURL != nil {
                    Text(l.hasEnded(now: now) ? "Webcast replay available" : "Waiting for stream uplink — switches automatically").ofont(.chip).foregroundStyle(t.fg)
                    Spacer(minLength: 6 * u)
                    Button { forceStream = true } label: { Label("Open stream now", systemImage: "play.fill").ofont(.chip, .semibold).labelStyle(.titleAndIcon).obuttonLabel(u) }
                        .buttonStyle(OButtonStyle())
                } else {
                    Text("No webcast listed yet").ofont(.chip).foregroundStyle(t.fg)
                }
            }
        }
    }

    /// Height, speed and pitch for the first nine minutes of flight, from a generic ascent profile. It is a guide to what
    /// is happening, not the vehicle's telemetry, and says so. Shown only once Launch Library confirms the flight.
    @ViewBuilder private func estimates(_ l: Launch, now: Date) -> some View {
        let tt = now.timeIntervalSince(l.net)
        if l.isInFlight, tt >= 0, tt <= 540 {
            let e = Ascent.estimate(tt)
            VStack(alignment: .leading, spacing: 5 * u) {
                Text("ESTIMATED · TYPICAL ASCENT, NOT TELEMETRY").ofont(.eyebrow, .semibold).tracking(1 * u).foregroundStyle(t.org)
                TelemetryStrip([("ALT", String(format: "%.0f km", e.altitudeKm)), ("VEL", "\(Int(e.velocityKmh).formatted()) km/h"), ("PITCH", String(format: "%.0f°", e.pitch))])
            }
            .padding(10 * u)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(t.bg.opacity(0.6), in: RoundedRectangle(cornerRadius: 8 * min(u, 1.6), style: .continuous))
        }
    }

    private func row(_ k: String, _ v: String, color: Color? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10 * u) {
            Text(k.uppercased()).ofont(.eyebrow, .semibold).tracking(1 * u).foregroundStyle(t.mut).frame(width: 78 * u, alignment: .leading)
            if let color { Capsule().fill(color).frame(width: 3 * u, height: 12 * u) }
            Text(v).ofont(.secondary).foregroundStyle(t.fg2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A generic two-stage ascent to low orbit: about 80 km and 8,000 km/h at stage separation (T+2:30), about 200 km and
/// 27,000 km/h at engine cut-off (T+8:40), pitching from vertical to horizontal. Used only for the labelled estimate.
public enum Ascent {
    public static func estimate(_ t: TimeInterval) -> (altitudeKm: Double, velocityKmh: Double, pitch: Double) {
        let t = max(0, min(t, 520))
        let alt = t <= 150 ? 80 * pow(t / 150, 2) : 80 + 120 * (1 - pow(1 - (t - 150) / 370, 2))
        let vel = t <= 150 ? 8000 * pow(t / 150, 1.6) : 8000 + 19000 * pow((t - 150) / 370, 1.15)
        let pitch = max(0, 90 * (1 - pow(t / 480, 0.7)))
        return (alt, vel, pitch)
    }
}
