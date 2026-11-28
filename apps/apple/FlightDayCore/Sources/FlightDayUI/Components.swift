import SwiftUI
import ImageIO
import FlightDayCore

// MARK: - Images

public struct DecodedImage: @unchecked Sendable {
    public let cg: CGImage
    /// Average relative luminance 0…1, used for the adaptive scrim.
    public let luminance: Double
}

public actor ImageLoader {
    public static let shared = ImageLoader()
    private var memory: [String: DecodedImage] = [:]
    private var order: [String] = []          // least recently used first
    private var bytes = 0
    /// Decoded pictures kept in memory. A full-screen backdrop is 20–30 MB decoded, so the cache is capped by size, not
    /// only by count: a screen that sits in Ambient for days keeps the last few pictures, not the last forty.
    #if os(watchOS)
    static let byteBudget = 24 << 20
    #else
    static let byteBudget = 96 << 20
    #endif

    private static func cost(_ img: DecodedImage) -> Int { img.cg.bytesPerRow * img.cg.height }

    public func image(_ url: URL, maxPixel: Int) async -> DecodedImage? {
        let key = "\(url.absoluteString)#\(maxPixel)"
        if let hit = memory[key] {
            if let i = order.firstIndex(of: key) { order.remove(at: i); order.append(key) }
            return hit
        }
        let data: Data? = url.isFileURL ? try? Data(contentsOf: url) : await NetCache.shared.image(url)
        guard let data, let img = Self.decode(data, maxPixel: maxPixel) else { return nil }
        if let old = memory[key] { bytes -= Self.cost(old); order.removeAll { $0 == key } }   // decoded twice at once
        memory[key] = img
        order.append(key)
        bytes += Self.cost(img)
        // Evict the least recently used, always keeping the picture just loaded.
        while order.count > 1, bytes > Self.byteBudget || order.count > 40 {
            let k = order.removeFirst()
            if let gone = memory.removeValue(forKey: k) { bytes -= Self.cost(gone) }
        }
        return img
    }

    public func bundled(_ name: String, maxPixel: Int) async -> DecodedImage? {
        guard let url = Bundle.module.url(forResource: name, withExtension: "jpg") else { return nil }
        return await image(url, maxPixel: maxPixel)
    }

    public func backdrop(_ b: Backdrop, maxPixel: Int) async -> DecodedImage? {
        switch b.source {
        case .bundled(let name): await bundled(maxPixel <= 700 ? name + "-small" : name, maxPixel: maxPixel)
        case .remote(let url): await image(url, maxPixel: maxPixel)
        case .themeColour: nil
        }
    }

    public static func decode(_ data: Data, maxPixel: Int) -> DecodedImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                     kCGImageSourceThumbnailMaxPixelSize: maxPixel, kCGImageSourceShouldCacheImmediately: true]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return DecodedImage(cg: cg, luminance: luminance(cg))
    }

    static func luminance(_ cg: CGImage) -> Double {
        let n = 12
        var px = [UInt8](repeating: 0, count: n * n * 4)
        guard let ctx = CGContext(data: &px, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return 0.4 }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
        var sum = 0.0
        for i in stride(from: 0, to: px.count, by: 4) {
            sum += 0.2126 * Double(px[i]) + 0.7152 * Double(px[i + 1]) + 0.0722 * Double(px[i + 2])
        }
        return sum / Double(n * n) / 255
    }
}

/// Cached remote image (disk + memory through `NetCache`), downsampled to the size it is shown at.
public struct RemoteImage<Placeholder: View>: View {
    let url: URL?
    let maxPixel: Int
    let contentMode: ContentMode
    let placeholder: Placeholder
    @State private var image: DecodedImage?

    public init(_ url: URL?, maxPixel: Int = 400, contentMode: ContentMode = .fill, @ViewBuilder placeholder: () -> Placeholder) {
        self.url = url; self.maxPixel = maxPixel; self.contentMode = contentMode; self.placeholder = placeholder()
    }

    public var body: some View {
        ZStack {
            if let image {
                Image(decorative: image.cg, scale: 1).resizable().aspectRatio(contentMode: contentMode).transition(.opacity)
            } else {
                placeholder
            }
        }
        .task(id: url) {
            guard let url else { image = nil; return }
            let img = await ImageLoader.shared.image(url, maxPixel: maxPixel)
            withAnimation(.easeOut(duration: 0.35)) { image = img }
        }
    }
}

