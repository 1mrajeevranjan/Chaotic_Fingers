// Assert-based self-check for the pure gesture logic.
//
// Run with:  swift run SelfCheck
//
// XCTest and swift-testing both ship inside Xcode, which is not required to
// build this package, so `swift test` cannot run here. This executable covers
// the same logic and exits non-zero on the first failure.

import Foundation
import ChaoticFingersCore

var failures = 0
var checks = 0

func check(_ name: String, _ condition: @autoclosure () -> Bool) {
    checks += 1
    if condition() {
        print("  ok   \(name)")
    } else {
        print("  FAIL \(name)")
        failures += 1
    }
}

func suite(_ name: String, _ body: () -> Void) {
    print("\(name)")
    body()
}

// Device-dependent modifier bits (IOLLEvent.h).
let lShift: UInt64  = 0x02
let rShift: UInt64  = 0x04
let lCommand: UInt64 = 0x08
let rCommand: UInt64 = 0x10
let lOption: UInt64 = 0x20
let rOption: UInt64 = 0x40
let shiftFlag: UInt64 = 0x0002_0000 // CGEventFlags.maskShift, side-agnostic

suite("BlockingMode") {
    check("keyboard releases on both-shift hold", BlockingMode.keyboard.releaseGesture == .shiftHold)
    check("trackpad releases on both-option hold", BlockingMode.trackpad.releaseGesture == .optionHold)
    check("both releases on both-command hold", BlockingMode.both.releaseGesture == .commandHold)
    check("none has no release gesture", BlockingMode.none.releaseGesture == nil)
    check("shortcut labels match the required holds",
          BlockingMode.selectable.map(\.releaseInstruction) == [
            "Hold both Shift keys for 3 seconds",
            "Hold both Option keys for 3 seconds",
            "Hold both Command keys for 3 seconds"
          ])

    check("keyboard suppresses keys", BlockingMode.keyboard.suppressesKeyboard)
    check("both suppresses keys", BlockingMode.both.suppressesKeyboard)
    check("trackpad leaves keys alone", !BlockingMode.trackpad.suppressesKeyboard)
    check("trackpad suppresses pointer", BlockingMode.trackpad.suppressesPointer)
    check("keyboard leaves pointer alone", !BlockingMode.keyboard.suppressesPointer)

    // The menu bar's default-mode picker and the More submenu are both built
    // from `selectable`, so `.none` must never leak into either.
    check("three selectable modes", BlockingMode.selectable.count == 3)
    check("none is not selectable", !BlockingMode.selectable.contains(.none))
    check("every selectable mode blocks something",
          BlockingMode.selectable.allSatisfy { $0.suppressesKeyboard || $0.suppressesPointer })
    check("every selectable mode has a release gesture",
          BlockingMode.selectable.allSatisfy { $0.releaseGesture != nil })
    check("selectable modes have distinct titles",
          Set(BlockingMode.selectable.map(\.title)).count == 3)
    check("keyboard title reads Keyboard", BlockingMode.keyboard.title == "Keyboard")
}

suite("Key event swallowing") {
    // Carbon kVK codes.
    let leftOption = 58, rightOption = 61, leftShift = 56, rightCommand = 54, keyA = 0

    // Regression: trackpad mode passed every key through, so holding both
    // Option keys to unlock also fired other apps' Option shortcuts.
    check("trackpad swallows left Option presses",
          BlockingMode.trackpad.swallowsKeyEvent(isFlagsChanged: true, keyCode: leftOption))
    check("trackpad swallows right Option presses",
          BlockingMode.trackpad.swallowsKeyEvent(isFlagsChanged: true, keyCode: rightOption))
    check("trackpad lets other modifiers through",
          !BlockingMode.trackpad.swallowsKeyEvent(isFlagsChanged: true, keyCode: leftShift))
    check("trackpad lets typing through",
          !BlockingMode.trackpad.swallowsKeyEvent(isFlagsChanged: false, keyCode: keyA))
    check("keyboard swallows typing",
          BlockingMode.keyboard.swallowsKeyEvent(isFlagsChanged: false, keyCode: keyA))
    check("keyboard swallows its Shift pair",
          BlockingMode.keyboard.swallowsKeyEvent(isFlagsChanged: true, keyCode: leftShift))
    check("both swallows its Command pair",
          BlockingMode.both.swallowsKeyEvent(isFlagsChanged: true, keyCode: rightCommand))
    check("idle swallows nothing",
          !BlockingMode.none.swallowsKeyEvent(isFlagsChanged: true, keyCode: leftOption))
}

