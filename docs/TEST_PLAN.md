# Test plan

Three layers. Automated tests never stand in for the two-Mac scenarios in §3 — those stay "unverified" until a person runs them.

## 1. Automated (any Mac) — `scripts/test.sh`

| Area | Test(s) | File |
|---|---|---|
| Wire codec, malformed input | `everyMessageRoundTrips`, `codecRejectsMalformedInput`, `frameDecoderHandlesSplitAndCoalescedReads` | ProtocolTests |
| Pairing & authentication | `trustedPeersEstablish…`, `untrustedPeerIsRejected…`, `pairingRequiresBothConfirmations…`, `manInTheMiddleSeesDifferentPairingCodes`, `reflectedHandshakeIsRejected` | ProtocolTests |
| Replay / reorder / loss | `tamperedReplayedAndReorderedRecordsAreRejected`, `lossOnTheWireFailsClosedAndReleasesKeys` | ProtocolTests |
| Duplicate events / stuck keys | `duplicateDownsAndOrphanUpsAreDropped`, `releaseAllClearsKeysButtonsAndEveryModifier`, `keyUpFollowsItsKeyDownAcrossTargetSwitch` | InputTests |
| Event order | `eventOrderIsPreservedThroughCoalescer`, `schedulerPutsInputAheadOfBulk…` | InputTests, SystemLogicTests |
| Caps Lock state machine | `capsTapSwitchesOptimistically…`, `capsNonOptimisticDecidesOnRelease`, `capsPoliciesAndShift` | InputTests |
| Input-source state machine | `toggleUsesExplicitTargetsAndVerifies`, `duplicateAndStaleRemoteRequestsDoNotDoubleToggle`, `remoteMapsLanguage…`, `ownSelectionsAreNotEchoed…`, `revertRestores…`, `preferencesOverride…`, `classifiesCommonSources` | InputTests |
| Multi-display / multi-Mac geometry | `crossingToRemoteOnTheRightAndBack`, `clampHandlesGaps…`, `snapKeepsMinimumOverlap`, `edgeResistance…` | SystemLogicTests |
| Scroll / pointer profiles | `scrollProfileOnlyTouches…`, `pointerProfileIsLinearByDefault` | SystemLogicTests |
| Metrics (no fake values) | `percentilesAndRingBuffer`, `linkStatsRttJitterAndLoss`, `stutterDetectorFlagsFreezesNotStops` | SystemLogicTests |
| Reconnect policy | `backoffGrowsCapsAndGivesUp` | SystemLogicTests |
| Config migration | `configMigratesV1AndSurvivesBadFields` | SystemLogicTests |
| Compatibility | `compatibilityIsFeatureBased` | SystemLogicTests |
| Clipboard loop / files / update | `clipboardNeverLoops`, `fileAssemblyVerifies…`, `fileNamesCannotEscape…`, `updateVerification…` | SystemLogicTests |
| Diagnostics & privacy | `diagnosticsSeparateFactsFromLikelyCauses`, `redactorStripsPersonalData` | SystemLogicTests |
| Benchmarks | `hotPathBenchmarks` (seal+open+decode, key-state) | SystemLogicTests |
| Localization | `scripts/l10n-keys.py` (every UI key has Korean; findings have English+Korean) | — |
| UI (all 18 pages, light/dark, real model) | `UCFix --render-pages <dir> [--dark]` | main.swift |
| Real Network.framework | `UCFix --selftest-network`: loopback TCP, SAS pairing, order, coalescing Σdx, RTT, release on disconnect | SelfTest.swift |
| Real TIS switching | `UCFix --selftest-tis`: 20 explicit toggles verified + duplicate remote request no-op + restore | SelfTest.swift |
| Permission denied | App started without Accessibility/Input Monitoring: features off, findings UCF-101/102 shown, no crash | manual on a fresh account |

## 2. Single-Mac manual

1. **Caps Lock (Enhanced, tap/hold)**: grant Input Monitoring; disable the macOS Caps Lock setting; set policy "Tap switches, hold turns on Caps Lock".
   - Tap 50× while typing `가a가a…`: every tap switches; dashboard "switch failures" stays 0; first letter after each tap is in the new language.
   - Hold ≥ 350 ms: Caps Lock LED on, language unchanged (reverted).
   - Shift+Caps toggles Caps Lock. With Caps on, a tap turns it off without switching.
   - Type fast `한글` then tap Caps mid-syllable: composition behaves as with the menu switch (committed), no extra characters.
2. **Emergency**: in Independent mode press ⌃⌥⌘⎋ — app pauses, menu shows Paused.
3. **Sleep/wake, lock/unlock, Wi-Fi off/on**: event history shows recovery; no stuck modifiers.
4. **Conflicts**: run Karabiner-Elements / BetterTouchTool / Logi Options+ / LinearMouse / Mos; check UCF-701 and that keys/scroll still behave.
5. **Mouse stutter diagnosis**: move the mouse continuously 2 min on Wi-Fi with AirDrop open (AWDL active), then with AirDrop off/Ethernet; compare freeze counts and UCF-402.
6. **Long run**: leave running 24 h; record CPU/memory every hour from the Performance page (`ps -o time=,rss=`).

## 3. Two-Mac scenarios (required, not yet run)

Prepare Mac A (keyboard) and Mac B, ideally different macOS versions and one Intel.

**Korean/English switching with Apple Universal Control (Enhanced)**
1. Pair A and B (codes match). Sync = synchronized, policy tap/hold on both.
2. Move pointer to B via Universal Control; tap Caps on A's keyboard; type. Expect: B switched (dashboard on A shows B's source with ✓), no double switch, Caps LED off on B.
3. Repeat 100× alternating A/B focus; count wrong-language first letters (target 0).
4. Change B's source via its menu → A follows. Disconnect Wi-Fi on B, change A, reconnect → B converges once.

**Keyboard latency / stutter**
5. Native vs Enhanced vs Independent: type a 200-char pangram on B; note visible lag; record UCF-104/602 and RTT P95.
6. Hold Shift on A, move the pointer to B mid-hold, release: no stuck Shift on either Mac.

**Independent mode**
7. Turn Universal Control off on both; confirm the gate; arrange B right of A; cross edges both ways on multi-monitor A; check clamping to B's displays, scaling, double-click, right/middle/extra buttons, media keys, scroll (wheel and trackpad, momentum).
8. Kill Wi-Fi on A while a key is held on B → key released on B within the timeout.
9. Lock B's screen while controlling → input stops; unlock → works again; type into a password field on B → blocked.
10. Send a 1 GB file during fast typing → no keystroke delay; checksum verified; cancel mid-way → `.part` removed.
11. Clipboard text/RTF/PNG both ways; copy from 1Password → not synced.

## Pass criteria

All automated tests green; no stuck keys in any scenario; Caps Lock wrong-language rate 0 in 100 tries; UC Fix event processing P99 < 1 ms; idle CPU < 1 %; memory < 50 MB.
