# Native UI and SDK compatibility

This branch replaces the SwiftUI form with UIKit controls. Capture, encoding, spool format, upload protocol, saved settings and Keychain service remain unchanged.

## Interface

- A scene-owned window uses `UIWindow(windowScene:)`; layout no longer assumes `UIScreen.main.bounds`.
- Compact layouts use `UITabBarController` and `UINavigationController`. On iOS 14 and later, a system `UISplitViewController` presents settings and recording side by side when space permits, and supplies the compact tab interface when space is constrained.
- Controllers share one model, so navigation and size changes retain settings and do not intentionally stop or restart capture.
- Native tables, labels, buttons, switches, sliders, steppers, alert dialogs and action sheets use system colors, Dynamic Type, layout margins and Auto Layout. No global bar background or forced light/dark appearance is applied.
- iOS 13 uses system blur material and its own standard bars. iOS 26+ uses the system's current standard navigation and tab-bar appearance when built with the matching/newer SDK. Accessibility settings can reduce translucency and motion.
- UI supports landscape and resizing. The video stream intentionally remains portrait, preserving the existing encoder and receiver behavior. This is not a promise of uninterrupted camera access in every multitasking mode.
- iOS 13 uses the tab interface; the modern two-column container is guarded by an iOS 14 availability check.

## Build target is different from verified compatibility

The minimum deployment target remains **13.6**, not 13.0. The previously merged version was tested on an iPhone 7 running iOS 13.6. Apple's current support matrix lists iOS 15+ deployment targets for Xcode 26/27. Actual Xcode 27.2 CI rejects 13.6 as an error (modern workflow run 46128173346). A single Xcode 27 binary therefore cannot cover iOS 13.6. This repository uses the same source with two build lanes:

- Legacy: project default 13.6; locally signed with Xcode 26.0.1 and installed/launched on iPhone 7 / iOS 13.6. This remains a separately tested compatibility path outside Apple's published support matrix.
- Modern: Xcode 27.2, explicit `LANCAM_DEPLOYMENT_TARGET=15.0` in CI, with iOS 27.2 simulator validation. This artifact cannot install on iOS 13.6.

The modern target override affects only that build command; the project's legacy deployment target and the phone OS remain unchanged.

The connected Mac currently has Xcode 26.0.1 / iOS 26 SDK and macOS 15.6.1. Xcode 27 requires macOS 26.6 or later. The new `ios-modern.yml` workflow requests GitHub's `xcode-27` runner and Xcode 27.2, and tests iPhone 17/light plus iPhone Duo/dark. Actual workflow results, not this configuration alone, determine what has been verified.

Building with the iOS 26 SDK alone does not unlock the full Duo layout. Apple documents that the iOS 27 SDK fills more of the inner display, and 27.1+ enables full display usage and adaptive vertical bars. System split containers provide the appropriate foundation; fold/unfold continuity, hinge reserved regions, camera behavior and on-device performance still need targeted validation.

## Verification

Local Xcode 26.0.1: simulator build and 11 unit tests passed; the 3 UI scenarios passed on the small-screen phone and in a dark regular-width iPad layout. The new UIKit UI was signed, installed and launched on iPhone 7 / iOS 13.6. A fresh recording produced one 37.133333-second H.264 MP4 (1080 × 1920, 10,712,501 bytes); full FFmpeg decoding completed without errors, the receiver had no pending sessions, and the phone spool was empty. The operator confirmed recording completed and text/navigation remained clear after switching to Dark Mode. This new UI evidence is recorded in [NATIVE-UI-VALIDATION.json](NATIVE-UI-VALIDATION.json); earlier recording/recovery evidence remains in `VALIDATION.json`.

CI runs the 11 unit and 3 UI tests on iOS 18.5 and iOS 27.2, plus 9 Linux receiver and 6 deployment/sandbox-script tests. See [PR #2 checks](https://github.com/customer-agent/IphoneWebCam/pull/2/checks) for actual results. The modern SDK builds have succeeded. The Duo screenshot shows native vertical system bars; navigation tests locate their accessible buttons without assuming a horizontal `TabBar` container. The simulator selector tries compatible runtimes when both the general and Duo-specific runtime share the same OS version.

The current stable-toolchain CI exercises the simulator's default device posture and rotation; it does not drive hinge angle changes. Apple lists `XCUIHinge` automation as a new feature in Xcode 27.3 beta. Closed/partially-open/open transitions and camera continuity during those transitions still require targeted validation; a passing default-posture test is not full foldable-hardware acceptance.

- Existing unit tests cover endpoint validation, spool recovery and acknowledgement-safe uploads.
- UI tests cover missing-credential rejection, manual focus controls and retaining a chosen frame rate through navigation and rotation. These tests address both compact and regular-width presentations.
- `IOS_SIMULATOR_DEVICE` selects an installed simulator type by name; `IOS_TEST_APPEARANCE` selects light/dark. The default simulator remains the small-screen iPhone SE.
- Simulator tests cannot validate real camera capture, signing, old-OS runtime loading or real foldable hardware. Do not infer these from a successful build.
- The previous `VALIDATION.json` records the earlier tested commit, not this UI migration.

## Official references

- [Adopting Liquid Glass](https://developer.apple.com/documentation/technologyoverviews/adopting-liquid-glass)
- [Supporting Dark Mode](https://developer.apple.com/documentation/uikit/supporting-dark-mode-in-your-interface)
- [Preparing for iPhone Duo](https://developer.apple.com/iphone-duo/prepare/)
- [Xcode SDK and system requirements](https://developer.apple.com/xcode/system-requirements)
- [Xcode 27.3 beta release notes](https://developer.apple.com/documentation/xcode-release-notes/xcode-27_3-release-notes)
- [GitHub Xcode 27 runner image](https://github.com/actions/runner-images/blob/main/images/macos/xcode-27-arm64-Readme.md)
