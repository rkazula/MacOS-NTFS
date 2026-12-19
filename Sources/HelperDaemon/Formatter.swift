import Foundation
import NTFSCore

/// MBR is understood by the widest range of devices but cannot describe more than 2 TB.
public func scheme(forDiskBytes n: UInt64) -> PartitionScheme {
    n <= 2_199_023_255_552 ? .mbr : .gpt
}

/// Turns a whole disk into a single NTFS partition. Everything on it is lost.
public struct Formatter {
    private let disks: DiskTool
    private let mkntfsPath: String
    private let forcedScheme: PartitionScheme?

    public init(disks: DiskTool, mkntfsPath: String, forcedScheme: PartitionScheme? = nil) {
        self.disks = disks
        self.mkntfsPath = mkntfsPath
        self.forcedScheme = forcedScheme
    }

    /// Returns the new partition, e.g. "disk4s1". `devicePath` is the whole disk's device node.
    public func format(wholeDisk: String, devicePath: String, label: String) throws -> String {
        let table = try forcedScheme ?? scheme(forDiskBytes: disks.sizeBytes(wholeDisk))
        try disks.unmountDisk(wholeDisk)
        let partition = try disks.partition(wholeDisk, scheme: table)
        let node = (devicePath as NSString).deletingLastPathComponent + "/" + partition
        do {
            // -Q: quick format, -c: 4 KiB clusters (the Windows default), -F: the device
            // is not a block device in the Linux sense mkntfs checks for.
            try runTool(mkntfsPath, ["-Q", "-F", "-c", "4096", "-L", label, node])
        } catch {
            throw VolumeError.io
        }
        return partition
    }
}
