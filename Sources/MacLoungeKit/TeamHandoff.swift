import Foundation

/// A local projection from the trusted parent. Only Packet is HandoffV1.
/// Identity, the term, acceptance and current execution status come from the host.
/// No decision from this view is an appointment, an approval or a start grant.
public struct TeamHandoff: Decodable, Equatable {
  enum Decision { case accept, decline }
  enum State: String, Decodable { case offered, declined, accepted }
  enum Target: String, Decodable { case inFlight, held, confirmed, absent }
  enum Cost: String, Decodable { case unreported, released, settled, disputed }
  struct Work: Decodable, Equatable {
    let id: String
    let target: Target
    let cost: Cost
  }
  struct Reference: Decodable, Equatable {
    let case_id, source_id, digest: String
    let revision, expires_at: Int64
  }
  struct Packet: Decodable, Equatable {
    let case_id, goal: String
    let epoch: Int64
    let refs: [Reference]
    let restrictions, open_items: [String]
    let execution_id: String?

    func valid(at now: Int64) -> Bool {
      guard !case_id.isEmpty, epoch > 0, goal == "review_scoped_change",
        restrictions == ["no_inherited_approval", "no_repeat_execution"],
        refs.contains(where: { $0.case_id == case_id }),
        Set(refs.map(\.case_id)).count == refs.count,
        refs.allSatisfy({
          !$0.case_id.isEmpty && !$0.source_id.isEmpty && $0.revision > 0 && now < $0.expires_at
            && $0.digest.utf8.count == 64 && $0.digest.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        })
      else { return false }
      guard let execution_id else { return open_items == ["review_required"] }
      return !execution_id.isEmpty && [
        ["review_required", "await_independent_readback"],
        ["review_required", "await_cost_settlement"],
        ["review_required", "await_independent_readback", "await_cost_settlement"],
      ].contains(open_items)
    }
  }

  let packet: Packet
  let offer, viewer, session, recipient: String
  let validFrom, validUntil: Int64
  let state: State
  let current: [Work]

  struct Card {
    fileprivate let snapshot: TeamHandoff
    var items: [String] { snapshot.packet.open_items }
    var work: Work? { snapshot.current.first }
    var canRespond: Bool { snapshot.state == .offered }
  }

  func preview(at now: Int64) -> Card? {
    guard !offer.isEmpty, !session.isEmpty, !recipient.isEmpty,
      viewer.utf8.elementsEqual(recipient.utf8), state != .declined,
      validFrom <= now, now < validUntil, packet.valid(at: now),
      current.count <= 1, current.first?.id == packet.execution_id
    else { return nil }
    return Card(snapshot: self)
  }

  /// Recheck the displayed terms, session and ledger view against a fresh projection.
  func response(_ decision: Decision, to card: Card, at now: Int64) -> Decision? {
    guard card.snapshot == self, preview(at: now)?.canRespond == true else { return nil }
    return decision
  }
}

#if DEBUG && canImport(SwiftUI)
import SwiftUI

/// Frozen Debug sample. Environment JSON cannot authenticate a ledger or transfer work.
public struct HandoffPreview: View {
  private struct Clock: Decodable { let now: Int64 }
  let projection: TeamHandoff?
  private let time: Int64?
  @State private var choice: TeamHandoff.Decision?
  #if os(macOS)
  @AccessibilityFocusState(for: .voiceOver) private var resultFocused: Bool
  #elseif os(iOS)
  @Environment(\.colorScheme) private var colorScheme
  #endif

  public init(json: String) {
    let data = Data(json.utf8)
    guard Self.hasUniqueKeys(data), Self.hasPacketFields(data) else {
      projection = nil
      time = nil
      return
    }
    projection = try? JSONDecoder().decode(TeamHandoff.self, from: data)
    time = try? JSONDecoder().decode(Clock.self, from: data).now
  }

  // The sample bypasses the Python projection. HandoffV1 requires a present
  // execution_id even when its value is null, and allows no extra fields.
  private static func hasPacketFields(_ data: Data) -> Bool {
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let packet = root["packet"] as? [String: Any],
      Set(packet.keys) == ["case_id", "epoch", "goal", "refs", "restrictions", "open_items", "execution_id"],
      let refs = packet["refs"] as? [[String: Any]]
    else { return false }
    return refs.allSatisfy { Set($0.keys) == ["case_id", "source_id", "revision", "digest", "expires_at"] }
  }

