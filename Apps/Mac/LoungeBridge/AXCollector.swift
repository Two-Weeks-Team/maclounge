import AppKit
import Carbon
import MacLoungeKit

@MainActor
final class AXCollector: ObservableObject {
  /// One line per app the user allowed: how the lounge reads it, or why it does not.
  @Published private(set) var statuses: [AXSupport.AppStatus] = []
  /// Why reading is stopped now, if it is.
  @Published private(set) var stopReason: String?
  /// The screen is locked. Set by the lounge from the system's lock notifications.
  var locked = false
  private var watch = AXSupport.Watch()
  private var names: [String] = []
  private var probes: [String: AXSupport.Probe] = [:]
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
    guard allowedToRead(), let app = NSWorkspace.shared.frontmostApplication,
      let bundle = app.bundleIdentifier, apps.contains(bundle) else { return }
    let pid = app.processIdentifier
    let item = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(item, 0.1)
    if AXSupport.manual.contains(bundle) {
      AXUIElementSetAttributeValue(item, "AXManualAccessibility" as CFString, kCFBooleanTrue)
    }
    observedPID = pid
    var newObserver: AXObserver?
    let status = AXObserverCreate(pid, { _, _, _, _ in
      // Run loop notifications never carry window content into the bridge.
      Task { @MainActor in BridgeClient.shared.collector.windowChanged() }
    }, &newObserver)
    let window = get(item, "AXFocusedWindow") != nil
    guard status == .success, let newObserver else {
      record(bundle, AXSupport.Probe(notifies: false, window: window))
      return
    }
    observer = newObserver
    let added = AXObserverAddNotification(newObserver, item, kAXFocusedWindowChangedNotification as CFString, nil)
    CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(newObserver), .commonModes)
    record(bundle, AXSupport.Probe(notifies: added == .success, window: window))
    windowChanged()
  }

  /// What one look at an app gave, for the settings.
  private func record(_ bundle: String, _ probe: AXSupport.Probe) {
    probes[bundle] = probe
    refreshStatuses()
  }

  func refreshStatuses() {
    let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
    statuses = names.map { name in
      let bundle = AXSupport.known[name]
      return AXSupport.status(
        name: name, running: bundle.map(running.contains) ?? false, probe: bundle.flatMap { probes[$0] })
    }
  }

  /// Checks made before every read: the permission, the lock and secure input. A revoked permission turns
  /// collection off until the user turns it on again.
  private func allowedToRead() -> Bool {
    watch.check(trusted: AXIsProcessTrusted(), locked: locked, secureInput: IsSecureEventInputEnabled())
    if stopReason != watch.reason { stopReason = watch.reason }
    if watch.stops.contains(.revoked), timer != nil { stopReading() }
    return watch.reads
  }

  private func windowChanged() {
    guard allowedToRead(), let observer, let pid = observedPID,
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
  private func stopReading() {
    if let activation { NSWorkspace.shared.notificationCenter.removeObserver(activation) }
    activation = nil
    detach()
    timer?.invalidate()
    timer = nil
    collector = LoungeAXCollector()
  }

  /// Turning collection on is the user's choice again: an earlier revoked permission no longer holds it off.
  func enable(_ enabled: Bool) {
    stopReading()
    watch = AXSupport.Watch()
    let profile =
      (try? String(contentsOf: BridgeClient.home.appending(path: "AGENTS.md"), encoding: .utf8))
      ?? ""
    names = AXSupport.allowed(profile: profile)
    refreshStatuses()
    guard enabled, allowedToRead() || !watch.stops.contains(.revoked) else { return }
    apps = Set(names.compactMap { AXSupport.known[$0] })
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
    guard allowedToRead(), let app = NSWorkspace.shared.frontmostApplication,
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
