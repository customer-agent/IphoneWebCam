# Repository guidance

Read README.md, CONTRIBUTING.md and docs/development.md before changing code.

- Preserve the iOS 13.6 compatibility path and acknowledgement-before-deletion behavior.
- Keep native UIKit controls and system appearance. Do not recreate capture/upload owners during layout changes.
- Use synthetic media, disposable directories and loopback test services for automated tests.
- Keep credentials, signing material, real recordings and personal acceptance reports out of commits, PRs and logs.
- Store local build/test output under ignored build/; do not replace the pinned dependency manifest with a machine-specific path.
- Document tested scope honestly. A simulator pass does not validate a physical camera or continuous recording.
- Keep third-party notices and source/rebuild instructions when changing native dependencies.
- Run checks relevant to the change. Do not disable tests, trust checks or data retention safeguards to obtain a passing result.
