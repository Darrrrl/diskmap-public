import Foundation
import Testing
@testable import DiskmapCore

@Suite struct ReviewTests {
    func example() throws -> Data {
        let tree = Tree("/Users/demo/Demo")
        tree.file("docs/report.txt", 42)
        let scan = ScanResult(root: tree.done(), errors: [], fileCount: 1)
        return try ReviewExport.render(scan, home: "/Users/demo", capacity: 1000, available: 500, now: .now)
    }

    @Test func expectedJSON() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "Fixtures/review.json")
        let expected = try String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .newlines)
        #expect(try example() == Data(expected.utf8))
    }

    @Test func metadataOnly() throws {
        let fx = try Fixture()
        let path = try fx.file("web/package.json", bytes: 0)
        try Data("private file contents".utf8).write(to: URL(fileURLWithPath: path))
        try fx.file("web/node_modules/file", bytes: 128)
        let scan = try fx.scan()
        let data = try ReviewExport.render(scan, home: fx.root, capacity: nil, available: nil,
                                           now: .now.addingTimeInterval(100 * 86400))
        let text = String(decoding: data, as: UTF8.self)
        #expect(!text.contains("private file contents"))
        #expect(!text.contains(fx.root))
        #expect(text.contains("Installed JavaScript packages"))
        #expect(text.contains("No Git repository"))
    }

    @Test func millionFiles() throws {
        let tree = Tree("/Users/demo")
        let long = String(repeating: "\u{01}", count: 150)
        for index in 0..<1000 {
            let folder = tree.folder(long + String(index) + "/" + long + "/" + long)
            folder.children = (0..<1000).map {
                Node(name: String($0), parent: folder, kind: .file, size: Int64($0 + 1))
            }
        }
        let scan = ScanResult(root: tree.done(), errors: [], fileCount: 1_000_000)
        let data = try ReviewExport.render(scan, home: "/Users/demo", capacity: nil, available: nil, now: .now)
        #expect(data.count <= 32768)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["fileCount"] as? Int == 1_000_000)
        #expect((json["sampleLimit"] as? Int ?? 20) < 20)
        #expect((json["sampleLimit"] as? Int ?? 0) > 0)
    }

    @MainActor @Test func localShare() async throws {
        let data = try example()
        let share = try ReviewShare(data)
        let token = share.token
        let actual = await Task.detached { ReviewShare.read(token) }.value
        #expect(actual == data)
        share.revoke()
        let revoked = await Task.detached { ReviewShare.read(token) }.value
        #expect(revoked == nil)
    }

    @Test func protocolAccess() throws {
        var server = ReviewServer()
        var shared: Data?
        func call(_ method: String, uri: String = ReviewServer.uri) throws -> [String: Any] {
            let request: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": method, "params": ["uri": uri]]
            let input = try JSONSerialization.data(withJSONObject: request)
            let reply = try #require(server.respond(input) { shared })
            return try #require(JSONSerialization.jsonObject(with: reply) as? [String: Any])
        }
        #expect(try call("resources/read")["error"] != nil)
        _ = try call("initialize")
        let notification = Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8)
        _ = server.respond(notification) { nil }
        #expect(try call("resources/read")["error"] != nil)
        shared = try example()
        let result = try #require(try call("resources/read")["result"] as? [String: Any])
        let contents = try #require(result["contents"] as? [[String: String]])
        #expect(contents.first?["text"] == String(decoding: try example(), as: UTF8.self))
        #expect(try call("resources/read", uri: "file:///example")["error"] != nil)
        for method in ["tools/call", "scan", "cleanup", "shell", "resources/write"] {
            #expect(try call(method)["error"] != nil)
        }
        shared = nil
        #expect(try call("resources/read")["error"] != nil)
    }

    @Test func passThroughFoldersCollapse() throws {
        let tree = Tree("/Users/demo")
        tree.file("Library/Containers/Wine/Data/Bottles/game/a.bin", 50)
        tree.file("Library/Containers/Wine/Data/Bottles/game/b.bin", 50)
        tree.file("Library/Containers/Wine/note.txt", 1)
        tree.file("docs/big/report.pdf", 60)
        tree.file("docs/small.txt", 30)
        let scan = ScanResult(root: tree.done(), errors: [], fileCount: 5)
        let data = try ReviewExport.render(scan, home: "/Users/demo", capacity: nil, available: nil, now: .now)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let paths = (json["largestFolders"] as? [[String: Any]])?.compactMap { $0["path"] as? String }
        #expect(paths == ["~/Library/Containers/Wine/Data/Bottles/game", "~/docs", "~/docs/big"])
    }
}

