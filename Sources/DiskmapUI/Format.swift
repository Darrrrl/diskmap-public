import DiskmapCore
import Foundation

enum Format {
    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    static func changed(_ seconds: Int64) -> String {
        "changed " + Date(timeIntervalSince1970: TimeInterval(seconds)).formatted(.relative(presentation: .named))
    }

    /// Short name for a folder in breadcrumbs: the last path part, or "/" for the disk root.
    static func title(_ node: Node) -> String {
        node.parent == nil ? (node.name == "/" ? "/" : (node.name as NSString).lastPathComponent) : node.name
    }

    /// What is special about an item, in plain words.
    static func notes(_ node: Node) -> [String] {
        var notes: [String] = []
        if node.flags.contains(.cloudOnly) { notes.append("in iCloud only (\(bytes(node.logicalSize))), not on this Mac") }
        if node.flags.contains(.hardLink) { notes.append("hard link, counted once") }
        if node.flags.contains(.clone) { notes.append("shares space with a copy, trashing it may free less") }
        if node.flags.contains(.unreadable) { notes.append("couldn't be read, contents missing") }
        if node.flags.contains(.otherVolume) { notes.append("another disk, not scanned") }
        return notes
    }
}
