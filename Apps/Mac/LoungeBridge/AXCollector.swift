import AppKit
import MacLoungeKit

@MainActor
final class AXCollector {
  private var timer: Timer?
  private var collector = LoungeAXCollector()
  private var apps = Set<String>()
  private var activation: NSObjectProtocol?
  private var observer: AXObserver?
  private var observedWindow: AXUIElement?
  private var observedPID: pid_t?
  private var lastTick = Date()

  private func detach() {
    if let observer {
      CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }
    observedWindow = nil
    observer = nil
    observedPID = nil
  }

  private func observeFrontmost() {
    detach()
    lastTick = Date()
    guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication,
      let bundle = app.bundleIdentifier, apps.contains(bundle) else { return }
    let pid = app.processIdentifier
    let item = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(item, 0.1)
    if ["com.google.Chrome", "company.thebrowser.Browser"].contains(bundle) {
      AXUIElementSetAttributeValue(item, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }
    observedPID = pid
    var newObserver: AXObserver?
    let status = AXObserverCreate(pid, { _, _, _, _ in
      // Run loop notifications never carry window content into the bridge.
      Task { @MainActor in BridgeClient.shared.collector.windowChanged() }
    }, &newObserver)
    guard status == .success, let newObserver else { return }
    observer = newObserver
    AXObserverAddNotification(newObserver, item, kAXFocusedWindowChangedNotification as CFString, nil)
    CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(newObserver), .commonModes)
    windowChanged()
  }

  private func windowChanged() {
    guard AXIsProcessTrusted(), let observer, let pid = observedPID,
      NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
    lastTick = Date()
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, 0.1)
    guard let value = get(app, "AXFocusedWindow"), CFGetTypeID(value) == AXUIElementGetTypeID() else { return }
    let window = value as! AXUIElement
    if let old = observedWindow {
      if CFEqual(old, window) { return }
      AXObserverRemoveNotification(observer, old, kAXTitleChangedNotification as CFString)
    }
    observedWindow = window
    AXObserverAddNotification(observer, window, kAXTitleChangedNotification as CFString, nil)
  }
  func enable(_ enabled: Bool) {
    if let activation { NSWorkspace.shared.notificationCenter.removeObserver(activation) }
    activation = nil
    detach()
    timer?.invalidate()
    timer = nil
    collector = LoungeAXCollector()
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
    activation = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
    ) { [weak self] _ in Task { @MainActor in self?.observeFrontmost() } }
    observeFrontmost()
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
    if apps.contains(bundle), observedPID != app.processIdentifier { observeFrontmost() }
    let now = Date()
    let delta = now.timeIntervalSince(lastTick)
    guard delta >= 1 else { return }
    let elapsed = min(2, Int(delta))
    // Keep fractional timer drift without counting a sleep interval as activity.
    lastTick = delta > 3 ? now : lastTick.addingTimeInterval(Double(elapsed))
    let name = app.localizedName ?? bundle
    func send(_ kind: String, _ title: String, _ url: String?, _ payload: [String: Any]) {
      var event: [String: Any] = [
        "source": "mac_ax", "kind": kind, "subject": title,
        "payload": payload.merging([
          "dropped": ["apps": collector.dwell.droppedApps, "fields": collector.dwell.droppedFields]
        ]) { a, _ in a },
      ]
      event["url"] = url
      BridgeClient.shared.send("event", event)
    }
    var window: AXUIElement?
    let page = collector.sample(app: name, allowed: apps.contains(bundle), seconds: elapsed) {
      let item = AXUIElementCreateApplication(app.processIdentifier)
      AXUIElementSetMessagingTimeout(item, 0.1)
      guard let value = get(item, "AXFocusedWindow"),
        CFGetTypeID(value) == AXUIElementGetTypeID(),
        let focus = get(item, "AXFocusedUIElement"),
        CFGetTypeID(focus) == AXUIElementGetTypeID()
      else { return true }
      window = (value as! AXUIElement)
      return get(focus as! AXUIElement, "AXSubrole") as? String == "AXSecureTextField"
    } readPage: {
      guard let window else { return ("", nil) }
      return (get(window, "AXTitle") as? String ?? name, address(window))
    }
    if let totals = collector.takeSummary() {
      send(
        "focus_summary", ISO8601DateFormatter().string(from: Date()), nil,
        ["items": totals.map { ["app": $0.key, "seconds": $0.value] as [String: Any] }])
    }
    if let page {
      send("page_dwell", page.title, page.url, ["seconds": page.seconds, "app": name])
    }
  }
}
