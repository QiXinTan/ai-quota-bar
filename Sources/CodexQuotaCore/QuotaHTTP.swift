import Foundation

enum QuotaHTTP {
    // The child can connect only to the identified local endpoint. Headers travel on stdin.
    static func request(
        _ url: String, port: UInt16, proxy: Bool, headers: [String: String], timeout: Int = 12
    ) async throws -> (Data, Int) {
        guard let endpoint = URLComponents(string: url),
              proxy ? endpoint.scheme == "https"
                    : (endpoint.host == "127.0.0.1" && endpoint.port == Int(port)
                       && ["http", "https"].contains(endpoint.scheme ?? "")) else {
            throw QuotaError.invalidResponse
        }
        let profile = """
        (version 1) (allow default) (deny network*) (allow network-outbound (remote ip "localhost:\(port)"))
        """
        var arguments = [
            "-p", profile, "/usr/bin/curl", "-q", "--silent", "--max-time", String(timeout),
            "--connect-timeout", String(min(timeout, 10)), "--max-filesize", "524288",
            "--write-out", "\n%{http_code}", "--header", "@-",
        ]
        if proxy {
            arguments += ["--proxy", "http://127.0.0.1:\(port)", "--noproxy", "", "--proto", "=https"]
        } else {
            // Antigravity's existing loopback server uses its own TLS certificate.
            arguments += ["--proxy", "", "--noproxy", "*", "--insecure", "--data", "{}"]
        }
        arguments += ["--url", url]
        guard headers.values.allSatisfy({ !$0.contains("\n") && !$0.contains("\r") }) else {
            throw QuotaError.invalidResponse
        }
        let input = Data(headers.map { "\($0.key): \($0.value)\n" }.joined().utf8)
        guard input.count <= 8_192 else { throw QuotaError.invalidResponse }
        return try await QuotaSubprocess.read(
            executable: URL(fileURLWithPath: "/usr/bin/sandbox-exec"), arguments: arguments,
            environment: [:], input: input, timeout: .seconds(timeout + 1), completeResponse: true
        ) { response in
            guard let end = response.lastIndex(of: 0x0A),
                  let code = Int(String(decoding: response.suffix(from: response.index(after: end)), as: UTF8.self)),
                  code >= 100 else { throw QuotaError.server("额度网络请求失败") }
            return (Data(response.prefix(upTo: end)), code)
        }
    }
}
