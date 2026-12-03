# Changelog

Changes below describe the source tree. They are not an App Store release announcement.

## Unreleased

### Features

- Alipan public-client OAuth/PKCE, native folder selection, multipart retry and verified remote acknowledgements; requires a project-owned App ID and live acceptance before release.

- Native UIKit recording/settings interface with system appearance and adaptive layouts.
- iOS 13.6 compatibility path, separately from the modern SDK build.
- Foreground H.264 recording with exposure, focus, frame rate and recording/rest controls.
- WebDAV, SMB 2/3, SFTP and the optional Linux receiver.
- Local upload queue, retry, remote confirmation and storage protection.
- Updated app icon based on the supplied transparent camera artwork.

### Maintenance

- Removed obsolete documentation redirect files; contribution and release instructions have single canonical locations.
- Bundled privacy declaration and offline privacy/license readers in Settings.
- Added native privacy regression checks, verified source packaging and a local Release archive command.

- MIT licensing for project-owned code, with separate third-party notices.
- User/developer documentation, contribution guidance and security reporting instructions.
- Privacy-preserving receiver diagnostics and protected setup-token output.
- Pinned CI actions and automated repository/history checks.

Known limitations and release prerequisites are maintained in [docs/releasing.md](docs/releasing.md).