  // JSONDecoder collapses duplicates. Track member names per object before
  // decoding, including objects in arrays. Leave syntax and types to Foundation.
  private static func hasUniqueKeys(_ data: Data) -> Bool {
    var scopes = [Set<String>]()
    var i = data.startIndex
    while i < data.endIndex {
      let start = i
      let byte = data[i]
      i += 1
      switch byte {
      case UInt8(ascii: "{"): scopes.append([])
      case UInt8(ascii: "}"):
        guard scopes.popLast() != nil else { return false }
      case UInt8(ascii: "\""):
        while i < data.endIndex, data[i] != UInt8(ascii: "\"") {
          if data[i] == UInt8(ascii: "\\") { i += 1 }
          i += 1
        }
        guard i < data.endIndex else { return false }
        i += 1
        let end = i
        while i < data.endIndex, [9, 10, 13, 32].contains(data[i]) { i += 1 }
        if i < data.endIndex, data[i] == UInt8(ascii: ":") {
          guard !scopes.isEmpty,
            let key = try? JSONDecoder().decode(String.self, from: data[start..<end]),
            scopes[scopes.count - 1].insert(key).inserted
          else { return false }
        }
      default: break
      }
    }
    return scopes.isEmpty
  }

  private func result(_ message: LocalizedStringKey) -> some View {
    Text(message)
      #if os(macOS)
      .accessibilityFocused($resultFocused)
      #endif
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Label("Handoff · Sample data", systemImage: "person.2").font(.headline)
      if choice == .decline || projection?.state == .declined {
        result("Declined here. No transfer requested.")
      } else if let projection, let time, let card = projection.preview(at: time) {
        Text("Review for \(projection.recipient) · Case \(projection.packet.case_id)").font(.title3.bold())
        ForEach(projection.packet.refs, id: \.case_id) { ref in
          Text("Source \(ref.source_id) · Version \(ref.revision)")
        }
        Text("At offer time").font(.headline)
        Text("Review the proposed change. Is the scope correct?")
        if card.items.contains("await_independent_readback") { Text("Independent readback pending") }
        if card.items.contains("await_cost_settlement") { Text("Cost settlement pending") }
        Text("Sample ledger at time \(time)").font(.headline)
        if let work = card.work {
          Text("Execution \(work.id)")
          switch work.target {
          case .inFlight: Text("Independent readback pending")
          case .held: Text("Outcome unknown · on hold")
          case .confirmed: Text("Independent readback confirmed")
          case .absent: Text("No change confirmed")
          }
          Text("Cost · \(work.cost.rawValue)")
        } else {
          Text("No outstanding execution at offer time.")
        }
        Text("Source text, private notes, access and approvals stay behind. Never repeat a previous execution.")
        if !card.canRespond {
          Text("Simulated acceptance by \(projection.recipient). No authentication or transfer verified.").bold()
        } else if choice == .accept {
          result("Acceptance selected locally. No transfer until the ledger confirms.")
        } else {
          Button {
            choice = projection.response(.accept, to: card, at: time)
          } label: {
            Text("Accept in preview")
              #if os(iOS)
              .foregroundStyle(colorScheme == .dark
                ? Color(red: 0.60, green: 0.82, blue: 1)
                : Color(red: 0, green: 0.30, blue: 0.66))
              #endif
          }
          .accessibilityIdentifier("handoff-accept")
          Button(role: .destructive) {
            choice = projection.response(.decline, to: card, at: time)
          } label: {
            Text("Decline")
              #if os(iOS)
              .foregroundStyle(colorScheme == .dark
                ? Color(red: 1, green: 0.70, blue: 0.68)
                : Color(red: 0.66, green: 0.07, blue: 0.13))
              #endif
          }
          .accessibilityIdentifier("handoff-decline")
        }
      } else {
        Text("Handoff on hold. Check the recipient, term and current ledger.")
      }
    }
    .buttonStyle(.bordered)
    .fixedSize(horizontal: false, vertical: true)
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding()
    #if os(macOS)
    .onChange(of: choice) { _, decision in
      if decision != nil { resultFocused = true }
    }
    #endif
  }
}
#endif
