import Foundation
import DiskmapCore

guard CommandLine.arguments.count == 2, let token = UUID(uuidString: CommandLine.arguments[1]) else { exit(2) }
var server = ReviewServer()
while let line = readLine() {
    if let reply = server.respond(Data(line.utf8), read: { ReviewShare.read(token) }) {
        FileHandle.standardOutput.write(reply + Data([10]))
    }
}
