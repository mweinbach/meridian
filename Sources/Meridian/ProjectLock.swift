import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif os(Windows)
import WinSDK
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
        #elseif os(Windows)
        // Independent workers need the same name across processes. Use
        // FNV-1a on the canonical path because Swift's Hasher is randomized.
        let path = directory.standardizedFileURL.resolvingSymlinksInPath().path.lowercased()
        let key = path.utf8.reduce(UInt64(0xcbf29ce484222325)) { ($0 ^ UInt64($1)) &* 1099511628211 }
        let name = Array("Global\\Meridian.Project.\(key)".utf16) + [0]
        guard let mutex = CreateMutexW(nil, false, name) else {
            throw NSError(domain: "Win32", code: Int(GetLastError()))
        }
        defer { _ = CloseHandle(mutex) }
        // An abandoned mutex also grants ownership to this thread.
        guard WaitForSingleObject(mutex, WinSDK.INFINITE) != UInt32.max else {
            throw NSError(domain: "Win32", code: Int(GetLastError()))
        }
        defer { _ = ReleaseMutex(mutex) }
        #endif
        return try operation()
    }
}