extension ReviewTests {
    @MainActor @Test func stdioClient() async throws {
        let data = try example()
        let share = try ReviewShare(data)
        let token = share.token
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let binary = root.appending(path: ProcessInfo.processInfo.environment["DISKMAP_TEST_BUNDLE"] == "1"
                                    ? "build/Diskmap.app/Contents/Helpers/diskmap-mcp" : ".build/debug/diskmap-mcp")
        @Sendable func readResource() async throws -> String? {
            try await Task.detached {
                let task = Process()
                task.executableURL = binary
                task.arguments = [token.uuidString]
                let input = Pipe(), output = Pipe()
                task.standardInput = input
                task.standardOutput = output
                try task.run()
                let requests = [
                    #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"fixture","version":"1"}}}"#,
                    #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
                    #"{"jsonrpc":"2.0","id":2,"method":"resources/read","params":{"uri":"diskmap://review/summary"}}"#
                ]
                input.fileHandleForWriting.write(Data((requests.joined(separator: "\n") + "\n").utf8))
                try input.fileHandleForWriting.close()
                let bytes = output.fileHandleForReading.readDataToEndOfFile()
                task.waitUntilExit()
                let replies = bytes.split(separator: 10)
                try #require(replies.count == 2)
                let reply = try #require(JSONSerialization.jsonObject(with: Data(replies[1])) as? [String: Any])
                if let error = reply["error"] as? [String: Any] {
                    try #require(error["code"] as? Int == -32002)
                    return nil as String?
                }
                let result = try #require(reply["result"] as? [String: Any])
                let contents = try #require(result["contents"] as? [[String: String]])
                return contents.first?["text"]
            }.value
        }
        let text = try await readResource()
        #expect(text == String(decoding: data, as: UTF8.self))
        share.revoke()
        let revoked = try await readResource()
        #expect(revoked == nil)
    }
}

struct ScanErrorCauseTests {
    @Test func errorsGroupedByCause() throws {
        let tree = Tree("/Users/demo")
        tree.file("a", 1)
        let errors = [ScanError(path: "/Users/demo/Library/Mail", code: EPERM),
                      ScanError(path: "/Users/demo/Library/Safari", code: EPERM),
                      ScanError(path: "/Users/demo/locked", code: EACCES)]
        let data = try ReviewExport.render(ScanResult(root: tree.done(), errors: errors, fileCount: 1),
                                           home: "/Users/demo", capacity: nil, available: nil, now: .now)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let causes = try #require(json["scanErrorCauses"] as? [[String: Any]])
        #expect(causes.map { $0["cause"] as? String } == ["Blocked by macOS privacy protection (Full Disk Access)", "No permission to read"])
        #expect(causes.map { $0["count"] as? Int } == [2, 1])
        #expect(causes.first?["examples"] as? [String] == ["~/Library/Mail", "~/Library/Safari"])
    }

    @Test func manyErrorsStayUnderCap() throws {
        let tree = Tree("/Users/demo")
        tree.file("a", 1)
        let long = String(repeating: "x", count: 200)
        // 200 distinct causes x 3 long examples is over the cap at limit 20, so the shrink loop must run.
        let errors = (0..<2_000).map { ScanError(path: "/Users/demo/\(long)/\($0)", code: Int32(1 + $0 % 200)) }
        let data = try ReviewExport.render(ScanResult(root: tree.done(), errors: errors, fileCount: 1),
                                           home: "/Users/demo", capacity: nil, available: nil, now: .now)
        #expect(data.count <= ReviewExport.byteLimit)
        let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect((json["scanErrorCauses"] as? [[String: Any]])?.count == 200)
        #expect(try #require(json["sampleLimit"] as? Int) < 20)
    }
}