/// Mono agency badge (no white logo boxes): "SPX", "NASA", "ULA" on a 6% white squircle.
public struct AgencyBadge: View {
    let launch: Launch
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    public init(_ launch: Launch) { self.launch = launch }
    public var body: some View {
        Text(String((launch.abbrev.isEmpty ? launch.provider : launch.abbrev).prefix(5)).uppercased())
            .ofont(.eyebrow, .semibold, mono: true).foregroundStyle(t.fg)
            .padding(.horizontal, 5 * u).padding(.vertical, 2 * u)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 4 * u, style: .continuous))
            .accessibilityLabel(launch.provider)
    }
}

// MARK: - Backdrop

/// The picture a backdrop view has on screen.
public struct BackdropShown: Sendable {
    public let backdrop: Backdrop
    public let image: DecodedImage
}

/// What a backdrop view shows and credits. Pure, so tests can pin it without a UI.
@MainActor public enum BackdropDisplay {
    /// One fetch for `requested`, never a second one and never another picture. When it fails the view keeps what it
    /// already shows: on a cold start that is the theme colour. The picture is fetched again the next time the view asks
    /// for it (a later rotation or launch). `Backdrop.themeColour` shows the colour without fetching.
    public static func load(_ requested: Backdrop, showing: BackdropShown?, fetch: (Backdrop) async -> DecodedImage?) async -> BackdropShown? {
        if case .themeColour = requested.source { return nil }
        guard let image = await fetch(requested) else { return showing }
        return BackdropShown(backdrop: requested, image: image)
    }

    /// The credit for the picture actually on screen; empty while the theme colour shows.
    public static func credit(_ shown: BackdropShown?) -> String {
        shown.map { "\($0.backdrop.title) — \($0.backdrop.credit)" } ?? ""
    }
}

/// The picture a backdrop view is showing and the credit line under it. The credit changes only once a picture is fully
/// on screen: during a crossfade the outgoing picture's credit stays, and a picture-to-colour change clears the credit only
/// after the picture has faded out. Pure, so tests can pin it without a UI.
@MainActor public struct BackdropCreditLine {
    public struct Fade: Sendable, Equatable {
        public let id: Int
        public let seconds: Double
    }
    /// The picture fading in or on screen; nil while the theme colour shows.
    public private(set) var shown: BackdropShown?
    /// The credit of the picture fully on screen.
    public private(set) var credit = ""
    private var fades = 0

    public init() {}

    /// Starts showing `next` (nil: the theme colour). Returns the crossfade to run, or nil when nothing changes.
    public mutating func begin(_ next: BackdropShown?) -> Fade? {
        guard next?.backdrop.id != shown?.backdrop.id else { return nil }
        let seconds = shown == nil ? 0.4 : 1.2
        shown = next
        fades += 1
        return Fade(id: fades, seconds: seconds)
    }

    /// Crossfade `id` has ended. Only the latest crossfade moves the credit, to the picture now fully on screen.
    public mutating func finish(_ id: Int) {
        if id == fades { credit = BackdropDisplay.credit(shown) }
    }
}

/// Living background. Operational workspaces show the photo at ~28% over the canvas; only ambient and launch-watch go full-bleed.
public struct BackdropView: View {
    let backdrop: Backdrop
    var fullBleed: Bool
    var maxPixel: Int
    /// "Animated" ambient: a very slow drift of the picture (off with Reduce Motion).
    var drift: Bool
    /// Receives the credit for the picture actually on screen (empty while the theme colour shows).
    var credit: Binding<String>?

    @Environment(\.theme) private var t
    @Environment(\.calm) private var reduceMotion
    @State private var line = BackdropCreditLine()
    @State private var drifted = false

    public init(_ backdrop: Backdrop, fullBleed: Bool = false, maxPixel: Int = 1920, drift: Bool = false, credit: Binding<String>? = nil) {
        self.backdrop = backdrop; self.fullBleed = fullBleed; self.maxPixel = maxPixel; self.drift = drift; self.credit = credit
    }

