import Foundation

public enum IntegrationService: String, CaseIterable, Identifiable, Codable, Sendable {
    case github = "GitHub Actions"
    case vercel = "Vercel"
    public var id: String { rawValue }
}

public struct Deployment: Identifiable, Equatable, Sendable {
    public enum Phase: String, Sendable {
        case queued = "Queued", running = "Running", passed = "Passed", ready = "Ready"
        case failed = "Failed", cancelled = "Cancelled", waiting = "Waiting", skipped = "Skipped", other = "Unknown"
        public var active: Bool { [.queued, .running, .waiting].contains(self) }
    }
    public let id: String
    public let provider: IntegrationService
    public let title: String
    public let branch: String?
    public let phase: Phase
    public let link: URL
    public let timestamp: Date?
    public init(id: String, provider: IntegrationService, title: String, branch: String? = nil, phase: Phase,
                link: URL, timestamp: Date? = nil) {
        self.id = id
        self.provider = provider
        self.title = title
        self.branch = branch
        self.phase = phase
        self.link = link
        self.timestamp = timestamp
    }
}

public enum DeploymentFeed {
    public static func valid(_ project: DeveloperProject) -> Bool {
        func token(_ value: String) -> Bool {
            !value.isEmpty && value.utf8.count <= 160 && value != "." && value != ".." &&
                !PrivateText.hasSecret(value) &&
                value.range(of: #"\A[a-zA-Z0-9._-]+\z"#, options: .regularExpression) != nil
        }
        let components = project.github.components(separatedBy: "/")
        return (project.github.isEmpty || (components.count == 2 && components.allSatisfy(token))) &&
            (project.vercel.isEmpty || token(project.vercel)) && (project.team.isEmpty || token(project.team))
    }

    public static func request(for provider: IntegrationService, project: DeveloperProject,
                               credential: String?) throws -> URLRequest {
        guard valid(project) else { throw DeveloperError.badSettings }
        let url: URL
        switch provider {
        case .github:
            guard !project.github.isEmpty, let endpoint = URL(string: "https://api.github.com/repos/" +
                project.github + "/actions/runs?per_page=5") else { throw DeveloperError.badSettings }
            url = endpoint
        case .vercel:
            guard credential?.isEmpty == false else { throw DeveloperError.noCredentials }
            guard !project.vercel.isEmpty, var parts = URLComponents(string: "https://api.vercel.com/v7/deployments")
            else { throw DeveloperError.badSettings }
            var query = [URLQueryItem(name: project.vercel.hasPrefix("prj_") ? "projectId" : "app", value: project.vercel),
                         URLQueryItem(name: "limit", value: "5")]
            if !project.team.isEmpty { query.append(URLQueryItem(name: "teamId", value: project.team)) }
            parts.queryItems = query
            guard let endpoint = parts.url else { throw DeveloperError.badSettings }
            url = endpoint
        }
        var result = HTTPRead.request(url)
        if provider == .github {
            result.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            result.setValue("2026-03-10", forHTTPHeaderField: "X-GitHub-Api-Version")
        }
        if let credential, !credential.isEmpty {
            guard credential.utf8.count <= 4096,
                  credential.utf8.allSatisfy({ (33...126).contains($0) }) else { throw DeveloperError.noAccess }
            result.setValue("Bearer " + credential, forHTTPHeaderField: "Authorization")
        }
        return result
    }

    public static func decode(_ data: Data, provider: IntegrationService, project: DeveloperProject) throws -> [Deployment] {
        guard valid(project), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rows = object[provider == .github ? "workflow_runs" : "deployments"] as? [[String: Any]]
        else { throw DeveloperError.badResponse }
        var seen = Set<String>()
        func label(_ value: String?) -> String? {
            guard let value, !value.isEmpty else { return nil }
            return PrivateText.redact(value, limit: 110)
        }
        let deployments = rows.prefix(5).compactMap { row -> Deployment? in
            switch provider {
            case .github:
                guard let id = row["id"] as? Int, id > 0, seen.insert(String(id)).inserted,
                      let link = URL(string: "https://github.com/" + project.github + "/actions/runs/\(id)") else { return nil }
                let status = (row["conclusion"] as? String) ?? (row["status"] as? String) ?? ""
                let phase: Deployment.Phase
                switch status {
                case "queued", "requested", "pending": phase = .queued
                case "in_progress": phase = .running
                case "success": phase = .passed
                case "cancelled": phase = .cancelled
                case "failure", "startup_failure", "timed_out", "stale": phase = .failed
                case "skipped", "neutral": phase = .skipped
                case "waiting", "action_required": phase = .waiting
                default: phase = .other
                }
                let date = (row["updated_at"] as? String).flatMap { try? Date($0, strategy: .iso8601) }
                return Deployment(id: "github-\(id)", provider: provider, title: label(row["name"] as? String) ?? "Workflow",
                                  branch: label(row["head_branch"] as? String), phase: phase, link: link, timestamp: date)
            case .vercel:
                guard let id = row["uid"] as? String, !id.isEmpty, seen.insert(id).inserted else { return nil }
                let inspector = (row["inspectorUrl"] as? String).flatMap(URL.init(string:))
                let link: URL
                if let inspector, inspector.scheme == "https", inspector.host == "vercel.com",
                   inspector.user == nil, inspector.password == nil, inspector.port == nil {
                    link = inspector
                } else {
                    guard let page = URL(string: "https://vercel.com/dashboard/deployments") else { return nil }
                    link = page
                }
                let status = (row["readyState"] as? String) ?? (row["state"] as? String) ?? ""
                let phase: Deployment.Phase
                switch status {
                case "READY": phase = .ready
                case "ERROR", "FAILED": phase = .failed
                case "BUILDING", "INITIALIZING", "DEPLOYING": phase = .running
                case "QUEUED", "PENDING": phase = .queued
                case "CANCELED", "CANCELLED": phase = .cancelled
                default: phase = .other
                }
                let meta = row["meta"] as? [String: Any]
                let created = row["createdAt"] ?? row["created"]
                let time = (created as? NSNumber)?.doubleValue ?? (created as? String).flatMap(Double.init)
                let date = time.flatMap { $0.isFinite ? Date(timeIntervalSince1970: $0 / 1000) : nil }
                let branch = label(meta?["githubCommitRef"] as? String ?? meta?["gitlabCommitRef"] as? String)
                let target = label(row["target"] as? String)?.capitalized ?? "Preview"
                return Deployment(id: "vercel-" + id, provider: provider, title: target, branch: branch, phase: phase,
                                  link: link, timestamp: date)
            }
        }
        if !rows.isEmpty && deployments.isEmpty { throw DeveloperError.badResponse }
        return deployments
    }

    public static func fetch(_ provider: IntegrationService, project: DeveloperProject, credential: String?) async throws -> [Deployment] {
        let request = try request(for: provider, project: project, credential: credential)
        let data = try await HTTPRead.data(request)
        return try decode(data, provider: provider, project: project)
    }
}

/// One-shot, cookie-free reads. A redirected request must never carry a
/// project access token to another host.
enum HTTPRead {
    final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    }
    static func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12)
        request.setValue("OrbitCue-macOS", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }
    static func data(_ request: URLRequest, allowMissing: Bool = false) async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let (body, response) = try await session.data(for: request, delegate: NoRedirect())
        guard let http = response as? HTTPURLResponse, body.count <= 2_000_000 else { throw DeveloperError.badResponse }
        if http.statusCode == 404 && allowMissing { return Data() }
        if http.statusCode == 429 || http.value(forHTTPHeaderField: "X-RateLimit-Remaining") == "0" && http.statusCode == 403 {
            throw DeveloperError.limit
        }
        if [401, 403, 404].contains(http.statusCode) { throw DeveloperError.noAccess }
        guard http.statusCode == 200 else { throw DeveloperError.badResponse }
        return body
    }
}
