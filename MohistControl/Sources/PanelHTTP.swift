import Foundation
import CFNetwork
import Security

// Only idempotent reads use this client. A proxy may close a CONNECT tunnel
// before the TLS handshake finishes. Start one fresh session with current settings.
enum PanelHTTP {
    static func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await perform(request) { session in try await session.data(for: request) }
    }

    static func download(for request: URLRequest) async throws -> (URL, URLResponse) {
        try await perform(request, resourceTimeout: 1800) { session in try await session.download(for: request) }
    }

    private static func perform<Result>(_ request: URLRequest, resourceTimeout: TimeInterval = 30,
                                        operation: (URLSession) async throws -> Result) async throws -> Result {
        func attempt(refreshProxy: Bool) async throws -> Result {
            try Task.checkCancellation()
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = request.timeoutInterval
            config.timeoutIntervalForResource = resourceTimeout
            if refreshProxy, let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() {
                config.connectionProxyDictionary = settings as? [AnyHashable: Any]
            }
            let session = URLSession(configuration: config)
            defer { session.finishTasksAndInvalidate() }
            return try await operation(session)
        }
        do {
            return try await attempt(refreshProxy: false)
        } catch let error as URLError where request.httpMethod == "GET" && transient(error) {
            try await Task.sleep(for: .milliseconds(350))
            return try await attempt(refreshProxy: true)
        }
    }

    private static func transient(_ error: URLError) -> Bool {
        switch error.code {
        case .networkConnectionLost, .cannotConnectToHost, .timedOut: return true
        case .secureConnectionFailed:
            let code = error.userInfo["_kCFStreamErrorCodeKey"] as? Int
            return code == Int(errSSLClosedNoNotify) || code == Int(errSSLClosedAbort)
        default: return false
        }
    }

    static func message(_ error: Error) -> String {
        if let urlError = error as? URLError, urlError.code == .secureConnectionFailed, transient(urlError) {
            return "TLS 握手期间连接被关闭，已重试一次。请检查网络或系统代理后再刷新。"
        }
        if error is DecodingError { return "已连接站点，但返回的数据格式无法识别。" }
        return error.localizedDescription
    }
}
