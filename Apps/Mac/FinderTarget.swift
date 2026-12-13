import AppKit
import ApplicationServices
import Carbon
import CoreGraphics
import MacLoungeHost

/// Finds the row of the file Finder has selected, in AppKit screen coordinates.
enum FinderTarget {
    // Finder retains the selected file when another app covers its window.
    @MainActor static var frontmostPID: pid_t? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.bundleIdentifier == "com.apple.finder", app.processIdentifier > 0 else { return nil }
        return app.processIdentifier
    }

    /// Reads the selected item that is `file` itself through the accessibility API when MacLounge may use it,
    /// without asking. Without that permission, or when no such row is visible, there is no target: the visit
    /// for the file is not drawn rather than touching the window somewhere else.
    ///
    /// Accessibility calls wait on Finder for up to half a second each, so this runs off the main thread;
    /// `screenHeight` is the main display's height, read on the main thread.
    nonisolated private static func find(file: URL, screenHeight: CGFloat, pid: pid_t) -> FinderPointing? {
        guard AXIsProcessTrusted(), let item = selectedItem(named: file, of: pid) else {
            return nil
        }
        return FinderPointing(selectedRow: appKitRect(item.row, screenHeight: screenHeight),
                              window: appKitRect(item.window, screenHeight: screenHeight), readAt: item.readAt)
    }

    /// Looks for the row without holding up the main thread.
    @MainActor static func locate(file: URL) async -> FinderPointing? {
        let height = NSScreen.screens.first?.frame.height ?? 0
        guard !Task.isCancelled, let pid = frontmostPID else { return nil }
        let search = Task.detached(priority: .userInitiated) {
            find(file: file, screenHeight: height, pid: pid)
        }
        let target = await withTaskCancellationHandler {
            await search.value
        } onCancel: {
            search.cancel()
        }
        guard !Task.isCancelled, frontmostPID == pid, let target, ContinuousClock.now < target.recheckAt,
              NSScreen.screens.first?.frame.height == height else { return nil }
        return target
    }

    /// The selected row or icon of `file` inside the focused Finder window, in screen coordinates from the top.
    /// The sidebar and the parent columns of a column view also have selections, and another tab can show a
    /// file with the same name, so a selection counts only when it is inside the window and Finder gives the
    /// file's own URL for it (`AXURL` on the item or on its name field). A selection without a URL is not used.
    private static func selectedItem(named file: URL, of pid: pid_t)
        -> (row: CGRect, window: CGRect, readAt: ContinuousClock.Instant)? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        guard let window: AXUIElement = value(app, kAXFocusedWindowAttribute), let bounds = frame(of: window) else {
            return nil
        }
        // Finder focuses the active AXList in column view or the AXOutline in list view.
        // Check it before traversing the sidebar and all parent columns. Focus alone
        // never identifies the file, and the usual window search still handles other views.
        var queue: [AXUIElement] = []
        if let focus: AXUIElement = value(app, kAXFocusedUIElementAttribute),
           let owner: AXUIElement = value(focus, kAXWindowAttribute), CFEqual(owner, window) {
            queue.append(focus)
        }
        let windowIndex = queue.count
        queue.append(window)
        var index = 0
        while !Task.isCancelled, index < queue.count, index < windowIndex + 800 {
            let element = queue[index]
            defer { index += 1 }
            for attribute in [kAXSelectedRowsAttribute, kAXSelectedChildrenAttribute] {
                guard let selected: [AXUIElement] = value(element, attribute), selected.count == 1 else { continue }
                for item in selected {
                    guard !Task.isCancelled else { return nil }
                    let start = ProcessInfo.processInfo.systemUptime
                    guard let rect = frame(of: item), bounds.contains(CGPoint(x: rect.midX, y: rect.midY)),
                          shows(file, in: item) else { continue }
                    // Only ask about a matching single AX item, then check the row again after the reply.
                    guard confirmsSelection(file, pid: pid) else { return nil }
                    // Resolving the URL can take several AX calls. The same window can
                    // still be focused after scrolling, sorting or changing the selection.
                    guard let current: AXUIElement = value(app, kAXFocusedWindowAttribute),
                          CFEqual(window, current), frame(of: current) == bounds else { return nil }
                    let readAt = ContinuousClock.now
                    guard let latest: [AXUIElement] = value(element, attribute),
                          FinderPointing.selectionIsCurrent(
                              original: rect, current: frame(of: item),
                              isSelected: latest.first.map { CFEqual($0, item) } == true,
                              selectionCount: latest.count,
                              elapsed: ProcessInfo.processInfo.systemUptime - start
                          ) else { return nil }
                    return (rect.intersection(bounds), bounds, readAt)
                }
            }
            // Only expand nodes reached from the window, not the focus shortcut.
            if index >= windowIndex, let children: [AXUIElement] = value(element, kAXChildrenAttribute) {
                queue.append(contentsOf: children)
            }
        }
        return nil
    }

    /// Read Finder's selection and the selected item's URL directly on the lookup task.
    /// Starting osascript on every frame check could exhaust the row's lifetime under load.
    /// A denied, ambiguous or late reply ends the visit. Never prompt during a recheck.
    private static func confirmsSelection(_ file: URL, pid: pid_t) -> Bool {
        typealias Descriptor = NSAppleEventDescriptor
        func read(_ property: OSType, of container: Descriptor) -> Descriptor? {
            guard !Task.isCancelled else { return nil }
            let record = Descriptor.record()
            record.setDescriptor(Descriptor(typeCode: UInt32(typeProperty)), forKeyword: UInt32(keyAEDesiredClass))
            record.setDescriptor(Descriptor(enumCode: UInt32(formPropertyID)), forKeyword: UInt32(keyAEKeyForm))
            record.setDescriptor(Descriptor(typeCode: property), forKeyword: UInt32(keyAEKeyData))
            record.setDescriptor(container, forKeyword: UInt32(keyAEContainer))
            guard let object = record.coerce(toDescriptorType: UInt32(typeObjectSpecifier)) else { return nil }
            let event = Descriptor(eventClass: UInt32(kAECoreSuite), eventID: UInt32(kAEGetData),
                                   targetDescriptor: Descriptor(processIdentifier: pid),
                                   returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
            event.setParam(object, forKeyword: UInt32(keyDirectObject))
            guard let reply = try? event.sendEvent(options: [.waitForReply, .neverInteract],
                                                   timeout: FinderPointing.recheckInterval / 2),
                  reply.paramDescriptor(forKeyword: UInt32(keyErrorNumber)) == nil else { return nil }
            return reply.paramDescriptor(forKeyword: UInt32(keyDirectObject))
        }
        guard let selection = read(UInt32(pSelection), of: .null()),
              selection.descriptorType == typeAEList, selection.numberOfItems == 1,
              let item = selection.atIndex(1), item.descriptorType == typeObjectSpecifier,
              let text = read(UInt32(pURL), of: item)?.stringValue,
              let url = URL(string: text), !Task.isCancelled else { return false }
        return FinderPointing.matchesFile(url, expected: file)
    }

    /// Whether the element or one of its first few descendants carries the file's URL. In icon view the name
    /// field inside the selected group has it; list and column rows keep it in their cells.
    private static func shows(_ file: URL, in element: AXUIElement, depth: Int = 0) -> Bool {
        guard !Task.isCancelled else { return false }
        if let url: URL = value(element, kAXURLAttribute) {
            return FinderPointing.matchesFile(url, expected: file)
        }
        guard depth < 4, let children: [AXUIElement] = value(element, kAXChildrenAttribute) else { return false }
        return children.prefix(16).contains { shows(file, in: $0, depth: depth + 1) }
    }

    private static func value<T>(_ element: AXUIElement, _ attribute: String) -> T? {
        guard !Task.isCancelled else { return nil }
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &result) == .success else { return nil }
        return result as? T
    }

    private static func frame(of element: AXUIElement) -> CGRect? {
        guard let position: AXValue = value(element, kAXPositionAttribute),
              let size: AXValue = value(element, kAXSizeAttribute) else { return nil }
        var origin = CGPoint.zero
        var extent = CGSize.zero
        guard AXValueGetValue(position, .cgPoint, &origin), AXValueGetValue(size, .cgSize, &extent),
              extent.width > 0, extent.height > 0 else { return nil }
        return CGRect(origin: origin, size: extent)
    }

    /// Quartz window and accessibility coordinates start at the top of the main display; AppKit's at the bottom.
    private static func appKitRect(_ rect: CGRect, screenHeight height: CGFloat) -> NSRect {
        NSRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height)
    }
}
