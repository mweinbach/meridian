import Foundation
#if canImport(Dispatch)
import Dispatch
#endif

/// A single independent geometry build. Only immutable inputs cross to the
/// worker. The group joins its one writer before the game reads the result.
final class SceneGeometryTask<Value: Sendable>: @unchecked Sendable {
    private var result: Value?
    #if canImport(Dispatch)
    private let group = DispatchGroup()
    #endif

    init(_ build: @escaping @Sendable () -> Value) {
        #if canImport(Dispatch)
        DispatchQueue.global(qos: .userInitiated).async(group: group) { self.result = build() }
        #else
        result = build()
        #endif
    }

    func finish() -> Value {
        #if canImport(Dispatch)
        group.wait()
        #endif
        return result!
    }
}
