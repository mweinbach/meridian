#if os(Android)
import CAndroidApp
import Meridian

extension GamepadController {
    /// Android may emit both R2 button events and analog trigger samples.
    /// Edge detection in the common controller suppresses repeated presses.
    mutating func handleAndroid(_ event: OpaquePointer) -> Bool {
        var next = state
        switch AInputEvent_getType(event) {
        case Int32(AINPUT_EVENT_TYPE_KEY):
            let key: GamepadState.Buttons
            switch AKeyEvent_getKeyCode(event) {
            case Int32(AKEYCODE_BUTTON_A): key = .jump
            case Int32(AKEYCODE_DPAD_UP), Int32(AKEYCODE_DPAD_LEFT): key = .previous
            case Int32(AKEYCODE_DPAD_DOWN), Int32(AKEYCODE_DPAD_RIGHT): key = .next
            case Int32(AKEYCODE_BUTTON_START), Int32(AKEYCODE_TAB): key = .menu
            case Int32(AKEYCODE_BUTTON_B): key = .respawn
            case Int32(AKEYCODE_BUTTON_X): key = .interact
            case Int32(AKEYCODE_BUTTON_Y): key = .view
            case Int32(AKEYCODE_BUTTON_L1): key = .sprint
            case Int32(AKEYCODE_BUTTON_R1): key = .descend
            case Int32(AKEYCODE_BUTTON_R2): key = .impact
            default: return false
            }
            if AKeyEvent_getAction(event) == Int32(AKEY_EVENT_ACTION_DOWN) { next.buttons.insert(key) }
            else { next.buttons.remove(key) }
        case Int32(AINPUT_EVENT_TYPE_MOTION):
            guard AInputEvent_getSource(event) & Int32(AINPUT_SOURCE_CLASS_JOYSTICK) != 0 else { return false }
            if AMotionEvent_getAction(event) == Int32(AMOTION_EVENT_ACTION_CANCEL) { reset(); return true }
            func axis(_ id: Int32) -> Float { AMotionEvent_getAxisValue(event, id, 0) }
            next.movement = V2(axis(Int32(AMOTION_EVENT_AXIS_X)), -axis(Int32(AMOTION_EVENT_AXIS_Y)))
            next.aim = V2(axis(Int32(AMOTION_EVENT_AXIS_Z)), -axis(Int32(AMOTION_EVENT_AXIS_RZ)))
            if max(axis(Int32(AMOTION_EVENT_AXIS_RTRIGGER)), axis(Int32(AMOTION_EVENT_AXIS_GAS))) > 0.5 {
                next.buttons.insert(.impact)
            } else { next.buttons.remove(.impact) }
        default: return false
        }
        update(next)
        return true
    }
}
#endif
