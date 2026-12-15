import Foundation

/// Which apps the user allowed the lounge to read, and how far each one lets it read.
public enum AXSupport {
  /// Apps the lounge knows how to read, by the name the user writes in AGENTS.md.
  public static let known: [String: String] = [
    "Safari": "com.apple.Safari", "Google Chrome": "com.google.Chrome",
    "Arc": "company.thebrowser.Browser", "Mail": "com.apple.mail", "Calendar": "com.apple.iCal",
    "Xcode": "com.apple.dt.Xcode", "Visual Studio Code": "com.microsoft.VSCode",
    "Cursor": "com.todesktop.230313mzl4w4u92",
  ]
  /// Chromium apps expose their page only after this attribute is set.
  public static let manual: Set<String> = ["com.google.Chrome", "company.thebrowser.Browser"]

  /// The names listed under "# 허용 앱" in AGENTS.md, in order, known or not.
  public static func allowed(profile: String) -> [String] {
    let list = profile.components(separatedBy: "# 허용 앱").dropFirst().first?.split(separator: "#").first ?? ""
    var seen = Set<String>()
    return list.split(whereSeparator: { $0 == "," || $0 == "\n" })
      .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "- \t")) }
      .filter { !$0.isEmpty && seen.insert($0).inserted }
  }

  /// What one look at an app's accessibility gave.
  public struct Probe: Equatable, Sendable {
    /// The app accepted a window-change observer.
    public var notifies: Bool
    /// Its focused window could be read.
    public var window: Bool
    public init(notifies: Bool, window: Bool) {
      self.notifies = notifies
      self.window = window
    }
  }

  public enum Reach: Equatable, Sendable {
    /// Window changes arrive as notifications; samples count time only.
    case notifications
    /// No notifications: the lounge samples every 2 seconds, only while the app is in front.
    case sampling
    /// Nothing could be read.
    case unreadable
  }

  public static func reach(_ probe: Probe) -> Reach {
    if !probe.window { return .unreadable }
    return probe.notifies ? .notifications : .sampling
  }

  public struct AppStatus: Equatable, Sendable, Identifiable {
    public var id: String { name }
    public let name: String
    public let summary: String
    /// Why the lounge does not see the app, when it does not. Empty when it reads as expected.
    public let reason: String
  }

  /// One line per app the user allowed, for the settings: what the lounge reads there, or why it does not.
  public static func status(name: String, running: Bool, probe: Probe?) -> AppStatus {
    guard let bundle = known[name] else {
      return AppStatus(name: name, summary: "지원하지 않음", reason: "라운지가 읽는 방법을 모르는 앱 이름이에요. 지원 앱: \(known.keys.sorted().joined(separator: ", "))")
    }
    guard let probe else {
      return AppStatus(
        name: name, summary: "아직 확인 전",
        reason: running ? "이 앱을 앞으로 가져오면 읽을 수 있는지 확인해요." : "실행 중이 아니라 아직 확인하지 못했어요.")
    }
    switch reach(probe) {
    case .notifications:
      return AppStatus(name: name, summary: "창 변경 알림으로 읽음", reason: "")
    case .sampling:
      return AppStatus(name: name, summary: "앞에 있을 때 2초마다 읽음", reason: "창 변경 알림을 보내지 않는 앱이에요.")
    case .unreadable:
      let why =
        manual.contains(bundle)
        ? "브라우저가 페이지 정보를 열지 않았어요. 브라우저를 다시 앞으로 가져오면 다시 시도해요."
        : "앱이 창 정보를 알려 주지 않아요."
      return AppStatus(name: name, summary: "읽지 못함", reason: why)
    }
  }

  /// Why reading stops now. The order is the order the settings name them.
  public enum Stop: String, CaseIterable, Sendable {
    case revoked, locked, secureInput

    public var reason: String {
      switch self {
      case .revoked: "손쉬운 사용 권한이 해제되어 수집을 껐어요. 권한을 허용한 뒤 수집을 다시 켜세요."
      case .locked: "화면이 잠겨 있어 읽지 않아요."
      case .secureInput: "암호 같은 보안 입력 중이라 읽지 않아요."
      }
    }
  }

  /// Whether the next read may happen. A revoked permission stays revoked until the user turns collection on again,
  /// even when the permission comes back on its own.
  public struct Watch: Equatable, Sendable {
    public private(set) var stops: Set<Stop> = []
    public init() {}

    public var reads: Bool { stops.isEmpty }
    public var reason: String? { Stop.allCases.first { stops.contains($0) }?.reason }

    /// The checks made just before a read.
    public mutating func check(trusted: Bool, locked: Bool, secureInput: Bool) {
      if !trusted { stops.insert(.revoked) }
      if locked { stops.insert(.locked) } else { stops.remove(.locked) }
      if secureInput { stops.insert(.secureInput) } else { stops.remove(.secureInput) }
    }
  }

  /// Seconds of reading to count at each sample. Time while reading is not allowed, and any gap longer than the
  /// sampling timer, count as nothing; samples closer than a second count later.
  public struct Clock: Equatable, Sendable {
    private var last: Date
    private var blocked = false
    public init(now: Date) { last = now }

    /// Starts over from now, as when reading begins.
    public mutating func reset(_ now: Date) {
      last = now
      blocked = false
    }

    /// Reading is not allowed now. The first allowed sample after this counts nothing, however long the timer
    /// waited, since part of that wait was not allowed.
    public mutating func block(_ now: Date) {
      last = now
      blocked = true
    }

    public mutating func tick(_ now: Date, reads: Bool) -> Int {
      let delta = now.timeIntervalSince(last)
      guard reads else {
        block(now)
        return 0
      }
      guard !blocked, delta <= 3 else {
        blocked = false
        last = now
        return 0
      }
      guard delta >= 1 else { return 0 }
      let counted = min(2, Int(delta))
      last = last.addingTimeInterval(Double(counted))  // Keeps fractional drift for the next sample.
      return counted
    }
  }
}
