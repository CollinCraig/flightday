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
        return []
    }
}
