# Garmin Training Transfer (Flutter rewrite)

Cross-platform (macOS + Windows) rewrite of the original Windows/WPF
`GarminTransfer` app, with a modern Material 3 UI. One Flutter codebase builds
both desktop apps.

## Workflow

1. **Accounts screen**
   - Connect a **donor** (sender) account: Garmin Connect login (with MFA
     prompt) or the official read-only Personal API key (`GCDC_…`), activities only.
   - Optionally connect a **receiver** account (Garmin Connect login) — needed
     for uploads/transfers. Not needed to merge and save to disk.
   - Swap donor/receiver roles, choose language (English / Čeština / Slovenčina),
     optionally save credentials (OS secure storage: macOS Keychain /
     Windows Credential Manager).
   - **Continue** is enabled once the donor is connected. You can also continue
     with local files only.
2. **Activities & Merge screen**
   - Load activities/workouts from the donor account, and/or **load FIT files
     from disk** (`.fit` or `.zip` containing a FIT) — the two sources can be mixed.
   - Tick items and **transfer them to the receiver**, or **save selected to disk**.
   - **HR merge pair:** mark exactly two activities — a **primary** (all data,
     e.g. trainer/indoor) and an **HR donor** (e.g. watch). In this mode only
     this pair can be transferred: the donor's heart rate is merged into the
     primary (with a second offset you can adjust, suggested offset available),
     then the merged FIT can be **saved to disk**, **uploaded to the receiver**,
     or **re-uploaded to the donor account**.
   - A copyable log panel is always visible.

Authentication notes are the same as the original app: the Personal API key is
read-only, Connect login uses the Garmin mobile-app OAuth flow (unofficial
endpoints may change), and HTTP 429 means Garmin is rate-limiting sign-in.

## Build & run

Requires the Flutter SDK (stable) and, per platform:

- macOS: Xcode (`flutter run -d macos`, `flutter build macos --release`)
- Windows: Visual Studio with Desktop development with C++ (`flutter build windows --release`)

```sh
flutter pub get
flutter analyze
flutter test
flutter run -d macos        # or: -d windows
flutter build macos --release
flutter build windows --release   # on Windows
```

### Windows installer (MSI)

On Windows (Flutter + Visual Studio C++ workload):

```powershell
.\installer\build-installer.ps1
```

This runs `flutter build windows --release`, installs the WiX 6.0.2 .NET tool
if needed, and produces `releases\GarminTrainingTransfer-<version>.msi` plus
`GarminTrainingTransfer-latest.msi` (version from `pubspec.yaml`). The package
(`installer/Package.wxs`) reuses the original app's `UpgradeCode`, so it
upgrades the 1.x WPF installation in place, installs per-machine to
Program Files, and creates Start Menu + Desktop shortcuts. Credentials are not
migrated from the WPF app (different secure-storage location) — enter them
once after upgrading. The `windows-installer` CI job builds the same MSI on
every tag / manual workflow run and uploads it as a workflow artifact.

GitHub Actions (`.github/workflows/build.yml`) builds an unsigned macOS app
and a Windows release on every tag / manual run. For distribution, sign the
macOS app with a Developer ID certificate (and add a
`keychain-access-groups` entitlement for `flutter_secure_storage` if you ship
with the App Sandbox) and notarize it.

## Structure

- `lib/models` — training items, settings
- `lib/services` — Garmin Connect client (SSO + OAuth 1.0), Personal API client,
  FIT parser/merger (preservation-first port of the original C# `FitMerger`),
  donor cache, credential store, ZIP helper
- `lib/state` — app state / workflow logic (accounts, pair selection, transfers)
- `lib/screens` — accounts screen, workspace (activities + merge pair), MFA dialog
- `lib/l10n` — EN/CS/SK strings ported from the original `.resx` files

## Tests

`flutter test` covers the FIT merger (synthetic primary/donor files, offsets,
summaries), workout-duration estimation, OAuth 1.0 signing, ZIP extraction,
localization parity, merge-pair selection rules, and a widget smoke test of
both screens.
