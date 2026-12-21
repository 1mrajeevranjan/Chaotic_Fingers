# Automatic Updates Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Chaotic Fingers installs new versions from mishorastudio.com by itself and shows the new version's release notes once on the dashboard.

**Architecture:** Sparkle 2 (Swift package) does checking, downloading, signature checks and installing. A small `UpdateController` starts it in Release builds and decides when the downloaded update may install (now, or after blocking ends). Pure feed parsing and the "show notes?" decision live in `ChaoticFingersCore` so SelfCheck covers them; `ReleaseNotesBanner` renders them at the top of the dashboard.

**Tech Stack:** Swift 5, SwiftUI + AppKit, Sparkle 2.x (SPM), Xcode project (hand-edited pbxproj), macOS 14+.

**Spec:** `docs/superpowers/specs/2026-12-21-auto-update-design.md`

## Global Constraints

- Feed URL: `https://www.mishorastudio.com/appcast/chaotic-fingers`
- `SUPublicEDKey`: the public half of the login-Keychain key `ed25519` (shiftOS's: `cw8RPdqsjoT5da9RpAlkJXQti0KCxDbYpJAbPNyRfKU=`, confirm with Sparkle's `generate_keys -p`).
- `MARKETING_VERSION` = `CURRENT_PROJECT_VERSION` = `1.3.0` (Debug and Release).
- Checks: automatic, downloads automatic, interval `3600` s; also at launch and on wake.
- Never install while `InputBlocker.isBlocking`; Debug builds never start the updater.
- Banner title copy: `What's new in <version>`; dismiss button: `Got it`.
- UserDefaults key for handled notes: `releaseNotes.handledVersion`.

## Review Focus

- Feed item description with no `<li>` (plain paragraph) → banner shows the paragraph text as one line, not nothing.
- HTML entities and tags inside `<li>` (`<b>Spaces</b> — it&#39;s`) → plain text `Spaces — it's`.
- Update finishes downloading mid-lock, then the lock ends by the hold gesture → install runs then, exactly once.
- Feed unreachable at launch → no banner, version not marked handled, retried next launch.
- Version strings compared numerically (`1.10.0` vs `1.9.0`) wherever "matching item" is chosen → exact string match on `sparkle:version`, no ordering needed.

---

### Task 1: Feed parsing and banner decision (Core)

**Files:**
- Create: `Core/ReleaseNotes.swift`
- Test: `Tests/SelfCheck/main.swift` (new suite)

**Interfaces:**
- Produces:
  - `public enum ReleaseNotes`
  - `static func items(inAppcast xml: String, version: String) -> [String]?` — `nil` if no `<item>` has `<sparkle:version>` == `version`; otherwise the plain-text `<li>`s of its `<description>` (CDATA unwrapped, tags stripped, `&amp; &lt; &gt; &quot; &#39;` decoded, whitespace trimmed, empties dropped); a description with no `<li>` yields its stripped text as one element; empty description → `[]`.
  - `static func shouldShow(current: String, handled: String?) -> Bool` — `false` when `handled == nil` (fresh install) or `handled == current`, else `true`.

- [ ] **Step 1: Write failing suite `"Release notes"`** with checks:
  - shiftOS-shaped feed (two items 1.3.1 / 1.3.0, `<h3>` + `<ul><li><b>Spaces</b> — it&#39;s new</li><li>Two</li></ul>` in CDATA) → `items(… "1.3.1") == ["Spaces — it's new", "Two"]`
  - same feed, `"1.2.9"` → `nil`
  - item whose description is `<p>Bug fixes.</p>` → `["Bug fixes."]`
  - `"1.3.0"` must not match item `1.3.0.1` → returns that item's notes only for exact `1.3.0`
  - `shouldShow(current: "1.3.1", handled: nil) == false`, `("1.3.1", "1.3.1") == false`, `("1.3.1", "1.3.0") == true`
- [ ] **Step 2:** `swift run SelfCheck` → compile error (`ReleaseNotes` missing).
- [ ] **Step 3:** Implement with `NSRegularExpression` / string ranges (Foundation only; Core has no AppKit).
- [ ] **Step 4:** `swift run SelfCheck` → `… checks passed`.
- [ ] **Step 5:** Add `Core/ReleaseNotes.swift` to the `ChaoticFingersCore` group + Sources phase in `project.pbxproj`; `xcodebuild … build` succeeds. Commit `feat: parse release notes from the update feed`.

### Task 2: Sparkle and the install gate

**Files:**
- Modify: `ChaoticFingers.xcodeproj/project.pbxproj` (package reference `https://github.com/sparkle-project/Sparkle` up to next major from `2.6.0`, product `Sparkle` linked into the app target and embedded via an "Embed Frameworks" copy phase with code-sign-on-copy; `MARKETING_VERSION`/`CURRENT_PROJECT_VERSION` = `1.3.0`; `INFOPLIST_KEY_*` not used — keys go in `App/Info.plist`)
- Modify: `App/Info.plist` (`SUFeedURL`, `SUPublicEDKey`, `SUEnableAutomaticChecks` true, `SUAutomaticallyUpdate` true, `SUScheduledCheckInterval` 3600)
- Create: `App/UpdateController.swift`
- Modify: `App/ChaoticFingersApp.swift` (own one `UpdateController`; call `blockingEnded()` from `blocker.onDeactivate`)