suite("ModifierPairs") {
    var pairs = ModifierPairs()
    check("starts with nothing held", pairs.activeHolds.isEmpty)

    pairs.update(flags: shiftFlag | lShift)
    check("one shift is not a hold", pairs.activeHolds.isEmpty)

    pairs.update(flags: shiftFlag | lShift | rShift)
    check("both shifts trigger shiftHold", pairs.activeHolds == [.shiftHold])

    // Regression: the side-agnostic maskShift bit stays set while the other
    // shift is still down, so a side-agnostic reader would keep both sides
    // latched and never cancel the hold.
    pairs.update(flags: shiftFlag | rShift)
    check("releasing left shift clears the hold", pairs.activeHolds.isEmpty)
    check("left shift reads as up", !pairs.leftShift)
    check("right shift still reads as down", pairs.rightShift)

    pairs.update(flags: 0)
    check("clearing flags releases everything", pairs == ModifierPairs())

    pairs.update(flags: lOption | rOption)
    check("both options trigger optionHold", pairs.activeHolds == [.optionHold])

    pairs.update(flags: lCommand | rCommand)
    check("both commands trigger commandHold", pairs.activeHolds == [.commandHold])

    pairs.update(flags: lShift | rShift | lCommand | rCommand)
    check("two pairs report two holds", pairs.activeHolds == [.shiftHold, .commandHold])

    pairs.update(flags: lShift | rOption)
    check("mismatched sides are not a hold", pairs.activeHolds.isEmpty)
}

suite("FailsafeTracker") {
    let esc = FailsafeTracker.escapeKeyCode
    let ret = FailsafeTracker.returnKeyCode
    let t0 = Date(timeIntervalSince1970: 1_000)

    var tracker = FailsafeTracker()
    check("esc alone does not fire", !tracker.accept(keyCode: esc, at: t0))
    check("second esc does not fire", !tracker.accept(keyCode: esc, at: t0.addingTimeInterval(0.2)))
    check("first return does not fire", !tracker.accept(keyCode: ret, at: t0.addingTimeInterval(0.4)))
    check("second return fires", tracker.accept(keyCode: ret, at: t0.addingTimeInterval(0.6)))
    check("sequence resets after firing", !tracker.accept(keyCode: ret, at: t0.addingTimeInterval(0.8)))

    var slow = FailsafeTracker()
    _ = slow.accept(keyCode: esc, at: t0)
    _ = slow.accept(keyCode: esc, at: t0.addingTimeInterval(0.1))
    _ = slow.accept(keyCode: ret, at: t0.addingTimeInterval(0.2))
    check("a gap past the window drops the sequence",
          !slow.accept(keyCode: ret, at: t0.addingTimeInterval(0.2 + FailsafeTracker.window + 0.1)))

    var interrupted = FailsafeTracker()
    _ = interrupted.accept(keyCode: esc, at: t0)
    _ = interrupted.accept(keyCode: esc, at: t0)
    check("an unrelated key resets", !interrupted.accept(keyCode: 0, at: t0))
    _ = interrupted.accept(keyCode: ret, at: t0)
    check("return after a reset does not fire", !interrupted.accept(keyCode: ret, at: t0))

    var noisy = FailsafeTracker()
    _ = noisy.accept(keyCode: ret, at: t0)
    _ = noisy.accept(keyCode: esc, at: t0)
    _ = noisy.accept(keyCode: esc, at: t0)
    _ = noisy.accept(keyCode: ret, at: t0)
    check("leading noise still lets the pattern complete", noisy.accept(keyCode: ret, at: t0))
}

