import Foundation
#if os(Windows)
import WinSDK
#elseif canImport(Android)
import Android
#elseif canImport(Glibc)
import Glibc
#endif

extension FileManager {
    /// Put a finished file where `url` is, over any file already there, in one
    /// step. Both must be on the same volume, as a file written beside `url` is.
    /// Foundation's `replaceItemAt` fails on Linux and is missing on Windows.
    func install(_ file: URL, at url: URL) throws {
        #if os(Windows)
        let source = Array(file.path.utf16) + [0], target = Array(url.path.utf16) + [0]
        guard MoveFileExW(source, target, DWORD(MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) else {
            throw NSError(domain: "Win32", code: Int(GetLastError()))
        }
        #else
        guard rename(file.path, url.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        #endif
    }
}
