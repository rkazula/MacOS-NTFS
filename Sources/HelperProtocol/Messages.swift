import Foundation

/// Where the privileged helper listens.
public let helperSocketPath = "/var/run/ntfsmanager.sock"

public enum Op: String, Codable, Sendable {
    case hello, info, list, mkdir, rename, remove, upload, download, cancel, format, eject, repair
}

/// One request from the app. `upload` and `download` must carry a file descriptor:
/// the app opens the Mac-side file itself, so the helper never touches Mac paths.
public struct Request: Codable, Equatable, Sendable {
    public var id: Int
    public var op: Op
    /// Partition such as "disk4s1"; for `format`, the whole disk ("disk4").
    public var device: String?
    public var path: String?
    public var newPath: String?
    public var size: UInt64?
    public var replace: Bool?
    public var label: String?
    /// For `upload`: the source file's modification time (seconds since 1970).
    public var modified: Double?
    /// For `cancel`: the id of the request to stop.
    public var targetId: Int?

    public init(id: Int, op: Op, device: String? = nil, path: String? = nil) {
        self.id = id
        self.op = op
        self.device = device
        self.path = path
    }
}

public enum ErrorCode: String, Codable, Sendable {
    case notAllowed, hibernated, busy, notFound, exists, invalidName, noSpace, notEmpty,
         deviceGone, cancelled, io, badRequest, unclean
}

public struct VolumeInfoDTO: Codable, Equatable, Sendable {
    public var label: String
    public var totalBytes: UInt64
    public var freeBytes: UInt64

    public init(label: String, totalBytes: UInt64, freeBytes: UInt64) {
        self.label = label
        self.totalBytes = totalBytes
        self.freeBytes = freeBytes
    }
}

public struct EntryDTO: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var name: String
    public var isDirectory: Bool
    public var size: UInt64
    /// Seconds since 1970.
    public var modified: Double
    public var id: String { name }

    public init(name: String, isDirectory: Bool, size: UInt64, modified: Double) {
        self.name = name
        self.isDirectory = isDirectory
        self.size = size
        self.modified = modified
    }
}

/// A reply. `ok == nil` marks a progress update; the final reply has `ok` set.
public struct Response: Codable, Equatable, Sendable {
    public var id: Int
    public var ok: Bool?
    public var error: ErrorCode?
    public var message: String?
    public var progressBytes: UInt64?
    public var buildId: String?
    public var info: VolumeInfoDTO?
    public var entries: [EntryDTO]?
    /// For `format`: the new partition, e.g. "disk4s1".
    public var device: String?

    public init(id: Int, ok: Bool? = nil, error: ErrorCode? = nil, message: String? = nil) {
        self.id = id
        self.ok = ok
        self.error = error
        self.message = message
    }
}
