import XCTest

/// Call before checking a value recorded from one run: a checksum, or where a
/// tumbling heap ends. They were recorded on Apple silicon. The engine repeats
/// itself exactly on one build and machine, but another math library rounds
/// some sines differently, and a falling heap then lands another way.
func skipUnlessRecordedHere() throws {
    #if !(canImport(Darwin) && arch(arm64))
    throw XCTSkip("Recorded on Apple silicon")
    #endif
}
