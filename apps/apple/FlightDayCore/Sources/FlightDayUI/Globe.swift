import SwiftUI
import FlightDayCore

#if canImport(SceneKit) && !os(watchOS)
import SceneKit
import ImageIO

#if os(macOS)
typealias PlatformColor = NSColor
#else
typealias PlatformColor = UIColor
#endif

/// What the globe shows. Equatable so SceneKit is only touched when something changed.
public struct GlobeState: Equatable, Sendable {
    public var iss: GeoPoint?
    public var track: [GeoPoint] = []
    public var ascent: [LaunchTrajectory.Point] = []
    public var home: GeoPoint?
    public var pads: [GeoPoint] = []
    /// Other tracked spacecraft (Hubble, Tiangong, visiting vehicles).
    public var others: [GeoPoint] = []
    public var selectedPad: GeoPoint?
    /// Draw the look-line from home to the selected pad (visible-from-home launches).
    public var showLookLine = false
    /// Sun position bucket (minutes since epoch / 10) so the terminator moves without constant updates.
    public var sunBucket: Int = 0
    public init() {}

    var focus: GeoPoint? { selectedPad ?? iss ?? home }
    /// Camera distance in Earth radii: closer when a pad is selected.
    var cameraDistance: Double { selectedPad != nil ? 2.7 : 3.5 }
    static let orbitRadius = 1.065
}

/// A named marker on the globe (the label drawn beside its dot).
struct GlobeMark: Identifiable, Equatable {
    enum Kind { case pad, iss, home, craft, otherPad }
    let id: String
    let text: String
    let point: GeoPoint
    let kind: Kind
    var radius: Double { kind == .iss || kind == .craft ? GlobeState.orbitRadius : 1.005 }
    /// Placement order: the selected pad first, then the station, home, other spacecraft, other pads.
    var priority: Int { switch kind { case .pad: 0; case .iss: 1; case .home: 2; case .craft: 3; case .otherPad: 4 } }
    var strong: Bool { kind == .pad || kind == .iss || kind == .home }
}

