import Meridian

/// Floating sticks capture pointer IDs, not indices: Android renumbers indices
/// when a finger lifts, and dragging across the screen must not switch sticks.
struct TouchNavigation {
    private struct Stick {
        let id: Int32
        let origin: V2
        let radius: Float
        var value = V2.zero

        mutating func move(to position: V2) {
            let offset = (position - origin) / radius
            let distance = (offset.x * offset.x + offset.y * offset.y).squareRoot()
            let deadZone: Float = 0.08
            guard distance > deadZone else {
                value = .zero
                return
            }
            let magnitude = min(1, (distance - deadZone) / (1 - deadZone))
            value = offset * (magnitude / distance)
        }
    }

    private var travel: Stick?
    private var look: Stick?
    private var lift: Stick?
    private var button: (stick: Stick, action: PortableHUD.Action)?

    mutating func press(id: Int32, at position: V2, in size: V2, action: PortableHUD.Action? = nil) {
        let stick = Stick(id: id, origin: position, radius: min(size.x, size.y) * 0.18)
        if let action {
            if button == nil { button = (stick, action) }
        } else if position.x < size.x * 0.5 {
            if travel == nil { travel = stick }
            else if lift == nil { lift = stick }
        } else if look == nil {
            look = stick
        }
    }

    mutating func move(id: Int32, to position: V2) {
        if travel?.id == id { travel?.move(to: position) }
        if look?.id == id { look?.move(to: position) }
        if lift?.id == id { lift?.move(to: position) }
        // A drag beginning on a button is still a look gesture. Once it leaves
        // the dead zone it can never become a tap by returning to the origin.
        if var press = button, press.stick.id == id {
            press.stick.move(to: position)
            if press.stick.value != .zero {
                button = nil
                if look == nil { look = press.stick }
            }
        }
    }

    @discardableResult
    mutating func release(id: Int32) -> PortableHUD.Action? {
        if travel?.id == id { travel = nil }
        if look?.id == id { look = nil }
        if lift?.id == id { lift = nil }
        guard button?.stick.id == id else { return nil }
        defer { button = nil }
        return button?.action
    }

    var input: Input {
        let axis = travel?.value ?? .zero
        let turn = look?.value ?? .zero
        return Input(
            move: V3(axis.x, -(lift?.value.y ?? 0), -axis.y) * 36,
            look: V2(turn.x, -turn.y) * 1.9
        )
    }
}
