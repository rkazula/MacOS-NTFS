import Foundation
import NTFSCore

public enum PartitionScheme: String, Sendable { case mbr = "MBR", gpt = "GPT" }

/// The disk management the helper needs from the system.
public protocol DiskTool: Sendable {
    /// Unmounts one volume if mounted. Throws `VolumeError.busy` when files are open on it.
    func unmount(_ device: String) throws
    func eject(_ wholeDisk: String) throws
    func unmountDisk(_ wholeDisk: String) throws
    /// Repartitions the disk with a single partition; returns it (e.g. "disk4s1"), unmounted.
    func partition(_ wholeDisk: String, scheme: PartitionScheme) throws -> String
    func sizeBytes(_ wholeDisk: String) throws -> UInt64
}

struct ToolFailure: Error { let output: String }

@discardableResult
func runTool(_ tool: String, _ args: [String]) throws -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: tool)
    p.arguments = args
    let out = Pipe()
    p.standardOutput = out
    p.standardError = out
    try p.run()
    let data = out.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    let text = String(decoding: data, as: UTF8.self)
    guard p.terminationStatus == 0 else { throw ToolFailure(output: text) }
    return text
}

/// `DiskTool` on top of /usr/sbin/diskutil.
public struct DiskUtil: DiskTool {
    static let diskutil = "/usr/sbin/diskutil"
    public init() {}

    func info(_ device: String) throws -> [String: Any] {
        let out = try runTool(Self.diskutil, ["info", "-plist", device])
        return (try PropertyListSerialization.propertyList(from: Data(out.utf8), format: nil) as? [String: Any]) ?? [:]
    }

    public func unmount(_ device: String) throws {
        guard let mount = try? info(device)["MountPoint"] as? String, !mount.isEmpty else { return }
        do { try runTool(Self.diskutil, ["unmount", device]) } catch { throw VolumeError.busy }
    }

    public func unmountDisk(_ wholeDisk: String) throws {
        do { try runTool(Self.diskutil, ["unmountDisk", wholeDisk]) } catch { throw VolumeError.busy }
    }

    public func eject(_ wholeDisk: String) throws {
        do { try runTool(Self.diskutil, ["eject", wholeDisk]) } catch { throw VolumeError.busy }
    }

    public func sizeBytes(_ wholeDisk: String) throws -> UInt64 {
        guard let n = try info(wholeDisk)["TotalSize"] as? NSNumber ?? info(wholeDisk)["Size"] as? NSNumber else {
            throw VolumeError.deviceGone
        }
        return n.uint64Value
    }

    public func partition(_ wholeDisk: String, scheme: PartitionScheme) throws -> String {
        // ExFAT shares its partition type with NTFS (0x07 in MBR, Microsoft Basic Data
        // in GPT), so the table diskutil writes is already correct for NTFS.
        do {
            try runTool(Self.diskutil, ["partitionDisk", wholeDisk, "1", scheme.rawValue, "ExFAT", "NTFSTMP", "R"])
        } catch { throw VolumeError.io }
        let out = try runTool(Self.diskutil, ["list", "-plist", wholeDisk])
        let plist = try PropertyListSerialization.propertyList(from: Data(out.utf8), format: nil) as? [String: Any]
        let disks = plist?["AllDisksAndPartitions"] as? [[String: Any]] ?? []
        let parts = disks.first?["Partitions"] as? [[String: Any]] ?? []
        // The data partition is the largest one (GPT also carries a small EFI partition).
        let best = parts.max { ($0["Size"] as? NSNumber)?.uint64Value ?? 0 < ($1["Size"] as? NSNumber)?.uint64Value ?? 0 }
        guard let id = best?["DeviceIdentifier"] as? String else { throw VolumeError.io }
        try unmount(id)
        return id
    }
}
