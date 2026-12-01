import Foundation

/// Endpoint validation shared by the Go and S3 backends.
///
/// Plain HTTP is only acceptable for loopback and private LAN addresses, so a
/// self-hosted development server still works while production traffic is forced
/// onto TLS.
public enum SyncEndpoint {
    public static func normalize(_ raw: String) throws -> URL {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            throw TransportError.invalidConfiguration("请填写同步服务地址")
        }
        if !text.contains("://") {
            let isLocal = text.hasPrefix("localhost") || text.hasPrefix("127.") || text.hasPrefix("[::1]")
            text = (isLocal ? "http://" : "https://") + text
        }
        while text.hasSuffix("/") { text.removeLast() }
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host != nil
        else {
            throw TransportError.invalidConfiguration("同步服务地址格式不正确")
        }
        if scheme == "http", let host = url.host,
           host != "localhost", host != "127.0.0.1", host != "::1",
           !host.hasPrefix("192.168."), !host.hasPrefix("10."), !host.hasPrefix("172.") {
            throw TransportError.invalidConfiguration("远程地址必须使用 HTTPS")
        }
        return url
    }
}
