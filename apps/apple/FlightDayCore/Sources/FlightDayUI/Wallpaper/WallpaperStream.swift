#if os(iOS) || os(macOS) || os(tvOS)
import SwiftUI
import AVKit
import AVFoundation
#if canImport(WebKit) && (os(iOS) || os(macOS))
import WebKit
#endif

/// Ambient-only muted stream lifecycle. Removing this view releases the player or embedded document.
struct WallpaperStreamPlayer: View {
    let url: URL
    @State private var player: AVPlayer?
    var body: some View {
        Group {
            if Webcast.isHLS(url) {
                VideoPlayer(player: player)
                    .onAppear {
                        let next = AVPlayer(url: url)
                        next.isMuted = true
                        next.allowsExternalPlayback = false
                        player = next
                        next.play()
                    }
                    .onDisappear { player?.pause(); player?.replaceCurrentItem(with: nil); player = nil }
            } else {
                #if canImport(WebKit) && (os(iOS) || os(macOS))
                WallpaperStreamWebView(url: url)
                #else
                Color.black
                #endif
            }
        }.background(Color.black).allowsHitTesting(false).accessibilityHidden(true)
    }
}

#if canImport(WebKit) && (os(iOS) || os(macOS))
@MainActor private func makeWallpaperStream(_ url: URL) -> WKWebView {
    let configuration = WKWebViewConfiguration()
    configuration.mediaTypesRequiringUserActionForPlayback = .audio
    #if os(iOS)
    configuration.allowsInlineMediaPlayback = true
    #endif
    let web = WKWebView(frame: .zero, configuration: configuration)
    if let id = Webcast.youTubeID(url), id.range(of: "^[A-Za-z0-9_-]{11}$", options: .regularExpression) != nil {
        let html = """
        <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1"><style>html,body{margin:0;height:100%;background:#000}iframe{border:0;width:100%;height:100%}</style></head>
        <body><iframe src="https://www.youtube.com/embed/\(id)?autoplay=1&amp;mute=1&amp;playsinline=1&amp;controls=0&amp;disablekb=1&amp;rel=0" allow="autoplay; encrypted-media"></iframe></body></html>
        """
        web.loadHTMLString(html, baseURL: URL(string: "https://flightday.app"))
    } else { web.load(URLRequest(url: url)) }
    return web
}
@MainActor private func stopWallpaperStream(_ view: WKWebView) {
    view.stopLoading()
    // Destroy the frame/document rather than retaining an offscreen decoder.
    view.loadHTMLString("", baseURL: nil)
}
#if os(macOS)
private struct WallpaperStreamWebView: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> WKWebView { makeWallpaperStream(url) }
    func updateNSView(_ view: WKWebView, context: Context) {}
    static func dismantleNSView(_ view: WKWebView, coordinator: Void) { stopWallpaperStream(view) }
}
#else
private struct WallpaperStreamWebView: UIViewRepresentable {
    let url: URL
    func makeUIView(context: Context) -> WKWebView { makeWallpaperStream(url) }
    func updateUIView(_ view: WKWebView, context: Context) {}
    static func dismantleUIView(_ view: WKWebView, coordinator: Void) { stopWallpaperStream(view) }
}
#endif
#endif
#endif
