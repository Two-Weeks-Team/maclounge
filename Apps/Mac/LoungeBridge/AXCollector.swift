import AppKit
import MacLoungeKit

@MainActor
final class AXCollector {
  private var timer: Timer?
  private var dwell = DwellCollector()
  private var totals = [String: Int]()
  private var ticks = 0
  private var apps = Set<String>()
  func enable(_ enabled: Bool) {
    timer?.invalidate()
    timer = nil
    guard enabled, AXIsProcessTrusted() else { return }
    let map = [
      "Safari": "com.apple.Safari", "Google Chrome": "com.google.Chrome",
      "Arc": "company.thebrowser.Browser", "Mail": "com.apple.mail", "Calendar": "com.apple.iCal",
      "Xcode": "com.apple.dt.Xcode", "Visual Studio Code": "com.microsoft.VSCode",
      "Cursor": "com.todesktop.230313mzl4w4u92",
    ]
    let profile =
      (try? String(contentsOf: BridgeClient.home.appending(path: "AGENTS.md"), encoding: .utf8))
      ?? ""
    let list =
      profile.components(separatedBy: "# 허용 앱").dropFirst().first?.split(separator: "#").first ?? ""
    apps = Set(
      list.split(separator: ",").compactMap {
        map[$0.trimmingCharacters(in: CharacterSet(charactersIn: "- \n"))]
      })
    timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
      Task { @MainActor in self?.sample() }
    }
  }
  private func get(_ item: AXUIElement, _ key: String) -> AnyObject? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(item, key as CFString, &value) == .success else {
      return nil
    }
    return value
  }
  private func address(_ window: AXUIElement) -> String? {
    var stack = [window]
    for _ in 0..<120 {
      guard let item = stack.popLast() else { break }
      if get(item, "AXSubrole") as? String == "AXSecureTextField" { continue }
      if get(item, "AXRole") as? String == "AXWebArea", let url = get(item, "AXURL") as? URL {
        return url.absoluteString
      }
      if let children = get(item, "AXChildren") as? [AXUIElement] {
        stack.append(contentsOf: children.prefix(40))
      }
    }
    return nil
  }
  private func sample() {
    guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication,
      let bundle = app.bundleIdentifier
    else { return }
    let name = app.localizedName ?? bundle
    ticks += 2
    totals[name, default: 0] += 2
    func send(_ kind: String, _ title: String, _ url: String?, _ payload: [String: Any]) {
      var event: [String: Any] = [
        "source": "mac_ax", "kind": kind, "subject": title,
        "payload": payload.merging([
          "dropped": ["apps": dwell.droppedApps, "fields": dwell.droppedFields]
        ]) { a, _ in a },
      ]
      event["url"] = url
      BridgeClient.shared.send("event", event)
    }
    if ticks >= 600 {
      send(
        "focus_summary", ISO8601DateFormatter().string(from: Date()), nil,
        ["items": totals.map { ["app": $0.key, "seconds": $0.value] as [String: Any] }])
      ticks = 0
      totals.removeAll()
    }
    guard apps.contains(bundle) else {
      _ = dwell.observe(app: name, allowed: false, secure: false, title: "", url: nil, seconds: 2)
      return
    }
    let item = AXUIElementCreateApplication(app.processIdentifier)
    AXUIElementSetMessagingTimeout(item, 0.1)
    if ["com.google.Chrome", "company.thebrowser.Browser"].contains(bundle) {
      AXUIElementSetAttributeValue(item, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }
    guard let value = get(item, "AXFocusedWindow"), CFGetTypeID(value) == AXUIElementGetTypeID()
    else { return }
    let window = value as! AXUIElement
    if let focus = get(item, "AXFocusedUIElement"), CFGetTypeID(focus) == AXUIElementGetTypeID(),
      get(focus as! AXUIElement, "AXSubrole") as? String == "AXSecureTextField"
    {
      _ = dwell.observe(app: name, allowed: true, secure: true, title: "", url: nil, seconds: 2)
      return
    }
    let title = get(window, "AXTitle") as? String ?? name
    if let page = dwell.observe(
      app: name, allowed: true, secure: false, title: title, url: address(window), seconds: 2)
    {
      send("page_dwell", page.title, page.url, ["seconds": page.seconds, "app": name])
    }
  }
}
