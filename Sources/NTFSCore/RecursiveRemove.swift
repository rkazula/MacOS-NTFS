import CNTFSShim

extension Volume {
    /// Removes a file, or a folder with everything inside it.
    public func remove(_ path: String, isCancelled: () -> Bool = { false }) throws {
        let path = try resolve(path)
        if isCancelled() { throw VolumeError.cancelled }
        if try stat(path).isDirectory {
            for child in try list(path) {
                try remove(path == "/" ? "/" + child.name : path + "/" + child.name, isCancelled: isCancelled)
            }
        }
        try check(nm_remove(try open(), path))
    }
}