    public var body: some View {
        GeometryReader { geo in
            ZStack {
                t.bg4
                if let shown = line.shown {
                    Image(decorative: shown.image.cg, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .scaleEffect(drift && fullBleed && !reduceMotion ? (drifted ? 1.07 : 1.0) : 1.0)
                        .clipped()
                        .opacity(fullBleed ? 1 : 0.28)
                        .id(shown.backdrop.id)
                        .transition(.opacity)
                }
                if fullBleed {
                    // Dedicated scrim so text never sits on a bright plume; scales with how bright the picture is.
                    let k = 0.75 + (line.shown?.image.luminance ?? 0.3) * 0.7
                    LinearGradient(stops: [
                        .init(color: t.bg4.opacity(min(0.9, 0.62 * k)), location: 0),
                        .init(color: t.bg4.opacity(min(0.6, 0.22 * k)), location: 0.4),
                        .init(color: t.bg4.opacity(min(0.95, 0.8 * k)), location: 1),
                    ], startPoint: .top, endPoint: .bottom)
                } else {
                    LinearGradient(colors: [t.bg4.opacity(0.55), t.bg4.opacity(0.1), t.bg4.opacity(0.7)], startPoint: .top, endPoint: .bottom)
                }
            }
        }
        .ignoresSafeArea()
        .task(id: backdrop.id) {
            credit?.wrappedValue = line.credit
            let next = await BackdropDisplay.load(backdrop, showing: line.shown) { await ImageLoader.shared.backdrop($0, maxPixel: maxPixel) }
            guard !Task.isCancelled else { return }
            var updated = line
            guard let fade = updated.begin(next) else { return }
            withAnimation(.easeInOut(duration: fade.seconds)) { line = updated }
            // The credit follows once the crossfade has ended. This wait is not tied to the view's task, so a backdrop
            // change mid-fade cannot strand the credit; a later crossfade supersedes it.
            let report = credit
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(fade.seconds))
                line.finish(fade.id)
                report?.wrappedValue = line.credit
            }
        }
        .onAppear { withAnimation(.easeInOut(duration: 70).repeatForever(autoreverses: true)) { drifted = true } }
        .accessibilityHidden(true)
    }
}

// MARK: - Tile

/// Lays its children out in a row and wraps to the next line when they run out of width — for rows of buttons, so a
/// label is never squeezed and broken mid-word at large text sizes.
public struct FlowLayout: Layout {
    var spacing: CGFloat
    public init(spacing: CGFloat = 8) { self.spacing = spacing }

    private func arrange(width: CGFloat, subviews: Subviews) -> (size: CGSize, points: [CGPoint]) {
        var points: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if x > 0, x + s.width > width { x = 0; y += rowHeight + spacing; rowHeight = 0 }
            points.append(CGPoint(x: x, y: y))
            x += s.width + spacing
            rowHeight = max(rowHeight, s.height)
            widest = max(widest, x - spacing)
        }
        return (CGSize(width: min(widest, width), height: y + rowHeight), points)
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width ?? .greatestFiniteMagnitude, subviews: subviews).size
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let points = arrange(width: bounds.width, subviews: subviews).points
        for (i, v) in subviews.enumerated() {
            v.place(at: CGPoint(x: bounds.minX + points[i].x, y: bounds.minY + points[i].y), proposal: ProposedViewSize(width: bounds.width, height: nil))
        }
    }
}

public struct TileBackground: ViewModifier {
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    var highlighted = false
    var radius: CGFloat?

    public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: (radius ?? t.radius) * min(u, 1.6), style: .continuous)
        switch t.surface {
        case .glass:
            if #available(iOS 26.0, macOS 26.0, tvOS 26.0, watchOS 26.0, *) {
                content.glassEffect(.regular, in: shape)
            } else {
                content.background(.ultraThinMaterial, in: shape)
                    .overlay(shape.strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
            }
        case .frosted:
            content
                .background(t.bg.opacity(t.tileAlpha), in: shape)
                .overlay(shape.strokeBorder(t.line, lineWidth: 1))
        case .console:
            content
                .background(t.bg.opacity(0.92), in: shape)
                .overlay(shape.strokeBorder(t.line, lineWidth: 1))
        }
    }
}

public extension View {
    func tileBackground(highlighted: Bool = false, radius: CGFloat? = nil) -> some View {
        modifier(TileBackground(highlighted: highlighted, radius: radius))
    }
}

public struct Tile<Trailing: View, Content: View>: View {
    let title: String
    let accessibilityTitle: String?
    var highlighted: Bool
    var fill: Bool
    let trailing: Trailing
    let content: Content
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u

