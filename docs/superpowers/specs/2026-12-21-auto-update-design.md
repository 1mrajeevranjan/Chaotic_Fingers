# Automatic updates and in-app release notes — design

## Intent
When a new version is published on mishorastudio.com, every running copy of
Chaotic Fingers gets it without the user doing anything, and the first time the
new version is open the dashboard tells them what changed.

## Goals
- Download and install new versions in the background, then quietly relaunch.
- Never cut a lock short: while keyboard or trackpad is blocked, wait.
- Show the new version's release notes at the top of the dashboard, once.
- Release notes come from the website (the text entered with "add as update"),
  never hard-coded.

## Non-goals
- No "Check for Updates…" menu item, update window or download progress UI.
- No beta channel, rollback or delta updates.
- Debug builds never update themselves.

## Anti-goals
- An update that relaunches the app while input is locked.
- A release note that shows on every launch, or on a fresh install.

## Approaches
- **A. Install as soon as downloaded, unless blocking (picked).** Fastest
  roll-out; the relaunch takes about a second and keeps the window/menu bar mode.
- B. Install only on quit — never interrupts, but menu bar copies started at
  login can go weeks without quitting.
- C. Ask with a "Restart to update" button — least automatic.

## Decided
- Sparkle 2 (Swift package), as shiftOS uses. Feed:
  `https://www.mishorastudio.com/appcast/chaotic-fingers` (already live, empty).
- Same EdDSA key as shiftOS (already in the login Keychain). Its public key goes
  in Info.plist and in the website's product record (`sparkle_public_key`).
- Automatic checks and automatic downloads on; check at launch, then hourly
  (Sparkle's minimum), and on wake.
- When an update is ready (`willInstallUpdateOnQuit`), install it immediately if
  nothing is blocked; otherwise hold the install and run it when blocking stops.
- `CFBundleVersion` = `CFBundleShortVersionString` = `1.3.0`, because the website
  publishes the marketing version as `sparkle:version`.

## Release notes banner
- On launch, if the running version differs from the last version whose notes
  were handled, fetch the feed, take the `<li>` items of the item whose
  `sparkle:version` matches, and show a "What's new in <version>" card directly
  under the dashboard header, above the mode picker. "Got it" dismisses it for
  good. The window grows to fit, as it already does.
- Fresh install (no previous version recorded): record the version, no banner.
- Feed unreachable or no matching item: no banner, try again next launch.
- Menu bar mode: the banner waits until the dashboard is next opened.

## Release process
- `script/package.sh` additionally writes `<dmg>.signature` with Sparkle's
  `sign_update`, signed after stapling. Upload the DMG and the signature together
  in the website admin, then "add as update".

## Left to the builder
- Feed parsing (pure, in Core, covered by SelfCheck) and the install gate.
- Where `sign_update` is found (Sparkle's package artifacts after one build).

## Constraints
- The first version with the updater has to be installed by hand.
- The app is not sandboxed, so Sparkle needs no XPC services.
