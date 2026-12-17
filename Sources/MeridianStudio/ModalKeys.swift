#if os(macOS)
import Foundation

/// Keyboard grammar of a modal transform, in the Blender tradition:
/// X, Y or Z locks an axis; Shift with the letter locks the other two. Pressing the same
/// lock again switches between the chosen orientation and world (or local, if world was
/// chosen), and a third press frees it. Digits, a sign and a point type an exact value.
enum ModalOutcome: Equatable { case handled, confirm, cancel, ignored }

extension TransformSession {
    mutating func key(_ text: String, shift: Bool, base: TransformOrientation) -> ModalOutcome {
        switch text.lowercased() {
        case "\u{1b}": return .cancel
        case "\r", "\u{3}", " ": return .confirm
        case "x", "y", "z":
            let axis = ["x", "y", "z"].firstIndex(of: text.lowercased())!
            let lock: Constraint = shift ? .plane(axis) : .axis(axis)
            let alternate: TransformOrientation = base == .world ? .local : .world
            if constraint != lock {
                constraint = lock
                orientation = base
            } else if orientation == base {
                orientation = alternate
            } else {
                constraint = .free
                orientation = base
            }
            return .handled
        case "\u{7f}", "\u{8}":
            guard !typed.isEmpty else { return .ignored }
            typed.removeLast()
            return .handled
        case "-":
            typed = typed.hasPrefix("-") ? String(typed.dropFirst()) : "-" + typed
            return .handled
        case let digit where digit.count == 1 && ((digit.first!.isASCII && digit.first!.isNumber) || digit == "."):
            if digit == ".", typed.contains(".") { return .handled }
            typed += digit
            return .handled
        default: return .ignored
        }
    }
}
#endif