/// Night-side Earth with the ISS ground track, launch pads, home marker and terminator. SceneKit, 30 fps, renders on demand.
public struct GlobeView: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    var interactive: Bool
    /// The camera position the labels were last laid out for; they fade while the globe flies to a new pad.
    @State private var settledView: String?
    @State private var trajectory: LaunchTrajectory?
    public init(interactive: Bool = true) { self.interactive = interactive }

    private var selected: Launch? { model.space.launches.first { $0.id == router.selectedLaunchID } }

    /// Names for the dots: selected pad, ISS, home (with the distance to the pad when it can be seen from home),
    /// other spacecraft and the other launch sites.
    private var marks: [GlobeMark] {
        let space = model.space
        var out: [GlobeMark] = []
        var selectedPad: GeoPoint?
        if let s = selected, let la = s.padLatitude, let lo = s.padLongitude {
            let p = GeoPoint(latitude: la, longitude: lo)
            selectedPad = p
            out.append(GlobeMark(id: "pad", text: s.rocket, point: p, kind: .pad))
        }
        if let iss = space.iss { out.append(GlobeMark(id: "iss", text: "ISS", point: GeoPoint(latitude: iss.latitude, longitude: iss.longitude), kind: .iss)) }
        if let home = model.homeLocation {
            var text = "Home"
            if let s = selected, let v = model.visibility(of: s) { text = "Home · \(Int(v.distanceKm.rounded())) km to pad" }
            out.append(GlobeMark(id: "home", text: text, point: home, kind: .home))
        }
        for o in model.objects where o.id != "25544" { out.append(GlobeMark(id: "craft-\(o.id)", text: o.name, point: o.position, kind: .craft)) }
        // Launch sites: pads within 60 km share one label (the Cape has several), named for the next rocket to fly there.
        var sites: [(point: GeoPoint, rocket: String, more: Int)] = []
        for l in space.upcoming.prefix(8) {
            guard let la = l.padLatitude, let lo = l.padLongitude else { continue }
            let p = GeoPoint(latitude: la, longitude: lo)
            if let sel = selectedPad, Geo.distanceKm(sel, p) < 60 { continue }
            if let i = sites.firstIndex(where: { Geo.distanceKm($0.point, p) < 60 }) { sites[i].more += 1 } else { sites.append((p, l.rocket, 0)) }
        }
        for (i, site) in sites.enumerated() {
            out.append(GlobeMark(id: "site-\(i)", text: site.more > 0 ? "\(site.rocket) +\(site.more)" : site.rocket, point: site.point, kind: .otherPad))
        }
        return out
    }

    private var state: GlobeState {
        let space = model.space
        var state = GlobeState()
        state.iss = space.iss.map { GeoPoint(latitude: $0.latitude, longitude: $0.longitude) }
        state.track = space.track
        state.ascent = trajectory?.points ?? []
        state.home = model.homeLocation
        state.others = model.objects.filter { $0.id != "25544" }.map(\.position)
        state.pads = space.upcoming.prefix(8).compactMap { l in
            guard let la = l.padLatitude, let lo = l.padLongitude else { return nil }
            return GeoPoint(latitude: la, longitude: lo)
        }
        if let s = selected, let la = s.padLatitude, let lo = s.padLongitude {
            state.selectedPad = GeoPoint(latitude: la, longitude: lo)
            state.showLookLine = model.visibility(of: s) != nil
        }
        state.sunBucket = Int(Date.now.timeIntervalSince1970 / 600)
        return state
    }

    public var body: some View {
        let space = model.space
        let state = self.state
        let viewKey = state.selectedPad.map { "\($0.latitude),\($0.longitude)" } ?? "follow"
        GlobeRepresentable(state: state, palette: .init(accent: PlatformColor(t.acc), amber: PlatformColor(t.org), green: PlatformColor(t.grn), surface: PlatformColor(t.bg4)), interactive: interactive)
            .overlay {
                GeometryReader { geo in
                    if let focus = state.focus {
                        labels(GlobeProjection(focus: focus, distance: state.cameraDistance, size: geo.size))
                            .opacity(settledView == viewKey ? 1 : 0)
                            .animation(.easeOut(duration: 0.25), value: settledView)
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .task(id: viewKey) {
                // The camera takes 0.85 s to fly to a pad; bring the names back once it has arrived.
                if settledView != nil { try? await Task.sleep(for: .milliseconds(900)) }
                if !Task.isCancelled { settledView = viewKey }
            }
            .task { await space.watchISS() }
            .task(id: (selected ?? space.selection.headline).map { "\($0.id):\($0.status)" }) {
                trajectory = nil
                if let launch = selected ?? space.selection.headline, launch.isInFlight { trajectory = try? await Hub.trajectory(launch.id) }
            }
            .overlay(alignment: .bottomLeading) {
                if let trajectory { Text(trajectory.estimated ? "Ascent · estimated" : "Ascent").ofont(.eyebrow).foregroundStyle(t.org).padding(10) }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Globe")
            .accessibilityValue(model.skySummary(selected: selected))
    }
}

extension GlobeView {
    private func labelSize(_ m: GlobeMark) -> CGSize {
        let size = (m.strong ? 10.5 : 9.5) * u
        return CGSize(width: CGFloat(m.text.count) * size * 0.57 + 4 * u, height: size * 1.35)
    }

    private func color(_ m: GlobeMark) -> Color {
        switch m.kind {
        case .pad: t.org
        case .iss: t.fg2
        case .home: t.grn
        case .craft: t.fg
        case .otherPad: t.org.opacity(0.8)
        }
    }

    /// Names beside the dots, laid out so they never overlap each other or sit on another dot.
    private func labels(_ projection: GlobeProjection) -> some View {
        let visible = marks.compactMap { m in projection.project(m.point, radius: m.radius).map { (m, $0) } }
        let rects = GlobeLabelLayout.place(
            visible.map { GlobeLabelLayout.Item(id: $0.0.id, anchor: $0.1, size: labelSize($0.0), priority: $0.0.priority) },
            in: CGRect(origin: .zero, size: projection.size).insetBy(dx: 4 * u, dy: 4 * u), gap: 4 * u, dot: 4 * u)
        return ZStack {
            ForEach(visible.map(\.0)) { m in
                if let r = rects[m.id] {
                    Text(m.text).ofont(m.strong ? 10.5 : 9.5, m.strong ? .semibold : .regular).foregroundStyle(color(m))
                        .lineLimit(1).fixedSize()
                        .shadow(color: .black.opacity(0.95), radius: 1.5 * u)
                        .position(x: r.midX, y: r.midY)
                }
            }
        }
        .animation(.linear(duration: 0.85), value: rects)
    }
}

struct GlobePalette {
    let accent: PlatformColor, amber: PlatformColor, green: PlatformColor
    /// The globe's own colour when the night-lights texture is not bundled (public track): the theme's colour.
    var surface: PlatformColor = GlobePalette.night
    static let night = PlatformColor(red: 0.07, green: 0.11, blue: 0.24, alpha: 1)
}

@MainActor
final class GlobeController {
    let scene = SCNScene()
    private let yaw = SCNNode(), pitch = SCNNode()
    let cameraNode = SCNNode()
    let perf = GlobeFrameCounter()
    func spinForMeasurement() { scene.rootNode.childNodes.first?.runAction(.repeatForever(.rotateBy(x: 0, y: 0.6, z: 0, duration: 10))) }
    private let markers = SCNNode()
    private let sun = SCNNode()
    private var last: GlobeState?
    /// True when the night-lights texture (NASA Black Marble, `earth-night.jpg`) is bundled. It ships on the House track
    /// only (FD, 2026-11-27); without it the globe is a plain sphere in the palette's surface colour (the theme colour).
    private(set) var textured = false
    private var earthMaterial: SCNMaterial?
    /// What the globe's surface is drawn with right now (a colour, or the texture's base colour).
    var earthSurface: Any? { earthMaterial?.diffuse.contents }

    /// Rotation that lines the texture's prime meridian up with +z (verified against the home / ISS markers on screen).
    static let textureYaw: Float = 0

    init() {
        scene.background.contents = PlatformColor.clear

        let earth = SCNSphere(radius: 1)
        earth.segmentCount = 96
        let m = earth.firstMaterial!
        m.lightingModel = .lambert
        m.diffuse.contents = GlobePalette.night
        if let url = Bundle.module.url(forResource: "earth-night", withExtension: "jpg"),
           let src = CGImageSourceCreateWithURL(url as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil) {
            m.emission.contents = img
            m.emission.intensity = 1.0
            textured = true
        }
        earthMaterial = m
        let earthNode = SCNNode(geometry: earth)
        earthNode.eulerAngles.y = SCNFloat(Self.textureYaw)
        scene.rootNode.addChildNode(earthNode)

        // Thin atmosphere rim.
        let halo = SCNSphere(radius: 1.022)
        halo.segmentCount = 64
        let hm = halo.firstMaterial!
        hm.lightingModel = .constant
        hm.diffuse.contents = PlatformColor(red: 0.48, green: 0.64, blue: 0.97, alpha: 0.05)
        hm.cullMode = .front
        hm.blendMode = .add
        hm.writesToDepthBuffer = false
        scene.rootNode.addChildNode(SCNNode(geometry: halo))

        let camera = SCNCamera()
        camera.fieldOfView = 34
        camera.zNear = 0.05
        cameraNode.camera = camera
        cameraNode.position = SCNVector3(0, 0, 3.5)
        pitch.addChildNode(cameraNode)
        yaw.addChildNode(pitch)
        scene.rootNode.addChildNode(yaw)

        let light = SCNLight()
        light.type = .directional
        light.intensity = 1100
        sun.light = light
        scene.rootNode.addChildNode(sun)
        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = 140
        scene.rootNode.addChildNode(ambient)

        scene.rootNode.addChildNode(markers)
    }

    static func vector(_ p: GeoPoint, radius: Double = 1) -> SCNVector3 {
        let la = p.latitude * .pi / 180, lo = p.longitude * .pi / 180
        return SCNVector3(SCNFloat(radius * cos(la) * sin(lo)), SCNFloat(radius * sin(la)), SCNFloat(radius * cos(la) * cos(lo)))
    }

    private func dot(_ p: GeoPoint, radius: Double, size: CGFloat, color: PlatformColor) -> SCNNode {
        let s = SCNSphere(radius: size)
        s.segmentCount = 10
        s.firstMaterial?.lightingModel = .constant
        s.firstMaterial?.diffuse.contents = color
        let n = SCNNode(geometry: s)
        n.position = Self.vector(p, radius: radius)
        return n
    }

    /// Great-circle interpolation so dotted paths follow the curve of the Earth.
    static func arc(_ a: GeoPoint, _ b: GeoPoint, steps: Int) -> [GeoPoint] {
        let va = vector(a), vb = vector(b)
        let d = Double(va.x * vb.x + va.y * vb.y + va.z * vb.z)
        let omega = acos(max(-1, min(1, d)))
        guard omega > 1e-4 else { return [a] }
        return (0..<steps).map { i in
            let f = Double(i) / Double(steps)
            let ka = sin((1 - f) * omega) / sin(omega), kb = sin(f * omega) / sin(omega)
            let x = ka * Double(va.x) + kb * Double(vb.x), y = ka * Double(va.y) + kb * Double(vb.y), z = ka * Double(va.z) + kb * Double(vb.z)
            return GeoPoint(latitude: asin(max(-1, min(1, y))) * 180 / .pi, longitude: atan2(x, z) * 180 / .pi)
        }
    }

    func apply(_ s: GlobeState, palette: GlobePalette, animated: Bool) {
        if !textured, earthMaterial?.diffuse.contents as? PlatformColor != palette.surface { earthMaterial?.diffuse.contents = palette.surface }
        guard s != last else { return }
        let first = last == nil
        let focusChanged = last?.focus != s.focus || last?.selectedPad != s.selectedPad
        last = s

        markers.childNodes.forEach { $0.removeFromParentNode() }
        let orbit = GlobeState.orbitRadius
        for point in s.ascent {
            markers.addChildNode(dot(point.location, radius: 1 + point.altitudeKm / 6371, size: 0.005, color: palette.amber))
        }
        for (i, pair) in zip(s.track, s.track.dropFirst()).enumerated() {
            let past = i < 9
            for p in Self.arc(pair.0, pair.1, steps: past ? 10 : 5) {
                markers.addChildNode(dot(p, radius: orbit, size: past ? 0.0045 : 0.006, color: past ? palette.accent : palette.amber))
            }
        }
        for p in s.pads where p != s.selectedPad { markers.addChildNode(dot(p, radius: 1.004, size: 0.011, color: palette.amber.withAlphaComponent(0.85))) }
        if let home = s.home { markers.addChildNode(dot(home, radius: 1.004, size: 0.012, color: palette.green)) }
        if let pad = s.selectedPad {
            markers.addChildNode(dot(pad, radius: 1.005, size: 0.016, color: palette.amber))
            let ring = SCNTorus(ringRadius: 0.045, pipeRadius: 0.0035)
            ring.firstMaterial?.lightingModel = .constant
            ring.firstMaterial?.diffuse.contents = palette.amber
            let rn = SCNNode(geometry: ring)
            rn.position = Self.vector(pad, radius: 1.006)
            // Torus axis is +y; align it with the surface normal.
            let up = SCNVector3(0, 1, 0), nrm = Self.vector(pad)
            let axis = SCNVector3(up.y * nrm.z - up.z * nrm.y, up.z * nrm.x - up.x * nrm.z, up.x * nrm.y - up.y * nrm.x)
            let angle = acos(max(-1, min(1, Double(nrm.y))))
            rn.rotation = SCNVector4(axis.x, axis.y, axis.z, SCNFloat(angle))
            markers.addChildNode(rn)
            if s.showLookLine, let home = s.home {
                for p in Self.arc(home, pad, steps: 14) { markers.addChildNode(dot(p, radius: 1.006, size: 0.004, color: palette.green)) }
            }
        }
        for o in s.others { markers.addChildNode(dot(o, radius: orbit, size: 0.011, color: palette.accent)) }
        if let iss = s.iss {
            markers.addChildNode(dot(iss, radius: orbit, size: 0.02, color: .white))
            markers.addChildNode(dot(iss, radius: 1.003, size: 0.007, color: PlatformColor.white.withAlphaComponent(0.5)))
        }

        // Sun direction (subsolar point; equation of time ignored — a few degrees at most).
        let date = Date(timeIntervalSince1970: Double(s.sunBucket) * 600)
        var utc = Calendar(identifier: .gregorian); utc.timeZone = TimeZone(identifier: "UTC")!
        let c = utc.dateComponents([.hour, .minute], from: date)
        let doy = Double(utc.ordinality(of: .day, in: .year, for: date) ?? 80)
        let decl = -23.44 * cos(2 * .pi / 365 * (doy + 10))
        let subsolar = GeoPoint(latitude: decl, longitude: -15 * (Double(c.hour ?? 12) + Double(c.minute ?? 0) / 60 - 12))
        sun.position = Self.vector(subsolar, radius: 10)
        sun.look(at: SCNVector3(0, 0, 0))

        guard first || focusChanged, let f = s.focus else { return }
        SCNTransaction.begin()
        SCNTransaction.animationDuration = animated && !first ? 0.85 : 0
        SCNTransaction.animationTimingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.8, 0.2, 1)
        // Keep the view a little north of the equator-on angle so the horizon curve reads well.
        yaw.eulerAngles.y = SCNFloat(f.longitude * .pi / 180)
        pitch.eulerAngles.x = SCNFloat(-max(-60, min(60, f.latitude)) * .pi / 180)
        cameraNode.position = SCNVector3(0, 0, SCNFloat(s.cameraDistance))
        SCNTransaction.commit()
    }
}

#if os(macOS)
typealias SCNFloat = CGFloat
struct GlobeRepresentable: NSViewRepresentable {
    let state: GlobeState
    let palette: GlobePalette
    let interactive: Bool
    func makeCoordinator() -> GlobeController { GlobeController() }
    func makeNSView(context: Context) -> SCNView { configure(GlobeSCNView(), context.coordinator, interactive) }
    func updateNSView(_ view: SCNView, context: Context) { context.coordinator.apply(state, palette: palette, animated: !context.environment.accessibilityReduceMotion) }
}
#else
typealias SCNFloat = Float
struct GlobeRepresentable: UIViewRepresentable {
    let state: GlobeState
    let palette: GlobePalette
    let interactive: Bool
    func makeCoordinator() -> GlobeController { GlobeController() }
    func makeUIView(context: Context) -> SCNView { configure(GlobeSCNView(), context.coordinator, interactive) }
    func updateUIView(_ view: SCNView, context: Context) { context.coordinator.apply(state, palette: palette, animated: !context.environment.accessibilityReduceMotion) }
}
#endif

/// Counts frames the globe actually drew (measurement runs only) and logs one line per second.
final class GlobeFrameCounter: NSObject, SCNSceneRendererDelegate, @unchecked Sendable {
    private var windowStart: TimeInterval = 0
    private var frames = 0
    func renderer(_ renderer: any SCNSceneRenderer, didRenderScene scene: SCNScene, atTime time: TimeInterval) {
        if windowStart == 0 { windowStart = time }
        frames += 1
        if time - windowStart >= 1 {
            PerfLog.write(String(format: "globe %.0f fps", Double(frames) / (time - windowStart)))
            windowStart = time; frames = 0
        }
    }
}

/// Keeps the whole globe in view whatever the shape of its tile: the field of view follows the shorter side
/// (`GlobeProjection` makes the same choice for the labels).
final class GlobeSCNView: SCNView {
    private func fit() { pointOfView?.camera?.projectionDirection = bounds.width < bounds.height ? .horizontal : .vertical }
    #if os(macOS)
    override func layout() { super.layout(); fit() }
    #else
    override func layoutSubviews() { super.layoutSubviews(); fit() }
    #endif
}

@MainActor private func configure(_ view: SCNView, _ controller: GlobeController, _ interactive: Bool) -> SCNView {
    view.scene = controller.scene
    view.pointOfView = controller.cameraNode
    view.backgroundColor = .clear
    view.antialiasingMode = .multisampling4X
    // Renders on demand (only when something on the globe changes), at up to 60 frames a second while it moves.
    view.preferredFramesPerSecond = 60
    view.rendersContinuously = false
    if PerfLog.enabled {
        // Measurement run: draw every frame while turning slowly, and log the frames actually drawn each second.
        view.rendersContinuously = true
        view.delegate = controller.perf
        controller.spinForMeasurement()
    }
    #if !os(tvOS)
    view.allowsCameraControl = false
    #endif
    return view
}
#endif

/// Globe where SceneKit exists and motion is welcome; the flat night map otherwise.
public struct EarthView: View {
    @Environment(\.calm) private var reduceMotion
    public init() {}
    public var body: some View {
        #if canImport(SceneKit) && !os(watchOS)
        if reduceMotion { FlatMapView() } else { GlobeView() }
        #else
        FlatMapView()
        #endif
    }
}

// MARK: - Mission control (globe-centric)

public struct MissionControlView: View {
    @Environment(AppModel.self) private var model
    @Environment(Router.self) private var router
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    var wide: Bool
    public init(wide: Bool) { self.wide = wide }

    private var selected: Launch? {
        model.space.launches.first { $0.id == router.selectedLaunchID } ?? model.space.selection.headline
    }

    public var body: some View {
        VStack(spacing: 6) {
        DemoSpaceCredit()
        SpaceAnniversaryLine()
        if wide {
            GeometryReader { geo in
                HStack(spacing: 12 * u) {
                    ManifestTile(limit: 8, selectable: true).frame(width: geo.size.width * 0.36)
                    VStack(spacing: 12 * u) {
                        globe
                        HStack(spacing: 12 * u) {
                            brief
                            // A third column only where each tile keeps a readable measure (not on Apple TV).
                            EventsTile(limit: 2)
                            WireTile(limit: 4)
                        }
                        .frame(height: max(150 * u, geo.size.height * 0.3))
                    }
                }
            }
        } else {
            VStack(spacing: 12 * u) {
                globe
                brief
                ManifestTile(limit: 6, selectable: true, scrolls: false)
                WireTile(limit: 4).frame(height: 330 * u)
            }
        }
        }
    }

    /// ISS telemetry, other spacecraft, next pass.
    @ViewBuilder private var issCard: some View {
        if let iss = model.space.iss {
            VStack(alignment: .leading, spacing: 5 * u) {
                HStack(spacing: 6 * u) {
                    Text("ISS").ofont(.eyebrow, .semibold).tracking(1 * u).foregroundStyle(t.mut)
                    Text("fix \(Fmt.ago(iss.timestamp))").ofont(.eyebrow, .regular, mono: true).foregroundStyle(Date.now.timeIntervalSince(iss.timestamp) > 120 ? t.org : t.mut)
                }
                TelemetryStrip(iss.telemetry)
                if !model.objects.filter({ $0.id != "25544" }).isEmpty {
                    Text(model.objects.filter { $0.id != "25544" }.map { "\($0.name) \(Int($0.altitudeKm)) km" }.joined(separator: " · "))
                        .ofont(.eyebrow, .regular, mono: true).foregroundStyle(t.fg).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
                if let p = model.nextPass {
                    HStack(alignment: .firstTextBaseline, spacing: 6 * u) {
                        Text("NEXT PASS").ofont(.eyebrow, .semibold).tracking(1 * u).foregroundStyle(t.mut).fixedSize()
                        TimeText("\(Fmt.when(p.rise)) · \(p.summary)").ofont(.chip, .regular, mono: true).foregroundStyle(p.visible ? t.grn : t.fg)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Next ISS pass over home \(Fmt.when(p.rise)), maximum elevation \(Int(p.maxElevation.rounded())) degrees, \(p.visible ? "visible" : "in shadow")")
                }
            }
            .padding(10 * u)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(t.bg.opacity(0.72), in: RoundedRectangle(cornerRadius: 8 * min(u, 1.6), style: .continuous))
        }
    }

    /// "Visible from home" for the selected launch.
    @ViewBuilder private var visibilityCard: some View {
        if let l = selected, let v = model.visibility(of: l) {
            VStack(alignment: .leading, spacing: 4 * u) {
                HStack(spacing: 8 * u) {
                    Circle().fill(t.grn).frame(width: 7 * u, height: 7 * u)
                    Text("Visible from home").ofont(.secondary, .semibold).foregroundStyle(t.fg2)
                }
                Text("\(v.summary) · \(Int(v.distanceKm)) km").ofont(.chip, .regular, mono: true).foregroundStyle(t.fg).fixedSize(horizontal: false, vertical: true)
                Text(v.skyNote).ofont(.eyebrow).foregroundStyle(t.mut).fixedSize(horizontal: false, vertical: true)
                if v.sonicBoom { Chip("possible sonic boom", color: t.org) }
            }
            .padding(10 * u)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(t.bg.opacity(0.72), in: RoundedRectangle(cornerRadius: 8 * min(u, 1.6), style: .continuous))
            .accessibilityElement(children: .combine)
        }
    }

    /// What the marks on the globe mean.
    private var legend: some View {
        HStack(spacing: 12 * u) {
            key(t.acc, "past"); key(t.org, "ahead · pads"); key(t.grn, "home")
        }
        .accessibilityHidden(true)
    }
    private func key(_ c: Color, _ label: String) -> some View {
        HStack(spacing: 5 * u) {
            Circle().fill(c).frame(width: 6 * u, height: 6 * u)
            Text(label).ofont(.eyebrow).foregroundStyle(t.mut).lineLimit(1).fixedSize()
        }
    }

    private var globe: some View {
        Group {
            if wide {
                // Telemetry in its own column so nothing sits on top of the globe.
                HStack(alignment: .top, spacing: 12 * u) {
                    VStack(alignment: .leading, spacing: 10 * u) {
                        Text("Orbit").ofont(.eyebrow).foregroundStyle(t.mut)
                        issCard
                        visibilityCard
                        Spacer(minLength: 0)
                        HStack(alignment: .center, spacing: 10 * u) { CrewChip(); legend }
                    }
                    .frame(width: 370 * u, alignment: .leading)
                    EarthView()
                }
                .padding(12 * u)
            } else {
                // Phone: the globe stays clear; telemetry reads as a strip underneath it.
                VStack(alignment: .leading, spacing: 8 * u) {
                    EarthView().frame(height: 250 * u)
                        .overlay(alignment: .topTrailing) { CrewChip() }
                    legend.padding(.horizontal, 2 * u)
                    issCard
                    visibilityCard
                }
                .padding(12 * u)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: wide ? .infinity : nil)
        .background(t.bg4.opacity(0.55), in: RoundedRectangle(cornerRadius: t.radius * min(u, 1.6), style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: t.radius * min(u, 1.6), style: .continuous).strokeBorder(t.line, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: t.radius * min(u, 1.6), style: .continuous))
    }

    @ViewBuilder private var brief: some View {
        Tile("Brief") {
            if let l = selected { TimeText(Fmt.when(l.net, precise: l.precise)).ofont(.eyebrow, .regular, mono: true).foregroundStyle(t.mut) }
        } content: {
            if let l = selected {
                ViewThatFits(in: .vertical) {
                    briefBody(l, aboutLines: 3)
                    briefBody(l, aboutLines: 1)
                    briefBody(l, aboutLines: 0)
                    briefBody(l, aboutLines: 0, place: false)
                }
            } else {
                Standby("antenna.radiowaves.left.and.right", "No launch selected")
            }
        }
    }
}

extension MissionControlView {
    /// The brief at one of three densities; the dock picks the fullest that fits its height.
    func briefBody(_ l: Launch, aboutLines: Int, place: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 7 * u) {
            Text("\(l.rocket) · \(l.mission)").ofont(.body, .semibold).foregroundStyle(t.fg2).lineLimit(place ? 2 : 1).fixedSize(horizontal: false, vertical: true)
            if aboutLines > 0, !l.about.isEmpty { Text(l.about).ofont(.secondary).foregroundStyle(t.fg).lineLimit(aboutLines).fixedSize(horizontal: false, vertical: true) }
            if place {
                Text([l.pad, l.orbit.isEmpty ? "" : "orbit \(l.orbit)"].filter { !$0.isEmpty }.joined(separator: " · ")).ofont(.chip).foregroundStyle(t.mut).lineLimit(1)
            }
            Spacer(minLength: 0)
            HStack(spacing: 8 * u) {
                WatchPill(l)
                TrackButton(l)
            }
            .fixedSize(horizontal: true, vertical: false)
        }
    }
}

/// Compact globe with the ISS telemetry strip — fills spare room on the home workspace with live data.
public struct EarthTile: View {
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var t
    @Environment(\.uiScale) private var u
    public init() {}
    public var body: some View {
        Tile("Orbit") {
            CrewChip()
        } content: {
            VStack(alignment: .leading, spacing: 8 * u) {
                EarthView().frame(maxWidth: .infinity, maxHeight: .infinity)
                if let iss = model.space.iss { TelemetryStrip(iss.telemetry) }
            }
        }
    }
}
