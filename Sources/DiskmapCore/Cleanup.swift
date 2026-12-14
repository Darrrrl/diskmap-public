import Darwin
import Foundation

struct Protection: Sendable {
    let home: String
    static let current = Protection(home: FileManager.default.homeDirectoryForCurrentUser.path)

    func reason(for path: String, application: Bool = false) -> String? {
        if application, path.hasPrefix("/Applications/") || path.hasPrefix("/System/Volumes/Data/Applications/") {
            return "In /Applications · uninstall it in Finder"
        }
        guard path.hasPrefix(home + "/"), !path.utf8.contains(0),
              !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else {
            return "Outside your home folder or invalid path"
        }
        let parts = path.dropFirst(home.count + 1).split(separator: "/")
        if application, parts.count == 2, parts.first == "Applications",
           parts.last?.lowercased().hasSuffix(".app") == true { return nil }
        guard parts.count >= 2, parts.first?.lowercased() != ".trash",
              !parts.contains(where: { $0.lowercased() == ".git" || $0.lowercased().hasSuffix(".app") }) else { return "Protected location" }
        return nil
    }
}

public struct Receipt: Sendable {
    public let original: String
    let application: Bool
    let destination: URL
    let device: Int32
    let fileID: UInt64
}

public struct CleanupReport: Sendable {
    /// Successful moves, or items still awaiting restoration after undo.
    public var receipts: [Receipt] = []
    public var errors: [String] = []
}

public struct Cleanup: Sendable {
    let protection: Protection
    let trash: @Sendable (URL) throws -> URL

    public init() {
        protection = .current
        trash = { url in
            var destination: NSURL?
            try FileManager.default.trashItem(at: url, resultingItemURL: &destination)
            guard let destination else { throw Issue.noReceipt }
            return destination as URL
        }
    }

    init(protection: Protection, trash: @escaping @Sendable (URL) throws -> URL) {
        self.protection = protection
        self.trash = trash
    }

    private enum Issue: LocalizedError {
        case changed, noReceipt
        var errorDescription: String? {
            switch self {
            case .changed: "Protected or changed since scanning. Scan again."
            case .noReceipt: "Moved to Trash. Use Finder to put it back."
            }
        }
    }

    private func verify(_ path: String, device: Int32, fileID: UInt64) throws {
        var info = stat()
        guard fileID != 0, lstat(path, &info) == 0, info.st_dev == device, info.st_ino == fileID,
              [S_IFDIR, S_IFREG].contains(info.st_mode & S_IFMT) else { throw Issue.changed }
    }

    private func validate(_ path: String, application: Bool) throws {
        guard protection.reason(for: path, application: application) == nil else { throw Issue.changed }
        var parent = (path as NSString).deletingLastPathComponent
        while true {
            var info = stat()
            guard lstat(parent, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { throw Issue.changed }
            if parent == protection.home { break }
            guard parent != "/" else { throw Issue.changed }
            parent = (parent as NSString).deletingLastPathComponent
        }
    }

    @concurrent public func move(_ items: [JunkItem]) async -> CleanupReport {
        var report = CleanupReport()
        for item in items {
            let path = item.path
            do {
                guard item.protectedReason == nil else { throw Issue.changed }
                try validate(path, application: item.application)
                try verify(path, device: item.node.device, fileID: item.node.fileID)
                let destination = try trash(URL(fileURLWithPath: path, isDirectory: item.node.kind == .directory))
                report.receipts.append(Receipt(original: path, application: item.application, destination: destination,
                                               device: item.node.device, fileID: item.node.fileID))
            } catch { report.errors.append(path + " — " + error.localizedDescription) }
        }
        return report
    }

    @concurrent public func undo(_ receipts: [Receipt]) async -> CleanupReport {
        var report = CleanupReport()
        for item in receipts {
            do {
                try validate(item.original, application: item.application)
                try verify(item.destination.path, device: item.device, fileID: item.fileID)
                guard renamex_np(item.destination.path, item.original, UInt32(RENAME_EXCL)) == 0 else {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            } catch {
                report.receipts.append(item)
                report.errors.append(item.original + " — " + error.localizedDescription)
            }
        }
        return report
    }
}
