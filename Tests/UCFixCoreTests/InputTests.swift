import Foundation
import Testing
@testable import UCFixCore

// MARK: - Key state / stuck keys / duplicates

@Test func duplicateDownsAndOrphanUpsAreDropped() {
    var t = KeyStateTracker()
    check(t.admit(.key(code: 1, down: true, flags: 0, isRepeat: false)))
    check(!t.admit(.key(code: 1, down: true, flags: 0, isRepeat: false)))     // duplicate
    check(t.admit(.key(code: 1, down: true, flags: 0, isRepeat: true)))       // auto-repeat is fine
    check(t.admit(.key(code: 1, down: false, flags: 0, isRepeat: false)))
    check(!t.admit(.key(code: 1, down: false, flags: 0, isRepeat: false)))    // orphan up
    check(!t.admit(.key(code: 2, down: true, flags: 0, isRepeat: true)))      // repeat without down
    check(t.droppedDuplicates == 1 && t.droppedOrphans == 2)
    check(t.admit(.button(index: 0, down: true, clickCount: 1, x: 0, y: 0)))
    check(!t.admit(.button(index: 0, down: true, clickCount: 1, x: 0, y: 0)))
}

@Test func releaseAllClearsKeysButtonsAndEveryModifier() {
    var t = KeyStateTracker()
    let flags = ModifierFlags.shift | ModifierFlags.control | ModifierFlags.option | ModifierFlags.command
    _ = t.admit(.flagsChanged(code: 56, flags: flags))
    _ = t.admit(.key(code: 9, down: true, flags: flags, isRepeat: false))
    _ = t.admit(.button(index: 0, down: true, clickCount: 1, x: 0, y: 0))
    let out = t.releaseAll(at: 5, 6)
    check(out.first == .button(index: 0, down: false, clickCount: 1, x: 5, y: 6))
    check(out.contains(.key(code: 9, down: false, flags: 0, isRepeat: false)))
    for code: UInt16 in [56, 59, 58, 55] { check(out.contains(.flagsChanged(code: code, flags: 0))) }
    check(t.isIdle)
    check(t.releaseAll().isEmpty) // idempotent
}

@Test func keyUpFollowsItsKeyDownAcrossTargetSwitch() {
    var r = KeyRouter<String>()
    check(r.route(code: 56, down: true, current: "mac-a") == "mac-a")       // Shift down on A
    check(r.route(code: 0, down: true, current: "mac-b") == "mac-b")        // cursor moved to B
    check(r.route(code: 56, down: false, current: "mac-b") == "mac-a")      // Shift up still goes to A
    check(r.route(code: 0, down: true, isRepeat: true, current: "mac-a") == "mac-b")
    check(r.route(code: 0, down: false, current: "mac-a") == "mac-b")
    check(r.heldKeys.isEmpty)
}

@Test func eventOrderIsPreservedThroughCoalescer() {
    // Moves may merge, but a click is never delivered before the move that preceded it.
    var c = PointerCoalescer(maxInFlight: 1)
    var sent: [Message] = []
    if let m = c.move(x: 1, y: 1, dx: 1, dy: 1) { sent.append(m) }
    check(c.move(x: 2, y: 2, dx: 1, dy: 1) == nil)            // in flight -> merged
    check(c.move(x: 3, y: 3, dx: 1, dy: 1) == nil)
    if let m = c.flush() { sent.append(m) }                      // click arrives: flush first
    sent.append(.button(index: 0, down: true, clickCount: 1, x: 3, y: 3))
    check(sent == [.pointer(x: 1, y: 1, dx: 1, dy: 1), .pointer(x: 3, y: 3, dx: 2, dy: 2),
                     .button(index: 0, down: true, clickCount: 1, x: 3, y: 3)])
    check(c.merged == 1)
}

// MARK: - Caps Lock state machine (P0)

