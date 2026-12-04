import Foundation
import ScreamrCore

private func usage() -> String {
    """
    Usage: screamr-mcp [options]

    Local stdio MCP server for screamr data (read-only by default).

    Options:
      --data-dir <path>   Override the screamr data directory (default: ~/Library/Application Support/Screamr,
                          or SCREAMR_DATA_DIR environment variable).
      --allow-writes      Enable write tools (update_meeting_tags, rename_meeting).
      -v, --version       Print version and exit.
      -h, --help          Show this help message and exit.
    """
}

private func writeStderr(_ text: String) {
    FileHandle.standardError.write(Data((text + "\n").utf8))
}

var dataDir: URL?
if let env = ProcessInfo.processInfo.environment["SCREAMR_DATA_DIR"], !env.isEmpty {
    dataDir = URL(fileURLWithPath: (env as NSString).expandingTildeInPath, isDirectory: true)
}
var allowWrites = false

let args = Array(CommandLine.arguments.dropFirst())
var i = 0
while i < args.count {
    switch args[i] {
    case "--data-dir":
        guard i + 1 < args.count else {
            writeStderr("Missing path after --data-dir\n\n" + usage())
            exit(2)
        }
        let expanded = (args[i + 1] as NSString).expandingTildeInPath
        dataDir = URL(fileURLWithPath: expanded, isDirectory: true)
        i += 2
    case "--allow-writes":
        allowWrites = true
        i += 1
    case "-v", "--version":
        print("\(MCPServer.serverName) \(MCPServer.serverVersion)")
        exit(0)
    case "-h", "--help":
        writeStderr(usage())
        exit(0)
    default:
        writeStderr("Unknown option: \(args[i])\n\n" + usage())
        exit(2)
    }
}

let data = ScreamrData(root: dataDir ?? ScreamrData.defaultRoot)
MCPServer(data: data, allowWrites: allowWrites).runStdio()
