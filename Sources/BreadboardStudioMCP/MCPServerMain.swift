import Foundation

/// Newline-delimited JSON-RPC on stdin and stdout.
@main
enum MCPServerMain {
    static func main() async {
        let server = MCPServer()
        while let line = readLine() {
            if let reply = await server.handle(line) {
                FileHandle.standardOutput.write(Data((reply + "\n").utf8))
            }
        }
    }
}
