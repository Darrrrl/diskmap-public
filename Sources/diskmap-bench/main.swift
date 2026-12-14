// Developer tool for docs/performance.md. Only touches the folder it is given.
//   diskmap-bench make <empty-folder> <files>   builds a synthetic tree: 100 files per folder, 3 levels
//   diskmap-bench scan <folder> [threads]       scans and prints time, totals and peak memory
import DiskmapCore
import Darwin
import Foundation

let args = CommandLine.arguments
func usage() -> Never {
    print("usage: diskmap-bench make <empty-folder> <files> | scan <folder> [threads]")
    exit(2)
}
guard args.count >= 3 else { usage() }

switch args[1] {
case "make":
    guard args.count == 4, let files = Int(args[3]) else { usage() }
    let root = args[2]
    let folders = (files + 99) / 100
    let blob = [UInt8](repeating: 7, count: 64 * 1024)
    DispatchQueue.concurrentPerform(iterations: folders) { i in
        let dir = "\(root)/\(i / 10_000)/\(i / 100 % 100)/\(i % 100)"
        try! FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        for f in 0..<min(100, files - i * 100) {
            let fd = open("\(dir)/f\(f)", O_CREAT | O_WRONLY | O_TRUNC, 0o644)
            if (i * 100 + f) % 1000 == 0 { _ = blob.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) } }
            close(fd)
        }
    }
    print("made \(files) files in \(folders) folders")
case "scan":
    let threads = args.count > 3 ? Int(args[3]) ?? Scanner.defaultThreads : Scanner.defaultThreads
    let start = Date()
    let result = try Scanner.scan(path: args[2], threads: threads)
    let seconds = Date().timeIntervalSince(start)
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    print(String(format: "%d files, %lld bytes on disk, %d errors, %.2f s with %d threads, peak memory %.0f MB",
                 result.fileCount, result.root.size, result.errors.count, seconds, threads, Double(usage.ru_maxrss) / 1_048_576))
default:
    usage()
}