    public init(_ title: String, highlighted: Bool = false, fill: Bool = true, accessibilityTitle: String? = nil, @ViewBuilder trailing: () -> Trailing, @ViewBuilder content: () -> Content) {
        self.title = title; self.accessibilityTitle = accessibilityTitle; self.highlighted = highlighted; self.fill = fill; self.trailing = trailing(); self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10 * u) {
            HStack(spacing: 8 * u) {
                TileTitle(title).accessibilityLabel(accessibilityTitle ?? title)
                Spacer(minLength: 4 * u)
                trailing
            }
            content
        }
        .padding(.horizontal, 16 * u).padding(.vertical, 14 * u)
        .frame(maxWidth: .infinity, maxHeight: fill ? .infinity : nil, alignment: .topLeading)
        .tileBackground(highlighted: highlighted)
    }
}

public extension Tile where Trailing == EmptyView {
    init(_ title: String, highlighted: Bool = false, fill: Bool = true, accessibilityTitle: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title, highlighted: highlighted, fill: fill, accessibilityTitle: accessibilityTitle, trailing: { EmptyView() }, content: content)
    }
}

public struct TileTitle: View {
    let text: String
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    public init(_ text: String) { self.text = text }
    public var body: some View {
        Text(t.surface == .glass ? text : text.uppercased())
            .ofont(t.surface == .glass ? 12.5 : 10.5, .semibold)
            .tracking(t.surface == .glass ? 0 : 1.15 * u)
            .foregroundStyle(t.mut)
            .lineLimit(1)
            .accessibilityAddTraits(.isHeader)
    }
}

public struct Chip: View {
    let text: String
    var color: Color?
    var filled: Bool
    var dot: Bool
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u

    public init(_ text: String, color: Color? = nil, filled: Bool = false, dot: Bool = false) {
        self.text = text; self.color = color; self.filled = filled; self.dot = dot
    }

    public var body: some View {
        let c = color ?? t.fg          // neutral chips sit on a slightly lighter pill: body colour keeps them above 4.5:1
        HStack(spacing: 5 * u) {
            if dot { Circle().fill(filled ? t.onAcc : c).frame(width: 5.5 * u, height: 5.5 * u) }
            TimeText(text).ofont(.eyebrow, .semibold).lineLimit(1)
        }
        .foregroundStyle(filled ? t.onAcc : c)
        .padding(.horizontal, 7 * u)
        .padding(.vertical, 3 * u)
        .background((filled ? c : (color == nil ? Color.white.opacity(0.06) : c.opacity(0.14))), in: RoundedRectangle(cornerRadius: (t.surface == .glass ? 10 : 5) * u, style: .continuous))
    }
}

public struct StatusChip: View {
    let launch: Launch
    @Environment(\.theme) private var t
    public init(_ launch: Launch) { self.launch = launch }
    public var body: some View {
        Chip(launch.status, color: t.statusColor(launch), dot: launch.isInFlight)
            .accessibilityLabel("Status \(launch.statusName.isEmpty ? launch.status : launch.statusName)")
    }
}

/// Quiet empty state: one small icon and one line. Unconfigured services are not shown at all (they live in Integrations).
public struct Standby: View {
    let symbol: String
    let title: String
    let detail: String
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u

