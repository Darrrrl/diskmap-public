import Foundation
import Testing
@testable import DiskmapCore

@Suite struct CleanupTests {
    @Test func rules() {
        let home = "/Users/demo"
        let tree = Tree(home)
        let uuid = UUID().uuidString
        let examples = [
            "derived-data": "Library/Developer/Xcode/DerivedData/App",
            "node-modules": "web/node_modules",
            "rust-target": "rust/target",
            "device-support": "Library/Developer/Xcode/iOS DeviceSupport/17",
            "simulators": "Library/Developer/CoreSimulator/Devices/" + uuid,
            "caches": "Library/Caches/demo",
            "docker": "Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw",
            "ai-models": ".cache/huggingface/hub/models--org--model"
        ]
        for (key, path) in examples {
            tree.file(key == "docker" ? path : path + "/debug", 123)
            tree.file("unrelated/" + (path as NSString).lastPathComponent + "/debug", 42)
        }
        tree.file("Editor.app/Contents/package.json", 1)
        tree.file("Editor.app/Contents/node_modules/module", 1)
        tree.file("web/package.json", 1)
        tree.file("web/node_modules/lib/package.json", 1)
        tree.file("web/node_modules/lib/node_modules/inner", 1)
        tree.file("rust/Cargo.toml", 1)
        tree.file("other/Cargo.toml", 1)
        tree.file("other/target/important", 1)
        tree.file("Library/Developer/CoreSimulator/Devices/invalid/data", 1)
        tree.file("Library/Developer/Xcode/Archives/App/file", 1)
        tree.file("Library/Containers/other/Data/vms/0/data/Docker.raw", 1)
        tree.file(".npm/_cacache/data", 1)
        tree.file("other/_cacache/data", 1)
        let groups = Junk.find(in: tree.done(), protection: Protection(home: home))
        #expect(groups.count == examples.count)
        for group in groups {
            var expected = [home + "/" + examples[group.id, default: ""]]
            if group.id == "caches" { expected.append(home + "/.npm/_cacache") }
            #expect(group.items.map(\.path) == expected)
            #expect(group.items.allSatisfy { $0.protectedReason == nil })
        }
    }

    @Test func aiModels() {
        let home = "/Users/demo"
        let tree = Tree(home)
        tree.file(".lmstudio/models/org/model-GGUF/model.gguf", 10)
        tree.file(".cache/lm-studio/models/org/older/model.gguf", 10)
        tree.file(".ollama/models/blobs/sha256-1", 10)
        tree.file("Projects/comfy/models/checkpoints/own.safetensors", 200 << 20)
        tree.file("Projects/tiny.gguf", 1024)
        tree.file(".cache/huggingface/hub/datasets--org--data/file", 10)
        let group = Junk.find(in: tree.done(), protection: Protection(home: home)).first { $0.id == "ai-models" }
        #expect(Set(group?.items.map(\.path) ?? []) == [home + "/.lmstudio/models/org/model-GGUF", home + "/.cache/lm-studio/models/org/older",
                                                         home + "/.ollama/models", home + "/Projects/comfy/models/checkpoints/own.safetensors"])
        #expect(group?.rule.allowsBulkSelection == false)
    }

    @Test func incompleteFolderIsLocked() throws {
        let tree = Tree("/Users/demo")
        tree.file("web/package.json", 1)
        tree.file("web/node_modules/file", 100)
        tree.folder("web/node_modules/partial").flags.insert(.unreadable)
        let group = try #require(Junk.find(in: tree.done(), protection: Protection(home: "/Users/demo")).first)
        #expect(group.items.first?.protectedReason != nil)
    }

    @Test func protected() {
        let tree = Tree("/")
        for prefix in ["System", "Library", "private", "Users/other", "Users/demo/.Trash", "Users/demo/repo/.git"] {
            tree.file(prefix + "/package.json", 1)
            tree.file(prefix + "/node_modules/pkg", 2)
        }
        let items = Junk.find(in: tree.done(), protection: Protection(home: "/Users/demo")).flatMap(\.items)
        #expect(items.count == 6)
        #expect(items.allSatisfy { $0.protectedReason != nil })
    }

    @Test func moveAndUndo() async throws {
        let fx = try Fixture()
        let fm = FileManager.default
        for name in ["one", "two", "three", "four"] {
            try fx.file(name + "/package.json", bytes: 42)
            try fx.file(name + "/node_modules/file", bytes: 4096)
        }
        let scan = try fx.scan()
        let protection = Protection(home: fx.root)
        let items = Junk.find(in: scan.root, protection: protection).flatMap(\.items)
        let destination = URL(fileURLWithPath: fx.path("fake-trash"))
        let cleanup = Cleanup(protection: protection) { url in
            try FileManager.default.moveItem(at: url, to: destination)
            return destination
        }
        let one = try #require(items.first { $0.path == fx.path("one/node_modules") })
        let blocked = Cleanup(protection: Protection(home: fx.path("two")), trash: cleanup.trash)
        #expect(await blocked.move([one]).errors.count == 1)
        try fm.moveItem(atPath: fx.path("three/node_modules"), toPath: fx.path("saved"))
        try fx.folder("three/node_modules")
        try fm.moveItem(atPath: fx.path("four"), toPath: fx.path("elsewhere"))
        try fm.createSymbolicLink(atPath: fx.path("four"), withDestinationPath: fx.path("elsewhere"))
        let moved = await cleanup.move(items.filter { $0.path != fx.path("two/node_modules") })
        #expect(moved.errors.count == 2)
        #expect(moved.receipts.map(\.original) == [one.path])
        #expect(!fm.fileExists(atPath: one.path))
        for path in ["one/package.json", "two/node_modules/file", "three/node_modules", "elsewhere/node_modules/file"] {
            #expect(fm.fileExists(atPath: fx.path(path)))
        }
        try fx.file("one/node_modules/new", bytes: 1)
        let conflict = await cleanup.undo(moved.receipts)
        #expect(conflict.errors.count == 1)
        #expect(fm.fileExists(atPath: one.path + "/new"))
        try fm.moveItem(atPath: one.path, toPath: fx.path("new-version"))
        let restored = await cleanup.undo(conflict.receipts)
        #expect(restored.errors.isEmpty)
        #expect(fm.fileExists(atPath: one.path + "/file"))
    }
}