**Interfaces:**
- Consumes: `InputBlocker.isBlocking`.
- Produces: `@MainActor final class UpdateController: NSObject, SPUUpdaterDelegate` with `init(isBlocking: @escaping () -> Bool)` and `func blockingEnded()`. Compiled body under `#if !DEBUG`; in DEBUG the class exists with no-op methods so call sites need no `#if`.

- [ ] **Step 1:** Add package + plist keys + versions; `xcodebuild -resolvePackageDependencies` then Release build succeeds; `Chaotic Fingers.app/Contents/Frameworks/Sparkle.framework` exists and `codesign --verify --deep --strict` passes.
- [ ] **Step 2:** Confirm public key: `…/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys -p` equals the `SUPublicEDKey` in `App/Info.plist`.
- [ ] **Step 3:** Implement `UpdateController`: `SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: nil)`; force `automaticallyChecksForUpdates`, `automaticallyDownloadsUpdates` true and `updateCheckInterval` 3600 in code (stored user defaults must not override); `checkForUpdatesInBackground()` 20 s after `NSWorkspace.didWakeNotification`. In `updater(_:willInstallUpdateOnQuit:immediateInstallationBlock:) -> Bool`: if not blocking call the block now, else keep it; `blockingEnded()` runs a kept block once and clears it; return `true`.
- [ ] **Step 4:** Debug build launches and logs nothing from Sparkle; Release build launches with `-SUFeedURL file:///nonexistent` without crashing. Commit `feat: install updates automatically with Sparkle`.

### Task 3: Release notes banner

**Files:**
- Create: `Views/ReleaseNotesBanner.swift` (view + `@Observable @MainActor final class ReleaseNotesModel`)
- Modify: `Views/LandingView.swift` (banner between header `Divider()` and `controls`)
- Modify: `App/ChaoticFingersApp.swift` (create model at launch, inject with `.environment`)

**Interfaces:**
- Consumes: `ReleaseNotes.items(inAppcast:version:)`, `ReleaseNotes.shouldShow(current:handled:)`.
- Produces: `ReleaseNotesModel` with `var notes: [String]?`, `let version: String`, `func load() async`, `func dismiss()`. Feed URL = `UserDefaults.standard.string(forKey: "SUFeedURL")` (lets tests pass `-SUFeedURL file://…`) else Info.plist `SUFeedURL`.

- [ ] **Step 1:** `load()`: if `!shouldShow` → when handled is nil store current as handled; return. Else fetch with `URLSession` (10 s timeout); on success with non-empty items set `notes`; on any failure leave handled unchanged. `dismiss()` stores current version as handled and sets `notes = nil`.
- [ ] **Step 2:** Banner: `boxedPane` card, sparkles symbol + `What's new in <version>` (`.callout.weight(.semibold)`), bullet rows in `.caption`, trailing `Got it` button (`.controlSize(.small)`); hidden when `notes == nil`. Respect reduce motion for its appearance.
- [ ] **Step 3:** Verify by screenshot: write a local feed with a 1.3.0 item (3 `<li>`s), launch Release app with `-SUFeedURL file://<feed> -releaseNotes.handledVersion 1.2.1` → banner visible with 3 rows; click-free check: relaunch with `-releaseNotes.handledVersion 1.3.0` → no banner; launch with no handled value and no argument override in a fresh defaults domain is covered by Task 1's `shouldShow`.
- [ ] **Step 4:** Commit `feat: show the new version's release notes on the dashboard`.

### Task 4: Release tooling and end-to-end update

**Files:**
- Modify: `script/package.sh` (after DMG staple: find `sign_update` under `~/Library/Developer/Xcode/DerivedData/*/SourcePackages/artifacts/sparkle/Sparkle/bin/` or the script's own `$WORK/dd`; write `dist/<dmg>.signature` = its output line; `--verify` it; skip with a note when `NOTARIZE=0`)
- Modify: `README.md` (Packaging: upload DMG + `.signature`, then "add as update")

- [ ] **Step 1:** End-to-end, locally: export app as 1.3.0 and as a temporary 1.3.1 (`MARKETING_VERSION`/`CURRENT_PROJECT_VERSION` overridden on the command line), package 1.3.1 with `NOTARIZE=0`, sign it with `sign_update`, write a feed with a 1.3.1 item pointing at `http://localhost:8765/…dmg` + its `edSignature`, serve with `python3 -m http.server 8765`. Run 1.3.0 with `-SUFeedURL http://localhost:8765/appcast.xml -releaseNotes.handledVersion 1.3.0`. Expected within ~2 min: process restarts, running bundle reports 1.3.1, dashboard shows the banner.
- [ ] **Step 2:** Same with keyboard blocking started first: no restart while blocked; restart after the Shift hold releases.
- [ ] **Step 3:** Remove every temporary build/feed; only `/Applications` copy remains. Commit `feat: sign DMGs for in-app updates`.
