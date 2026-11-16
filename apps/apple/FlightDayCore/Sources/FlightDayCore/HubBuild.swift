import Foundation

public struct HubBuild: Sendable, Identifiable {
    public let id: String
    public let name: String
    public let state: String
    public let label: String
    public let detail: String
    public let url: URL?
    public init?(_ json: JSONValue) {
        guard let id = json["id"].string, let name = json["name"].string, let state = json["state"].string else { return nil }
        self.id = id; self.name = name; self.state = state
        label = json["label"].string ?? state
        detail = json["detail"].string ?? ""
        url = json["url"].url
    }
    /// Same deployed source as the web client: /v1/usage hosts[].t3.prs, deduplicated by URL.
    public static func pullRequests(_ report: UsageReport) -> [HubBuild] {
        #if FLIGHTDAY_HOUSE

        var seen = Set<String>()
        return report.allHosts.flatMap { host in
            (host.t3?.prs ?? []).compactMap { pr -> HubBuild? in
                guard let url = URL(string: pr.url), ["https", "http"].contains(url.scheme), url.host != nil,
                      seen.insert(url.absoluteString).inserted else { return nil }
                let path = url.path.split(separator: "/").map(String.init)
                let github = url.host == "github.com" && path.count >= 4 && path[2] == "pull" && Int(path[3]) != nil
                let name = github ? "\(path[1]) #\(path[3])" : "Pull request"
                let detail = (github ? path[0] + " · " : "") + "from " + host.host
                let state = pr.state?.isEmpty == false ? pr.state! : "unknown"
                return HubBuild(["id": .string(url.absoluteString), "name": .string(name), "state": .string(state),
                                 "label": .string(state.capitalized), "detail": .string(detail), "url": .string(url.absoluteString)])
            }
        }
    
    
        #else
        return []
        #endif
    }
}
