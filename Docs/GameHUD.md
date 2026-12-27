# Game HUD

Open **Mission → Edit game HUD…** in macOS Studio. Add a layer, or start with **Objective card and prompts** in a scene with a mission. Click a layer in the list or canvas, drag it into position and set its anchor, dimensions, offset and visibility. Use the inspector to change text, binding, tint, texture or menu choices. A drag commits one undo step. Switch between widescreen, 4:3 and a phone with insets. Turn off **Show all layers** to preview live visibility. The editor never activates choices. Close the sheet and use Play to exercise them. Stopping Play restores the authored scene.

An optional top-level `hud` in the scene contains a layout. Removing it restores the built-in mission overlay and tools. An authored layout replaces that overlay, including the legacy touch targets. Playback takes priority over game UI. Caption-only edits and film output don't acquire HUD widgets. A game PNG with HUD enabled includes the current display. Layer order is back to front, with one optional modal menu above all layers.

## Reproducible agent example

The following JSONL session works on an empty scene. The selected view changes once, at tick zero. Inspect the layout, reopen the menu and save the scene. `setHUD` validates the entire replacement before changing the game. A null layout restores the built-in HUD.

```jsonl
{"op":"reset","terrain":false}
{"op":"setHUD","layout":{"margin":24,"scale":1,"widgets":[{"id":"card","kind":"panel","size":[260,52]},{"id":"view","kind":"label","offset":[12,6],"size":[236,40],"text":"Camera","binding":"viewMode"},{"id":"settings","kind":"prompt","anchor":"bottomRight","size":[180,52],"binding":"openMenu"},{"id":"views","kind":"menu","anchor":"center","size":[320,184],"text":"Camera","choices":[{"title":"Continue","action":"dismiss"},{"title":"Walk","action":"firstPerson"},{"title":"Follow","action":"thirdPerson"}]}]}}
{"op":"hudInput","command":"next"}
{"op":"hudInput","command":"accept"}
{"op":"inspect","path":"/viewMode"}
{"op":"inspect","path":"/hud/widgets/3/choices"}
{"op":"hudInput","command":"toggle"}
{"op":"save","path":"views.scene.json"}
```

## Layout and input

- A widget requires a unique `id`, `kind`, and `size` in [width, height] order. Choose one of nine `anchor` values such as `topLeft`, `center` or `bottomRight`. Positive `offset` moves right and down. A 1152 × 648 safe display starts at unit scale. Hosts pass platform insets in display units. The authored `margin` and `scale` apply inside them. Oversize elements shrink proportionally and stay inside the safe rectangle.
- A `panel` paints a rounded rectangle. An `image` uses a registered project `texture`, aspect fitted as an icon with a maximum 32-texel side. Optional `color` uses straight sRGB [r,g,b,a] in 0…1. A `progress` bar follows completed objectives divided by total objectives.
- A `label` or `prompt` appends its `binding` to literal `text`. Bindings are `none`, `title`, `objective`, `target`, `progress`, `distance`, `elapsed`, `viewMode`, `interaction` and `openMenu`. A prompt invokes the game's interact or finished-level restart, except `openMenu` which reopens an eligible menu. Choose `visibility` from `always`, `player`, `mission`, `inProgress`, `canInteract`, `finished` and `hidden`.
- A `menu` takes focus when visible. Set `choices` to one through eight title/action pairs. Actions are `dismiss`, `interact`, `respawn`, `restart`, `firstPerson`, `thirdPerson` and `fly`. Mission actions still use the live game's eligibility checks. Include a dismiss choice for touch users. Dismissal lasts until the objective changes or the menu is reopened. Focus is transient and never advances the simulation.
- Navigate with arrows or W/S, controller D-pad or left stick. Accept with Return, Space, F, controller south or west. Cancel with Escape, Backspace or controller east. Tab or the controller menu button toggles the eligible menu. Hover changes focus. Click or tap a row to activate it. The modal consumes even a missed press and blocks movement, aim and gameplay actions while simulation continues at its normal fixed cadence.
- Agent navigation accepts `previous`, `next`, `accept`, `cancel` or `toggle`. Inspect `/focusedHUDChoice` for the current zero-based index when focused. The authored layout is also available through `Game.setHUD` and `Game.hud`.
