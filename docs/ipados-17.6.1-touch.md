# iPadOS 17.6.1 desktop touch fix

## Source and diagnosis

Repository: https://github.com/fspecii/LinPad

This branch, `fix/ipados-17.6.1-touch`, starts at the published `v1.5.0` tag
(`48bafe3`). The cloned upstream `main` is retained as `main` and `origin/main`.

The reported symptom is that the top panel works while the desktop, icons, windows
and overview ignore taps, double taps and long presses on iPadOS 17.6.1.

In v1.5.0, `DesktopRootView.desktopArea` puts `LinuxPopupLayerHost` above both
`DesktopSurface` and `WindowLayer`. The top panel is outside that stack. The
popup host is a full-area `UIViewRepresentable` that is always hit-testable;
`LinuxPopupLayer.hitTest` returns nil outside its popup subviews. Older SwiftUI
hosting views can still intercept the touch at the representable boundary. This
layer structure explains the boundary between the working panel and blocked desktop.

Upstream addressed this same hosting problem for iPadOS 16 in
[8f0af42](https://github.com/fspecii/LinPad/commit/8f0af42cbe718b99ab0ae5b23e2ee9fe8001aa89).
That change is present on main and absent from v1.5.0. This branch backports the
same hit-testing gate using v1.5.0's native Observation support. Applying this
diagnosis to the reported iPadOS 17.6.1 device is an inference from the symptom
and source; confirmation requires testing the rebuilt app on that device.

## Change

- `LinuxGUIBridge.hasPopups` records whether the popup container has children.
- Adding a popup enables the SwiftUI host's hit testing. Removing the last popup
  disables it; removing one of several popups leaves it enabled.
- The empty popup layer stays mounted, so the bridge can attach the next menu.
  With hit testing disabled, taps reach desktop icons, windows and the overview.

The minimum OS stays at iPadOS 17.0, as in the v1.5.0 release.

## Regression tests

`LinuxPopupLayerTests` contains three tests that mount the real SwiftUI popup
host over a UIKit control. They check the empty host, active popup hit testing,
multiple popup removal, and reopening after the host stops taking touches.
Checking only the popup UIView's `hitTest` would miss the hosting-boundary bug.

`TouchRoutingUITests`, in the existing `DockTapUITests.swift` test source, contains
five tests. Each starts the graphics-capable harness with a fake Linux window,
then switches to an empty workspace using the top panel. They exercise:

1. Tapping a desktop icon and closing the opened window.
2. Long-pressing an icon and opening it from its context menu.
3. Long-pressing the empty desktop and choosing Open Terminal.
4. Double-tapping a window title bar to maximize it.
5. Tapping overview workspace thumbnails and the background to close overview.

The graphics-capable harness matters: the plain mock host does not mount the
Linux popup layer and would miss this failure.

The existing CI desktop job now runs these touch tests after the DesktopKit unit
tests and retains both result bundles on failure. CI uses its available iPad
runtime; exact 17.6.1 verification remains a device check.

## Run on a Mac

Use Xcode with an installed iPad simulator. An iPadOS 17.x runtime exercises the
older SwiftUI implementation; use the physical iPad for exact 17.6.1 verification.
List installed simulators and set their identifier locally:

```sh
xcrun simctl list devices available
export LINPAD_SIMULATOR='<iPad simulator identifier>'
```

From `desktop/DesktopKit`, run the hosted-view regression tests:

```sh
xcodebuild test -scheme DesktopKit \
  -destination "platform=iOS Simulator,id=$LINPAD_SIMULATOR" \
  -only-testing:DesktopKitTests/LinuxPopupLayerTests \
  CODE_SIGNING_ALLOWED=NO
```

From the repository root, run the five touch regression tests. The committed
harness project already includes their source file:

```sh
xcodebuild test \
  -project desktop/UXHarness/DesktopUX.xcodeproj \
  -scheme DesktopHarness \
  -destination "platform=iOS Simulator,id=$LINPAD_SIMULATOR" \
  -only-testing:DesktopUITests/TouchRoutingUITests \
  CODE_SIGNING_ALLOWED=NO
```

Build the device app using [INSTALL-DEVICE.md](../release/INSTALL-DEVICE.md).
Its build command accepts your own development team on the command line. This
patch changes the native app; installing a Linux rootfs update alone will not
apply it. The existing Linux image can be reused.

On the iPad running 17.6.1, check the five interactions above, then open a Linux
app's menu, interact with it, dismiss it, and repeat a desktop tap. Repeat after
rotating the device and returning from the background. Record the app build,
OS version and which interaction fails if the symptom remains.

## Validation status in this workspace

- Four changed/added Swift files passed tree-sitter Swift syntax parsing.
- `git diff --check` passed.
- XCTest execution, Apple SDK type checking and an IPA build are pending: this
  workspace runs Linux and has no Xcode or iPad simulator.
- Exact-device confirmation on iPadOS 17.6.1 is pending.
