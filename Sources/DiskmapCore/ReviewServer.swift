import Foundation

public struct ReviewServer {
    public init() {}
    private var initialized = false
    private var ready = false
    static let uri = "diskmap://review/summary"

    public mutating func respond(_ line: Data, read: () -> Data?) -> Data? {
        typealias JSON = [String: Any]
        let request = try? JSONSerialization.jsonObject(with: line) as? JSON
        let id = request?["id"]
        func reply(_ key: String, _ value: JSON) -> Data? {
            try? JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id ?? NSNull(), key: value])
        }
        func error(_ code: Int, _ message: String) -> Data? {
            reply("error", ["code": code, "message": message])
        }
        guard let request else { return error(-32700, "Invalid JSON") }
        guard request["jsonrpc"] as? String == "2.0", let method = request["method"] as? String else {
            return error(-32600, "Invalid request")
        }
        if id == nil {
            if method == "notifications/initialized" && initialized { ready = true }
            return nil
        }
        let params = request["params"] as? JSON
        switch method {
        case "initialize" where !initialized:
            initialized = true
            let version = params?["protocolVersion"] as? String ?? ""
            let supported = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
            return reply("result", ["protocolVersion": supported.contains(version) ? version : supported[0],
                                    "capabilities": ["resources": JSON()],
                                    "serverInfo": ["name": "diskmap", "version": "0.4"]])
        case "ping": return reply("result", [:])
        case "resources/templates/list" where ready: return reply("result", ["resourceTemplates": []])
        case "resources/list" where ready:
            let resource = ["uri": Self.uri, "name": "Storage review", "mimeType": "application/json"]
            return reply("result", ["resources": read() == nil ? [] : [resource]])
        case "resources/read" where ready:
            guard params?["uri"] as? String == Self.uri, let snapshot = read(),
                  let text = String(data: snapshot, encoding: .utf8) else { return error(-32002, "Review unavailable") }
            return reply("result", ["contents": [["uri": Self.uri, "mimeType": "application/json", "text": text]]])
        default: return error(-32601, "Method unavailable")
        }
    }
}
