import AppKit
import Carbon
import MacLoungeKit

@MainActor
final class AXCollector: ObservableObject {
  /// One line per app the user allowed: how the lounge reads it, or why it does not.
  @Published private(set) var statuses: [AXSupport.AppStatus] = []
  /// Why reading is stopped now, if it is.
  @Published private(set) var stopReason: String?
  /// Whether collection is on. Every callback checks it first, so one scheduled before the user turned collection
  /// off, or before a revoked permission turned it off, reads nothing and registers nothing.
  @Published private(set) var collecting = false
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
  private var clock = AXSupport.Clock(now: Date())

  private func detach() {
    if let observer {
      CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
    }
    observedWindow = nil
    observer = nil
    observedPID = nil
  }

  private func observeFrontmost() {
    guard collecting else { return }
    if reloadProfile() { refreshStatuses() }
    detach()
    clock.reset(Date())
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

  /// Whether the screen is locked now, from the session itself, so a collector started while locked knows it before
  /// any lock notification arrives.
  private static func screenLocked() -> Bool {
    guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
    return (session["CGSSessionScreenIsLocked"] as? Bool) ?? ((session["CGSSessionScreenIsLocked"] as? Int) ?? 0 != 0)
  }

  /// Reads the allowed apps from the profile again. An app taken off the list, or a profile that is gone or empty,
  /// stops every read of it at once, including the observer already registered for it.
  @discardableResult
  private func reloadProfile() -> Bool {
    let profile =
      (try? String(contentsOf: BridgeClient.home.appending(path: "AGENTS.md"), encoding: .utf8))
      ?? ""
    let now = AXSupport.allowed(profile: profile)
    guard now != names else { return false }
    names = now
    if collecting {
      apps = Set(names.compactMap { AXSupport.known[$0] })
      if let pid = observedPID,
        NSWorkspace.shared.runningApplications.first(where: { $0.processIdentifier == pid })?.bundleIdentifier
          .map({ !apps.contains($0) }) ?? true
      {
        detach()
      }
    }
    return true
  }

  func refreshStatuses() {
    // The apps the profile allows show before collection is turned on, so the user sees what it would read.
    reloadProfile()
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
    watch.check(
      trusted: AXIsProcessTrusted(), locked: locked || Self.screenLocked(), secureInput: IsSecureEventInputEnabled())
    if stopReason != watch.reason { stopReason = watch.reason }
    if watch.stops.contains(.revoked), collecting { stopReading() }
    // Time while reading is not allowed is never counted as time on a page.
    if !watch.reads { clock.block(Date()) }
    return watch.reads
  }

  private func windowChanged() {
    guard collecting else { return }
    // The settings list follows the profile too.
    if reloadProfile() { refreshStatuses() }
    guard allowedToRead(), let observer, let pid = observedPID,
      let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier == pid,
      front.bundleIdentifier.map(apps.contains) ?? false
    else { return }
    clock.reset(Date())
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
    collecting = false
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
    refreshStatuses()
    guard enabled else { return }
    collecting = true
    guard allowedToRead() || !watch.stops.contains(.revoked) else { return }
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
    guard collecting else { return }
    // The settings list follows the profile too.
    if reloadProfile() { refreshStatuses() }
    guard allowedToRead(), let app = NSWorkspace.shared.frontmostApplication,
      let bundle = app.bundleIdentifier
    else { return }
    if apps.contains(bundle), observedPID != app.processIdentifier { observeFrontmost() }
    let elapsed = clock.tick(Date(), reads: true)
    guard elapsed > 0 else { return }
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
