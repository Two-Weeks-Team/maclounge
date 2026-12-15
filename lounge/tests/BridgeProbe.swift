import Foundation
import MacLoungeKit

/// Drive the Mac application's actual NWConnection and disk spool using synthetic events.
@main struct BridgeProbe {
  @MainActor static func main() async throws {
    let home = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
    let client = BridgeClient(home: home)
    func waitFor(_ label: String, _ ready: () -> Bool) async throws {
      for _ in 0..<400 {
        if ready() { return }
        try await Task.sleep(for: .milliseconds(50))
      }
      throw NSError(domain: label, code: 1)
    }
    func add(_ n: Int) {
      client.send("event", [
        "source": "mac_ax", "kind": "page_dwell", "subject": "synthetic \(n) person@example.invalid",
        "payload": ["seconds": 120],
      ])
    }
    if CommandLine.arguments[2] == "offline" {
      for i in 0..<50 { add(i) }
      return
    }
    func acked() -> Bool {
      client.connected && (try? Data(contentsOf: home.appending(path: "spool.ndjson")).isEmpty) == true
    }
    try await waitFor("first handshake and 50 ACKs") { acked() && client.cards.last?.id == "first" }
    try Data().write(to: home.appending(path: "ready"))
    try await waitFor("disconnect") { !client.connected }
    add(50)
    try await waitFor("second handshake and ACK") { acked() && client.cards.last?.id == "second" }
    guard client.cards.map(\.id) == ["first", "second"], client.error.isEmpty else {
      throw NSError(domain: "Unexpected queue contents", code: 2)
    }
  }
}
