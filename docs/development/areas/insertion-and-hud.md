# Insertion, pasteboard, and HUD focus

Read before changing text insertion, pasteboard capture or restore, selection capture, or which window holds key focus during a dictation.

## Platform facts

- **Insertion:** **paste is primary** — it lands across Electron/Chromium/native and undoes in a
  single ⌘Z. AX-insert/type are unreliable (secondary only; AX is verified by reading the field
  value back, else falls back to paste).
- **Context:** frontmost bundle id always available; **⌘C→pasteboard is the universal selection
  capture**; **browser URL via AppleScript/Apple Events, NOT AX** (AX returns nil on Chromium).
  Footgun: synthesized ⌘C has a settle-time race — wait for the pasteboard changeCount to bump (or
  retry) before reading the selection.

## Invariants

- **The recording HUD is key only while it is visible and cancellable** (`HUDState.holdsKeyFocus` and the
  take's `isCancellable`, through `HUDController.takesKeyFocus`); once the take starts acting, neither a
  render nor a click on the plate makes it key again. Separately, while the HUD's Cancel, Discard, or Close
  action is available, it **claims Escape from every app** as a Carbon hot key (`EscapeClaim`) and releases
  it the moment the action goes away (a take turning non-cancellable, a clicked voice-command choice, the
  HUD hiding). A take started by a double-tap trigger leaves focus with the app when that claim succeeds and
  takes focus if it is refused; a refused claim is retried on the next presentation, not on focus changes.
  With no claim, Escape is handled locally only when it is typed into the HUD itself.
  Synthesized ⌘C/⌘V/Return go to the key window, so the
  HUD (`HUDPanel`) must relinquish key focus before any selection-capture ⌘C or paste ⌘V —
  `HUDController.relinquishKeyFocus()` runs when a take begins acting (an insert's `TakeLease.beginActing`,
  an agent delivery, a voice command's first act), in `runOnSelection`, in `pasteLast`, and on every
  non-recording `render`. Take code reaches the HUD only through `HUDChannel`, never `HUDPresenting` directly.
  **Arming is deliberately outside this**: it shows no HUD (`ui_design.md` §5's timing contract — a
  panel before the mic is live invites speech it cannot record), so the panel is NOT key while the mic
  comes up and ESC does not reach us there. That is not a gap: `handleCommit`'s `.arming` case means
  the TRIGGER cancels an arming dictation — release for a hold trigger, second tap for a latched one.
  It also means a wedged bring-up can no longer swallow the user's typing, which it did when arming
  held key focus. Do not add an arming HUD to "restore" ESC.
  `CorrectionPanelController` solves the same problem by capturing `previousApp`
  + selection first, then orderOut → activate → wait → paste.
- **A paste is held only where the page plainly takes no text.** The insertion snapshots read whether the focused
  element is a page (`AXWebArea`) that answers that its value is not settable and that it has no editable ancestor
  (`ContextProbe.focusedState(readsText:)`, `TextTarget.plainlyTakesNoText`); any other role or an unanswered read is
  not that. When the press-time and the paste-time reads both say so, a paste mode sends
  no ⌘V: the words stay for Paste last dictation, the HUD says so with its Paste last button, and History records
  the take as failed with the reason (`TextTarget.pastesNothingInto`, `InsertOutput.Result.held`). The target
  decision, the pre-⌘V recheck and a Return are unaffected, and typing and AX-insert modes are never held. The
  accepted cost: a page that handles a paste on the page itself (a canvas or whiteboard taking pasted text as an
  object) reads the same way to Accessibility, so a take there is held too and lands with one click on Paste last
  dictation, which pastes without this check. Which browsers report a focused page body this way was not surveyed. Surveyed
  2026-11-27 over the apps running on one Mac: terminals (Ghostty, Terminal, iTerm) report a text area; windows,
  groups and apps that answer nothing are not pages, so they paste as before.
- **A clipboard snapshot is read in a child process.** Another app
  renders a promised flavor (a large image, typically) only when it is read, and macOS offers no bounded or
  cancellable read, so a read in the app blocks the main thread, and with it the HUD and every hotkey, for the
  whole render. `PasteboardSnapshot.read` runs `PasteboardReader`: a copy of the app binary started with
  `--read-pasteboard`, which reads the named pasteboard's `changeCount` and says it is ready, then sends its plain
  text and then every flavor. Starting and reading have a limit each: the child is killed when it isn't ready within
  `defaultStartupBudgetSeconds` (5 s, or the caller's read budget if that is longer), or when reading outlasts
  `readBudgetSeconds` (1 s), counted from ready. The first contact with the pasteboard server is part of the start,
  as it can be slow on a Mac short of memory and makes no other app render anything; a hung server is therefore given
  up on after the start limit. One read waits at most about 6 s. A paste reads again when a copy landed during its
  read, but only within the first second, and that read gets both limits in full: one cut to the time left would keep
  only the text (`aReadRepeatedLateKeepsTheWholeClipboardOrNoneOfItIsTouched`). For an on-device model the early read overlaps
  transcription; with a cloud model it starts once the transcript is back. A paste whose early read got nothing reads
  once more, so a declined paste can wait about 12 s in all (a second more if a copy made it read again), plus any
  earlier paste's pending restore. With a single
  1 s limit for both, a slow start alone declined the paste: the contributor of the split reported starts of the
  47 MB binary at 0.28–0.47 s at rest and over 1 s under memory pressure on an 8 GB Apple Silicon Mac, with about
  2,100 major page faults after some 100 s idle (reported 2026-12-22, not measured again here). Both reads keep the same number of flavor bytes
  (`maxSnapshotBytes`), so the in-process read, the fallback for a child that cannot start, keeps what the child
  would: a 26.6 MB TIFF alone on the clipboard was emptied by a paste while the child kept a smaller cap (downstream,
  2026-11-27), and an image-only clipboard of over 8 MB read in the app was emptied (downstream, 2026-11-30), which the
  app's smaller cap would do; the cap is no longer a cause of either (`aLargeImageIsRestoredWhole`,
  `aLargeImageReadInThisProcessIsRestoredWhole`). The accepted cost is on the fallback only: a large eager flavor no
  longer stops the read, so a promised flavor after it is rendered on the main thread if the render budget is not
  yet spent, and that render can run past the budget. A read in the app that its budget or its cap cut short logs
  which one and how many bytes it had (never the content), so a lost clipboard says why. A read cut short, or one over its cap, keeps the plain
  text, and says so (`PasteboardSnapshot.loss`). The clipboard operations report what they did to the take
  through one channel, `TextInserter.clipboardChanged`, bound to the take that started them: a paste or selection
  capture that accepts such a snapshot reports `notKept`, and a copy, or a paste into a mode that syncs the
  clipboard, that leaves the take's own words there reports `holdsTheWords`, which clears it.
  `DictationController.finish` adds what is left to the ending's completion or error line, keeping that ending up
  at least five seconds, and to its History entry as a "Clipboard" fact
  (`aPasteThatCouldKeepOnlyTheClipboardsTextSaysSo`, `aPasteThatLeavesItsWordsOnTheClipboardSaysSoAfterTheLoss`,
  `aClipboardOverTheSizeLimitKeepsOnlyItsPlainTextAndSaysSo`,
  `aClipboardThatCouldNotBeKeptIsSaidOnEveryEndingThatDoesNotLeaveTheWordsOnIt`). It says what the read could
  keep, not what a later restore did, which is still true when the user copies something newer first. A
  selection capture's restored snapshot, kept for the next paste, holds only what it put back, so that paste
  reports nothing again. A restore whose full write is refused, which also falls
  back to the text, happens after the take ends and is not reported. A read that got nothing in time (the owner
  is slow to render even its plain text, or the child was not ready within its start limit) returns
  nil and the paste is declined, keeping the user's clipboard; the words stay for Paste last dictation. Even a
  plain-text-only clipboard goes to the child: its types say nothing about whether its text is already rendered
  (`aSlowPlainTextOnlyClipboardIsReadInTheChildToo`). A full read through the child took 0.02 s, a 4 MB PNG
  included, in a Release dev build (measured 2026-11-27; the first launch right after the build took 0.87 s). A
  child that cannot start, or exits without an answer, falls back to the in-process read below, but only while the
  read's own deadline (`readBudgetSeconds` from its start) has not passed: with no time left that read would keep only
  the plain text, and the paste would lose the rest of the clipboard, so it is declined instead
  (`aHelperThatStartsLateAndDiesGivesNothingRatherThanOnlyTheText`).
  `DevCLI.handleFlags` answers the flag and sets the helper, so a host that never calls it keeps the in-process
  read. The child also ends itself after `childLifetimeSeconds` in case the app is gone. Tests:
  `aSlowImageInAnotherAppIsRenderedForTheChild` (a JXA script in its own process is the slow source; a
  slow provider in the test process would render on the test's own main thread),
  `aSourceSlowerThanTheDeadlineKeepsOnlyItsPlainText`, `aSlowPlainTextGivesNothingToRestore`,
  `aSlowHelperStartStillGetsItsFullReadBudget`, `aSlowHelperStartAndSlowImageStillKeepsPlainText`,
  `aHelperThatNeverStartsTimesOutAtTheStartupBudget`, `framesHandleEveryStateAndEventOrdering`. Other clipboard
  reads (the Agent mode's spoken "clipboard", `currentClipboardText`) still read in the app.
- **One clipboard transaction at a time.** `TextInserter.exclusively` serializes every clipboard snapshot: a
  paste holds it from its snapshot through the ⌘V and the registered restore, a selection capture through its
  restore, and a prefetch for its read. The read suspends, so without it a second paste could stage its scratch
  while the first reads, and the first would snapshot that scratch as the user's clipboard and later restore
  dictated text. A transaction waits for a pending restore's configured delay rather than forcing it, since a
  target that reads the ⌘V late would otherwise get the user's
  clipboard or the next paste's text. A prefetch takes the gate itself, so a paste awaits its prefetch before
  taking the gate, never inside it. Because a paste can now wait (on its prefetch, a pending restore, or a read)
  after the take's target check, it checks again just before the keystroke whenever it waited
  (`TextInserter.targetStillFocused`, set by `InsertOutput` from the same `decideInsertion`; Paste last dictation, a
  correction's paste and a selection capture don't set it and check only that the same app is in front). That check
  suspends, so the synchronous checks come after it, with nothing between them and the keystroke: the take
  still wants it, the same app is in front (`frontmostApp`), and the clipboard still holds the scratch (so a
  tool that rewrites every copy can skip a paste in a mode with a paste settle delay; skipping is the safe
  direction). The app starts the reader once at launch (`PasteboardReader.warm`), touching no pasteboard, so the
  first real read usually finds the binary in memory. That is no guarantee: macOS can drop its pages again when
  memory runs short, which the start limit is for. A
  discarded or replaced prefetch is cancelled, so it gives up its place in the gate. A selection capture takes the
  prefetch when it still matches, and leaves the snapshot it restored as the prefetch, stamped with the
  `changeCount` its own restore claimed, so the paste after it reads nothing. Reads that are not snapshots (the
  Agent mode's spoken "clipboard", `currentClipboardText`) still force a pending restore: they run inside the
  synchronous text pipeline. Tests: `aSecondPasteDuringTheFirstsClipboardReadWaitsAndRestoresTheUsersClipboard`,
  `aTargetThatReadsThePasteLateStillGetsThatPastesText`, `anotherAppInFrontAfterTheReadSkipsThePaste`,
  `aPasteThatWaitedOnTheClipboardChecksItsTargetAgainBeforeTheKeystroke`,
  `aCopyLandingWhileTheTargetIsCheckedAgainIsNeitherPastedNorOverwritten`.
- **The in-process read stays synchronous `@MainActor`.** It is the fallback when no helper is set or the child
  cannot start. `NSPasteboard`/`NSPasteboardItem` are main-thread-only: `data(forType:)` on a promised flavor
  drives CFPasteboard's cross-process XPC bridge, and doing that off-main corrupts the CF object graph and
  **PAC-traps** (`EXC_BREAKPOINT` in `__CF_IS_OBJC` ← `_CFXPCCreateXPCObjectFromCFObject`), a shipped crash.
  **`runWithDeadline`/`runWithBudget` are the wrong tool for any AppKit work**: `operation` is `@escaping
  @Sendable`, so it lands on the cooperative pool, and on expiry they only abandon it, so an abandoned render
  kept touching items the main actor then invalidated. With no suspension point a single `capture` is atomic
  against the clipboard; `renderBudgetSeconds` is checked between flavors, so one wedged flavor still blocks
  main for its whole render, which is why the child exists. Nested types do **not** inherit the enclosing
  `@MainActor`, so `capture`/`restore`/`restoreFull` each say so; a `SlowDataProvider`-style test sleeps on the
  main actor, so keep such delays just over the budget (~0.3 s).
- **Only a take that may paste reads the clipboard.** `Mode.mayPaste` decides, from the mode's output and
  insertion method (AX insert counts, since it falls back to paste); any other take reads the clipboard only when
  the user asks for it by voice. The read starts while the engine transcribes, once the press's mode is known
  (`startClipboardPrefetch`), as a task `beginScratchPaste` awaits, so nothing before the paste waits for it:
  routing, a rewrite, help and the Agent path run while it reads. It drains a pending restore before it reads,
  for the same reason `beginScratchPaste` does. The paste uses that snapshot once, only for the same pasteboard
  and only when `changeCount` has not moved; anything else, including a phrase that routes to a pasting mode
  after the transcript, is a fresh read. Every terminal drops the task.
- **A long agent roster lays out only the rows in view.** Once the roster needs a scroll view, its rows are a lazy
  stack, so showing and updating the HUD costs about the same with hundreds of conversations as with a few. As
  measured in a debug build on 2026-11-25, with 400 rows over five takes (show, three updates, transcribing,
  hide): 19 to 40 ms a take, against 160 to 300 ms with every row laid out. The harness that measured it was not
  kept: it only timed the takes, and a HUD that is never put on screen does not scroll, so it could not show
  whether the row in front is scrolled into view. Check that in the running app, with a few hundred rows and the
  conversation in front far down the list.
