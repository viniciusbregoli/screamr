import Foundation
import ScreamrCore

/// Local Model Context Protocol server over newline-delimited JSON-RPC 2.0 on stdio.
public struct MCPServer {
    public static let serverName = "screamr"
    public static let serverVersion = "0.1.0"
    public static let supportedProtocolVersions = [
        "2025-11-25",
        "2025-06-18",
        "2025-03-26",
        "2024-11-05",
    ]

    public let tools: ScreamrTools

    public init(data: ScreamrData = ScreamrData(), allowWrites: Bool = false) {
        self.tools = ScreamrTools(data: data, allowWrites: allowWrites)
    }

    public init(tools: ScreamrTools) {
        self.tools = tools
    }

    /// Processes a single JSON-RPC line and returns the response bytes, or nil for blank lines and notifications.
    public func handleLine(_ line: String) -> Data? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let rawObject: [String: JSONValue]
        do {
            let value = try JSONDecoder().decode(JSONValue.self, from: Data(trimmed.utf8))
            guard let object = value.objectValue else {
                return encodeError(id: .null, code: -32600, message: "Invalid Request: expected a JSON object")
            }
            rawObject = object
        } catch {
            return encodeError(id: .null, code: -32700, message: "Parse error: \(error.localizedDescription)")
        }

        let hasID = rawObject["id"] != nil
        let requestID: JSONRPCID
        if let rawID = rawObject["id"] {
            switch rawID {
            case .int(let i): requestID = .int(i)
            case .string(let s): requestID = .string(s)
            case .null: requestID = .null
            default:
                return encodeError(id: .null, code: -32600, message: "Invalid Request: id must be a string, integer, or null")
            }
        } else {
            requestID = .null
        }

        guard rawObject["jsonrpc"]?.stringValue == "2.0",
              let method = rawObject["method"]?.stringValue, !method.isEmpty else {
            return hasID ? encodeError(id: requestID, code: -32600, message: "Invalid Request") : nil
        }

        // JSON-RPC notifications omit `id` and must never receive a response.
        guard hasID else { return nil }

        let params: [String: JSONValue]
        if let rawParams = rawObject["params"], rawParams != .null {
            guard let dict = rawParams.objectValue else {
                return encodeError(id: requestID, code: -32602, message: "Invalid params: expected an object")
            }
            params = dict
        } else {
            params = [:]
        }

        switch method {
        case "initialize":
            return encodeResult(id: requestID, result: initializeResult(params: params))

        case "ping":
            return encodeResult(id: requestID, result: .object([:]))

        case "tools/list":
            let list = tools.specs.map { $0.toMCPJSON() }
            return encodeResult(id: requestID, result: .object(["tools": .array(list)]))

        case "tools/call":
            guard let name = params["name"]?.stringValue, !name.isEmpty else {
                return encodeError(id: requestID, code: -32602, message: "Invalid params: missing tool 'name'")
            }
            guard tools.hasTool(name) else {
                return encodeError(id: requestID, code: -32602, message: "Unknown tool: \(name)")
            }
            let arguments: [String: JSONValue]
            if let rawArgs = params["arguments"], rawArgs != .null {
                guard let dict = rawArgs.objectValue else {
                    return encodeError(id: requestID, code: -32602, message: "Invalid params: 'arguments' must be an object")
                }
                arguments = dict
            } else {
                arguments = [:]
            }
            let result = tools.call(name: name, arguments: arguments)
            return encodeResult(id: requestID, result: .object([
                "content": .array([
                    .object([
                        "type": .string("text"),
                        "text": .string(result.text),
                    ]),
                ]),
                "isError": .bool(result.isError),
            ]))

        default:
            return encodeError(id: requestID, code: -32601, message: "Method not found: \(method)")
        }
    }

    /// Reads newline-delimited JSON-RPC messages from stdin and writes responses to stdout until EOF.
    public func runStdio() {
        let stdout = FileHandle.standardOutput
        while let line = readLine(strippingNewline: true) {
            if let response = handleLine(line) {
                var frame = response
                frame.append(0x0A)
                stdout.write(frame)
            }
        }
    }

    private func initializeResult(params: [String: JSONValue]) -> JSONValue {
        let requested = params["protocolVersion"]?.stringValue
        let negotiated: String
        if let requested, Self.supportedProtocolVersions.contains(requested) {
            negotiated = requested
        } else {
            negotiated = Self.supportedProtocolVersions[0]
        }

        let modeNote = tools.allowWrites
            ? "Write tools (update_meeting_tags, rename_meeting) are enabled."
            : "Running in read-only mode."

        return .object([
            "protocolVersion": .string(negotiated),
            "capabilities": .object([
                "tools": .object([:]),
            ]),
            "serverInfo": .object([
                "name": .string(Self.serverName),
                "version": .string(Self.serverVersion),
            ]),
            "instructions": .string(
                "Local MCP server for screamr (macOS voice dictation and meeting recorder). "
                + "Reads meetings, transcripts, summaries, recognized people, dictation history, dictionary, and snippets from disk. "
                + modeNote
            ),
        ])
    }

    private func encodeResult(id: JSONRPCID, result: JSONValue) -> Data {
        struct Response: Encodable {
            let jsonrpc = "2.0"
            let id: JSONRPCID
            let result: JSONValue
        }
        return (try? JSONFormat.compact(Response(id: id, result: result))) ?? Data()
    }

    private func encodeError(id: JSONRPCID, code: Int, message: String) -> Data {
        struct ErrorBody: Encodable {
            let code: Int
            let message: String
        }
        struct ErrorResponse: Encodable {
            let jsonrpc = "2.0"
            let id: JSONRPCID
            let error: ErrorBody
        }
        return (try? JSONFormat.compact(ErrorResponse(id: id, error: ErrorBody(code: code, message: message)))) ?? Data()
    }
}