    public init(_ symbol: String, _ title: String, _ detail: String = "") { self.symbol = symbol; self.title = title; self.detail = detail }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8 * u) {
            Image(systemName: symbol).font(.system(size: 13 * u, weight: .regular)).foregroundStyle(t.dim)
            VStack(alignment: .leading, spacing: 2 * u) {
                Text(title).ofont(.secondary, .medium).foregroundStyle(t.fg)
                if !detail.isEmpty { Text(detail).ofont(.chip).foregroundStyle(t.mut).lineLimit(2) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Hairline separator between rows.
public struct Hairline: View {
    @Environment(\.theme) private var t
    public init() {}
    public var body: some View { Rectangle().fill(t.line).frame(height: 1) }
}

// MARK: - Time

/// Live "T-03:51:10" that ticks every second.
public struct CountdownText: View {
    let target: Date
    public init(to target: Date) { self.target = target }
    public var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            Text(Countdown.tMinus(to: target, now: ctx.date))
                .contentTransition(abs(target.timeIntervalSince(ctx.date)) < 600 ? .numericText(countsDown: target > ctx.date) : .identity)
                .accessibilityLabel(target > ctx.date ? "T minus \(Countdown.words(to: target, now: ctx.date))" : "T plus \(Countdown.words(to: ctx.date, now: target))")
        }
    }
}

public struct ClockText: View {
    var seconds = false
    public init(seconds: Bool = false) { self.seconds = seconds }
    public var body: some View {
        TimelineView(.periodic(from: .now, by: seconds ? 1 : 15)) { ctx in
            ClockLabel(ClockPreferences.parts(DisplayClock.now, seconds: seconds))
        }
    }
}

/// Both keeps the familiar twelve-hour reading visually secondary.
public struct ClockLabel: View {
    let parts: ClockParts
    public init(_ parts: ClockParts) { self.parts = parts }
    public var body: some View {
        (Text(parts.primary) + Text(parts.secondary.map { " (\($0))" } ?? "").font(.caption).foregroundStyle(.secondary))
            .accessibilityLabel(parts.text)
            .lineLimit(1).minimumScaleFactor(0.45)
    }
}

/// Preserve secondary typography when Both is embedded in a sentence, chip or control value.
public struct TimeText: View {
    let value: String
    private static let secondary = try! NSRegularExpression(pattern: #"\(\d{1,2}:\d{2}(?::\d{2})? [AP]M\)"#)
    public init(_ value: String) { self.value = value }
    public var body: some View {
        var text = Text("")
        var cursor = value.startIndex
        for match in Self.secondary.matches(in: value, range: NSRange(value.startIndex..., in: value)) {
            guard let range = Range(match.range, in: value) else { continue }
            text = text + Text(String(value[cursor..<range.lowerBound]))
                + Text(String(value[range])).font(.caption).foregroundStyle(.secondary)
            cursor = range.upperBound
        }
        return (text + Text(String(value[cursor...]))).accessibilityLabel(value)
    }
}

public enum Fmt {
    public static func dayLine(_ d: Date = .now) -> String { d.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)) }
    /// House preference, with an optional device override.
    public static func time(_ d: Date) -> String {
        ClockPreferences.time(d)
    }
    /// "today 17:47", "tomorrow 00:30", "Tue 22:14", "Dec 23".
    public static func when(_ d: Date, precise: Bool = true, now: Date = .now) -> String {
        let cal = Calendar.current
        guard precise else { return d.formatted(.dateTime.month(.abbreviated).day()) }
        if cal.isDateInToday(d) { return "today \(time(d))" }
        if cal.isDateInTomorrow(d) { return "tomorrow \(time(d))" }
        if abs(d.timeIntervalSince(now)) < 6 * 86400 { return "\(d.formatted(.dateTime.weekday(.abbreviated))) \(time(d))" }
        return d.formatted(.dateTime.month(.abbreviated).day())
    }
    public static func ago(_ d: Date, now: Date = .now) -> String {
        let m = Int(now.timeIntervalSince(d) / 60)
        if m < 1 { return "just now" }
        if m < 60 { return "\(m)m ago" }
        if m < 48 * 60 { return "\(m / 60)h ago" }
        return "\(m / 1440)d ago"
    }
    public static func tokens(_ n: Int) -> String {
        n >= 1_000_000 ? String(format: "%.1fM", Double(n) / 1_000_000) : n >= 1000 ? String(format: "%.0fk", Double(n) / 1000) : "\(n)"
    }
}

/// Thin meter used for usage limits and volume.
public struct Meter: View {
    let value: Double
    var color: Color?
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    public init(_ value: Double, color: Color? = nil) { self.value = value; self.color = color }
    public var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(t.sel)
                Capsule().fill(color ?? (value > 0.9 ? t.red : value > 0.7 ? t.org : t.grn)).frame(width: max(3 * u, g.size.width * min(1, max(0, value))))
            }
        }
        .frame(height: 4 * u)
        .accessibilityValue("\(Int(value * 100)) percent")
    }
}

/// Header note for a tile fed by remote data: its age, or "as of HH:MM" in amber once the data is stale.
public struct AsOf: View {
    let date: Date?
    let stale: Bool
    @Environment(\.theme) private var t
    public init(_ date: Date?, stale: Bool) { self.date = date; self.stale = stale }
    public var body: some View {
        if let date {
            TimeText(stale ? "as of \(Fmt.time(date))" : Fmt.ago(date)).ofont(.eyebrow, .regular, mono: true).foregroundStyle(stale ? t.org : t.mut)
                .accessibilityLabel(stale ? "Last updated at \(Fmt.time(date))" : "Updated \(Fmt.ago(date))")
        }
    }
}

public extension View {
    /// Dims content whose source has gone stale, so old numbers are never mistaken for live ones.
    /// Old data steps back but stays readable: at 70 % body text is still 4.5:1 on a tile (it was 3.1:1 at 55 %).
    func dimmedWhenStale(_ stale: Bool) -> some View { opacity(stale ? 0.7 : 1) }
}