@Test func capsTapSwitchesOptimisticallyAndHoldEngagesCaps() {
    var e = CapsLockEngine(policy: .tapSwitchHoldCaps, holdThreshold: 0.35, optimistic: true)
    check(e.keyDown(at: 0, capsLockOn: false, shift: false) == [.setCapsLock(false), .toggleLanguage])
    check(e.keyUp(at: 0.1) == [])                                   // short tap: done, already switched
    check(e.keyDown(at: 1, capsLockOn: false, shift: false) == [.setCapsLock(false), .toggleLanguage])
    check(e.tick(at: 1.2) == [])
    check(e.tick(at: 1.4) == [.revertLanguage, .setCapsLock(true)]) // became a hold
    check(e.tick(at: 1.5) == [])                                    // fires once
    check(e.keyUp(at: 2) == [])
    check(e.keyDown(at: 3, capsLockOn: true, shift: false) == [.setCapsLock(false)]) // caps on: press just turns it off
}

@Test func capsNonOptimisticDecidesOnRelease() {
    var e = CapsLockEngine(policy: .tapSwitchHoldCaps, holdThreshold: 0.35, optimistic: false)
    check(e.keyDown(at: 0, capsLockOn: false, shift: false) == [.setCapsLock(false)])
    check(e.keyUp(at: 0.2) == [.toggleLanguage])
    _ = e.keyDown(at: 1, capsLockOn: false, shift: false)
    check(e.keyUp(at: 1.5) == [.setCapsLock(true)])                // missed tick still resolves as hold
}

@Test func capsPoliciesAndShift() {
    var off = CapsLockEngine(policy: .system)
    check(off.keyDown(at: 0, capsLockOn: false, shift: false).isEmpty)
    var only = CapsLockEngine(policy: .switchOnly)
    check(only.keyDown(at: 0, capsLockOn: false, shift: false) == [.setCapsLock(false), .toggleLanguage])
    check(only.tick(at: 5).isEmpty)
    var s = CapsLockEngine(policy: .tapSwitchHoldCaps)
    check(s.keyDown(at: 0, capsLockOn: false, shift: true) == [.setCapsLock(true)])
    check(s.keyUp(at: 0.05).isEmpty)
}

// MARK: - Language engine (P0)

final class FakeTIS: InputSourceSystem {
    var sources: [InputSourceInfo]
    var currentID: String
    var failNextSelects = 0
    var selectCalls = 0
    init(_ sources: [InputSourceInfo], current: String) { self.sources = sources; currentID = current }
    func currentSource() -> InputSourceInfo? { sources.first { $0.id == currentID } }
    func selectableSources() -> [InputSourceInfo] { sources }
    func select(id: String) -> Bool {
        selectCalls += 1
        if failNextSelects > 0 { failNextSelects -= 1; return false }
        guard sources.contains(where: { $0.id == id }) else { return false }
        currentID = id; return true
    }
}

let abc = InputSourceInfo(id: "com.apple.keylayout.ABC", name: "ABC", languages: ["en"])
let us = InputSourceInfo(id: "com.apple.keylayout.US", name: "U.S.", languages: ["en"])
let ko2 = InputSourceInfo(id: "com.apple.inputmethod.Korean.2SetKorean", name: "2-Set Korean", languages: ["ko"])
let ko3 = InputSourceInfo(id: "com.apple.inputmethod.Korean.390Sebulshik", name: "3-Set Korean", languages: ["ko"])
let ja = InputSourceInfo(id: "com.apple.inputmethod.Kotoeri.RomajiTyping.Japanese", name: "Hiragana", languages: ["ja"])

@Test func classifiesCommonSources() {
    check(LanguageEngine.classify(abc) == .english)
    check(LanguageEngine.classify(us) == .english)
    check(LanguageEngine.classify(ko2) == .korean)
    check(LanguageEngine.classify(InputSourceInfo(id: "com.apple.keylayout.2SetHangul", name: "", languages: ["ko"])) == .korean)
    check(LanguageEngine.classify(ja) == .japanese)
    check(LanguageEngine.classify(InputSourceInfo(id: "com.apple.inputmethod.SCIM.ITABC", name: "", languages: ["zh-Hans"])) == .chinese)
}

