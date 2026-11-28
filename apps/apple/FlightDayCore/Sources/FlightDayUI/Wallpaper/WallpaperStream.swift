#if os(iOS) || os(macOS) || os(tvOS)
import SwiftUI
import AVKit
import AVFoundation
#if canImport(WebKit) && (os(iOS) || os(macOS))
import WebKit
#endif

/// Ambient-only muted stream lifecycle. Removing this view releases the player or embedded document.
/// iPhone, iPad and Mac play only what `Webcast.ambientStream(for:)` admits; Apple TV plays HLS only.
struct WallpaperStreamPlayer: View {
    let url: URL
    @State private var player: AVPlayer?
    var body: some View {
        Group {
            #if canImport(WebKit) && (os(iOS) || os(macOS))
            switch Webcast.ambientStream(for: url) {
            case .native(let stream)?:
                hls(stream)
            case .youTube(let id)?:
                WallpaperStreamWebView(content: .youTube(id))
            case nil:
                Color.black
            }
            #else
            if Webcast.isHLS(url) { hls(url) } else { Color.black }
            #endif
        }.background(Color.black).allowsHitTesting(false).accessibilityHidden(true)
    }

    private func hls(_ stream: URL) -> some View {
        VideoPlayer(player: player)
            .onAppear {
                let next = AVPlayer(url: stream)
                next.isMuted = true
                next.allowsExternalPlayback = false
                player = next
                next.play()
            }
            .onDisappear { player?.pause(); player?.replaceCurrentItem(with: nil); player = nil }
    }
}

#if canImport(WebKit) && (os(iOS) || os(macOS))
/// What the ambient web view may load: the generated YouTube embed, or (House builds only) the stream's page.
/// A public build never loads a provider page here.
enum WallpaperStreamContent: Equatable {
    case youTube(String)
}

@MainActor private func makeWallpaperStream(_ content: WallpaperStreamContent) -> WKWebView {
    let configuration = WKWebViewConfiguration()
    configuration.mediaTypesRequiringUserActionForPlayback = .audio
    #if os(iOS)
    configuration.allowsInlineMediaPlayback = true
    #endif
    let web = WKWebView(frame: .zero, configuration: configuration)
    switch content {
    case .youTube(let id):
        let html = """
        <!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1"><style>html,body{margin:0;height:100%;background:#000}iframe{border:0;width:100%;height:100%}</style></head>
        <body><iframe src="https://www.youtube.com/embed/\(id)?autoplay=1&amp;mute=1&amp;playsinline=1&amp;controls=0&amp;disablekb=1&amp;rel=0" allow="autoplay; encrypted-media"></iframe></body></html>
        """
        web.loadHTMLString(html, baseURL: URL(string: "https://flightday.app"))
    }
    return web
}
@MainActor private func stopWallpaperStream(_ view: WKWebView) {
    view.stopLoading()
    // Destroy the frame/document rather than retaining an offscreen decoder.
    view.loadHTMLString("", baseURL: nil)
}
#if os(macOS)
private struct WallpaperStreamWebView: NSViewRepresentable {
    let content: WallpaperStreamContent
    func makeNSView(context: Context) -> WKWebView { makeWallpaperStream(content) }
    func updateNSView(_ view: WKWebView, context: Context) {}
    static func dismantleNSView(_ view: WKWebView, coordinator: Void) { stopWallpaperStream(view) }
}
#else
private struct WallpaperStreamWebView: UIViewRepresentable {
    let content: WallpaperStreamContent
    func makeUIView(context: Context) -> WKWebView { makeWallpaperStream(content) }
    func updateUIView(_ view: WKWebView, context: Context) {}
    static func dismantleUIView(_ view: WKWebView, coordinator: Void) { stopWallpaperStream(view) }
}
#endif
#endif
#endif
