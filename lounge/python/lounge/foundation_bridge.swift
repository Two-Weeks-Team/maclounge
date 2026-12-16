// The on-device Apple model as a chat model for the lounge agent, over stdin and stdout, one JSON object a line.
//
// In: {"instructions": "...", "prompt": "...", "tools": [{"name", "description", "parameters": <JSON schema>}]}.
// Out: {"type": "call", "name", "args"} when the model asks for a tool, then the next line in must be
// {"type": "result", "content": "...", "ok": false when the agent refused it}; {"type": "final", "content"} or {"type": "error", "message"} at the end.
// Tools run in the Python agent, with its permissions, budget and records; this process only relays.
import Foundation
import FoundationModels

func emit(_ object: [String: Any]) {
    let data = try! JSONSerialization.data(withJSONObject: object)
    FileHandle.standardOutput.write(data)
    FileHandle.standardOutput.write("\n".data(using: .utf8)!)
}

let relay = NSLock()
nonisolated(unsafe) var called: Set<String> = []

@available(macOS 26.0, *)
struct Relayed: Tool {
    let name: String
    let description: String
    let parameters: GenerationSchema

    func call(arguments: GeneratedContent) async throws -> String {
        // One tool at a time: the agent answers calls in the order they were asked.
        relay.lock()
        defer { relay.unlock() }
        let args = (try? JSONSerialization.jsonObject(with: Data(arguments.jsonString.utf8))) ?? [:]
        emit(["type": "call", "name": name, "args": args])
        guard let line = readLine(),
              let reply = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              reply["type"] as? String == "result"
        else { throw CocoaError(.fileReadUnknown) }
        // A refused call (a made-up path, a tool outside the run) is not a read: its reminder still comes.
        if reply["ok"] as? Bool ?? true { called.insert(name) }
        return reply["content"] as? String ?? ""
    }
}

@available(macOS 26.0, *)
func schema(_ s: [String: Any], name: String) -> DynamicGenerationSchema {
    if let options = s["anyOf"] as? [[String: Any]] {
        let real = options.filter { $0["type"] as? String != "null" }
        if real.count == 1 { return schema(real[0], name: name) }
    }
    if let values = s["enum"] as? [String] { return DynamicGenerationSchema(name: name, anyOf: values) }
    switch s["type"] as? String {
    case "object":
        let props = s["properties"] as? [String: Any] ?? [:]
        let required = Set(s["required"] as? [String] ?? [])
        return DynamicGenerationSchema(
            name: name,
            description: s["description"] as? String,
            properties: props.keys.sorted().map { key in
                let sub = props[key] as? [String: Any] ?? [:]
                return .init(
                    name: key, description: sub["description"] as? String,
                    schema: schema(sub, name: name + "_" + key), isOptional: !required.contains(key))
            })
    case "array":
        return DynamicGenerationSchema(arrayOf: schema(s["items"] as? [String: Any] ?? [:], name: name + "_item"))
    case "integer": return DynamicGenerationSchema(type: Int.self)
    case "number": return DynamicGenerationSchema(type: Double.self)
    case "boolean": return DynamicGenerationSchema(type: Bool.self)
    default: return DynamicGenerationSchema(type: String.self)
    }
}

@main struct Bridge {
    static func main() async {
        guard #available(macOS 26.0, *) else {
            emit(["type": "error", "message": "unavailable: macOS 26 or later"])
            return
        }
        guard case .available = SystemLanguageModel.default.availability else {
            emit(["type": "error", "message": "unavailable: \(SystemLanguageModel.default.availability)"])
            return
        }
        guard let line = readLine(),
              let input = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
        else {
            emit(["type": "error", "message": "bad input"])
            return
        }
        do {
            let tools: [any Tool] = try (input["tools"] as? [[String: Any]] ?? []).map { t in
                let name = t["name"] as? String ?? "tool"
                let root = schema(t["parameters"] as? [String: Any] ?? ["type": "object"], name: name)
                return Relayed(
                    name: name, description: t["description"] as? String ?? "",
                    parameters: try GenerationSchema(root: root, dependencies: []))
            }
            let session = LanguageModelSession(
                model: .default, tools: tools, instructions: input["instructions"] as? String ?? "")
            var reply = try await session.respond(to: input["prompt"] as? String ?? "")
            // The small model sometimes writes its decision as text. It is asked once, in the same session, to use
            // the tool the agent needs; what it then does is what the agent records.
            if let must = input["require"] as? String, !called.contains(must), tools.contains(where: { $0.name == must }) {
                let nudge = input["nudge"] as? String ?? "판단을 글로 쓰지 말고 \(must) 도구를 호출해 제출하세요."
                reply = try await session.respond(to: nudge)
            }
            // Reading: each of the event's source tools the model has not called yet is named once; whether what it
            // reads then matters is still the model's call.
            for item in input["read_each"] as? [[String]] ?? [] where item.count == 2 && !called.contains(item[0]) {
                reply = try await session.respond(to: item[1])
            }
            emit(["type": "final", "content": reply.content])
        } catch {
            emit(["type": "error", "message": String(describing: error)])
        }
    }
}