@Test func toggleUsesExplicitTargetsAndVerifies() {
    let tis = FakeTIS([us, abc, ko2, ja], current: abc.id)
    let eng = LanguageEngine(system: tis)
    let (o1, b1) = eng.toggle(now: 0)
    check(o1 == .switched(ko2.id, attempts: 1))
    check(b1 == .setInputSource(seq: 1, language: .korean, sourceID: ko2.id))
    let (o2, b2) = eng.toggle(now: 1)
    check(o2 == .switched(abc.id, attempts: 1))                     // ABC preferred over U.S.
    check(b2 == .setInputSource(seq: 2, language: .english, sourceID: abc.id))
    tis.currentID = ja.id
    check(eng.toggle(now: 2).outcome == .switched(ko2.id, attempts: 1)) // from Japanese, Caps goes to Korean
    tis.failNextSelects = 1
    check(eng.toggle(now: 3).outcome == .switched(abc.id, attempts: 2)) // retried once
    tis.failNextSelects = 5
    check(eng.toggle(now: 4).outcome == .failed(target: ko2.id, actual: abc.id))
}

@Test func duplicateAndStaleRemoteRequestsDoNotDoubleToggle() {
    let tis = FakeTIS([abc, ko2], current: abc.id)
    let eng = LanguageEngine(system: tis)
    check(eng.handleRemote(seq: 5, language: .korean, sourceID: ko2.id, origin: "A", now: 0) == .switched(ko2.id, attempts: 1))
    check(eng.handleRemote(seq: 5, language: .korean, sourceID: ko2.id, origin: "A", now: 0) == nil)   // duplicate
    check(eng.handleRemote(seq: 4, language: .english, sourceID: abc.id, origin: "A", now: 0) == nil) // stale/out of order
    check(tis.currentID == ko2.id)
    check(eng.handleRemote(seq: 6, language: .korean, sourceID: ko2.id, origin: "A", now: 0) == .alreadyActive(ko2.id))
    eng.resetOrigin("A")                                                                               // peer restarted
    check(eng.handleRemote(seq: 1, language: .english, sourceID: abc.id, origin: "A", now: 0) == .switched(abc.id, attempts: 1))
}

@Test func remoteMapsLanguageWhenSourceIDDiffers() {
    let tis = FakeTIS([us, ko3], current: us.id)                       // this Mac uses 3-Set and U.S.
    let eng = LanguageEngine(system: tis)
    check(eng.handleRemote(seq: 1, language: .korean, sourceID: ko2.id, origin: "A", now: 0) == .switched(ko3.id, attempts: 1))
    let none = LanguageEngine(system: FakeTIS([us], current: us.id))
    check(none.handleRemote(seq: 1, language: .korean, sourceID: ko2.id, origin: "A", now: 0) == .noSource(.korean))
}

@Test func ownSelectionsAreNotEchoedButUserChangesAre() {
    let tis = FakeTIS([abc, ko2], current: abc.id)
    let eng = LanguageEngine(system: tis)
    _ = eng.handleRemote(seq: 1, language: .korean, sourceID: ko2.id, origin: "A", now: 10)
    check(eng.sourceDidChange(now: 10.01) == nil)                    // our own select -> no echo (no ping-pong)
    tis.currentID = abc.id                                             // user picked ABC from the menu
    check(eng.sourceDidChange(now: 20) == .setInputSource(seq: 1, language: .english, sourceID: abc.id))
}

@Test func revertRestoresPreviousSourceAfterHold() {
    let tis = FakeTIS([abc, ko2], current: ko2.id)
    let eng = LanguageEngine(system: tis)
    _ = eng.toggle(now: 0)
    check(tis.currentID == abc.id)
    check(eng.revert(now: 0.4)?.outcome == .switched(ko2.id, attempts: 1))
    check(eng.revert(now: 0.5) == nil)
}

@Test func preferencesOverrideAutoPick() {
    let tis = FakeTIS([abc, us, ko2, ko3], current: abc.id)
    let eng = LanguageEngine(system: tis, preferences: LanguagePreferences(koreanSourceID: ko3.id, englishSourceID: us.id))
    check(eng.toggle(now: 0).outcome == .switched(ko3.id, attempts: 1))
    check(eng.toggle(now: 1).outcome == .switched(us.id, attempts: 1))
}
