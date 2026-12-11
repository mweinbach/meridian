import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

extension GameProject {
    /// An advisory lock on the stable project directory. A scene or manifest
    /// file itself is unsuitable because atomic saves replace its inode.
    /// Release the lock on process exit, even if an editor or agent crashes.
    public func withExclusiveAccess<T>(_ operation: () throws -> T) throws -> T {
        try Self.withDirectoryLock(root, operation)
    }

    package static func withDirectoryLock<T>(_ directory: URL, _ operation: () throws -> T) throws -> T {
        #if canImport(Darwin) || canImport(Glibc)
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        while flock(fd, LOCK_EX) != 0 {
            if errno != EINTR { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        }
        defer { _ = flock(fd, LOCK_UN) }
        #endif
        return try operation()
    }
}
