# Adaptive layout

Loam runs on iPhone, iPad and iPhone Duo, Apple's foldable iPhone (iOS 27.1). Windows can be any size and resize continuously (Split View, Stage Manager, folding), so lay screens out from the space they get, never from the device.

## Rules

- Use size classes (`@Environment(\.horizontalSizeClass)`, or `@Environment(\.isRegularWidth)` from `Loam/Core/AdaptiveLayout.swift`) or the container's own geometry (`containerRelativeFrame`, `GeometryReader`, `onGeometryChange`).
- Don't use `UIScreen` (`UIScreen.main.bounds` and friends), `UIDevice.current.userInterfaceIdiom`, `UIDevice.current.orientation` or the interface orientation for layout. An iPad window can be narrower than an iPhone, and iPhone Duo is one device with two very different displays.
- No breakpoints from physical sizes or device models. Let content reflow: cap widths instead of switching layouts at a fixed width.
- Cap a `List`, `Form` or `ScrollView` with `readableContentWidth(_:)` (`Loam/Features/Root/ReadableContentWidth.swift`), applied to the scroll view itself: its content gets centred margins while it still scrolls from anywhere. Pass `AdaptiveLayout.formColumnWidth` for forms.
- Cap anything else, or the content inside a `ScrollView`, with `adaptiveColumn(maxWidth:alignment:)`. It centres the view, caps its width and fills the width below the cap, so phones look the same. Use `AdaptiveLayout.readableColumnWidth` (560 pt) for text-led screens (sign-in, onboarding, consent, paywall) and `AdaptiveLayout.formColumnWidth` (640 pt) for form-like screens. Apply edge-to-edge backgrounds after it.
- Size sheets with `adaptiveSheetSizing(.form)` (short forms and prompts) or `.page` (maps and other big content). It uses `presentationSizing` on iOS 18 and later and does nothing earlier or on compact width.
- Don't hardcode the iPhone Duo hinge or fold position. Use the system's reserved-region and arrangement APIs, which need the iOS 27.1 SDK: wrap them in a `#if compiler(>=…)` check for the Swift version that ships with that SDK and `if #available(iOS 27.1, *)`, as `MainTabView` does for the iOS 27 tab role, so older Xcode versions still build.
- Keep `UILaunchScreen` in Info.plist and don't add `UIRequiresFullScreen`: every window size must work.

## iPhone Duo

| Display | Size classes (portrait) |
| --- | --- |
| Outer, 5.4 in | compact width, regular height (like an iPhone) |
| Inner, 7.6 in | regular width, regular height (like a small iPad) |
| Inner, 50/50 Split View | compact width, regular height |

The app moves between displays while running when the device folds or unfolds, so size classes change at runtime. Keep state in models and `@State`, not in layout decisions made once.

## Manual test matrix

Check each changed screen at each size, including rotating and resizing while it's open:

| Where | Size class | What to check |
| --- | --- | --- |
| iPhone SE / mini, portrait | compact × regular | Nothing clips; phone look unchanged |
| iPhone Pro Max, landscape | regular × compact | Columns capped; sheets and keyboard usable |
| iPhone Duo outer display | compact × regular | Same as an iPhone |
| iPhone Duo inner display, full screen | regular × regular | Columns centred, sheets as cards |
| iPhone Duo inner, 50/50 Split View | compact × regular | Phone layout, nothing cut off |
| iPhone Duo fold / unfold while on a screen and with a sheet open | changes live | State kept, layout reflows |
| iPad full screen, portrait and landscape | regular × regular | Columns centred, sheets as cards |
| iPad Split View 1/3, 1/2, 2/3 | compact or regular width | Reflows at every split |
| iPad Stage Manager, drag the window from smallest to largest | changes live | No jumps, clipping or stretched controls |
| Largest Dynamic Type sizes at each of the above | — | Text scrolls, buttons stay reachable |

In the simulator, use an iPad and drag the Split View divider or resize the Stage Manager window to sweep through widths; use an iPhone Duo simulator or device for folding.
