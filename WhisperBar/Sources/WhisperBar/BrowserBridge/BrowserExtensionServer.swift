import Foundation
import Network
import OSLog

struct ExtensionHTTPRequest: Equatable, Sendable {
    enum ParseResult: Equatable, Sendable {
        case incomplete
        case invalid
        case complete(ExtensionHTTPRequest)
    }

    static let maximumSize = 64 * 1024
    private static let headerTerminator = Data("\r\n\r\n".utf8)

    let method: String
    let path: String
    let headers: [String: String]
    let body: Data

    static func parse(_ data: Data) -> ParseResult {
        guard data.count <= self.maximumSize else { return .invalid }
        guard let headerEnd = data.range(of: self.headerTerminator) else { return .incomplete }
        guard let head = String(data: data[data.startIndex ..< headerEnd.lowerBound], encoding: .utf8) else {
            return .invalid
        }

        var lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count == 3 else { return .invalid }

        var headers: [String: String] = [:]
        for line in lines {
            guard let separator = line.firstIndex(of: ":") else { return .invalid }
            let name = line[..<separator].trimmingCharacters(in: .whitespaces).lowercased()
            headers[name] = line[line.index(after: separator)...].trimmingCharacters(in: .whitespaces)
        }

        let contentLength = headers["content-length"].flatMap(Int.init) ?? 0
        let body = data[headerEnd.upperBound...]
        guard contentLength >= 0 else { return .invalid }
        guard body.count >= contentLength else { return .incomplete }

        return .complete(ExtensionHTTPRequest(
            method: String(requestLine[0]),
            path: String(requestLine[1]),
            headers: headers,
            body: Data(body.prefix(contentLength))
        ))
    }
}

enum ExtensionRequestOutcome: Equatable, Sendable {
    case accepted(BrowserMeetReport)
    case rejected(status: Int, reason: String)

    var statusLine: String {
        switch self {
        case .accepted: "204 No Content"
        case .rejected(403, _): "403 Forbidden"
        case .rejected(404, _): "404 Not Found"
        case .rejected: "400 Bad Request"
        }
    }
}

final class BrowserExtensionServer: @unchecked Sendable {
    static let port: UInt16 = 47842
    static let allowedOrigin = "chrome-extension://cblchmeoaihckkaccmkehlligdkmjjmg"
    static let reportPath = "/v1/meet"

    private let queue = DispatchQueue(label: "com.whisperx.whisperbar.browser-extension")
    private let logger = Logger(subsystem: "com.whisperx.whisperbar", category: "browser-extension")
    private let onReport: @Sendable (BrowserMeetReport) -> Void
    private var listener: NWListener?

    init(onReport: @escaping @Sendable (BrowserMeetReport) -> Void) {
        self.onReport = onReport
    }

    static func outcome(for request: ExtensionHTTPRequest) -> ExtensionRequestOutcome {
        guard request.headers["origin"] == self.allowedOrigin else {
            return .rejected(status: 403, reason: "unexpected origin")
        }
        guard request.method == "POST", request.path == self.reportPath else {
            return .rejected(status: 404, reason: "unknown endpoint")
        }
        guard let report = try? JSONDecoder().decode(BrowserMeetReport.self, from: request.body) else {
            return .rejected(status: 400, reason: "malformed report")
        }
        return .accepted(report)
    }

    func start() throws {
        guard self.listener == nil, let port = NWEndpoint.Port(rawValue: Self.port) else { return }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)
        parameters.allowLocalEndpointReuse = true

        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            self?.serve(connection)
        }
        listener.stateUpdateHandler = { [logger] state in
            switch state {
            case .ready:
                logger.notice("Listening for the Google Meet extension on 127.0.0.1:\(Self.port)")
            case let .failed(error):
                logger.error("Google Meet extension listener failed: \(error.localizedDescription, privacy: .public)")
            default:
                break
            }
        }
        listener.start(queue: self.queue)
        self.listener = listener
    }

    func stop() {
        self.listener?.cancel()
        self.listener = nil
    }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: self.queue)
        self.receive(on: connection, accumulated: Data())
    }

    private func receive(on connection: NWConnection, accumulated: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            let received = accumulated + (data ?? Data())

            switch ExtensionHTTPRequest.parse(received) {
            case let .complete(request):
                let outcome = Self.outcome(for: request)
                if case let .accepted(report) = outcome {
                    self.onReport(report)
                } else if case let .rejected(_, reason) = outcome {
                    self.logger.error("Rejected extension request: \(reason, privacy: .public)")
                }
                self.respond(outcome, on: connection)
            case .invalid:
                self.respond(.rejected(status: 400, reason: "invalid request"), on: connection)
            case .incomplete where error == nil && !isComplete:
                self.receive(on: connection, accumulated: received)
            case .incomplete:
                connection.cancel()
            }
        }
    }

    private func respond(_ outcome: ExtensionRequestOutcome, on connection: NWConnection) {
        let response = "HTTP/1.1 \(outcome.statusLine)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}