suite("Release notes") {
    // Shaped like the website's real appcast (shiftOS's feed).
    let feed = """
    <?xml version="1.0" encoding="utf-8"?>
    <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
      <channel>
        <title>Chaotic Fingers Changelog</title>
        <item>
          <title>1.3.1</title>
          <sparkle:version>1.3.1</sparkle:version>
          <description><![CDATA[<h3>What's new in Chaotic Fingers 1.3.1</h3>
    <ul>
    <li><b>Spaces</b> — it&#39;s new &amp; &quot;better&quot;</li>
    <li>Two</li>
    <li>   </li>
    </ul>]]></description>
        </item>
        <item>
          <title>1.3.0.1</title>
          <sparkle:version>1.3.0.1</sparkle:version>
          <description><![CDATA[<ul><li>Hotfix</li></ul>]]></description>
        </item>
        <item>
          <title>1.3.0</title>
          <sparkle:version>1.3.0</sparkle:version>
          <description><![CDATA[<p>Bug fixes.</p>]]></description>
        </item>
        <item>
          <title>1.2.0</title>
          <sparkle:version>1.2.0</sparkle:version>
          <description></description>
        </item>
      </channel>
    </rss>
    """
    check("list items become plain lines",
          ReleaseNotes.items(inAppcast: feed, version: "1.3.1") == ["Spaces — it's new & \"better\"", "Two"])
    check("a version not in the feed has no notes",
          ReleaseNotes.items(inAppcast: feed, version: "1.2.9") == nil)
    check("a paragraph without a list is one line",
          ReleaseNotes.items(inAppcast: feed, version: "1.3.0") == ["Bug fixes."])
    check("version match is exact, not a prefix",
          ReleaseNotes.items(inAppcast: feed, version: "1.3.0.1") == ["Hotfix"])
    check("an empty description gives no lines",
          ReleaseNotes.items(inAppcast: feed, version: "1.2.0") == [])
    check("an empty feed has no notes",
          ReleaseNotes.items(inAppcast: "<rss><channel></channel></rss>", version: "1.3.1") == nil)

    // Regression (final review): tags were removed with no separator, so
    // words merged and a list-free note repeated the website's heading.
    func notes(_ description: String) -> [String]? {
        ReleaseNotes.items(inAppcast: "<item><sparkle:version>9</sparkle:version><description><![CDATA[\(description)]]></description></item>",
                           version: "9")
    }
    check("the heading is not repeated in a list-free note",
          notes("<h3>What's new in Chaotic Fingers 9</h3><p>Bug fixes.</p>") == ["Bug fixes."])
    check("each paragraph is its own line", notes("<p>One.</p><p>Two.</p>") == ["One.", "Two."])
    check("a line break inside a list item keeps the words apart",
          notes("<ul><li>Fixed<br>crash</li></ul>") == ["Fixed crash"])
    check("adjacent tags inside a list item keep the words apart",
          notes("<ul><li><b>Keys</b>-<i>new</i></li></ul>") == ["Keys - new"])

    check("a fresh install shows nothing", !ReleaseNotes.shouldShow(current: "1.3.1", handled: nil))
    check("notes already handled stay hidden", !ReleaseNotes.shouldShow(current: "1.3.1", handled: "1.3.1"))
    check("a new version shows its notes", ReleaseNotes.shouldShow(current: "1.3.1", handled: "1.3.0"))
}

print("")
if failures == 0 {
    print("\(checks) checks passed")
} else {
    print("\(failures) of \(checks) checks FAILED")
    exit(1)
}
