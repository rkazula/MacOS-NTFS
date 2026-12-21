import CNTFSShim

public enum VolumeError: Error, Equatable, Sendable {
    case notFound, exists, noSpace, notEmpty, hibernated, unclean, busy, deviceGone, invalid, io, cancelled

    init(code: Int32) {
        switch code {
        case NM_ENOENT: self = .notFound
        case NM_EEXIST: self = .exists
        case NM_ENOSPC: self = .noSpace
        case NM_ENOTEMPTY: self = .notEmpty
        case NM_EHIBERNATED: self = .hibernated
        case NM_EUNCLEAN: self = .unclean
        case NM_EBUSY: self = .busy
        case NM_EDEVICE: self = .deviceGone
        case NM_EINVAL: self = .invalid
        default: self = .io
        }
    }
}
