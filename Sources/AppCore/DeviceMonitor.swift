import DiskArbitration
import Foundation
import Observation

/// An external disk the app can work with: an NTFS volume, or a disk that could be formatted.
public struct Device: Identifiable, Equatable, Hashable, Sendable {
    /// "disk4s1" for an NTFS volume; the whole disk ("disk4") when there is none.
    public let id: String
    public let wholeDisk: String
    public let name: String
    public let vendor: String
    public let sizeBytes: UInt64
    public let isNTFS: Bool

    public init(id: String, wholeDisk: String, name: String, vendor: String, sizeBytes: UInt64, isNTFS: Bool) {
        self.id = id
        self.wholeDisk = wholeDisk
        self.name = name
        self.vendor = vendor
        self.sizeBytes = sizeBytes
        self.isNTFS = isNTFS
    }
}

private func wholeName(_ bsd: String) -> String {
    guard let r = bsd.range(of: #"^disk\d+"#, options: .regularExpression) else { return bsd }
    return String(bsd[r])
}

/// Builds the device list from DiskArbitration descriptions (one dictionary per disk or partition).
public func devices(from descriptions: [[String: Any]]) -> [Device] {
    var groups: [String: [[String: Any]]] = [:]
    for d in descriptions {
        guard let bsd = d["DAMediaBSDName"] as? String else { continue }
        let proto = d["DADeviceProtocol"] as? String ?? ""
        if d["DADeviceInternal"] as? Bool ?? true { continue }
        if proto == "Virtual Interface" || proto == "Disk Image" { continue }
        groups[wholeName(bsd), default: []].append(d)
    }
    var result: [Device] = []
    for (whole, members) in groups {
        let wholeDesc = members.first { $0["DAMediaBSDName"] as? String == whole } ?? members[0]
        let vendor = [wholeDesc["DADeviceVendor"] as? String, wholeDesc["DADeviceModel"] as? String]
            .compactMap { $0?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
        let diskSize = (wholeDesc["DAMediaSize"] as? NSNumber)?.uint64Value ?? 0
        let ntfs = members.filter { ($0["DAVolumeKind"] as? String)?.lowercased() == "ntfs" }
        if ntfs.isEmpty {
            let volumeName = members.compactMap { $0["DAVolumeName"] as? String }.first { !$0.isEmpty }
            result.append(Device(id: whole, wholeDisk: whole, name: volumeName ?? (vendor.isEmpty ? whole : vendor),
                                 vendor: vendor, sizeBytes: diskSize, isNTFS: false))
        }
        for part in ntfs {
            guard let bsd = part["DAMediaBSDName"] as? String else { continue }
            let label = part["DAVolumeName"] as? String ?? ""
            result.append(Device(id: bsd, wholeDisk: whole, name: label.isEmpty ? "Bez nazwy" : label, vendor: vendor,
                                 sizeBytes: (part["DAMediaSize"] as? NSNumber)?.uint64Value ?? diskSize, isNTFS: true))
        }
    }
    return result.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
}

/// Watches disks come and go.
@MainActor @Observable
public final class DeviceMonitor {
    public private(set) var devices: [Device] = []
    /// Devices added by hand (development: disk images served by the dev helper).
    @ObservationIgnored public var extraDevices: [Device] = [] { didSet { publish() } }
    @ObservationIgnored private var session: DASession?
    @ObservationIgnored private var known: [String: [String: Any]] = [:]

    public init() {}

    public func start() {
        guard session == nil, let s = DASessionCreate(kCFAllocatorDefault) else { return }
        session = s
        let me = Unmanaged.passUnretained(self).toOpaque()
        DARegisterDiskAppearedCallback(s, nil, { disk, ctx in DeviceMonitor.changed(disk, ctx, gone: false) }, me)
        DARegisterDiskDescriptionChangedCallback(s, nil, nil, { disk, _, ctx in DeviceMonitor.changed(disk, ctx, gone: false) }, me)
        DARegisterDiskDisappearedCallback(s, nil, { disk, ctx in DeviceMonitor.changed(disk, ctx, gone: true) }, me)
        DASessionSetDispatchQueue(s, DispatchQueue.main)
    }

    /// Re-reads every known disk (the kind of a volume changes after formatting).
    public func refresh() {
        guard let session else { return }
        for name in known.keys {
            if let disk = DADiskCreateFromBSDName(kCFAllocatorDefault, session, name),
               let desc = DADiskCopyDescription(disk) as? [String: Any] {
                known[name] = desc
            }
        }
        publish()
    }

    private func publish() {
        devices = AppCore.devices(from: Array(known.values)) + extraDevices
    }

    private nonisolated static func changed(_ disk: DADisk, _ ctx: UnsafeMutableRawPointer?, gone: Bool) {
        guard let ctx, let bsd = DADiskGetBSDName(disk).map({ String(cString: $0) }) else { return }
        let desc = DADiskCopyDescription(disk) as? [String: Any]
        let monitor = Unmanaged<DeviceMonitor>.fromOpaque(ctx).takeUnretainedValue()
        MainActor.assumeIsolated {
            monitor.known[bsd] = gone ? nil : desc
            monitor.publish()
        }
    }
}
