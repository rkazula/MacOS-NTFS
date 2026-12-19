import Foundation
import NTFSCore

public struct Formatter {
    public init(disks: DiskTool, mkntfsPath: String) {}
    public func format(wholeDisk: String, devicePath: String, label: String) throws -> String { throw VolumeError.invalid }
}
