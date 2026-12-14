import Foundation
import CoreFoundation

/// The app serves one immutable snapshot while its review sheet stays open.
/// Each session has a fresh local port name. No shared files or network listeners.
@MainActor public final class ReviewShare {
    public let token = UUID()
    private var port: CFMessagePort?
    private var source: CFRunLoopSource?
    private let snapshot: NSData

    public init(_ data: Data) throws {
        guard data.count <= ReviewExport.byteLimit else { throw CocoaError(.fileReadTooLarge) }
        snapshot = data as NSData
        var context = CFMessagePortContext(version: 0, info: Unmanaged.passUnretained(snapshot).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        guard let local = CFMessagePortCreateLocal(nil, Self.name(token), { _, command, _, info in
            guard command == 1, let info else { return nil }
            let value = Unmanaged<NSData>.fromOpaque(info).takeUnretainedValue()
            return Unmanaged.passRetained(value as CFData)
        }, &context, nil), let listener = CFMessagePortCreateRunLoopSource(nil, local, 0) else {
            throw CocoaError(.featureUnsupported)
        }
        port = local
        source = listener
        CFRunLoopAddSource(CFRunLoopGetMain(), listener, .commonModes)
    }

    public func revoke() {
        if let source { CFRunLoopSourceInvalidate(source) }
        if let port { CFMessagePortInvalidate(port) }
        source = nil
        port = nil
    }

    isolated deinit { revoke() }

    nonisolated static func name(_ token: UUID) -> CFString {
        "local.diskmap.review." + token.uuidString as CFString
    }

    nonisolated public static func read(_ token: UUID) -> Data? {
        guard let remote = CFMessagePortCreateRemote(nil, name(token)) else { return nil }
        var reply: Unmanaged<CFData>?
        let status = CFMessagePortSendRequest(remote, 1, nil, 1, 2, CFRunLoopMode.defaultMode.rawValue, &reply)
        guard status == kCFMessagePortSuccess, let data = reply?.takeRetainedValue() as Data?,
              data.count <= ReviewExport.byteLimit else { return nil }
        return data
    }
}
