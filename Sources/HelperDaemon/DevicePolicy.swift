import DiskArbitration
import Foundation

/// Decides which devices the helper may touch. Consulted on every request.
public protocol DevicePolicy: Sendable {
    /// The path to open for `device` (e.g. "disk4s1"), or nil to refuse.
    func resolve(_ device: String) -> String?
}

public struct DiskFacts: Equatable, Sendable {
    public var isInternal: Bool
    public var isWhole: Bool
    public var isVirtual: Bool
    public var isBootOrSystem: Bool

    public init(isInternal: Bool, isWhole: Bool, isVirtual: Bool, isBootOrSystem: Bool) {
        self.isInternal = isInternal
        self.isWhole = isWhole
        self.isVirtual = isVirtual
        self.isBootOrSystem = isBootOrSystem
    }
}

/// Only physical external media. Many USB sticks report as non-removable, so
/// removability is deliberately not part of the rule.
public func isAllowed(_ f: DiskFacts) -> Bool {
    !f.isInternal && !f.isVirtual && !f.isBootOrSystem
}

/// "disk4s1" -> "disk4". Names that do not look like a partition are returned unchanged.
public func wholeDisk(of device: String) -> String {
    guard let r = device.range(of: #"^disk\d+"#, options: .regularExpression) else { return device }
    return String(device[r])
}

func isDiskName(_ s: String) -> Bool {
    s.range(of: #"^disk\d+(s\d+)?$"#, options: .regularExpression) != nil
}

/// What DiskArbitration reports about a disk, or nil if it does not exist.
public func diskFacts(_ device: String) -> DiskFacts? {
    guard isDiskName(device), let session = DASessionCreate(kCFAllocatorDefault),
          let disk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, device),
          let desc = DADiskCopyDescription(disk) as? [String: Any] else { return nil }
    let proto = desc[kDADiskDescriptionDeviceProtocolKey as String] as? String ?? ""
    // A missing "internal" flag is treated as internal: refuse when unsure.
    let isInternal = desc[kDADiskDescriptionDeviceInternalKey as String] as? Bool ?? true
    return DiskFacts(
        isInternal: isInternal,
        isWhole: desc[kDADiskDescriptionMediaWholeKey as String] as? Bool ?? false,
        isVirtual: proto == "Virtual Interface" || proto == "Disk Image",
        isBootOrSystem: bootDisks.contains(wholeDisk(of: device)))
}

/// Whole disks backing the running system, found once at startup.
let bootDisks: Set<String> = {
    var result: Set<String> = []
    var fs = statfs()
    if statfs("/", &fs) == 0 {
        let from = withUnsafeBytes(of: fs.f_mntfromname) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
        result.insert(wholeDisk(of: (from as NSString).lastPathComponent))
    }
    if let out = try? runTool("/usr/sbin/diskutil", ["info", "-plist", "/"]),
       let plist = try? PropertyListSerialization.propertyList(from: Data(out.utf8), format: nil) as? [String: Any] {
        if let parent = plist["ParentWholeDisk"] as? String { result.insert(parent) }
        for store in plist["APFSPhysicalStores"] as? [[String: Any]] ?? [] {
            if let s = store["APFSPhysicalStore"] as? String { result.insert(wholeDisk(of: s)) }
        }
    }
    return result
}()

public struct ExternalDiskPolicy: DevicePolicy {
    public init() {}

    public func resolve(_ device: String) -> String? {
        guard let facts = diskFacts(device), isAllowed(facts) else { return nil }
        return "/dev/" + device
    }
}
