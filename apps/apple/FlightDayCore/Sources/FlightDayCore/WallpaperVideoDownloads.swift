#if os(iOS) || os(macOS) || os(tvOS)
import Foundation
import VideoToolbox
import CoreMedia

public enum WallpaperVideoHardware {
    public static func codecs() -> Set<WallpaperVideoCodec> {
        let types: [(WallpaperVideoCodec, CMVideoCodecType)] = [(.av1,kCMVideoCodecType_AV1),(.hevc,kCMVideoCodecType_HEVC),(.h264,kCMVideoCodecType_H264)]
        return Set(types.filter { VTIsHardwareDecodeSupported($0.1) }.map(\.0))
    }
}

/// Unwired delegate: foreground and relaunched apps recreate the same identifier and reconcile tasks.
/// App/SceneDelegate background-session completion plumbing is intentionally a next-slot integration step.
public final class WallpaperVideoDownloads: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let cache: WallpaperVideoCache
    private let incoming: URL
    private var session: URLSession!
    private let completions = DispatchGroup()
    private let finishedEvents: @MainActor @Sendable () -> Void
    public init?(cache: WallpaperVideoCache, wifiOnly: Bool, finishedEvents: @escaping @MainActor @Sendable () -> Void = {}) {
        self.cache = cache; incoming = cache.incomingURL; self.finishedEvents = finishedEvents
        super.init()
        guard WallpaperFeature.available, !DemoHouse.enabled else { return nil }
        let config = URLSessionConfiguration.background(withIdentifier: "app.flightday.wallpaper.video.v1")
        config.allowsCellularAccess = !wifiOnly
        config.allowsExpensiveNetworkAccess = !wifiOnly
        config.allowsConstrainedNetworkAccess = false
        config.waitsForConnectivity = true
        config.isDiscretionary = true
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.httpAdditionalHeaders = ["User-Agent": "FlightDay", "Accept": "video/mp4,image/webp"]
        config.httpMaximumConnectionsPerHost = 2
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }
    public func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        completions.notify(queue: .main) { [finishedEvents] in Task { @MainActor in finishedEvents() } }
    }
    public func invalidate() { session.invalidateAndCancel() }
    public func enqueue(_ request: WallpaperVideoRequest) async throws {
        guard WallpaperFeature.available, !DemoHouse.enabled else { throw WallpaperVideoError.disabled }
        let descriptor = String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
        let session = self.session!
        let resume = await cache.resumeData(for: request)
        let admitted = await cache.authorize(request) {
            let task = resume.map { session.downloadTask(withResumeData: $0) } ?? session.downloadTask(with: request.file.url)
            task.taskDescription = descriptor; task.resume()
        }
        if !admitted { throw WallpaperVideoError.disabled }
    }
    public func reconcile() {
        session.getAllTasks { [cache] tasks in
            for task in tasks {
                Task {
                    guard let text = task.taskDescription, let data = text.data(using: .utf8),
                          let request = try? JSONDecoder().decode(WallpaperVideoRequest.self, from: data),
                          await cache.permits(request) else { task.cancel(); return }
                }
            }
        }
    }
    public func remove(pack: String) async throws {
        try await cache.remove(pack: pack) // revoke before cancellation; completion races cannot reactivate
        session.getAllTasks { tasks in
            for task in tasks {
                if let text = task.taskDescription, let data = text.data(using: .utf8),
                   let request = try? JSONDecoder().decode(WallpaperVideoRequest.self, from: data), request.pack == pack { task.cancel() }
            }
        }
    }
    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                           totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let text = downloadTask.taskDescription, let data = text.data(using: .utf8),
              let request = try? JSONDecoder().decode(WallpaperVideoRequest.self, from: data),
              totalBytesWritten <= request.file.bytes,
              totalBytesExpectedToWrite < 0 || totalBytesExpectedToWrite <= request.file.bytes else { downloadTask.cancel(); return }
    }
    public func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                           newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        // Background sessions may handle redirects themselves; final response URL is checked again before promotion.
        completionHandler(nil)
    }
    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error = error as NSError?, let resume = error.userInfo[NSURLSessionDownloadTaskResumeData] as? Data,
              let text = task.taskDescription, let data = text.data(using: .utf8),
              let request = try? JSONDecoder().decode(WallpaperVideoRequest.self, from: data) else { return }
        completions.enter()
        Task { [cache, completions] in defer { completions.leave() }; try? await cache.keepResumeData(resume, for: request) }
    }
    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let text = downloadTask.taskDescription, let data = text.data(using: .utf8),
              let request = try? JSONDecoder().decode(WallpaperVideoRequest.self, from: data) else { return }
        do {
            // URLSession deletes location after this callback. Move synchronously before crossing into the actor.
            try FileManager.default.createDirectory(at: incoming, withIntermediateDirectories: true)
            let preserved = incoming.appendingPathComponent(UUID().uuidString)
            try FileManager.default.moveItem(at: location, to: preserved)
            let response = downloadTask.response as? HTTPURLResponse
            completions.enter()
            Task { [cache, completions] in
                defer { completions.leave() }
                do { try await cache.ingest(preserved, request: request, responseURL: response?.url, status: response?.statusCode ?? 0) }
                catch { try? FileManager.default.removeItem(at: preserved) } // scenes remain available; no ambient error UI
            }
        } catch { /* No verified file is published on any download/filesystem error. */ }
    }
}
#endif
