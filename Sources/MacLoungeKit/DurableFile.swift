import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// A small file that is written to storage, not only to memory, before `write` returns.
/// Visit records use it because `UserDefaults` may write to disk only after the app has moved on.
public struct DurableFile: Sendable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    /// A file in the app's Application Support folder, which survives app updates and restarts.
    public static func applicationSupport(_ name: String, folder: String? = nil) -> DurableFile {
        var base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        if let folder { base.appendPathComponent(folder, isDirectory: true) }
        return DurableFile(url: base.appendingPathComponent(name))
    }

    /// The saved bytes, or nil when nothing has been saved. Throws when the file exists but cannot be read.
    public func read() throws -> Data? {
        do {
            return try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    /// Replaces the file in one step: a restart sees either the earlier bytes or these, never a mix. With
    /// `permissions`, the new bytes have that mode before they take the file's place, so a failure leaves the earlier
    /// file as it was; without, the file gets the default mode for new files, as before.
    public func write(_ data: Data, permissions: Int? = nil) throws {
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let draft = folder.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString)")
        guard FileManager.default.createFile(atPath: draft.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: draft.path])
        }
        do {
            if let permissions {
                try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: draft.path)
            }
            let handle = try FileHandle(forWritingTo: draft)
            defer { try? handle.close() }
            try handle.write(contentsOf: data)
            // Flushes the bytes to storage before the draft takes the file's place.
            try handle.synchronize()
            guard rename(draft.path, url.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } catch {
            try? FileManager.default.removeItem(at: draft)
            throw error
        }
        Self.synchronizeFolder(folder)
    }

    /// Removes the file. Removing a file that does not exist succeeds.
    public func remove() throws {
        do {
            try FileManager.default.removeItem(at: url)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            return
        }
    }

    /// Records the rename itself, so the new name survives a power loss as well as a quit.
    private static func synchronizeFolder(_ folder: URL) {
        let descriptor = open(folder.path, O_RDONLY)
        guard descriptor >= 0 else { return }
        _ = fsync(descriptor)
        close(descriptor)
    }
}
