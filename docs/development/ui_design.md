# KeyScribe — UX & UI Design Contract

> Canonical UX specification for the macOS app. Read with `design.md`, `../reference/config_schema.md`,
> `ui_components.md`, and `icon_design.md`. This document defines the user-facing product
> contract; implementation details do not override it.

---

## 1. Product posture

KeyScribe is a **quiet utility**. It stays out of the way while idle, gives immediate and
truthful feedback while dictation is active, and becomes detailed only when the user asks.

The everyday loop is one gesture:

```
Focus a text field → hold or tap the hotkey → speak → release → result arrives
```

The default user does not need to learn modes, model management, prompts, regular expressions,
or insertion methods. Those capabilities remain available and understandable in context.

### Non-negotiable UX rules

- Never imply that cloud processing, redaction, context reading, or history storage is more
  private or reliable than it is.
- Never hide a consequential state. The user must be able to tell which mode ran, whether a
  cloud request is in flight, what data category may leave the Mac, and whether text was
  inserted or copied instead.
- Do not put raw pipeline concepts in the default path. Say what the feature accomplishes;
  reveal implementation terms only in Advanced.
- Use the same wording for a concept everywhere. A privacy toggle, HUD badge, history badge,
  and help panel must describe the same behavior.
- Prefer a visible explanation to a warning dialog. Ask for confirmation only before actions
  that lose data, send a request, grant a permission, or materially change future behavior.

### Voice interactions and confirmations

A prompt adds another interaction to the voice workflow: read the question, decide, start recording
again, speak, and wait for recognition. Even a spoken “yes” adds interruption, latency, and another
chance of being misheard. A small dialog or a voice-answer option does not make that cost negligible.

Do not require a different mode or shortcut to answer a Voice Commands question. A necessary spoken
answer uses the same Voice Commands shortcut; ordinary dictation keeps its own purpose (see §5).
Do not require reaching for the mouse to complete a voice command. Reusing the shortcut preserves
consistency, but the additional recording cycle still needs justification.

Prefer clear intent in the initial command and explicit opt-in to a capability over repeated prompts
or first-interaction approval for every app. One-time enabling consent and confirmations for costly,
hard-to-reverse actions remain appropriate. A proposed prompt must explain the harm it prevents,
why predictable behavior or a clearer command cannot adequately address it, and the complete path
for answering it. Evaluate that path from the initial shortcut press through the final result.

---

## 2. First run

A cold install cannot perform the one-gesture loop yet: there is no on-device speech model, and
Microphone and Accessibility are not granted. First run is the **single
sequenced experience KeyScribe allows itself** — not a settings tour, not a feature wall, and not a
request for every permission at once. Its only goal is to reach the first successful dictation.

The sequence is short, and each step states its purpose in plain language:

1. **One sentence on what KeyScribe does**, then a single primary action to begin.
2. **Choose and download one on-device speech model.** Show its size and that it stays on the
   Mac; recommend the default English engine, and offer no legacy model. The built-in macOS model is an
   ordinary entry in the same picker (its action reads `Use <model>` instead of `Download`), never a
   separate shortcut, and every choice states its accuracy label; the selected model's card adds its processing speed. The picker opens on the recommended
   model unless the active model is one the user already downloaded and setup still offers — never on
   the built-in model just because it is active. Downloading is required — nothing can be
   transcribed without it. Progress attaches to the choice, not a separate screen. First run never
   offers cloud speech: while cloud speech is available in the build (§7 Speech Models), the step adds
   one quiet line above its action, “Hard for speech recognition to follow you? You can add a cloud
   model later in Speech Models.”, and nothing else; without it the step shows no such line.
3. **Grant Microphone, then Accessibility — in that order, each explained beside its request and
   asked just before it is first needed:** Microphone to hear you, Accessibility to detect a
   modifier-key trigger and place text. State what still works if one is declined. (A key+modifier
   trigger registers as a system hotkey and needs no permission; Input Monitoring is never requested.)
4. **Try your voice.** Land the user on a focused text field and let them produce one real dictation;
   completion unlocks only after one succeeds. The instruction names the user's **resolved**
   trigger (never a hardcoded key), and the trial owns that shortcut: an inline **Use a different
   key…** affordance changes the Plain Dictation trigger in place (it edits the Direct mode itself,
   the same data Modes edits — not a duplicate setting), and a Direct mode the migration left with
   no trigger leads with a choose-a-key picker instead of dead-ending. A low-prominence **Skip for
   now** stays available so a hardware or permission snag never traps the user; both it and
   **Continue** lead to the AI opt-in (the AI step's own Finish is one click, so no one is ever
   more than two clicks from done). Taking Skip still records setup as complete, so an incomplete
   setup is a supported, not a blocked, state.
5. **Optional: make rough dictation clear (BYOK).** A slim opt-in card shows a tiny rough-to-polished
   example, an **Add AI cleanup…** action, and a one-click **Finish**. Choosing to connect reveals the compact
   connection form in place. Speech set up in first run stays on this Mac, so only a rewrite leaves the
   machine here. Connecting the
   first service auto-enables and links the everyday rewrite modes, then lands on a short
   **playground** that shows exactly what the service does: the two headline rewrite demos —
   Cleanup and Edit Selection — each naming its real trigger and showing the user's own
   before → after the moment they try it. Dictation itself is not re-taught here (the trial already
   proved it), and Email-style spoken routing is not taught in first run because the suffix is hard
   to observe when it succeeds.

Each step states its purpose in roughly one line — the tone is fewer words, not more. The
permissions relaunch resumes onboarding at the **trial** (the step whose modifier tap the relaunch
exists to revive). A small **step indicator** (dots; the playground shares the AI step's dot) tracks
progress, steps **cross-fade**, and the intro waveform animates a gentle variable-color sweep — all
gated on Reduce Motion (static and identical to a still frame when it is on). Trigger keys render as
**keycap glyphs** in the trial and playground rows.

After first run, every other capability — dictionary, history, additional modes — is introduced
just in time, never as a wall. First run is the only exception, because the everyday loop (and the
one optional taste of rewrite modes) is otherwise impossible to demonstrate.

---

## 3. Progressive discovery and contextual help

Configure inline, explain briefly, open reference on demand. Each kind of content has exactly one
presentation, so every interaction has a predictable purpose:

| Content | Presentation |
|---|---|
| Essential controls, current status, required actions | Always visible |
| Brief explanation: what a control does, its limit, a data-sharing notice | Always visible, one or two short sentences beside the control (a `SettingRow`'s caption) |
| Instructions, examples, command lists, troubleshooting, detailed data flow | Help dialog, opened from a link that names it |
| Additional controls for an optional feature | Inline disclosure (`DisclosureSection`) |
| Diagnostic details and example results | Inline disclosure |
| Actionable warning or error | Inline beside the affected control (`IssueText`) |

A help dialog's link names what it opens (**What can I say?**, **How Claude Code connects**, **About reply
updates**, **What History keeps**), never a generic “Learn more”. A dialog holds no settings, so nothing is
configured in two places, and a disclosure never holds only explanation. When a brief explanation and a
dialog cover the same control, the brief one says what a person must know to decide, and the dialog answers
the rest without sending the reader to another dialog. Audit each explanation by its purpose rather than
converting one presentation into another wholesale.

The shared components are `Setting row with help` and `Help dialog` from `ui_components.md`. Do not use
unnamed info icons or tooltip-only explanations for information that affects data, privacy, or output.

### Required help locations

| Concept | Level-1 wording | Must explain beside the control or in its help dialog |
|---|---|---|
| Mode | “How KeyScribe handles this dictation” | How automatic selection, one-shot overrides, app rules, and spoken routing interact. |
| Cloud rewrite | “Improve text with a language model” | The provider/model, that only an explicit BYOK connection can run it, and the fallback result. |
| Best-effort redaction | “Hide recognizable sensitive text before cloud rewrite” | It is pattern matching, can miss content, disables all context, and does not make cloud use safe for every secret. |
| Context | “Send useful context with the rewrite” | Exactly which categories are sent and that they cannot be used with privacy mode. |
| Fragment | “Reusable writing instruction” | The fragment is appended to a mode’s rewrite instruction, in order; it is not executable code. |
| Dictionary | “Words KeyScribe should recognize” | Engine support varies; entries always help rewrite prompts when a rewrite is enabled. |
| Replacement | “Change a recognized phrase automatically” | Replacements occur before rewrite; regular expressions are Advanced. |
| Does (mode summary, read-only) | What the mode does, set by the template it was created from: dictation, replacing the selected text, or answering about it | The selection is copied after you finish speaking. Editing sends it to the rewrite service and replaces it; answering sends it with your spoken request, shows and reads the answer aloud, and never changes the selected text. There is no control to change it; create the mode from the matching template instead. |
| Insertion method | “How finished text reaches the target app” | Paste is the normal Settings behavior; Insert and Type are TOML-only compatibility escapes. |
| History | “Keep dictations on this Mac” | Recordings of your voice are never saved (a spoken reply kept for diagnosis keeps its generated audio); transcript and final text may be sensitive; per-mode exclusion and retention are available. |

### Help writing rules

- Lead with the user-visible effect, not the internal mechanism.
- State limits beside the benefit, in the same caption or the same dialog section.
- Use a concrete example for fragments, trigger phrases, regex, and redaction.
- Do not bury required permissions in an error after the user configured a feature. Explain
  them beside the setting and request them only when needed.

---

## 4. Visual language

### Character

Native, restrained, and precise. The interface should feel at home beside TextEdit, Terminal,
and developer tools: low chrome, strong hierarchy, no decorative gradients, no mascot imagery,
and no attention-seeking motion.

The visual system distinguishes three kinds of information:

- **Action:** neutral controls and standard macOS accent treatment.
- **State:** recording, processing, success, fallback, or error.
- **Data boundary:** local-only, cloud transcription, cloud rewrite, best-effort redaction, or
  context shared.

Data-boundary signals are semantic labels plus icons. Color may reinforce them but may never be
the only signal.

### Layout and typography

- Use macOS system typography and standard control sizes.
- Use a single comfortable settings column with section cards only where grouping materially
  improves scanning. Avoid a dashboard.
- Settings use a sidebar for top-level destinations and a content column with grouped rows.
- A mode editor is a detail page, not a modal with a long unstructured form. Its footer is an
  action row: **Duplicate Mode** leads, **Delete Mode** sits alone at the trailing edge in red with
  a trash icon and a confirmation dialog — the same destructive-action convention the Speech Models
  and AI Services editors follow (routine actions lead, the destructive one is trailing, red, and
  confirmed; never stacked with routine actions).
- The HUD is intentionally compact and uses sentence-case labels.
- Monospaced text is reserved for hotkeys, model IDs, regular expressions, and code-like
  examples. It is not body-copy styling.

### Color and icons

- Default states use the system label hierarchy and accent color.
- Recording uses a clear active accent plus motion; processing uses a neutral progress state.
- The recording accent is red on a dark HUD and a darker burgundy on a light one, so the dot keeps
  its weight against a light material instead of reading as a warning light.
- Every window — Settings, History, Add to Vocabulary, first run, About — follows the Mac's
  appearance. Only the HUD, the transient surface that floats over the user's app, takes the
  **HUD appearance** setting (Match System, Opposite of System, Light, Dark; default Match System).
  Opposite of System exists because an overlay sharing the app's appearance loses its edge against
  it. The HUD card also carries a visible hairline border in every appearance, heavier under
  Increase Contrast, and a pinned Light or Dark keeps the high-contrast variant.
- Local/cloud/redaction/context states use the `Data boundary badge` vocabulary. Do not invent
  a competing set of shields, locks, colors, or phrases per screen.
- Symbols support labels. A microphone alone does not mean “recording”, and a shield alone does
  not mean “safe”.

### Motion and sound

- Recording feedback starts on the same run-loop turn as capture.
- The input-level indicator is the only continuous HUD animation. It respects Reduce Motion by
  becoming a changing level value without bouncing or pulsing.
- Sanctioned onboarding motion (all Reduce-Motion gated, no artwork or sound): the intro waveform's
  gentle variable-color sweep and the step cross-fade between wizard steps.
- The HUD recording indicator's red halo and dot are level-driven motion; Reduce Motion falls back to
  the fixed-geometry intensity-only dot.
- Completion, fallback, and errors settle quickly; no celebratory animation.
- Start/end sounds are optional and must have equivalent visual feedback.
- "Other audio" chooses what happens to everything else playing while you dictate: **Quiet** (the default)
  turns it down but leaves it audible, **Mute** silences it, **Unchanged** leaves it alone. Quiet is the
  default because going fully deaf mid-dictation costs you a meeting you are half-listening to, and because
  audio still playing is the ambient cue that a latched recording is still running.
- Both Quiet and Mute work by *ducking* the output (the same call FaceTime uses), not by toggling the
  device's mute flag — so neither can strand the device quiet (a crash mid-dictation releases the duck
  automatically). The duck lands *after* the start sound finishes (ducking first would swallow the cue,
  which routes through the same output). So with the start sound **off** the change is instant — pick that
  for a dictation that feels immediate. The output device that was ducked is the one restored on
  completion, even if the default output changed mid-dictation.
- The same "Other audio" choice applies to everything Read Agent Replies Aloud and Ask answers speak (replies, notices, answers,
  "repeat that"; not the voice sample in Settings): the duck lands when the voice becomes audible and lifts
  a short grace after it stops, so a next reply that speaks within the grace does not pump the audio, while
  one still being prepared past it gets the audio back until it speaks. Stop gives the audio back at once, and so
  does a dictation that cuts a reply off or starts in the grace after one: its press keeps the audio down until recording starts, then the
  dictation's own choice applies.
  Changing the choice while a reply plays applies at once. The duck spares KeyScribe's own process, so the
  voice stays at full level. Dictation and reading aloud each hold the duck, and the output comes back up
  only once neither does; a dictation pressed over a reply carries the reply's duck until recording starts or
  the take ends, so on an output that is lowered the audio does not rise and fall in between.
- **Keep other audio unchanged** is a switch for the current output, named under its title ("On this output:
  AirPods Pro"), for headphones, where other audio usually does not reach the microphone. No output is left
  unchanged by default, and the Mac's own speakers (built-in transport with the speaker source) are never
  offered and a stored mark for them is ignored, since that is the choice that puts other audio into the
  transcript. macOS
  says nothing reliable about whether an output reaches the microphone (a Bluetooth speaker reports as
  Bluetooth, and a headphone jack names the jack, not what is plugged in), and a wrong guess puts other audio
  into the transcript. The choice is remembered per output and follows the output mid-take: switching to an
  output left unchanged lifts the duck there, switching away lowers the new output within one route check, and
  changing the choice mid-take applies at once. Settings names the output by its selected source when the
  device has several (speakers or headphones on one device), and follows both a new output and a new source.
  Replies and answers read aloud still lower an output left unchanged.

---

## 5. HUD

The HUD is a movable, transient status surface. It is not a transcript editor and it never
becomes a second destination for configuration.

### Moving the HUD

The HUD sits at one of a set of anchors: the corners and the middle of each screen edge, never
the middle of the screen. One anchor is saved and applied on whichever display the HUD appears, so the
position is not per-display. The spoken-reply panel uses the same anchor. Both appear on the display holding
the frontmost app's window: the HUD when each take starts, including one started while the last take's result
still shows, and the spoken-reply panel each time it opens. Neither changes display while it stays up; when that display is resized or rearranged it moves to the same position on it, and when the display is gone it moves to the display it now sits on, or the main one. With no frontmost window it uses the display it is already on. There are two ways to change the position,
and both write the same anchor:

- **Drag** the HUD, in any state including “What you can say”, or the spoken-reply panel, from anywhere but a
  button or scroll bar. A moment after the drag ends it snaps to the anchor nearest where its header was
  dropped, and both panels use that anchor from then on.
- **Move HUD…** in the menu bar opens a picker without starting a dictation.

**The picker.** The display the next HUD would use dims lightly and shows one marker at every anchor. That
display is the one holding the frontmost app's window, decided before the picker appears and fixed while it
is open; no other display dims or shows markers. A marker is a compact rounded button
named for its position (“Top left”, “Bottom center”). It marks a
choice, not the HUD's size, and it reads as a button before the pointer reaches it: a material fill, a
visible border, and a primary-colored label. Hover strengthens the fill and border, a press fills it with
the accent color, and keyboard focus adds an accent ring outside the border. The saved position carries a
checkmark, an accent border and tint, and is exposed to assistive technology as selected. Markers shrink
on a small display so that none overlap and all stay inside the usable area. There is no animation.

The middle of the screen holds the instructions, which are text and not a button or a card, so they cannot
be mistaken for a ninth position: the heading “Move HUD”, then “Click a position around the screen.”, “You
can also drag the HUD during dictation.”, and “Esc to cancel”. The drag line names dictation so that
nothing in the picker reads as draggable. The text is white with a shadow over a soft dark gradient that
is wider than the text block and fades out with no edge, so busy content behind it, such as terminal
output, never runs through the lines.

Clicking a marker saves that anchor and closes the picker at once; choosing the saved one just closes it.
There is no confirmation, preview, or Done button, and the next HUD appears at the new anchor. Hover and
keyboard focus change nothing. Escape, a click anywhere else (which is consumed, on any display), another
app taking focus, and a display being connected, removed, or rearranged all close the picker and save
nothing.

**Move HUD…** is available whenever nothing is in progress, including while the HUD shows a finished
dictation's message or “What you can say”, which is when a user notices the HUD is covering something.
Opening the picker then closes that message the way its own timer or Escape would, so nothing of it is
left behind. It is disabled while a dictation is arming, recording, transcribing, or being rewritten,
while a voice-command question is waiting, and while a reply is being read aloud. The picker never delays
work: pressing a dictation trigger, or anything else that shows the HUD or the spoken-reply panel, closes
it without saving first. Opening it records nothing, plays no cue, and changes neither the frontmost app
nor the next dictation's mode or conversation. **Reset HUD Position** (Settings ▸ Advanced) returns the
anchor to the default.

**Timing contract: the HUD never appears until speech spoken immediately after its appearance will
be recorded.** The HUD is the visual half of the start cue (start/end sounds are optional and must
have equivalent visual feedback), so it appears at the same instant the cue ends — never at the press.
Speech that starts with the press is recorded too, from the moment the mic delivers, and the cue stays in
the recording, because cutting it out would cut the speech under it. A trigger is therefore acknowledged by *silence*: nothing is shown while
the microphone is brought up, which on a cold Bluetooth route is 200–500 ms (a built-in mic with
sounds off is ~50 ms and reads as instant). Recording is the first thing the user sees; a failed arm
shows Error with no HUD before it; a dictation released or cancelled during bring-up shows nothing at
all. There is no "arming"/"preparing" HUD: a panel that appears before the mic is live grants visual
permission to speak before anything can be recorded, and users react to the panel appearing, not to its
label. A modifier-only shortcut starts the mic as the key goes down, before its chord grace ends, so the
macOS microphone indicator lights briefly when that key turns out to be part of another shortcut; nothing
from that press is kept. A Bluetooth headset input is the exception: it starts when the press is confirmed,
because opening its mic switches it to call mode.

### HUD lists

HUD text uses the same opaque foreground colors in every state: a strong title and a quieter, readable
status, detail, or hint. Light and dark surfaces keep enough tint to prevent the app underneath from
washing out either foreground. Increase Contrast gives secondary text the primary foreground. Shadows
belong to the surface, never to its text or controls. Warning text uses a darker amber in light appearance
and a lighter amber in dark appearance so its words remain readable as well as distinct in color.

Every list the HUD shows (the Agent session list, a voice command choice, “What you can say”, and the
spoken reply's text) is the same two surfaces, so a list looks and behaves the same wherever it appears:

- **The plate** holds the indicator, the title and status line, and the state's own controls. It is the HUD
  card, in front, with a soft shadow toward the list. It never moves when the list appears, changes height,
  scrolls, or leaves: its edge stays at the anchor.
- **The drawer** holds the list, its hint, and any buttons that act on the list (a choice's Cancel and
  repair action). It sits behind the plate, slightly narrower on each side, one material step away from the
  plate, with the same border rule under Increase Contrast and a tint that still separates the two under
  Reduce Transparency. It opens away from the anchored edge: above the plate for a bottom anchor, below it for
  a top anchor, and below it at the middle of a side unless only above fits. Only an empty edge of the drawer
  tucks behind the plate; rows, hints, headings and the scroll bar always start clear of it.
- **One row.** A number when the user answers by number, a 16-point mark only when it tells rows apart, the
  name, and a short detail at the trailing edge, orange when it means the row cannot be used. A choice or a
  phrase to say is never shortened: its name wraps, because two options can differ only in the middle and a
  phrase cut short cannot be said. Only the Agent session list keeps one line per row and truncates a name in
  the middle (the full text on hover, VoiceOver reads it whole), since its rows are status, not something to
  pick or say. When any row's name and detail do not fit side by side, every detail in that list sits under its
  name and wraps, so one list never mixes the two layouts and a detail that tells rows apart is never cut. The
  highlighted row has an accent fill; a clickable row fills on hover. VoiceOver reaches the plate before the
  drawer at every anchor.
- **One scroll rule.** A list as tall as its rows until a shared cap (the Agent session
  list also stops at five rows), then it scrolls inside the drawer with the scroll bar in the drawer's
  trailing margin. Nothing scrolls on its own except the Agent session list's move to the conversation in front.
- **One footer.** Every drawer ends the same way, outside the scrolling rows: at most one short line saying what
  to do now, with the real names, numbers and shortcut (a shortcut shows as keycaps), then the way out as a
  neutral button at the leading edge, with a choice's repair button before it. Escape does exactly what the way
  out does: **Cancel recording** while a take records (the Agent session list, or answering a choice,
  which keeps the question), **Cancel** while a choice waits or its answer is being processed, **Close** for
  “What you can say”. The spoken reply keeps its own controls on the plate. Repair buttons name where they go in
  a few words (“Microphone Settings…”). A plate alone has no footer: an ordinary
  recording stays as compact as it is (a hold-to-talk hand is on the key, not the pointer), and Escape still
  cancels it, the same key every list uses.
- Lists keep the HUD's usual width. A state with no list (an ordinary recording, the outcomes and their actions)
  is the plate alone. The drawer adds no animation: it changes with the panel's height.

### HUD states

Every HUD state, and the speaking panel, shares one header: an indicator in a 30 pt column, a title
and a status line. The title says what the take is: the mode
while an ordinary take runs and the outcome when it ends. Where the target is not on screen it is the
title instead: in the Agent mode, the conversation the take goes to, from recording through sending and the
receipt; in the speaking panel, the conversation being read. The HUD never names the app an ordinary take
types into: that app is in front of the user, the name cannot tell two windows of one app apart, and the
endings already say when the words did not land (copied, nothing to type into, a password field). The title
carries no icon. The status line says what is happening now. Completion notices use an amber notice
indicator, distinct from the error triangle, even when insertion succeeded; a failed completion keeps its
failure indicator. Recovery actions prioritize insertion permissions over rewrite settings, and Paste last
dictation over secondary service maintenance. Choice-panel Cancel is a neutral secondary button. An ending
that offers a button stays eight seconds, so the button can be reached.

The dictation HUD has a shared hint area. A mode's code can offer a short corner hint or a longer
instruction through its HUD presentation; there is no editable hint setting. The HUD chooses one hint:
recovery guidance first, a working Escape shortcut second, then the offered mode guidance. A hint belongs
to that presentation, survives recording-level updates, and clears when the next presentation replaces it.
A pending voice-command choice never inherits guidance from a different state it replaces.

The corner keeps quiet 10 pt text near the upper-right border with about an 8 pt inset, no keycap,
border, fill, or pointer interaction. It sits in the card's top margin, just above the title, and takes no
width from it: a title wraps only when it would without the hint. Its supporting gray becomes the primary
foreground under Increase Contrast. Longer instructions use readable secondary text below the status,
wrapping without truncation; the plate grows above the drawer rather than letting the text overlap it.
Focus changes never move the title.

While the visible HUD has an available Cancel, Discard, or Close action, it claims Escape from any app
and shows **Esc to cancel**, **Esc to discard**, or **Esc to close**. Clicking another app does not stop
that shortcut from working. The claim ends when the action becomes unavailable, including insertion,
noncancellable command dispatch, and a completed take. Ordinary takes keep their existing keyboard focus;
double-tap takes still leave typing with the target app when the Escape claim succeeds.

If the global claim fails, a focused HUD can still handle Escape locally. When focus leaves it, the hint
says **Click the HUD, then press Esc to cancel.** Clicking the plate restores its keyboard focus without
cancelling. A panel that intentionally stays non-key instead points to its existing **Cancel**, **Close**,
or **Discard Dictation** button. There is no new timer, polling, animation, or delay before work starts.

| State | Primary content | Secondary content | Available action |
|---|---|---|---|
| Ready (one-shot mode picked from the menu) | Mode name | “Next dictation” | None; replaced when recording starts |
| Recording | Mode name + a red level circle (halo + dot; Reduce Motion: intensity-only dot) | “Listening”, or “Listening — tap [trigger] again to stop” for a latched tap-to-toggle recording | Stop if tap-to-toggle |
| Recording (Agent mode) | The conversation in front's name (“[name], disconnected” when it is a disconnected conversation in front), or “No conversation focused”, + the level circle; VoiceOver reads “Recording to [name]”. After release the title stays that conversation until a name said in the take resolves to another, which then takes the title before anything is sent (“docs” over “Sending…”), and the receipt keeps it (“docs” over “Sent”) | “Listening” as above, then the open sessions as numbered rows (a small agent or host mark before its name only when the list mixes them, over the project, live state at the trailing edge, the conversation in front highlighted), then one short addressing example when another conversation can be named | As Recording; rows are not clickable while recording |
| Recording, near the limit | Same, plus an orange ring around the level circle that drains to empty | “Stops in 0:SS”, counting down | As Recording |
| Transcribing | Mode name (the conversation in the Agent mode) | “Transcribing”; “Using Apple Speech while [selected model] gets ready” when Apple Speech transcribes the take because the selected model is still being prepared (§5 Speech models getting ready) | Cancel when safe |
| Recording with a cloud speech model | As Recording | `Cloud transcription · [host]` when upload is allowed at the press; a take refused at the press has no badge and stays on this Mac. Past the upload limit, `On this Mac — too long to send`; recording continues to the normal limit | As Recording |
| Sending audio / transcribing with a cloud service | As Transcribing | “Sending audio to [host]…” before the request starts, then “Transcribing with [service]” once the request body is sent. A confirmed password field keeps the take local and says “Kept on this Mac — password field” | Cancel, or **Transcribe on this Mac** after the wait threshold. The button cancels just the upload and continues the same take with the Backup; the dictation shortcut still gives the busy cue |
| Loading the speech model (a load takes more than a second) | Mode name | “Loading speech model…”; “Using Apple Speech while [selected model] gets ready” while Apple Speech loads; “Getting [model] ready…” while the take waits for the selected model's preparation | Cancel, as Transcribing |
| Waiting for Check Audio (a dictation committed while a check the user started in History holds the speech model) | Mode name | “Waiting for Check Audio to finish…” with the **Esc to discard** hint. After 10 seconds it turns to the error triangle and says Check Audio is taking longer than expected, the recording is held until the check ends, and quitting the app discards it (quitting cancels the take) | **Discard Dictation**; Escape does the same from any app (claimed without taking key focus, so typing elsewhere is not swallowed). Transcription resumes on its own when the check ends |
| Waiting for a slow agent page (Agent mode: a moment after release the page in front has not said which conversation it shows, while its host is connected and nothing else named the front) | Mode name | “Waiting for [host] to show its conversation…” with the **Esc to cancel** hint, for at most a few seconds; when the page has said it is not focused, “Click in [host]’s message box to send…” instead | Cancel, as Transcribing (Escape, or click the HUD and press Esc); the words are kept for Paste last dictation. While the line asks for a click, a click or key asks the page again instead of ending the wait; otherwise a click or key ends it. The take goes on to the conversation the page then names, or fails as below |
| Voice command opening an app | Mode name | “Opening [app]…” only while “open” starts an app, then “Looking in [app]…” while its tabs or sidebar fill; “switch to” never starts one, so never shows it | None; shown only once the command is acting, so it is not cancellable and does not take key focus away from the app being opened |
| Rewriting | Mode name | “Rewriting with [connection name]”. Boundary badges: `Cloud rewrite`, then `Best-effort redaction` or the exact shared context categories | Insert without rewriting after timeout (the shortcut does the same once it is shown) |
| Answering (a `speak` mode) | Mode name | “Answering with [connection name]” and the same badges as Rewriting | Escape cancels; nothing is inserted |
| Complete | “Inserted” | Mode name, followed by “Spoken edits: …” naming the live edits that ran, each once in the order first used with a count when repeated (“Spoken edits: new line ×2, scratch that”), so a user can tell a spoken edit worked; it stays five seconds. A copied completion keeps its explanation first and names the edits after it | None; dismiss automatically |
| Target changed | “Copied instead of inserting” | “Focus changed while KeyScribe was working”, or “Accessibility is off — copied to the clipboard. Paste with ⌘V.” when the copy is due to a missing Accessibility grant | Paste last dictation; when Accessibility is off, **Accessibility Settings…** instead, since synthetic ⌘V can’t fire (the same for every ending copied for that reason) |
| Nothing to type into | “Nothing to type into. Paste last dictation has it.” (the error headline) | none; nothing is pasted and the clipboard is left alone | Paste last dictation |
| Stopped at the limit | “Stopped at the [limit] limit” (e.g. “5-minute”) | “Inserted without rewriting — dictate again to continue” when the mode rewrites, “Inserted — dictate again to continue” when it does not, or the copied explanation | Paste last dictation when copied |
| Rewrite fallback | “Inserted without rewriting” — or “Copied without rewriting” if the target also changed; “Dictation failed” when the local text then could not be inserted | A short cause, such as “The model reached its output limit while reasoning.”, or “Rewrite could not be completed” when none was recorded. History keeps the full reason and advice. When copied, the focus-change or Accessibility explanation comes first. Stays five seconds when it carries a reason | AI Service Settings… opens the affected service when the failure names one. Paste last dictation also remains available when copied and Accessibility permits it |
| Rewrite skipped | “Inserted without rewriting” — or “Copied without rewriting”; “Dictation failed” when the local text then could not be inserted | “You skipped the rewrite after 17.5 seconds.”, timed from when the rewrite started. The user chose this, so a delivered skip has its own neutral indicator, never success or failure styling; a failed delivery shows the failure styling first and keeps this line as context. When copied, the focus-change or Accessibility explanation comes first. Stays five seconds | No AI Service Settings… action. Paste last dictation remains available when copied and Accessibility permits it |
| Reasoning setting not applied | The completed state’s own title (“Inserted”, or “Copied instead of inserted”) | “Reasoning setting not applied.” followed by a plain explanation naming the service and model — e.g. “[service] didn't accept a reasoning setting for [model], so the model uses its own. Rewrites may be slower.” Stays five seconds | None. Carried by the completion itself — never a second, delayed HUD that a following dictation could cancel unseen — once per connection and model each time the app runs. Shown when a requested reasoning setting had to be dropped and the service did not confirm the model used no reasoning, when no lower level was accepted, or when the model reasoned with reasoning off. Also shown when an OpenRouter route could only be found without guaranteeing the setting. Never after a fallback, whose reason already says what happened. On a copied completion it follows the explanation of where the text went, which is read first |
| Clipboard not kept whole | The ending’s own title | “Your clipboard was too large or too slow to read in time, so only its text could be kept.”, or “… so it could not be kept.” when it held no text. On a completion it follows any reasoning notice and the completion stays five seconds; on an error it follows the error’s message, and the error stays at least five seconds | None. Recorded in History as a “Clipboard” fact on every ending that writes History. Shown when a paste or selection capture of the take read a clipboard over the size limit or slower than the read allows. Not shown when the take leaves its own words on the clipboard (a copied ending, or a paste into a mode that syncs the clipboard), and only in History on endings with no completion or error line (a rewrite fallback, a skipped rewrite, the length limit, an answer read aloud) |
| What you can say (any mode) | The mode's name with a neutral `info.circle` in the recording icon's place (no green, no pulse), and “What you can say” beneath it; an agent mode adds “Unnamed instructions go to name” or “No conversation focused. Open one, or name a conversation in your instruction.” | The phrases for that mode, each with what it does, in ordered groups, each under a small heading that VoiceOver reads as a header; an empty group is not shown, and the status line sits above every group. **Commands** come first, ordered by task as the cheat sheet orders them. In an agent mode: send (“tell” and a name with an instruction, an instruction with no name, “ask” and a name with a question, and “tell conversation one …”, which says it uses the numbers shown while recording, since the help appears after the take), then “open”, “check on” a conversation and all conversations, “rename this conversation to …”, “repeat that” and “that sounded wrong” while Read Agent Replies Aloud is on, and “go back” and “…. cancel” (said last, after a pause) last. In every other mode, Commands holds only “…. cancel”, saying what it does not do there (nothing inserted, changed, or asked). In Voice Commands: “open” and “switch to” with apps that are running, “open” and a running app followed by “…” while **Find items in apps** is on (a running app whose tabs the command reads, from the same set of apps it reads, when one is running, worded “Finds the open tab or window in … that best matches what you say”, otherwise the first running app, worded “Finds a window or sidebar item you name in …”), the two reply commands while replies are read aloud, and “go back” and “cancel” last. **Saved commands** (Voice Commands only) lists every saved place and saved action with its verb and sample input, alphabetically. **Spoken edits**, when the mode has spoken edits on (in an agent mode too, worded for the message being sent), in a fixed order: new line, new paragraph, tab, “scratch that”, “insert clipboard contents”, “insert clipboard as code”, “begin verbatim … end verbatim”. **Replacements**: the mode's replacement rules as verified examples (a pattern rule shows the phrases its own pattern matches completely, an open-ended capture as “…”; a pattern outside the supported forms is left out), alphabetically, each kept only when running it through the mode's own text stages, up to and including its rules, gives that output, so a rule a spoken edit or help itself would beat is not shown, while later polishing (numbers, the dictionary) never hides a rule that works; a rule never appears under Commands. **End your dictation with**: other modes’ spoken suffixes, alphabetically, each shown as “… ” and the configured phrase exactly as written, one per mode, and only a phrase that routes there from this mode; a pattern phrase is left out. Each command has one row and one phrase: other wordings stay on the cheat sheet's “Other ways to say it” page, and every command on a mode's main cheat-sheet page has a row. No row shows a bracket placeholder or an invented app or conversation name: agent rows use the name of the conversation in front, or another conversation's when none is, and leave out the name-led and numbered rows when there is no conversation; free text shows as “…”. A row that cannot work right now keeps its place and says why: “repeat that” notes “There’s nothing to repeat yet”, and with no conversation in front the unnamed instruction and the rename note “Open a conversation first”. Every mode has at least the cancel row, so the list is never empty. An edit-selection mode shows only that row and how to give an instruction (“Select text first, then say how to change it …”), since its words are an instruction, not text the stages change. The list is a HUD list (§5 HUD lists): the phrase is the row's name and what it does is its detail, and the plate never scrolls. There is no “Show more”. Invisible output reads “New line”, “New paragraph”, “Tab”, “then presses Return”; a whole-take rule notes “Say alone”. | **Close** in the footer; closes after about 15 seconds, stretched for a longer list (the base time for every ten rows, up to three times it), held while the pointer is over it and not timed at all while VoiceOver runs; Escape closes it from any app while it shows; the next recording replaces it. Never takes key focus, never read aloud, nothing sent, run, inserted or recorded in History. Outside Voice Commands the words are kept for **Paste Last Dictation**, and a line below the list says so (“Paste Last Dictation types what you said.”), so a reply that happened to be these words is not lost. Shown for a whole take of “what can I say” or “show commands” (optional “please”), checked before any rule runs; a longer take is ordinary text. In a mode that answers questions, “what can I say” is the question and goes to the mode like any other; “show commands” still shows the help. While a voice command choice waits, the request is that choice's answer: the choice stays and its note says how to answer |
| Voice command ran (Voice Commands mode) | Where it went — the app, the place and its browser (“Gmail · Google Chrome”), or the window and its app (“Budget — Numbers · Numbers”) — or the script or shortcut it ran (“Deploy”); a script that reported a result shows that message instead (“Switched to Inbox”) | “Voice command”, or “Started, still running” when the action has not finished; under a reported result, the script's name. A script's informational result (“Nothing waiting”) shows as an Advisory instead, with no failure styling. A window that closed, moved to another desktop, or could not be confirmed in front, and a search where some app did not list its windows, show an Error saying so (Accessibility off adds **Accessibility Settings…**). A browser that refused control, and a script whose error output carries the Apple Events not-permitted code (`-1743`) on an error line, show an Error with **Automation Settings…** (“Manager couldn’t control another app. Check Automation access for [app].”, followed by the script's denial line, which names the app that refused, even when later error lines follow); the button only opens that pane, never retries or asks again. A browser whose permission prompt is still up shows an Error (“[browser] is waiting for you to allow [app] to control it. Answer the prompt, then try again.”) without an **Automation Settings…** button, since the prompt is already up. If an action later fails, an Error naming the failure follows unless a dictation is in progress or a voice command choice is on screen, in which case History alone records it | None; dismiss automatically |
| Voice command needs a choice (Voice Commands mode) | “Which one?” for apps, places, and a script's own options, “Which action?” for `run` | A HUD list (§5 HUD lists) of numbered rows, each a name with a detail that tells it apart (app, browser and host, app identity where names repeat, a window's app plus its document or site when two titles are the same, Script/Shortcut, or the name of the script that offered the option), then the footer: how to answer right now (waiting: “Press [shortcut] and say “two”, or click a row.” with the real Voice Commands shortcut as keycaps; while answering: “Say a number, such as “two”.”; while the answer is processed, no line, since the plate says so) and Cancel, led by one line when window rows still read the same (“Same name; the lower number is further forward.” within one app instance, else “Same name; these windows can’t be told apart.”) | Click a row; Cancel. Stays until answered, dismissed, or idle for the timeout |
| Voice command not recognized (Voice Commands mode) | “Command not recognized” | What the speech model heard, before any replacement: “Heard “stitch to Mail”” — omitted when the target was a password field | None; dismiss automatically |
| Voice command matched nothing (Voice Commands mode) | What found nothing: “No script or shortcut is called “sorb legs”.”, “No matching app, place, or window found for “kiwi”.”, or “No open tab matches …” | The heard excerpt, under the same rules as above | None; dismiss automatically |
| No speech (real audio, none spoken) | “No speech detected” | Mode name | None; dismiss automatically |
| Nothing heard (mic muted/dead) | “Nothing heard — check your microphone” | — | Microphone Settings… |
| Error | Plain-language failure | Single next action | Retry, open permissions, Speech Models… when the selected model is not installed or not ready yet, or dismiss as applicable |
| Config problem (after an external edit, or a Settings change that couldn't be saved) | “Couldn’t read [file] — [parser message] — previous version still in use” (or “— ignored until fixed”), or “[file] — “[key]” (did you mean “[key]”?) has no effect”, or “Couldn’t save settings.toml — [reason]” | — | None; dismisses automatically. During a dictation it waits until the dictation's result has shown, and is shown only if the problem still stands |
| Settings replaced (after an edit to `settings.toml` that sets something else, while app-wide changes made in Settings were not saved) | “settings.toml was changed outside [app], so its contents replaced Settings changes that hadn’t been saved. Check Settings and make them again.” | — | None; dismisses after eight seconds. Shown in place of that reload's config-problem notice, which Settings still lists. During a dictation it waits until the dictation's result has shown, or until a cancelled dictation ends; a dictation that ends on a question shows it as the question's note |

**Cloud speech fallback and cancellation.** An ending with a notice line says why upload was refused, or that
it may have been received, when the Backup transcribes instead. A known password field shows the keep-local
status during transcription, not a fallback notice afterwards. Cancelling after the request started says where
the audio was sent or may have been received; when the take can appear in History, its audio receipt stays there
without any transcript. Cancelling earlier still dismisses the HUD. A take that sent or may have sent audio
and has no other History entry keeps its audio receipt without text. VoiceOver announces the recording badge
on entry for all modes.

**Config problems.** The HUD names only problems just introduced — each new unreadable file, unread key, or
settings file that couldn't be saved once, never during a dictation: one that arises during a dictation is named
once what the dictation ends on (its result, or Help) has left the HUD, if it still stands, or becomes the note
of a question the dictation ends on. Settings → Advanced keeps listing every current
problem until it is fixed, and an unreadable file also stays in the menu status. An unread key is an advisory, not a
failure: it shows with an info icon rather than the error triangle, and a batch that includes an
unreadable file shows as the failure. While a voice-command question is waiting, the announcement becomes
the question's note instead of covering the list.

**Recording limit.** A single take has a length limit, which can be shorter for a speech model that
loses accuracy on long takes (`design.md` §4.8); the countdown and the stopped-at-limit copy always name
the limit that applied. Reaching it ends the take
the way a release does — the recording is transcribed and inserted, never discarded. The warning
reuses what the Recording HUD already shows rather than adding to it: in the final stretch a thin
orange ring drains around the level circle and the “Listening” line becomes a countdown. VoiceOver
announces the countdown once when it begins, not every second. A take the limit stopped is inserted
without the AI rewrite. The completion state says a rewrite was skipped only if one was due, so the
user never mistakes a raw fragment for a rewritten result. An edit-in-place take stopped by the limit leaves the selection unchanged and
says so as an Error. It adds that what was said is in History only once that entry has been
confirmed saved, so a failed save never sends the user looking for an entry that does not exist. A take
stopped by the limit never presses the mode's Return, including a take that is only a spoken Return
command; the latter reports “Stopped at the [limit] limit — Return not pressed”. An agent take stopped
by the limit is never sent, since sending submits it: an Error says so and points to Paste last dictation for
what was captured. An agent take whose microphone stopped never selects or opens a conversation either;
it reports that the command did not run.

**Agent session list.** A recording in the Agent mode lists the open sessions so the user
can address one. Its displayed and spoken name is the name the user sees for it: the user's KeyScribe
override, else what herdr shows on its pane (the pane title a herdr hook sets, else the pane's label), else
the name the user gave the agent in herdr, else the agent's explicit conversation name, else its herdr tab,
else its workspace, else a name generated from the project folder, or from the agent's name while a host has not
said which folder a new conversation is in yet (replaced by the folder's name once it does; a name no one could say
is never kept). The pane comes before the agent's own
name because that is what the user sees in herdr, and an agent's own name may be a title it generated. A
deliberate name for one conversation beats a place that can hold several. The same order applies to the
other places a conversation can run in, closest first: a tmux window the user renamed and a tmux session
the user named (only while tmux shows its status line, and a window name only while tmux does not let
programs rename windows), a Zellij tab the user renamed (a Zellij pane title follows the program's own
title, so it is not a name), a bb thread's title as bb shows it, a Codex conversation's title, a user-set OpenCode title, a Pi Roam
conversation's sidebar name, an Ultimate
standing agent's handle or a title the user gave an Ultimate conversation (never one Ultimate generated; an untitled
Ultimate branch is called `ultimate` and the number Ultimate shows, `ultimate 61` for #61, which stays one of its
other names once it has a title, and a number after `ultimate` that names no listed conversation holds; its current sidebar title
is also an explicit address after “tell”, “open” or “check on”, including generated titles), a Ghostty
terminal or tab name the user set (a tab only in a window without splits, since Ghostty does not say which
split belongs to which tab), and an iTerm tab title the user set. A title a program writes into its
terminal is never a name, and a terminal app is read only when it already allows the app to script it,
so naming never asks for access: saying “open” and a conversation's name there once asks for it. A read of
the terminal app that fails or is not allowed drops only that app's names (keeping its last answer after a
failure) and never makes the conversation's place unknown. Terminal and Warp offer no name the user provably set, so they give none.
Each place is described in its own words (“tmux window backend”, “Ghostty terminal Architect”). A
conversation that runs in herdr inside a named terminal tab gets the herdr name first and the tab after
it. A read that fails keeps the names the conversation had; a conversation that never had a place answers
that it has none, so a failing read never holds dictation for a user who named nothing. A newly named or
renamed terminal tab is read again at the next press of an Agent shortcut, and every second while Settings is open.
A name around several conversations, such as a tab holding a tmux client with several agents, is a shared
label and asks. Two panes showing the same
title or label, and two herdr agents whose names sound the same (on separate herdr servers, or differing
only in punctuation), are qualified by their agents like a shared place label, and the bare name asks. Names use the same normalization as Rename. Duplicate names gain a
distinguishing word; an arriving native name never steals an existing handle. Native names and place
labels that cannot be addressed under the reserved row grammar fall through to the next source (a pane to
its tab, then its workspace) before the project. A native rename or a renamed place updates an unaliased
conversation for the next take; a KeyScribe override keeps winning. A tab still on its default number and
a pane never renamed give no name.

A tab or workspace label that covers several conversations names each of them by the label and its agent
(workspace `cos` holding a Claude and a Pi conversation gives `cos claude` and `cos pi`), and two of the
same agent then gain a distinguishing word. A conversation whose pane has its own label still counts, so
workspace `cos` with a pane named `pi` and one unnamed Claude pane gives `pi` and `cos claude`. A pane title,
agent name or conversation title several conversations share is qualified first by the workspace label that
tells them apart, and only by the agent when their workspaces don't (none, the same one, or the shared name
itself): `marvin` in workspaces `cos` and `web` gives `cos marvin` and `web marvin`, while `marvin` twice in `cos`
gives `marvin claude` and `marvin pi`; a shared name that is the agent's own (`@ultimate` twice) is not
qualified by the agent again and takes a distinguishing word. A host's project (Ultimate's) counts as the
workspace that tells conversations apart, but never names a conversation or answers to its name on its own.
A name already given in one of these forms keeps it. When a live conversation's name changes (the agent
reports a new title, its place is renamed or first read, or the user renames it), the name just before still
reaches it while no other conversation answers to that name, as its name or as a place label it shares, so a take said with the
name the user last saw never falls back to a shorter name that is only its first words. A rename also keeps
the name a change the user did not make had replaced, such as a folder name a tmux session took over, and Use
Default Name keeps the name the user had chosen. A
previous name survives an app restart or update while the conversation runs; one that several conversations
had asks which was meant. Said bare,
such a label never picks one: “tell cos to run the tests” and “cos, run the tests” are held and ask
““cos” could be “cos claude” or “cos pi”. Nothing sent.”, adding “Name the panes in herdr to tell them apart.”
when only a distinguishing word separates them. This holds for messages, open, and questions alike. Two
places with the same label, even on separate herdr servers, are one spoken label listing all of their
conversations, and so are two separate places with the same label, each holding one conversation (two
workspaces named `cos` give `cos claude` and `cos pi`, or a distinguishing word for the same agent). A lone
conversation under the label is just `cos`; when a second conversation opens there,
it becomes `cos claude` for the next take, and it keeps that name after the other closes, so the full name
the user learned keeps working (words after a name are the message, so “tell cos claude …” would otherwise
send “claude …”). The qualified name also survives restarting the app while the conversation runs. With
only that conversation left, the bare label reaches it. A new conversation that
opens alone under the label is `cos`. A disconnected conversation still counts.

Each conversation shows one name, and the other names the user deliberately gave it still reach it: its
herdr agent name and its pane label, which reach it like a name. A pane
titled `marvin` whose agent herdr calls `cos` is shown as `marvin`, and both “Ask Marvin what we should do
next” and “Ask cos what's outstanding” reach it; a particular agent named `cos` also beats a workspace label
`cos` several conversations share. A pane title or bb thread title that lost to a KeyScribe name, and the agent's own
conversation name when a herdr name took its place, may be text nobody chose, so they reach it only when
said in full after “tell”, “ask” or “open”, as do the opening words bb shows for a thread it has not titled,
which are never a shown name; part of one is ordinary message text, because such names are
task phrases that everyday instructions start with. A tab or workspace label of one conversation that lost to a higher name
does not deliver: after “tell”, “ask” or “open” it holds, ““chief” is the herdr workspace label of
“marvin”. Nothing sent. Try “tell marvin, …”” (“ask marvin, …” when the user said “ask”), and History keeps the line without the suggestion, which appears only while
that conversation can take a message. Another name two conversations have asks which one, and one equal to
a conversation's shown name reaches that conversation. Renaming a conversation to another one's other name
is refused as taken. The conversation list shows the other names under the place (“Also answers to
“cos””), as does the Rename sheet after where the name comes from, and receipts, spoken replies and retry suggestions always use the shown name. A pane title is
display text a hook can change: a take uses the names frozen when its recording started.

Place labels are read in the background when a conversation connects, when the listed conversations
change, and when a recording that could go to an agent starts; while Settings is open they are also
read every few seconds while a conversation runs in a named place and less often otherwise. A tab renamed
since the last read takes its new name at the next recording, which reads the labels again. A take resolves
against the names frozen when its recording started, plus any new name a read during the recording gave
one of those same conversations: the conversation in front at the start and the row numbers never change, and
a new name never takes a frozen one or adds a conversation. When the take is resolved while a read is
still running, it waits for that read up to a second. A take that would go to the conversation in front
is held, “Couldn’t check conversation names yet. Nothing sent. Say it again, or start with “tell” and a name or
conversation number.”, if the read still has not finished or the first read of one of the listed conversations has not
finished, because its first words may be a name that read did not deliver; a take that named a known
conversation goes ahead. A read that finishes but fails never holds a take: the conversation keeps the names
last read (or its remembered name), and Settings and the Rename sheet say “Couldn’t read its herdr names
since 3:42 PM. Using the names last read.” from the first failure until a read works again. So a pane renamed just before recording is reached by its new name. A failed read keeps the names last
shown, and so does a read that cannot tell which pane holds the conversation, for that conversation alone;
only a read that shows the label gone, or herdr reporting the pane closed, changes the name. After a
restart, a conversation keeps its remembered name until its place has been checked. A new conversation in the same pane gets
the pane's name once the old one has closed, and nothing else of the old conversation: its held messages,
spoken replies and disconnection stay with the old one.
Automatically generated titles never rename a conversation. For Claude Code, custom names are kept
separate from generated titles. For
Pi, the name is the session name its user set (`/name`), as the connector reports it; for omp, the name its
user set (`/rename`), never the title omp generates, read by the connector at each run boundary because omp
announces no rename; for Copilot, the name its user set (`/rename`), as reported by the connector.
A recording HUD row carries one small mark before its name, and only when it tells the rows apart: when the
list mixes agents, each row's agent mark: the symbol the agent's own definition gives
(vector artwork for a built-in integration, otherwise its supplied glyph), else the
shortest start of the agent's name that no other agent in the list shares (“Cl” beside “Co”) on a color taken
from its id, so a new agent needs no artwork; otherwise, when the
list mixes host apps, the app's icon. A list of one agent in one host shows no marks. An unknown host does not
confirm a uniform roster. VoiceOver reads the agent's name with the row.
Recording rows stay on one line: number, optional 10 pt identity mark, spoken name, and a live status only when it differs from Ready. Rows are 28 pt high, with the same five-row cap and frozen order. The full spoken name, agent identity when shown, and working directory are available on hover; VoiceOver retains the project and full state. Directories and generated titles remain in conversation details and search results instead of taking a second line in the recording roster. A connector that can
show it labels its own session with the same name (the name in quotes on the agent's status line, after the
connector's name, which Claude Code adds and the Pi connector writes itself), so the
terminal on screen can be matched to its row; the label is display only and never renames the agent's
conversation. While the session runs a connector older than the one the app ships, the label adds the step that
loads the new one (“docs” · Update: /reload-plugins, or `/reload` in Pi, or a restart where the agent has no reload
command), and a long name is cut short with an
ellipsis so the step still shows. A bb thread shows the same name on its row in bb's sidebar when its bb title differs, only while the app that
named it is running: a plugin that finds that app quit or relaunched, or is retired, stops showing the names it
was given, since nothing could correct them, and shows them again once the app sends them. A brief loss of the
connection to the same launch keeps them.
Installing the bb plugin turns on bb's row details for that, says so in the consent sheet, and records
which of bb's switches it changed. The switches are changed once, so a user who later turns them off keeps
them off. Uninstalling offers a second destructive button, "Uninstall and Turn Off Row Details", but only when
the install changed something; plain Uninstall leaves bb's switches as they are. Renaming a bb thread, spoken or in Settings, also sets its bb title,
because there the user chose the name; a name KeyScribe made up is never written to bb. The user can address a conversation by starting the take with “tell” and its name or its number (“tell docs run the
tests”, “tell conversation two …”); the “tell” (or “please tell”) is optional (“docs, run the tests”), and “conversation” or
“session”, which mean the same everywhere the spoken grammar takes that word, may come before a name as before a number (“session docs,
run the tests”, “open conversation docs”) — a sentence about sessions, such as “Session timeout is too short”, is
still a message, and a conversation whose own name starts with “session” or “conversation” matches whole first. A row number
always needs “conversation” or “session”, and “conversation two” is always row two,
even beside a conversation named two. A name made only of number words — the words a row number accepts,
including “to”, “too” and “for” — is reached only with “tell” or “open”, because a take that starts with a
number is ordinary prose: “One more thing: …”, “For the record, …” and “Two tests failed” go whole to the
conversation in front. A number never falls back to a row: “tell two …” or “open two” with no conversation
named two is held with “No conversation named “two””. A name with other words is matched without “tell”,
longest first, so with conversations named two and two bugs, “two bugs, run tests” addresses two bugs. That
has a deliberate cost: “Two bugs are left in the parser” is also an address to two bugs, with “are left in
the parser” as its message, just as “Backend is failing” addresses backend. No guess is made about whether
the name was meant; the session list shows the names, and renaming one avoids the clash. Names match the way Voice Commands targets do: the
whole name, a run of its words, or its words in any order, so “tell jk boots …” and “tell boots jk …” both
reach `foo-jk-boots-manager-1234`. The longest leading run of words that fits a name is the address, and a
comma or colon ends it. Each of the name's words counts once, so “tell build build the project” sends “build the
project”. After “tell” or “ask”, a word said in the singular or the plural matches either form in the name,
so “ask review manager …” reaches `reviews_manager_queue`; two names that differ
only that way count as the same name. Without “tell”, only the whole name addresses, matched as written: part of
a name is reached only after “tell”, “ask” or a bring-forward word (where it needs at least two of its words),
because the start of a sentence is usually just prose, and a name taken from a title reads like one (“Reply with
the word pong.” stays a message for the conversation in front even beside a conversation named “reply with
pong”). A take that starts with what sounds like an address
but does not match is held rather than sent to the conversation in front: “session to …” (a misheard
row) and a long word one sound away from a name (“keyscrib …”). One exception keeps the take: when that
misheard word sounds like the conversation in front itself, it is sent there, since both readings agree.
Without “tell” the whole take is sent, misheard word included; after “tell” the misheard address is removed
like any other. Otherwise the HUD says which name it sounded like.

When the name matches no conversation at all (“No conversation named “architect””), the HUD adds one retry
it would accept: “Try “tell keyscribe, …”” for a message, “Try “open keyscribe”” after a bring-forward word.
It names the one qualifying conversation whose name resembles what was said: one that begins with those words,
that those words begin with, or whose first words are each a near miss of them. When
no name resembles them, or several resemble them equally, there is no retry, since naming an unrelated conversation
reads as a guess at what was meant. A
message retry offers only a conversation that can take a message now (its connector is live); an open retry
offers any conversation still running, since bringing a terminal forward needs no connector. Disconnected
conversations are never offered, and when none qualifies the line ends at the problem. A conversation is
offered under its current name, so a pane renamed during the take is offered by its new label, never the one
it left. Its Agent
Settings… button shows every name and renames a conversation; the spoken rename is not offered here, because
it renames the conversation in front, not the one the user meant. History records only
“No conversation named “architect”. Nothing sent.”, since the names offered change as conversations come and go. A status
question about an unknown name never reaches this line: it is a message (see below). Whenever a message is held
with words in it (an unknown, ambiguous, unconnected, or disconnected conversation, nothing focused, or names not read yet), the HUD
line ends “Your words are kept for Paste last dictation.”, because the held text is the last dictation (History
on or off), so the user can paste it into the agent or dictate the address again without repeating the
message; History keeps the line without that sentence.

“Ask” works like “tell” for a conversation's name or number (“ask docs to review the changes”, “ask session
two whether it is done”), and a name one sound away is held the same way. An unknown word after “ask” followed
by a question (“ask frontend what changed”, “ask frontend why it is stuck”: “what”, “whether”, “why” or “how”
not followed by “to”, or “if”, “when” or “where” followed by “it”, “they”, “he” or “she”) is held with
“No conversation named “frontend””, since it was plainly meant as an address. With “the” before the word the
take stays a message, as for any “the” that names no conversation (below), so “ask the team whether it is
done” reaches the conversation in front. A common adverb or a reflexive after “ask” is never taken for an unknown name, so
“ask again if it fails” and “ask yourself whether …” stay messages; after a bring-forward word it still
holds (“open first” with no conversation named first). Anything else after “ask” is an
instruction for the conversation in front, so “ask clarifying questions first” and “ask me before you push”
are messages, not addresses. After “tell” or “ask”, one “the” may come before the name (“ask the docs what
changed”) when the name is followed by a break: the end of the take, a comma or colon, or a word that starts
what is said to it (such as “to”, “that”, “whether” and “what”). Without a break
(“tell the docs run the tests”, “tell the session two run the tests”, “tell the backend team the API
changed”) it is unclear whether the name was meant, so the take is held and never sent to another
conversation: “Did you mean “docs”? Nothing sent. Say “tell docs,” with a pause, or “tell docs to …”.”. When that
conversation is the one in front, the whole take is sent to it as said. Words after “the” that name no
conversation (“tell the users that the API changed”) are the message for the conversation in front. A
conversation whose own name starts with “the”, or with an opening word such as “so” or “okay”
(“so long”), matches whole first.

An address that matched is always removed from the message, and a name that was said whole is never traded
for a longer one it sounds like: “tell keyscribe glue the adapters together” sends “glue the adapters
together” to keyscribe even when keyscribe blue is in front. Short words are left alone without
“tell”, so “build the project” beside a conversation named `builds` is still a message. Words that fit several conversations at the winning address length and match tier go to the
one closest to you: the conversation in front first, then one on screen, then a standing agent, one you dictated to in
the last few days or typed in, opened or renamed by voice in the last day, then the rest. Among equally close ones they go to the
first conversation alphabetically by its displayed name, whatever order the session list shows, except a
place label shared by several conversations, which asks (above). A whole-name match wins over a looser match at the same
address length. The receipt names the conversation that received it; no choice is required for an accepted
tie, and the next take is routed afresh. A first match that is no longer available is held, never replaced by the next one. The list is not a question: a take that does not start with a name or
number from the list sends to the conversation in front, and with nothing in front it is held: “No
conversation focused. Open one, or name a conversation in your instruction.”
A take that is only an address, with nothing to send (“docs”, “tell docs”, “conversation two”), is held: it sends
nothing and the HUD says “Only a name was heard: “docs”. Nothing sent. Say your instruction after “docs”, or
“open docs” to bring it forward.” Nothing a take says is remembered for later takes: “select” and “choose” are
ordinary words, so “select docs” is a message for the conversation in front.
A take whose last sentence is “cancel” or “never mind”, after a pause the speech engine writes as `.`, `!`, `?` or
`…` (“Run the tests. Cancel.”), sends nothing and the HUD says “Cancelled. Nothing sent.”. Alone, after a comma, or
inside a sentence (“cancel”, “if it fails, cancel”, “tell docs cancel the deployment”) it is message text.
An optional “please” before or after a recognized command (“please open docs”, “repeat that, please”,
“please rename this conversation to docs”) changes nothing, and an address followed only by “please”
(“docs, please”) is held like an address alone.
A take that is only a bring-forward word and an address opens that conversation: the words Voice Commands
uses to bring something forward (such as “open”, “switch to”, “go to”), an
optional “the”, then a conversation number, a whole name, or part of a name of at least two of its words (“open
docs”, “switch to conversation two”, “open jk boots”). It sends nothing, brings its terminal forward, and remembers nothing:
a later take without a name goes to it only while it is the conversation in front when that take starts. A bring-forward word followed by a few words is navigation
even when those words name nothing: the take is held with the reason and never sent, so a misheard name
cannot become a message. The held line names the closest conversation when one sounds like what was heard,
or the equally close ones, without opening any (the narrow sound-alike that
addresses is a separate rule and the only one that may open). “session” after a bring-forward word is
always a name, however long, so “open session zebra” is held, and so is “go to session backend review” when
only “backend” is a conversation: words left over after a name never turn the take back into a message. More words after the verb than that limit
make the take a message, as does a pronoun (“open it”), and the limit is fixed, so which conversations are
running never changes whether a sentence is navigation. An Open that moved focus remembers where the user was
as the one return destination Voice Commands keeps, so “go back” on either trigger returns there and toggles
as it does after a voice command. Where the user was is the conversation shown in the terminal the take was
pressed in, when the terminal can say which one, otherwise the app and window. A user who switched
apps, or windows of the same terminal, while speaking is remembered by the window alone, never by a
conversation seen somewhere else. A destination is recorded
only on evidence of movement: the window changed, or the conversation was selected exactly and differs from the
one left; an Open that brought nothing forward, selected nothing in the same window, found the user already in
front of that conversation, or was cancelled or superseded before it could tell, leaves the earlier destination
in place. Every switch that moves focus remembers the conversation it left the same way, whichever trigger
moved it, and a script run by voice reads nothing. Going back to a conversation opens it the
way Open does, and the destination becomes the conversation the user just left, so two conversations in one window
toggle. A return the user stopped, or that the feature or a system sleep stopped, ends like a stopped voice
command and leaves the destination for another try. A conversation that has ended
or that nothing could show returns to its app and window instead; a terminal that came forward without
selecting the conversation reports that and keeps the destination for another try. A take that is only “go
back” in the Agent mode is that return, never a message: it moves focus and nothing else, sends no pending
dictation, and reports what Voice Commands would (“Nothing to go back
to.” when there is no destination). “Go back” inside a longer take, or after “tell” and a name, is ordinary
message text. A take that is only “repeat that” or “say that again” is
the same kind of local command on either trigger: it replays the last spoken reply that started playing,
exactly as it was heard, ahead of any still waiting, and sends nothing. A newer result for the same conversation does not replace the replay, and an unavailable
notice is never merged again with notices still waiting. It does not repeat the front check, since the user asked for it.
The HUD names the conversation (“docs”), or says “There’s nothing to repeat yet.” or “Read Agent Replies Aloud is off.”;
History records the command and adds no second copy of the line. A take that is only “read the whole reply” or “read the
full reply” is the same kind of command and answers the same way, but reads the last
reply in full instead of its summary, even when no summary could be made, in the spoken form a short reply is read in
with each table row read as its cells: every sentence kept, a code block named as one, a link
said as “a link”, a path as its file name, a number written with “#” left out, and a secret the redaction recognizes
said as “a hidden value”. It reads the last reply, never a notice that came after it, and “repeat that” afterwards
still gives what was heard before it. Nothing is sent to a service for it,
it is never recorded as heard, and Stop, Escape or a new dictation stops it like any reply. In the Agent mode it is a
command only while Read Agent Replies Aloud is on and a reply has been heard; otherwise it is sent to the agent. Inside a longer take or after “tell” and a name it is
message text. A take that is only “rename this conversation to” or “rename this session to” a new name (“name this
conversation …” and “call this session …” work too) renames the conversation in front when the take started,
with the same check Settings' Rename uses, and sends nothing; it
changes nothing about where later takes go. The feature is rechecked right before the name is saved. Only the
conversation in front can be renamed by voice, because
long, changing generated names are hard to say right for one in the background: switch to it first. The
name has a word limit and a character limit and is stored as it will be said (“auth 2” becomes “auth
two”). Once a take starts with “rename this conversation” (or session), it is never sent: no name, a longer one, or more words
after the name's clause ends (“rename this conversation to docs. Run the tests.”) is held with the reason,
so an instruction never becomes part of a name. “Rename conversation to” and “rename the conversation to” rename
too, but only when “to” follows “conversation” at once, so “rename conversation handler to chatHandler” stays a
message. Without “this”, “session” is not enough (“rename session to token” is a message), because in
code that is often a variable. Any other take without “this conversation” or “this session” (“rename this to
parseConfig”, “rename this function to parseConfig”) is a message for the agent, and the command is recognized from the words as heard, so replacements never
change it. The mode's local text stages (spoken edits, replacements, numbers), without the AI rewrite, then
run on the words after it before the name is read: “rename this
conversation to docs, scratch that, notes” names it notes. The HUD shows “Renamed keyscribe to auth refactor” long enough to read, so a misheard name is caught
and fixed by saying it again. A name another conversation holds, or a row name such as “conversation three” or “session three”,
is refused with the reason and nothing changes. A conversation the user disconnected is renamed like any other
when it is the one in front, with no step added and nothing sent to it; the receipt adds “[old name] is
disconnected, so only [app name]’s name changed”, because its app's own title is left alone. When no conversation
can be found in front, the reason is the one sending gives, in the same order (input that could not be watched,
the app not answering in time, a specific problem with the app's copy such as not connected or not set up, with
its action, a pane problem, or the app's own window being in front), each saying “Nothing was renamed.”; History records the same reason. Only a front with none
of these says “Switch to a conversation, then say the rename command again” with **Agent Settings…**. It never
renames a conversation that was in front earlier, a parent, or the only connected one. History records Rename, the conversation, the new name and how it was chosen. After “tell” and a
name it is message text.

A status check is an explicit command, never a question: questions are what people say to agents, so a
question such as “what are you waiting for?”, “do you need anything from me?” or “what does docs need from
me?” is a message to the conversation in front like any other dictation. Only a whole take that starts with “check on”
is answered by KeyScribe, and it sends nothing: “check on docs” (a conversation's name,
including a name reached only after a verb), “check on conversation two” or “session two”, “check on this
conversation” for the conversation in front when the take started, and “check on all conversations” (or “sessions”). “Who needs me?” is
the one other phrase, the same as checking on all conversations. Capitals, closing punctuation, an opening “please”, “hey”,
“so” or “okay”, and a closing “please” are fine; nothing else is added. Which window is in front never decides whether a take is a
check or a message; it only decides which conversation “this conversation” means. “Check on” inside a longer take
(“before you change anything, check on docs”) and after “tell” or “ask” and a name (“tell docs check on
the build”) is message text. After “check on”, words that name no conversation are held like any unknown
name when they are no longer than a conversation name can be, or when they begin a name or a title the sidebar
shows, with the reason and the words kept for Paste last dictation (“No conversation named “frontend”. Nothing
sent.”), and never checked on the conversation in front instead; other longer words (“check on the deploy before we
merge today”) are a message. A conversation named with an everyday word makes
“check on” that word a status check, so “tell” is how to say it to the agent. With no conversation in front,
“check on this conversation” says “No conversation focused. Nothing sent. Say “check on” and a conversation’s
name.”

Every answer starts with “Status for docs:” and ends with what is reported (the HUD's “open” hint follows
it); it never says “Nothing sent.”, since a status check sends nothing. It says only what is reported,
in this order: the prompt's own question when it is short (“waiting for your answer to “keep the schema or add
a migration?””), read with the same redaction as a spoken reply, and for an approval only when its title asks a
question (ends in “?”), since bb titles an approval with its reason; else a description from the chosen summary
service (the HUD says “Checking docs…” while it waits), else the state (“waiting for approval”), which for an
open prompt follows its kind: a confirm is waiting for approval, a select, input or editor waiting for an answer,
anything else “a dialog is open”. The HUD adds
“Say “open docs” to see it”, unless the app cannot open that conversation; speech leaves it out. A working conversation is “working. No pending input
request is reported.” and an idle one “idle. No pending input request is reported.”, never that it needs
nothing. One that is not connected is “not connected. Its current status is unavailable.” with what it was last
seen, and one whose state was carried over because its agent's session list could not be read is
“last seen waiting for approval. Its current status is unavailable.” A description is used only while
the prompt it describes is still the one pending; if the prompt or state changed meanwhile, the answer is
rebuilt from what is pending now. The answer shows in the HUD, and is given like a reply when Read Agent Replies Aloud is on,
even with the conversation in front; speech that has to wait (for the dictation HUD, or while its audio is
prepared) is dropped if what it reports stopped being true, its state, prompt, connection or freshness,
while “repeat that” still replays it as heard. An answer replaces a notice about the same conversation that
is still waiting to play or being described, so the same news is not heard twice; finished replies stay
queued. A conversation the user disconnected is reported as disconnected, with **Agent
Settings…**, which opens on its row under **Not available**. Checking all conversations counts the conversations waiting for input, typed turns and
conversations without a connector included, and names them in recording order (“Status for all
conversations: two need you: docs and backend.”); a state carried over from an earlier
check is not counted. When some agents could not be checked, a state is carried over, or a conversation
without a connector could be waiting without reporting it, the answer adds “Some conversations couldn’t be
checked.”, and with none to name it says “no pending input requests are reported, but some conversations
couldn’t be checked” instead of an all-clear. Spoken, it is dropped if the names or that completeness
changed while it waited. Checking never changes where a later take goes or the window in front. History records Check
status and the conversation (or all conversations), never the answer.

An opening “please”, “hey”, “so” or “okay” is skipped before “tell”, “ask” or a conversation's name, so “hey
docs, run the tests” addresses docs.

While KeyScribe looks for a remembered conversation, the HUD says so (“Opening docs…”). KeyScribe
follows the agent's processes outward and selects each layer it passes through: the multiplexer pane showing the agent (herdr or tmux, for example), then the terminal tab and split holding that pane (or holding the agent directly),
then the terminal app. A
terminal that names each surface with an id its processes carry (cmux) is selected by that id, so it works
for every agent. A terminal with its own command line (WezTerm) is selected through that command, and counts only once the terminal reports that pane focused: WezTerm cannot
raise another of its windows, so a pane in a window behind the front one reads “Brought WezTerm forward.
Couldn’t find docs’s pane”. kitty is selected the same way, and also raises the window, but only once the
user has turned on its remote control (`allow_remote_control` and `listen_on`, which the FAQ explains);
until then it only comes forward (“Select docs’s terminal yourself”), and KeyScribe never edits its
configuration. Rex is a multiplexer whose server runs apart from its app: Open focuses the agent's block, against the server the agent's block reports and only when that is the server the
process tree reaches, which also makes the block's tab the session's active one. The one Rex app attached to that
session is then always asked to show the session, like any scripted terminal
(Automation), because the app may be showing a session on another host that the local
server does not list. When no
app is attached to the session, or the block cannot be addressed, the one connected Rex app still comes
forward; with several, none is guessed. Rex hides a block's environment from other processes, so the block is
known only from the agent's connector report; without one the Rex pane is unresolved and Rex only comes
forward. In front, the app reports the local session it shows, and the agent counts as shown only when its
block is the focused block of that session's active tab. A place's description leaves out a multiplexer the app's
name already starts with (“Rex Beta”, not “Rex Beta · Rex”). When no process shows the agent's surface id, the agent's connector is asked instead:
KeyScribe asks it to run the terminal's own focus command for its surface, and only a connector that announced it can is asked. An older
connector says how to get there: “Brought cmux forward. Update the Claude Code connector in Settings, then run
/reload-plugins in docs to open its tab”. Every layer is found by something stable — a pane id, a tty, or the terminal's own
session link — never by matching a title, so Open never guesses a pane. A terminal with
no route for its tabs, or one Open had nothing to look for (no session link, no tty), only comes forward and
says so (“Select docs’s terminal yourself”). The first Open into a scripted terminal asks for Automation
permission for that terminal, so a user who never says Open never sees the prompt; while macOS asks, the HUD
says what the access is for (“Allow access to Ghostty to open the tab for docs”).
The receipt stays short when it worked: “Opened docs” only when every layer confirmed its selection, and
“Asked Warp to show docs” when the terminal accepted a session link but cannot report which tab it chose.
Anything less says what came forward and what is still missing — “Brought Ghostty forward. Couldn’t find
docs’s tab.” The missing part names the layer that
fell short: the terminal’s tab (its pane, in a terminal whose route calls its places panes), a multiplexer’s pane (“Couldn’t select docs’s herdr pane”, or “Couldn’t
confirm docs’s Zellij pane” when a session open in several windows cannot say which one moved), or a
terminal with no tab route, where the next step is the user’s (“Select docs’s terminal yourself”). These
stay up long enough to read. A multiplexer command counts only when it succeeded, or when its own answer
says the pane was already selected — never on an exit status another failure shares. When Automation for that terminal was refused, the HUD is an error with **Automation Settings…**, held long enough to use. Cancelling the take stops every pane, tab, or window change
KeyScribe has not started. A request already handed to a connector is best effort: it is withdrawn if the
connector has not collected it, and it carries an expiry, so a connector that collects it late (or after a
reconnect) refuses it instead of moving the terminal seconds later.
Anything after a matched address makes the take a message, so “open keyscribe and run the tests” is sent
as said, and so is a longer instruction after the verb (“open the readme and fix the typo”). A short one is
navigation: “open the readme” alone is held with “No conversation named “readme””, and “tell keyscribe open
the readme” sends it. A misheard name with nothing after it follows the address rule: held, unless it
sounds closely like the conversation in front, which is then opened. Words that fit several conversations
choose one as an address does.
Settings has no Talk to button: Settings configures the integration, and addressing a conversation belongs
where the user is already working.

**Routing.** Each take is routed on its own and nothing is remembered for the next one. A take that starts
with a conversation's name or number goes there, and only that take does. Otherwise it goes to the
conversation in front when its recording started, and with none it is held: “No conversation focused. Open
one, or name a conversation in your instruction.” An unknown or unavailable name never falls back to the
conversation in front. Naming, opening, checking or renaming a conversation never sets where a later take
goes.

When recording starts, KeyScribe reads which conversation the front terminal shows. Exactly one listed conversation must be confirmed there, in the app and window that had
focus at the press, for it to be this take's conversation in front. The read never asks for Automation access, so a
terminal not yet allowed reads as unknown. When macOS has not yet asked about that terminal and that leaves a take
with no conversation, the HUD says the app
needs permission to read that terminal, sends nothing, keeps the words, and offers **Allow Access…**, which raises
the macOS Automation prompt; “didn’t answer in time” is kept for a terminal that is allowed and did not answer. A bb thread is in front when bb is the app in front with the
same window focused as at the press, and bb's plugin last said the window you used most recently shows that
thread on its page (in a split, once the focused pane agrees with the page). bb's new-thread page, under the same
checks, puts a new conversation in front: the headline reads “To a new bb conversation”, and an unnamed
take is sent from that page's message box as if you had pressed Return, after any text already typed there, so bb
starts the thread with the project, agent and settings chosen on the page. The receipt reads “Sent to a new bb
conversation”, and its reply is read aloud like any dictated turn's. If the page left the front before sending,
nothing is sent and the HUD says so; if bb would not send, the words are left in that box and the HUD says what
bb said (“Not sent to a new bb conversation: bb said “Enter a prompt or attach a file.” Your words are in its
prompt box”), or, when bb gave no reason, says to press Return there. This works in a bb with no thread yet too. With nothing in front while a copy of bb is the app
in front, the take says which copy and why instead of “No conversation focused”: “bb Work doesn’t have the
KeyScribe plugin. Nothing sent. Agent settings shows how to install it.” when its folder was never connected,
“bb Work’s data folder isn’t set up yet. Nothing sent. Reopen bb Work to set it up.”, with no button, when the
folder its app names is not a bb data folder, and “bb Work isn’t connected. Nothing sent. Agent settings shows its status.”
when its plugin isn't connected. A connected copy says which step is missing instead: “Accessibility is off — {appName} can’t read which bb
Work window is in front. Nothing sent.”, with **Accessibility Settings…**; “{appName} can’t read which bb Work
window is in front. Nothing sent. Click in bb Work’s window, then try again.”; “bb Work hasn’t shown {appName} a
conversation. Nothing sent. Open or click in one in bb Work, then try again.”; “bb Work’s conversation in front isn’t in its list
yet. Nothing sent. Try again in a moment.”, or “bb Work’s plugin can’t start conversations. Nothing sent. Agent
settings can update it.” A copy whose page is in front while its server is not running (an Ultimate project restarting,
or one not listed, on an `ultimate.localhost` address while the integration is on) says “Ultimate for app isn’t answering. Nothing sent.”, or “An
Ultimate project isn’t answering. Nothing sent.” when the project is not known. A copy that is not answering is waited
for while the user is still speaking, and when it comes back the take goes to the conversation its page showed before,
or, when no earlier report is known, to the conversation the page's address names, and to no other: otherwise
“Ultimate for app restarted while you spoke, and {appName} couldn’t confirm the conversation in front. Nothing sent.” A
page that had moved to a new side chat or a problem before its server stopped is not waited for.
The plugin-missing, not-connected, and can't-start lines have **Agent
Settings…**, where the plugin's check says why; the Accessibility line has **Accessibility Settings…**; the others
have no button. Any other bb page that shows no thread, such as its settings, has no conversation in front. A Codex
conversation is in front when the terminal pane of the `codex` process whose title holds its thread id is in front,
as for other agents, or, in a terminal whose pane titles cannot be read, when the focused window's title holds the
start of exactly one listed Codex thread id; the `thread-id` item the plugin's install adds to Codex's terminal title
puts it there. An OpenCode conversation is in front when the terminal pane of an `opencode` process whose title is
`OC | ` and that conversation's title is in front, or, in a terminal whose pane titles cannot be read, when the focused
window's title is; never while OpenCode's window title setting is off, for a tab that isn't the one shown, or for a title
two conversations from the service's list share, even if only one appears in the app. Being in front also means its reply is not read aloud while you look
at it, as for a terminal. Unknown, no terminal in front, a different app or window, or a
front view that could belong to another session leaves the take with nothing focused. Recording still
starts, since the take may name a conversation or be a command that needs none. The read runs beside the
recording, and a reading that lands more than a moment after release is ignored, however long transcription
takes; focus that moves during the recording never redirects it. The read only sees the pane in front when
it lands, so it is trusted only when no key press or click happened between the press and the moment the read
finished. A press or click that arrives
later but happened in that window drops it at once, from the headline and highlight as well as delivery;
input after the read never does, however long the take. A key
KeyScribe itself takes as a shortcut, such as the stop press of a chord, never reaches the app and is not
counted. A host that reports what its page shows (Ultimate) gives the take its front at once: the
conversation its last report named before the press is the headline from the start, unless a click or key came
after that report or comes during the recording (one after release changes nothing), and the page's own answer to
the press's read replaces it only when it says something else. With nothing focused, an unnamed take is held: “No conversation focused. Nothing
sent. Open one, or name a conversation in your instruction.” When a connected host's page is still answering at that
moment, with nothing else naming the front, the take waits a few seconds more and the HUD says “Waiting for [host] to show its
conversation…”; a page that answers then gets the take, if no click or key came after the read was asked and it answers for the
window the take started in. When the host or terminal had not answered by then, or could not answer, the hold, and “check on this conversation” or a rename of it, say so instead: “Ultimate for app didn’t answer in time. Nothing sent.”, or the
terminal's name, and the words are kept for Paste last dictation. When the last answer came for another window than
the one the take started in, the take says “The window changed after the press. Nothing sent.” rather than nothing
focused or that window's page problem. When input cannot be observed at all (no Accessibility), the hold,
and “check on this conversation” or a rename of it, say so instead and offer **Accessibility Settings…**. A spoken name or conversation number still
wins and never waits for the read, and neither does a take that reaches an agent mode only through a spoken
phrase after the press. When the read lands, only the highlight and the headline change: the list keeps its
order and numbers, a list that scrolls brings the conversation into view, and VoiceOver hears its name once.

The list opens with the sessions waiting for input (approval, an answer,
or an open dialog), then the other sessions; within each group the most recent comes first, where a
session's recency is the later of its last use and its start, so a session just started leads until
another is used after it; sessions with neither follow alphabetically. A session is used
when a take is sent to it, when it is opened by voice, or when the user submits a prompt in it;
a prompt sent from another device through Claude Code's Remote
Control counts the same way. Slash commands and `!` shell commands never reach the connector, so they are not
use: they do not reorder the list, and they do not hold a queued take for review. Settings keeps its list alphabetical: it is an inventory, not
an addressing surface. The conversation in front is highlighted across the whole row with a subtle accent
background and a semibold name. The title names that conversation once; the row needs no extra In front
label.
Ready, Working and other live states remain at the trailing edge. The list is frozen when recording starts — numbers,
order, and names never change for that take, new sessions do not join it, and a session that ended keeps
its row marked Ended rather than handing its number to a neighbour. Live states update in place. A state
that means the session cannot receive (Not connected, Disconnected, Ended) is orange, and the
word itself says so, so colour is never the only signal. The footer line says where unnamed words go and offers one short
addressing example for an available conversation near the focused row (“Speak to api blue, or say “tell docs …”.”),
when there is another conversation; a name too long to repeat reads “this conversation”, since the plate already
shows it whole. With nothing in front, or a conversation in front that cannot receive, it says how to start, by
name and by number (“Start with “tell api …” or “tell conversation 1 …”.”). A single focused conversation needs no line. Long names use
only the example with the conversation number to keep the line short. When names cannot be loaded, the hint
says so and uses only a number. With no available conversations, it asks the user to connect one in Agent
settings. The roster shows at most five rows, fewer on a small display, with the rest
scrollable. On each recording it scrolls the conversation in front into view without changing its number.
Live status changes do not scroll the list again. A session changing state
during the take is not announced again to VoiceOver. In the usual layout the level circle and title stay where
every other recording shows them: the panel keeps its usual width, and when the HUD sits at the bottom of the
screen the list opens above the header instead of below it. A conversation name long enough to wrap still grows
the header. At the middle of a screen edge the header stays at the anchor and the list opens below it unless
only above fits, the same rule as the spoken-reply panel and “What you can say”. Wherever the list
sits, VoiceOver reaches the header first. Ordinary dictation never shows the list. The list is a HUD list
(§5 HUD lists): the row's detail is its live state.

**Agent delivery.** Receipts below are quoted as History records them (“Sent to docs”); the HUD shows the same
receipt as the conversation’s name over its outcome (“docs” over “Sent”, “Queued. Sends when it finishes”).
A take is sent only to a conversation that is ready for it. While a turn is
running, the take goes into that turn when the agent takes messages during a turn, the way typing there does
(“Sent to docs”); otherwise it waits and is sent when the turn finishes (“Queued for docs”, “Sends when it
finishes”), unless that conversation is the one in front and its connector can enter it for the user, below.
When the conversation is waiting on the user instead (an approval, a question, or a dialog), the take still
waits for the turn, and the receipt says what it waits on, how to respond, and what happens to the message
(“Waiting for approval. Say “open docs” to respond; this message stays queued”). An open dialog whose prompt
reports its kind is named by it: a confirm reads as an approval, a select, input or editor as a question, and
anything else as a dialog. It is named the same way in the receipt, the
spoken notice, the conversation list and a status check, its "last seen" included.
While the conversation's connector has not answered, the receipt is “docs hasn’t confirmed it yet; still waiting”,
or “docs is busy; still waiting” while the conversation is running a turn, and the take lands when the connector
catches up. A take larger than an agent message may be (measured as the text travels,
escapes included) is not handed off: “That message is 300 KB; a message to an agent can be up to 256 KB. Nothing
sent.”, with Paste last dictation. “May not have reached docs: check its terminal” appears only with evidence
that it may be lost: the connector went away or restarted while holding it, or says it does not know it. When the
answer is that it reached the conversation, the receipt is “Sent to docs”. When a take's time runs out before any
connector collected it, it is not sent and never sends later on its own: the HUD says “docs didn’t take it in
time. Nothing sent.” When a connector had collected it, the app cannot tell, so the HUD says “May not have reached
docs”, and a receipt that still comes says “Sent to docs”. Every “Nothing sent.” offers **Paste last dictation**,
which pastes the words of the take that notice is about. A take left uncertain still has its turn's reply spoken when nothing says that turn belongs to another
message, and History's Delivery line records
when each side saw the message, for diagnosing a receipt that went missing.
A take for the conversation in front whose prompt box already holds text is added after that text, and the whole
is sent as one message, the way Return sends it, so a message can be started by typing and finished by voice. The
receipt is “Sent to docs with the text in its prompt box”, and History's Delivery line says the typed text went
too, since History keeps only what was said. Claude Code's box is sent by the app pressing Return after the same
checks as any message it puts in the box; when a check fails, the joined text stays there (“Not sent to docs: the
message was added to its prompt box after text already there. Review it there and press Return to send it”).
Nothing is joined when the take or the text in the box starts with `/` or `!`, and a take for a conversation that
is not in front never is.
A take that would no longer fit what is on screen is not sent, and never sends later on its own: for
example, the user sent that conversation a message after the take was decided, its question was answered,
or its prompt box already holds text that the take cannot join. The HUD says so, why, and how to recover (“Not sent to docs: its
prompt box already has text. Send or clear that text there, then say this again”); it never says who wrote
that text. When the app cannot see the prompt box of a conversation that is not in front, a take for it is sent on
its own, as a message the agent takes beside whatever is typed there. Either way, text already in the agent's prompt box is left exactly as it was, and what was said stays in
History. With **Read Agent Replies Aloud** on, a take the conversation did not take is also spoken once, as a short
line naming the conversation and the reason (“docs didn’t take that: its prompt box has text”); what to do
stays in the HUD and History. It is spoken whether that happens at once or after the take was queued, and even with the conversation in front:
it is the only notice of a refusal that comes after the user has moved on. It waits like any spoken reply
while a recording is open, never reads the text in the prompt box or the take itself, does not replace or
get replaced by that conversation's replies, and is not added to History again.

After the user interrupts a Claude Code turn, Claude Code takes only a prompt the user enters until one is
sent, and refuses one the connector submits. The connector then puts the message in the prompt box, only
when the box is empty, never when it starts with `/` or `!` (Return would run it as a command or in the shell), and only for that
refusal; every other refusal leaves the box alone. When that
conversation is confirmed as the one in front, the app presses Return for the user and reports “Sent to
docs” once the connector sees the prompt arrive, or “May not have reached docs” when it does not. Otherwise
Return is never pressed and the advisory says the message is waiting (“Not sent to docs: its last turn was
interrupted, so the message is waiting in its prompt box. Press Return there to send it”). A spoken reply belongs to
that take only for the turn that starts right after the prompt the press sent, within a few seconds; when the
prompt is not seen before the confirmation runs out, when another prompt is typed first, or when no turn starts
(a slash command), no later turn is read as the take's. A connector that
could not fill the box reports “docs’s last turn was interrupted, so it takes only a message you
type. Nothing sent. Type one there, then dictate again.”.

A take for the conversation in front while its turn runs is entered the same way, so the agent reads it as a
message the user typed: during the turn, where it reads typed text, and as the user's own. The connector puts it
in the prompt box only when the box is empty, the agent is working rather than waiting on the user, and the text
does not start with `/` or `!`. Right before pressing Return, the app checks that the conversation is the one in
front, asks the connector whether the box still holds exactly the message with no dialog holding the keys, and
checks that the same window still has focus; only then is Return pressed, and the receipt is “Sent to docs”. Otherwise the message stays in the box (“Not sent to docs: the
message is in its prompt box. Review it there and press Return to send it”). Text the user types while the message
goes in stays in the box with it, and Return is never pressed (“Not sent to docs: the message was added to its
prompt box after text already there. Review it there and press Return to send it”). A take for a conversation that
is not in front, one that carries an attached image, and one the box will not take go to the agent as a steer when
its connector steers: the receipt is “Sent to docs”, the message shows above the agent's prompt as typed queued
messages do until the agent takes it in, and then as the user's prompt in the conversation. If the conversation
cannot take it after all, the take gets a late outcome, shown, recorded and spoken like any refusal that comes
after the user has moved on: the user started typing there (“Not sent to docs: its prompt box already has text.
Send or clear that text there, then say this again”), pressed Esc before it went in and the conversation is not
the one in front, or a check before Return failed (“Not sent to docs: its last turn was interrupted, so the
message is waiting in its prompt box. Press Return there to send it”; when it is in front, the app presses
Return for the user as for any message left in the prompt box, and the take stays “Sent”), or, after
text the user typed meanwhile, the message added after it), or the agent turned it away (“Not sent to docs”, with
the reason). A lost connection to the agent does not take back a message it already took. A message that went
in but was not read before the turn ended stays in the conversation for the next turn and has no spoken reply of
its own. A take that waits on the user, that has an earlier message still on its way or waiting, or whose
connector does not steer waits for the turn as above; one turned away because an
approval just opened waits on it, named by the prompt's kind when the connector reported it (“Waiting for
approval…”) and otherwise “Dialog open…”. An approval or question the agent decides on in the moment
before Return lands is held back until it has, so Return never answers it. The take's spoken reply is the reply of
the turn that read the message: the running turn when it took it in, unless an earlier take already claimed that
reply, or the turn the message starts when the running one ended first; it is heard once.

A take addressed to a conversation that is not connected, or that the user disconnected, says so by name
(“docs isn’t connected to {app}. Nothing sent.”, followed by its agent's step when its connector is set up, such as
“Run /reload in it, then try again.”, “docs is disconnected. Nothing sent.”, or “The conversation in front is
disconnected”) with **Agent Settings…**, which opens on that conversation's row under **Not
available**, and never falls through to another conversation. A
disconnected conversation's name is still recognized for this, but it never appears in the numbered list.
"The conversation in front is disconnected" needs the conversation's terminal facts, which only a connected
conversation sends; one disconnected since before the app last started, in a multiplexer pane, may not be
recognized as the one in front, and the take then says no conversation is focused.
A host page that shows a conversation the user disconnected names it the same way (“@ultimate is disconnected from
{app}. Reconnect it in {app}’s Agent settings.”), and a line about what a page shows never uses the host's internal
number for a conversation. A connector that stopped trying to connect says so in the agent's own status line, with the
command that connects it again.

A running agent whose connector has not connected has no name the app could match, so a spoken name meant for
it asks like any unknown name. While such a process is listed in Settings, a spoken name that matches no
conversation, or only sounds like one, but is that process's folder or its whole description, says so with
**Agent Settings…**, where the process's row says what to do. Only it is named (“Pi in
reviews isn’t connected yet. Nothing sent.”); when several processes share that name, all of them are named and none is
picked (“Claude Code in reviews and 2 Pi conversations in reviews aren’t connected yet. Nothing sent.”). The button
scrolls Settings to the first named row and highlights every named row briefly (no animation with Reduce
Motion); a row that has not appeared within a few seconds, because its process ended, is not waited for. A name that
matches none of those processes says nothing about them: the line is the ordinary one for an unknown name, with its
retry example, since a process the name does not match is not what was meant. It never connects, reloads or enrolls
anything, and never sends to it.
What was said is kept for Paste last dictation, and connecting the conversation never sends it.

**The clipboard in an agent message.** “Insert clipboard contents” and “insert clipboard as code” work
in an agent message as they do in any dictation when the clipboard holds text. When it holds copied
files, the message gets their full paths; when it holds an image or a PDF, the app saves it as a file in the
temporary folder and the message gets that path. A saved file is deleted once it is a day old: by an hourly
check while the app runs, at launch, and on the next save. History keeps the message as sent, path
included. Paths are never put in a code block. Pi, omp and GitHub Copilot CLI also receive the image itself with the message; Claude
Code opens the file from its path. Saying the phrase again before copying anything new reuses the file
already saved. When the clipboard's text is only a web address and it also holds an image, as a browser's
Copy Image can leave it, the image is used. The HUD says what went: “Sent to docs with 1 image” when the
image itself went with the message, “Sent to docs with the path to 1 image” (or “1 file” for a PDF) when only
its path did, and the same after “Queued for docs”. When the clipboard had nothing to insert, the message is
still sent with the spoken words in it, and the HUD says so as an advisory (“Sent to docs, but the clipboard
had nothing to insert, so “insert clipboard contents” went as words”).

**Voice command choice.** The list interrupts the user, so it is used sparingly (`principles.md` §4,
“Asking is a last resort”): navigation settles ties it can order by itself, and the list appears only when
no predictable default exists or a wrong guess would run the wrong action. When a command matches more than
one destination at the same step in those cases, the HUD asks instead of guessing. The user answers with the
Voice Commands shortcut (“two”, “the second one”, “the last one”, “cancel”) or by clicking a row. Another
mode's shortcut never answers: it closes the question and dictates as usual, so a list left on screen never
turns real dictation into a command. The list is frozen when it appears: rows never reorder or refill, and a chosen row
that has since disappeared reports that rather than choosing its neighbour. While answering, the list
stays on screen with the normal status (`Listening`, `Transcribing`) in place of its subtitle — never a
microphone-only HUD — and during microphone bring-up the question stays exactly as it was, so the timing
contract above still holds. A reply that is neither a number nor a command keeps the list and shows
what was heard in place of its subtitle (“Heard “tube””), without repeating the answer hint below the
rows; a number outside the list keeps the list and says which numbers are valid. The next answer
recording replaces that line, and nothing restores it afterwards. Silence, a failed transcription, or cancelling the answer recording also keep it; a failure that offers a repair (such as **Microphone Settings…**) keeps the list and shows its message as the subtitle with the repair button beside **Cancel**. The question is
neither success nor failure, so it plays no cue. It is dismissed by an answer, spoken or clicked
**Cancel** or Escape (from any app while the question waits, without taking
key focus), a new command, the idle timeout (restarted each
time the list is shown again), starting another mode, switching to an app other than the one the
command was given in (any app, when it was given in KeyScribe's own window), locking the screen,
sleep, turning Voice Commands off, or editing its saved commands. More matches than
the list can show offer no list: the Error asks the user to say more of the name.
A clicked row runs only if no new dictation starts while its destination is being looked up, and its
result appears once any interrupted answer recording has finished unwinding.
**Focus:** the waiting question never takes key focus, including when a row is clicked, so typing
keeps reaching the app the user was in; it holds key focus only while an answer is recording or being
transcribed, exactly like Recording. There is no keyboard selection — no number keys, arrows, or Return
for the list — because the answer is spoken (see §9); Escape only dismisses it, like Cancel.

Badges and explanations never truncate: the badge row wraps to as many rows as needed and the HUD
grows vertically (its per-state height is a minimum, not a cap).

**Heard excerpt.** An unrecognized voice command, a command whose script, shortcut, app, place, window,
or tab matched nothing, and an answer to a choice that was not understood, show what the speech model heard so a mishearing is visible at a glance. It is the raw transcript,
never the text after vocabulary replacements, and the HUD does not claim it is what the command
reader received: Preview a command (§7) shows how a typed phrase reads after replacements. Besides a name in the Agent session list, it is the one HUD text
that truncates. Whitespace is folded to single spaces, the phrase is cut to
a fixed character budget, and it shows at most two lines; a shortened excerpt keeps
its start and ends in a single ellipsis. Titles, list details, hints, and actions keep wrapping. The
excerpt is not shown, read by VoiceOver, or kept in a note when the take's target was a password
field, the same rule that keeps such a take out of History; History being
off or the mode being excluded from it does not hide it. VoiceOver reads the title, then the excerpt,
once; a retained list announces only the changed line. Timing is unchanged: the standalone Error
dismisses after three seconds and a new recording replaces it. The two no-speech outcomes both
record the same no-speech outcome in History; they differ only in the render — the microphone repair action appears
only when the take's audio peak never cleared the digital-silence floor.

The local-only states — Recording, Transcribing, Complete, Target changed, Stopped at the limit, and
Error — are the whole HUD for a local dictation. The Ready state is the brief acknowledgment shown only when a
one-shot mode is chosen from the menu; there is no separate ready flash on hotkey invoke — see the
HUD timing contract below. Rewriting and Rewrite fallback
appear when AI rewrite is enabled for the dictation. There is **one** Rewriting state: a rewrite is
always treated as a cloud data boundary — it names the connection and shows the
`Cloud rewrite` badge even for a local endpoint — so the boundary-badge behavior below always
governs it (KeyScribe does not currently distinguish a "polishing on this Mac" sub-state).

### Speech models getting ready

Some speech models (Whisper) take minutes to load the first time on each macOS version, while later loads take
about a second. KeyScribe prepares such a model in the background, never in the middle of a take: at launch,
when it is selected, and after a macOS update, whatever **Keep speech recognition ready** is set to; afterwards
that setting decides whether it stays loaded. When an app update moved the model to new files, the preparation
downloads them first. The menu's status line reads `Getting <model> ready…` meanwhile (§6).
While such a model is selected, KeyScribe asks macOS to install Apple Speech's language files in the background,
without prompting, so later takes can use Apple Speech.

A take pressed before the model is ready is not held for it when Apple Speech can take it: Apple Speech
transcribes the dictation if it is available on this Mac and its language files are already installed (a take
never starts a download). From its load to the end of the take the HUD's status line says “Using Apple Speech
while [selected model] gets ready”, and the completed take's notice repeats it unless the take ends with a notice
of its own (the recording limit, a skipped or failed rewrite). History records Apple Speech,
and Apple Speech's recording limit and dictionary matching apply. If Apple Speech cannot load, the take goes to
the selected model instead. Otherwise the take waits for the selected model; while that model is being prepared
the status line says “Getting [model] ready…” instead of “Loading speech model…”. If the preparation fails while
a take waits, the take uses Apple Speech when it can, and otherwise ends at once with “[model] isn’t ready yet”
and **Speech Models…**.

A preparation that fails, or shows no progress for eight minutes, ends the menu line. Until the next launch, or
until a download or test in Speech Models gets the model ready, later takes go straight to Apple Speech when they can, and the status line says “Using Apple Speech: [model]
isn’t ready”; otherwise they end at once with “[model] isn’t ready yet”. When the load fails on complete model
files, it runs the model's test (§7 Speech Models), which quarantines a model that cannot transcribe. A stall
runs no test. When the files were still being downloaded, nothing is tested or quarantined: the model stays
selected and the next launch tries again. Testing such a model in Settings downloads it first. A preparation
that finishes later still counts.

### The speaking panel

A spoken reply (§7 Agent) has its own small panel, separate from the dictation HUD and drawn with the
same card, appearance and anchor, at the dictation HUD's normal width whether or
not the summary is shown. Its header shows a stop button, the exact name of the conversation being read with
"Speaking · Esc stops playback" beneath it, and a small trailing chevron; a long name wraps onto at most two lines. The
stop button is a steady 16-point rounded square on a 26-point rounded-square halo, the same filled-halo
language as the listening indicator; while audio plays the halo's opacity gently rises and falls,
never its size, and under Reduce Motion it is static. The button's 30-point hit target never changes, and its
accessible label is "Stop speaking". The chevron's tooltip and accessible label are "Show spoken text" or "Hide
spoken text", and VoiceOver hears whether it is collapsed or expanded. The halo does not follow the audio level or
the voice.

**The title opens the conversation.** When KeyScribe knows how to open the reply's conversation, the title is a
plain button: the name followed by a small secondary up-right arrow (`arrow.up.right`), in the title's own font,
with a pointing-hand cursor and an underline on hover. The arrow stays on the name's last line, never on a line of
its own. The title takes at most two lines, linked or not; a longer name is shortened in the middle, keeping its
end, so conversations with similar names stay apart. Its accessible label is "Open conversation “<name>”", its
tooltip "Open “<name>”. If it can't be selected, KeyScribe may bring its app forward.", and VoiceOver
reads it after the stop or close button and before copy and the chevron. Clicking it does what saying "open" and
the conversation's name does, and changes nothing else: playback continues, the text stays open or closed, the
panel keeps its place and dismissal rules and never takes key focus. Repeat clicks while it opens count once. When
opening takes longer than a moment the status line reads "Opening conversation…" until it ends; a confirmed open
shows nothing, since the conversation coming forward is the confirmation. Anything else is said once on the status
line and announced to VoiceOver. When the app came forward but its tab could not be selected (though a pane inside
it may have been), the status reads "Tab not selected" with the app's name on the line below, shortened in the
middle when too wide so a distinguishing end such as "Insiders" stays; its tooltip and VoiceOver say it in full,
"Brought <app> forward. Couldn't select the tab." A terminal that calls the conversation's place something else
names it ("Pane not selected" in WezTerm, "Session not selected" in Rex). The
other lines are "Couldn't select its <multiplexer> pane" (or "Couldn't confirm its
<multiplexer> pane") when the tab was selected but not the pane inside it, "No access to select it in <app>",
"Asked <host> to open it" when a host took the request without confirming it, the host's own reason, "This
conversation has ended", or "Couldn't confirm it opened". The line returns to the playback status after a few
seconds, and the title can be clicked again. While the title can open the conversation, or the conversation is
still being checked, the status line keeps room for two lines and never takes more, so neither the button appearing
nor this feedback moves the controls; a longer line, such as a host's reason, ends in an ellipsis and shows in full
in its tooltip and to VoiceOver. The room stays until the reply leaves the panel, even when the check finds no way to open the
conversation, so the controls never move under the pointer.

Stop, Close and Escape withdraw the shown reply's open still pending, and starting a dictation (from the moment its
key goes down, even if that key turns out to be part of a shortcut) withdraws any open still pending, before any
step KeyScribe still controls; a request already handed to a host or terminal cannot be recalled. A reply finishing
on its own (including a text-only reply closing after its reading time), or another result taking the panel, leaves
a click to finish, and drops only its feedback. Clicking the next reply's title while an earlier open is still
pending replaces it: only the latest click is carried out.

The title is a button when the conversation's host can open conversations, or its terminal route has a step that
selects the conversation's tab, or a multiplexer pane inside it. A route that can only bring the terminal app
forward leaves the title plain, and so does a line that is not about one conversation (unavailable summaries merged
across conversations, a refusal, an answer about selected text).

Showing the spoken text adds the complete text the moment playback starts: exactly the words handed to speech,
after redaction and cleanup, without the spoken conversation-name prefix the header already shows. The text
wraps at the panel's width and is never truncated or highlighted word by word.
The text is a HUD list's drawer (§5 HUD lists) with the controls as its plate: no divider, the drawer's edge
is the boundary. The gap past the plate and the drawer's outer padding stay outside the scrolling viewport, so
clipped text never runs under the plate, and both are included in the text's height budget.

Showing or hiding the text changes only the panel's height, and never moves the stop button: the header keeps
its screen position and the text opens away from the anchored edge, the same way the Agent session list
does in the dictation HUD: above the header for a bottom anchor, below it for a top anchor, and below it for a
side anchor unless only above fits. The chevron points toward the text: down when it opens below, up when it
opens above, right when collapsed. The panel always stays within the screen. On a screen too short for the
whole text, the header keeps its place and the text area is capped to the space left and scrolls, so the
complete summary and the stop button both stay reachable; nothing scrolls on its own. A long text also stops
growing at the same height cap as the dictation HUD's lists and scrolls from there.

The choice is remembered across launches and carries to the next summary, whose text replaces the previous
one. Showing or hiding the text never restarts, pauses or changes playback, never clears the queue and never
takes focus. The text exists only while the panel shows it; it is never written to settings, History or logs.

The panel appears when audio actually starts, never while it is being prepared, and disappears when playback
finishes or stops. It never takes key focus. Clicking stop or pressing Escape, in either state, stops playback,
cancels audio and summaries being prepared, drops waiting summaries and hides the panel, leaving the feature on
for the next result. While the panel shows, Escape is consumed: it never reaches the app in front, so stopping the voice
can have no side effect there, and it reaches that app again the moment the panel hides. If Escape cannot be
claimed because another process holds it, the status line reads only "Speaking" and the stop button is the way
to stop. Starting a dictation hides the panel, and releases Escape, before the dictation HUD appears; a
waiting summary starts only once the dictation HUD has hidden again, so the two never share the anchor. The
dictation HUD appearing for any other reason, such as the acknowledgement for a mode chosen under Next
Dictation, likewise silences the summary being read and hides the panel; that summary is not resumed, and the
rest wait. There is no countdown or
waveform.

**An answer about selected text** (`output = "speak"`) uses the same panel with the mode's name
in the header. Unlike a reply summary, it appears as soon as the answer arrives, with the full answer text
already expanded, and the status reads "Getting ready to speak · Esc stops" until audio starts, then
"Speaking · Esc stops playback". Collapsing or expanding an answer's text does not change the remembered
choice for reply summaries. The panel shows the answer as written; the voice reads it without Markdown, code
marks, links with or without their `http://` ("a link"), or the folders of a file path (only the file's name), and ends a sentence at a paragraph break or a list item that has no closing mark of its own,
so a heading or a word on its own line is not run into the next one. The natural voice reads the answer a sentence at a time, so the first sentence
plays while the rest are prepared; a sentence the natural voice cannot make or play in time is read by the
macOS voice together with the rest. A copy button in the header copies the answer as written; its glyph
briefly becomes a checkmark, as a copyable value's does.

When the voice finishes, or stop or Escape silences it, the panel stays with the answer for a reading pause
and then closes itself: the status reads "Finished speaking · Esc closes", and the stop button becomes a
close button. The pause grows with the answer's length within fixed bounds.
Hovering the panel holds it open, and the pause starts again when the pointer leaves; while VoiceOver is
running it does not close by itself, as with the help panel. Escape stays claimed while the panel shows, so
the first press stops the voice and the next closes the panel; it reaches the app in front again once the
panel closes. The panel also closes at once from the close button, when the next dictation starts, or when a
reply summary needs it. An answer interrupts a reply summary or notice that is playing. An
interrupted notice is read again, from its start, once the answer ends; an interrupted reply summary is
not, and "repeat that" replays it. Queued replies wait until the answer ends. Stop or Escape stops the
answer only. The answer's voice is the one chosen for agent replies; a `speak`
mode's editor shows the same voice picker under **Answer**, says that the choice also applies to Read
Agent Replies Aloud. The voice can be chosen even with no agent connected.

**Text only.** When the shared voice picker is set to **Off — text only**
(`[agents.spoken_result] text_only`), answers and agent replies (summaries, notices, refusals, "repeat
that" and agent answers) use the answer panel without speech. The panel appears with the full text expanded,
the mode's or conversation's name in the header, the close and copy buttons, and the status "Text only · Esc
closes" ("Text only" when Escape cannot be claimed). The chevron reads "Show text" or "Hide text". Nothing about speech happens: no voice is warmed or made,
other audio is never lowered, and no "Getting ready to speak" or "Speaking" status appears. The reading pause
starts as soon as the panel appears, with the same length-aware pause, hover hold and VoiceOver rule as a
finished spoken answer; VoiceOver hears the name and the text when it appears. A text-only reply waits its turn
like a spoken one: the next reply or notice in the queue appears only once the panel closes, by its pause, the close
button or Escape, so they arrive one at a time in the order they would have been read. The same relevance,
in-front skip, supersession, stop and cancellation rules apply as when speaking, so text-only never adds,
replays or drops a reply or notice. Text-only replies and notices also wait while the user records or the dictation HUD shows,
and while an answer has the panel; one counts as given, and a reply goes to History, only once its panel is on screen.
An answer that takes the panel from a shown reply or notice hands it back when the answer closes: it is shown
again before the rest, and is not recorded twice. An answer switching to text keeps the panel throughout.
Starting a dictation, or the dictation HUD appearing, closes the reply or notice shown, as it silences a spoken one, and
the rest wait. Choosing **Off — text only** while an answer, reply or notice is being spoken, or is about to be, stops
the audio at once and leaves its text on the panel as a text-only result; nothing waiting is dropped, and a reply
already heard is not recorded twice. A spoken reply summary keeps its own panel behavior above: it hides when playback ends.

### Rules for cloud and privacy state

- A cloud request always names the selected connection, not a generic “AI” label.
- A cloud request with privacy enabled displays **“Best-effort redaction”**. Its expanded help
  says: “Replaces recognizable sensitive text with tokens before the request and restores it on this
  Mac. Pattern matching can miss content, so it doesn’t make every secret safe to send. It turns all
  context off.”
- A cloud request without privacy enabled displays every enabled category: `App shared`
  and/or `Preceding text shared`.
- While a rewrite is pending, the HUD shows the processing state and never the pre-rewrite
  transcript. KeyScribe cannot know in advance whether a rewrite is light or heavy, so the rule is
  mechanical: rewrite enabled and pending ⇒ no transcript shown. The raw transcript is not the
  expected result and showing it creates false confidence.
- When the wait passes the **max-wait escape-hatch threshold** (`design.md` §4.1 latency
  budgets), show **Insert without rewriting**. This action is always explicit; the HUD never
  auto-inserts the un-rewritten transcript early. Until the user acts, the rewrite keeps waiting, so a
  slow model can finish. Only the automatic limits in `design.md` §4.1 end it on its own (a service that does
  not connect within a few seconds, and the whole-rewrite backstop): a dictation then inserts
  the local text with the Rewrite fallback state and History records a reason naming the limit; a
  selection rewrite leaves the selection unchanged and shows the failure in the HUD, without a History
  record. Once **Insert without rewriting** is on screen, pressing the dictation shortcut does the same
  thing; before then a press is ignored with the busy cue, so dictating again right after a release never
  skips that dictation's rewrite. Escape and Insert without rewriting both cancel the request, and a reply
  arriving afterwards is discarded. Inserting without rewriting is a choice, not a failure: the HUD shows
  Rewrite skipped, and History labels the entry `Rewrite skipped` and records how long the rewrite ran.

### HUD copy rules

- Describe the current operation, not the pipeline stage number.
- Do not say “secure”, “safe”, “private”, or “protected” for best-effort redaction.
- Completion must report the actual outcome: inserted, copied, local fallback, or no result.
- A completed rewrite stays a success when its reasoning preference could not be applied. Amber
  rewrite fallback means the local text was kept instead. A fallback shows a short cause and, when
  its service is known, **AI Service Settings…** opens that named service. History retains the full
  reason and advice. The repair action does not replace **Paste last dictation** when paste is available.
- Inserted-versus-copied is reported even in the fallback states: a local fallback whose target
  changed says it copied, not inserted. Whenever the outcome is copied, the HUD offers Paste last
  dictation.

---

## 6. Menu bar

The menu bar is the app’s control center while keeping the normal interaction hotkey-first.
Opening it must answer: Is KeyScribe ready? What will the next dictation do? Where can I change
that?

### Reopening when the icon is unreachable

The status item is the control center, but it must never be the *only* way in. KeyScribe has no Dock
icon, so a user whose icon is not reachable — hidden behind the notch, pushed off a full menu bar,
tucked away by a menu-bar manager, or dragged out of the bar — would otherwise have no way to open
Settings at all. Reopening the app (double-clicking it in Finder, which macOS delivers to the running
instance rather than launching a second copy) therefore opens Settings. If onboarding is still open,
reopening re-fronts that window instead, so the wizard is never buried under Settings.

This is a reachability guarantee, not a repair: it does not un-hide the status item, and KeyScribe
never overrides a deliberate hide by forcing the item visible.

### Menu structure

```
KeyScribe
Plain Dictation · Parakeet TDT-CTC 110M

Next Dictation ▸
  Automatic — Plain Dictation ✓
  ─────────────
  Plain Dictation
  Cleanup
  Message
  Email
  Edit Selection
  Manage Modes…

Paste Last Dictation
Read Agent Replies Aloud ✓
Last Reply in History…

────────────────
Add to Vocabulary…

────────────────
Speech Model ▸
  Parakeet TDT-CTC 110M ✓
  Apple Speech
  ─────────────
  Manage Speech Models…
History…

────────────────
Move HUD…
Settings…
About & Notices…
Quit KeyScribe
```

**Quit** always quits, from the menu bar, from ⌘Q in a Settings window, and when the app relaunches itself
(a permission repair or Erase All). This is a deliberate KeyScribe policy: Quit dismisses open dialogs and
discards unsubmitted drafts, such as a half-filled command sheet, without asking. Settings already applied
remain saved, since panes apply each change as it is made. macOS would
otherwise refuse to quit with a beep, which left Quit dead whenever a command sheet sat in a Settings window
hidden behind other apps, and would leave a relaunch running two copies.

The first row is a single status line that answers "ready?", "what mode?", and "which model?" at once.
When ready it reads **`<next mode> · <model>`** — the mode being the pending **one-shot override** if one
is set, otherwise the mode that Automatic resolves to (never the literal word "Automatic"); the model
is the active STT engine, or `<service> (cloud)` while a cloud speech model is current
(`Plain Dictation · Gemini (cloud)`). When something needs attention it is **replaced** by a short, clickable
summary that opens the Settings pane where it is fixed — `Settings file needs attention…` /
`A config file needs attention…` / `N config files need attention…` (Advanced), a missing permission,
or `Relaunch to finish setup…` (Permissions), in that precedence. While the selected model is being prepared
in the background (§5 Speech models getting ready) and nothing needs attention, it reads
**`Getting <model> ready…`** instead, not clickable; while a cloud speech model is current it keeps the
cloud status instead, since takes go to the cloud model. It stays the menu's normal width and
color; the detail lives in the pane, and the red badge marks it. A config advisory never appears here. There is no
separate "Next dictation" row — selecting a one-shot mode is reflected here, in the `Next Dictation`
checkmark, and in the HUD acknowledgement.

`Speech Model ▸` lists the **usable** (installed or system-managed) engines; selecting one switches the
active STT engine (and starts loading + warming it). While cloud speech is available (§7 Speech Models),
a separator follows the local models, then the saved cloud models, each titled
`<service> · <model> (cloud)`, then the disabled caption **Used for every dictation until you change
it**. Exactly one item is checkmarked: the current cloud model when there is one, otherwise the active
local model. Picking a cloud model makes it current; picking a local model makes that model current, as
**Use On This Mac** does. `Manage Speech Models…` opens the full Speech Models settings pane for
installs, deletes, cloud models, and self-tests.

The menu leads with actions around the next or most recent dictation. Vocabulary follows as an
in-the-moment correction tool. Speech model selection and History are occasional management tasks,
so they sit together above Settings instead of competing with the primary loop. **Move HUD…** sits directly
above Settings, with no separator between them, and opens the position picker (§5 Moving the HUD); it is
disabled while it cannot open.

> **`Add to Vocabulary…`** opens the standalone vocabulary panel; it is
> always present here and is also bound to a global chord shortcut (default ⌃⌥⇧V, rebindable
> in General ▸ Shortcuts; `[shortcuts]` in `config_schema.md`). The update UX is two complementary
> pieces: a **`Check for Updates…`** item (between `Settings…` and `About & Notices…`) is an on-demand
> check, shown whenever an updater is present (the public build; inert dev/white-label builds omit it);
> and an **`Update Available…`** item plus the amber badge below are the passive "an update is waiting"
> affordance, rendered only when the updater reports one. The public build uses Sparkle (EdDSA-verified);
> a build with no injected updater shows neither.

**Read Agent Replies Aloud** is shown only when an agent is connected and the agent bridge is available.
Its checkmark is the **Read Agent Replies Aloud** switch (§7 Agent), with the same effects: off stops playback, closes a shown reply and drops
waiting and in-progress replies, on keeps the configuration and replays nothing. It needs no AI service, since notices are spoken
without one.

**Last Reply in History…** appears once a spoken reply has been saved to History in this session, and opens History
with that entry selected (§8), where its audio can be played again or saved while it is still held. Deleting that
entry hides the item; if History cannot find the entry, the status line says "That reply is no longer in History."

**About & Notices…** names the licenses for bundled libraries and runtime-downloaded models, including
the Silero VAD support model and production-only Sparkle binary. The app bundle carries the GPLv3
license, component index, and resolved dependencies' supplied license/notice files under
`Contents/Resources/Legal` so the notices travel with binary distributions instead of existing only in
the source checkout.

The modes listed under `Next Dictation` are the user's enabled dictation modes. **Agent** is listed only when an
agent is connected and the agent bridge is available, as **Read Agent Replies Aloud** is; Settings ▸ Modes always
shows it. A mode whose rewrite cannot run is listed but disabled, with the reason after its name (“needs an AI
service”, or “needs a rewrite model” when its service has none). A fresh install shows **Plain Dictation** (the Direct floor, with no rewrite, on Fn), and **Agent** (no
shortcut by default) once an agent is connected. First AI
setup materializes and connects the two headline rewrite modes (Cleanup and Edit Selection); the other
starters stay available in the Modes pane's **Add Mode…** template chooser. Templates are reusable, so
adding one never removes it from the chooser.

### One-shot manual-mode override

Selecting a mode from `Next Dictation` applies **to the next dictation only**. The submenu states
this in place (`Applies to the next dictation only`), and the HUD briefly acknowledges the choice
in its Ready state (mode name, secondary `Next dictation`) before recording. When that dictation
ends or is cancelled, KeyScribe returns to Automatic mode resolution.

`Automatic — [resolved mode]` is always the first item and makes the resolver’s current choice
visible. Its inline menu description, or adjacent help in Settings, explains that app rules and
spoken routing can choose a different remaining pipeline after transcription.

### Dynamic status

- Idle: show the local STT readiness state, a required permission issue, model download status,
  or an update indicator.
- Recording: reflect that capture is active — the menu-bar glyph **tints red while recording** and
  reverts on commit. The menu remains secondary to the HUD.
- Cloud rewrite: show that a request is in progress and the connection name.
- Do not permanently change the menu-bar glyph to imply that all future dictations use cloud.
  The actual route is determined at dictation time.

### Status badges on the menu-bar icon

Two small corner badges on the menu-bar glyph, distinct by position and color so they read at a
glance and can show simultaneously:

- **Error badge — small red dot, top-left.** Shown when there is a configuration or model problem.
  *Wired to:* a malformed config, any missing required permission, an **unusable active STT model**
  (deleted out from under us), a **mode whose shortcut can never fire** (another mode claims the same
  press written a different way, so shadowing drops this one), and the AI checks — a **dangling
  connection** (a mode names a deleted connection), a mode whose rewrite uses a **service with no rewrite
  model** (one set up only for cloud speech), a **structurally misconfigured connection** (no
  model, or OpenAI-compatible with no base URL, or token-command auth with no command), and a **failed
  Test Connection**. The
  **`Settings…` menu item carries a matching red dot** while any of these hold, so opening the menu
  points at where the problem is fixed instead of dead-ending at the glyph. Opening
  Settings **flags the offending sidebar pane with a matching red dot** — Advanced (config) ·
  Permissions · Speech Models (model) · AI Services (connection) · Modes — and the offending connection's row (orange = incomplete, red = test failed)
  and any mode wired to a failed connection (its row, red ⚠) are flagged in-pane. A mode whose shortcut
  can never fire is flagged the same way, in its Modes-list row (**Shortcut never fires**) as well as in
  its trigger row — the editor alone would hide it behind a selection. While open, the
  sidebar clears the flag the moment it's fixed. The menu-bar dot and the `Settings…` dot follow the
  sidebar's flags, so all three move together and they cannot disagree. A config **advisory** — a key a config file
  carries that nothing reads, usually a typo — puts an **amber** dot on the Advanced sidebar row
  instead, and nothing on the menu bar: it means "an edit did nothing", not "something is broken". Red
  outranks amber on the same row. **A missing key is not always an error** —
  it is legitimate when an OpenAI-compatible endpoint is set to No Auth, but hosted providers and
  API Key auth require a saved Keychain key before testing or fetching models. **KeyScribe never
  passively probes the provider** (privacy invariant); the only live AI signal is the
  **user-initiated** Test Connection. (It survives both the
  template glyph's appearance adaptation and the red recording tint.)
- **Update badge — small amber dot, top-right.** Shows when an app update is available. The
  update menu item carries a matching amber indicator so opening the menu reveals the same
  trail without treating the update like an error.

Both are non-modal, dismiss themselves when their condition clears, and never block dictation. Keep
them subtle — they hint, they don't alarm.

---

## 7. Settings

Settings follows the user’s configuration path, from basic behavior to increasingly technical
capabilities. The panes are whatever `SettingsDestination` defines, and their sidebar order is
fixed — a new pane takes its place in this progression rather than being appended:

1. **General** — startup, feedback, and model memory behavior.
2. **Speech Models** — the speech model every dictation uses: local models with their language
   capability and download/prepare/select/delete (any per-engine preparation step, such as a model
   conversion, is named for what it does), and, while cloud speech is available, cloud models with
   their Backup on this Mac.
3. **Vocabulary** — global recognition terms and automatic corrections.
4. **AI Services** — named BYOK connections; hosted-provider keys live in Keychain.
5. **Modes** — automatic rules and per-mode behavior.
6. **History** — audit/correction/diagnostics of past dictations, with the history enable and
   retention controls inline (see §8).
7. **Permissions** — review and repair macOS access.
8. **Advanced** — configuration, diagnostics, interface repair, experimental features, beta updates, and
   reset.

General, Vocabulary, and Advanced never send speech or text off this Mac. Speech Models decides where speech is
recognized: on this Mac unless the user picks a cloud speech model, which then receives every
dictation's audio. AI Services, and the rewrite-related parts of Modes, govern the optional cloud
rewrite and hold the connections a cloud speech model signs in with.

**Where a failure appears.** A failed operation (save, add, delete) and a config file the pane can't
read appear in a **pane notice** above the pane's scrolling content, so scrolling can never hide them.
The notice leads with the outcome — a short red title saying what didn't happen (`Replacement wasn’t
saved`, `Changes to Notes weren’t saved`) — then one plain line naming the file that needs fixing and
what still works (`Your existing replacements are still working.`, said only when the running app really
kept a previous version), **Show in Finder**, and a collapsed **Technical details** holding the line,
column, and parser message. It sizes to its content up to a fixed height, then scrolls within itself, so
expanding **Show more** or Technical details never squeezes out the pane; it shows two notices before
that link, and never moves focus or scrolls the pane. Field validation stays beside
its field, and advisories beside their setting. A failed add keeps the draft so the user can retry; a
notice clears when that same operation later succeeds, or — for a file it couldn't read — when the file
loads again; an unrelated save or reload never clears it. Speech Models lists each model's download or
test failure there by model name, and the model's list row keeps its status marker.

Editable fields preserve the typed draft while invalid and explain the correction inline. Blank required
fields give a neutral hint; entered invalid values show an inline error. Names, phrases, identifiers,
endpoints, and regular expressions reject empty, multi-line, malformed, or unreasonably large values;
multiline writing instructions remain supported with a visible size limit.
Editable textual input uses leading alignment, so a trailing space stays visible as it is typed. A field
may sit in a trailing form-value column, but its content does not become trailing-aligned; that
alignment is reserved for form labels and comparable numeric scalar values.

For OpenAI-shaped connections, KeyScribe automatically selects the compatible request format from the endpoint's
own response. The setup flow never asks people to choose an API protocol, and detection never infers from a
model name.

### General

Show the few choices a new user is most likely to need:

- A **Plain Dictation** summary showing its current shortcut and press behavior, with a clearly exposed
  **Edit in Modes** button. The shortcut remains owned by Plain Dictation (Direct mode), so the button
  routes to that selected editor instead of creating a second setting. The compact row shows the key and
  its press behavior; its footer explains that Plain Dictation is used whenever no other mode matches.
- **Sound feedback** controls all dictation sounds: starting, completing, canceling, and needing
  attention. Its **Play dictation sounds** switch reveals a continuous **Dictation sounds volume**
  slider with quiet/loud speaker endpoints; turning sounds off hides the slider without resetting its
  value. Maximum plays the sounds at full level and the Mac's output volume still applies. The slider
  defaults to maximum, uses a perceptual attenuation taper, and plays one start-sound preview at the
  selected volume when released — releasing the slider is the only preview, deliberately: hearing the
  level is a consequence of setting it, not a separate button to press. The quiet endpoint reads as a
  crossed-out speaker at zero, where sounds are on but silent; at zero the start cue is skipped outright,
  so recording begins as immediately as it does with sounds switched off.
- **HUD** holds the HUD appearance picker (Match System, Opposite of System, Light, Dark). Its footer
  says that every window, Settings included, still follows the Mac.
- **During dictation** groups keeping the Mac awake, **Other audio** (Quiet, Mute, Unchanged), and, while
  Other audio lowers anything and the current output is not the Mac's own speakers, **Keep other audio
  unchanged** for that output. Both are `SettingRow`s whose help stays visible: Other audio says Quiet turns
  playback down, Mute silences it, and that it also applies while replies and answers are read aloud; the
  switch says to turn it on only for headphones that it is remembered for this output, and that replies and
  answers read aloud still lower audio. The section has no footer.
- Microphone choice, with a short explanation of following the Mac’s current input
- Open at login
- (History enable and retention live in the **History** pane, not here.)
- **Shortcuts** immediately follows Dictation and shows global chords for **Add to Vocabulary**
  and **Paste Last Dictation**, both of which are always available from the menu. Each uses a
  chord-only **shortcut well** (`None` in its menu clears it; a mouse button is rejected at capture
  with a hint). Add to Vocabulary defaults on to **⌃⌥⇧V**; Paste Last Dictation defaults off. A chord
  that collides with a higher-precedence hotkey, such as a Mode trigger, shows an inline **shadowed**
  breadcrumb and will not fire — mode triggers win.
- A **mode trigger well** also records a **modifier-only trigger**: hold one to four modifiers with no
  key and release. It records the physical keys you pressed (**Left-⌘**, not "either ⌘"), however many —
  so a trigger recorded on one side does not fire on the other, and a recorded ⌃⌥⇧⌘ shows as **Custom**
  rather than matching the menu's sideless entry. Left and right of the same modifier cannot be combined,
  and the well says so instead of recording. Its menu still
  offers a short list of the familiar sideless triggers, and anything else you record shows as
  **Custom**. A modifier set that is a strict subset of another
  contending mode's set is *pressed on the way into* it, and the well says so as an advisory; the
  chord grace makes pressing the larger one as a single motion start only that mode. The larger
  shortcut's well says so too, and so does a key-plus-modifiers shortcut whose modifiers include a
  contending mode's modifier-only trigger (⌥/ beside a Right-⌥ trigger): pressed slowly, the other mode
  starts and is then cancelled.
- Every shortcut well records the **character a key types**, not its position, so a saved chord may
  not exist on another keyboard layout. A chord the active layout cannot produce is never registered,
  and the well says so with a **Not on your current keyboard layout** caption rather than looking
  bound and silently doing nothing.

The warm-up tier lives behind a `Keep speech recognition ready` disclosure pinned above the model
list in Speech Models (collapsed by default; the collapsed row shows the current tier's benefit, such as `Fastest start-up`). Explain Fastest,
Balanced, and Frugal as a memory/first-response tradeoff (it governs the STT model's memory
residency, the natural voice that reads Agent replies, and idle microphone warm-up), not as cache
terminology. The footer copy **never shows a raw
byte count** — it describes behavior, not size.

### Speech Models

Speech Models is a standing master/detail pane on the shared Settings list layout (ui_components.md
"Settings list pane") — the same three-column shape as AI Services, Modes, and History. The pane's
global **Performance** control, **Keep speech recognition ready** (the selected engine's idle memory
and microphone warm-up behavior), is pinned above the list — the same "global controls above the
list" placement History uses for its enable/retention controls.

The left list has two persistent sections, with **Cloud** between them while cloud speech is available (below) —
**On This Mac** (usable/downloaded models, including the always-usable system engine) and **Available to Download** (catalog models not yet on disk; a model
mid-download or verifying stays here until it verifies `Ready`, then promotes). Rows show only names
plus status; there are no radio controls, per-row actions, or bottom download menu — acquisition is
the selected model's own **Download** button. Selecting a model fills the right detail pane, under the
shared detail header (icon + name + **Recommended** or **Legacy** badge), with its best-use description,
its accuracy label (`Top` / `High` / `Good` / `Lower accuracy` — graded without a dictionary against the
best offered model, never a WER figure, so a single-voice benchmark is not presented as a score) followed,
on models that use the dictionary while recognizing speech, by that benefit on the same line; a processing
speed label (`Fastest` / `Fast` / `Slower processing`, never seconds), language coverage (the count, and for a
model that turns unsupported languages into unrelated text, the languages named in the user's locale on a
secondary line beneath it), disk requirement, and
light/moderate/high memory use, and the one primary lifecycle action:
**Current**, **Use This Model**, **Download**, or its live install/test state. A model in
**Available to Download** shows an `AVAILABLE TO DOWNLOAD` label and a reduced read-only preview — the
facts and the `Download` button only, with no recognition or maintenance controls. Downloaded models do not
become active until **Use This Model** is pressed. Once a model is on this Mac, the detail's
**Recognition and maintenance** disclosure (the shared full-row `DisclosureSection`) holds dictionary-recognition tuning
plus a single maintenance row: **Test model** and **Reinstall model** lead the row, and **Delete
model** sits alone at the trailing edge in red — the destructive action is spatially separated from
routine maintenance, never stacked with it. Exactly one active engine is visually enforced, and
deleting it still requires confirmation.

**Legacy models** are on their way out: they keep working and stay installable, but first run no longer
offers them, they sort to the end of the list, an uninstalled one's row reads `Legacy · …`, and the
detail shows an advisory `IssueText` — *Being phased out. Switch to <recommended model>, the recommended
model.* — including when it is the active model. The app never switches a user off a legacy model on its
own; that happens only when the model is retired a later release, through the replaced-model notice below.

**Apple Speech** is one entry that runs one of two Apple models. It uses Apple Speech wherever this
Mac and language support it, and otherwise Apple Dictation, Apple's earlier dictation model. The list
name never changes. Its detail shows which model is in play as a plain secondary line under the facts:
`Using Apple Speech`, or `Using Apple Dictation (compatibility mode) — Apple Speech isn’t available
on this Mac` (or `… for <language>`, or `… Apple Speech couldn’t be downloaded yet` when its download
failed and Apple Dictation stood in; the app retries in the background and switches back once it lands).
When neither Apple model covers the language of the Mac (the system language Apple Speech is asked for),
the entry leaves the list, as it does below macOS 26, once the app has checked, a moment after launch: it is
not usable there, so it cannot be picked or become the Backup. If it was the active model, the model
deleting the active one would pick takes over with the replaced-model notice below, and that choice is
saved. When macOS lists no languages for one of the two models, the entry stays and its line says what
the other model can do; when neither can run the language, it reads `Apple Speech isn’t available for <language>` and claims no model in use. The fallback is a valid outcome, not a problem, so it is not an
`IssueText`. Its Languages fact reads `Languages vary by Mac`, because macOS sets that coverage and it
differs between the two models.

When the saved model can no longer run here — it was retired, or it needs a newer macOS — launch picks
the model deleting the active one would (the default English model if it is usable, otherwise a downloaded
model the user already has — legacy included — and only then Apple Speech on macOS 26+ where it covers the
Mac's language) and saves that choice. The new active model's detail
then shows an advisory `IssueText` naming what changed — for example *Moonshine Base (English) is no
longer included in KeyScribe. Now using Apple Speech.* — or, when nothing usable is installed, asks for a
download. The notice clears when the user selects a model. It does not return after a relaunch, because
the replacement is already saved. A saved model that is known but merely not installed is never
rewritten; dictation shows the not-installed error with **Speech Models…**.

### Cloud speech models

Cloud speech is reached only while the build sets its seam and the Experimental cloud transcription flag
is on; otherwise Speech Models, the menu, AI Services, Modes, and first run show none of what follows.
There is no consent step: adding a cloud model and pressing **Use This Model** is the agreement, as with an
AI service, and the setup screens say what is sent where.

- **Speech for dictation** card, pinned between **Keep speech recognition ready** and the list: **Current**
  (`<service> · <model> (cloud)` or `<model> (on this Mac)`), and while a cloud model is current, **Backup on
  this Mac** and **Use On This Mac**, which makes the Backup current.
- **Cloud** follows **On This Mac** and comes before **Available to Download**, so it stays below the models on the
  Mac without sinking under the download catalog: the user's cloud models, then an **Add Cloud Model…** row. With
  none, the section says “Hard for speech recognition to follow you? You can add a cloud model here.” A row shows
  the service name, its model (or `No model yet`, `<model>, test to add`) and one status: `Current`, `No model set`,
  or the AI service status words. While a cloud model is current, the local model it falls back to shows `Backup`
  and its detail says “Backup on this Mac — transcribes when <cloud model> can't take a dictation.”; exactly one
  model reads `Current`.
- **Add Cloud Model…** opens a chooser shaped like Add AI Service: **Providers** (the hosted providers that offer
  speech, then Custom) and **Your AI Services** (saved services that can transcribe and have no cloud model yet,
  signing in with their saved credentials). The two sections select independently, even where a provider and a
  saved service share a name. When a saved service of a hosted provider would send speech to exactly the
  provider's own speech endpoint, its sign-in is ready, and it has no cloud model yet, the provider's preview offers
  that sign-in first (`<service>'s saved API key`, its token command, or no sign-in needed), with **A different API
  key** to add a separate service instead, so a key already saved for rewriting need not be pasted again. The
  preview (`NEW CLOUD MODEL`) shows Endpoint, Sign-in (with that choice, where offered), and Model, the disclosure
  below, a pricing link for a hosted provider, and one **Add Model** action; adding opens the model's editor.
- **Disclosure**, on the preview and in the editor's **Speech for dictation** section: “When it's your speech
  model, every dictation's voice goes to <host>, voice commands and agent requests included. Redaction hides
  text only and can't apply to audio. <Provider>'s retention and prices apply.” An `http` endpoint adds the
  advisory “Audio is not encrypted between this Mac and <host>.”
- **Editor**: the AI service editor in its speech form. Its header reads `Cloud speech model · <host>`;
  **Connection** holds the name and sign-in, and for a custom server its Base URL and sign-in method;
  **Model** is a picker of the models tested with the app for a hosted provider, or a typed model name for a
  custom server, saved only once **Test Connection** passes. **Test Connection** sends a short speech clip built into the
  app and, if it returns text, a short generated silent clip, never the user's voice. The provider may bill for it;
  it passes when the speech clip returns text and the silent clip returns nothing. **Speech for dictation**
  holds the disclosure, then **Use This Model** (with the reason it is unavailable beneath it), or, for the
  current model, `Current — used for every dictation`, **Use On This Mac**, and the **Backup on this Mac**
  picker, whose choices name their memory use. **Used by** and **Delete Cloud Model** follow. Changing a
  custom server's Base URL or sign-in while a key is saved asks “Change this server?”, with **Change
  Server** and **Cancel**, and says the saved key is removed.
- **Delete Cloud Model** confirms with what happens: speech switching to the Backup when this model is
  current, and whether the AI service and its key are removed or stay in AI Services because a rewrite still
  uses them. While a cloud model is current, deleting the last usable local model is blocked, and its delete
  action says so: “Cloud speech needs a downloaded model on this Mac as its backup.” On macOS 26 and later,
  where Apple Speech covers the Mac's language, it counts as usable, so deleting the last downloaded model
  makes it the Backup and the delete message names it. A press while a cloud model is current and its Backup
  is not usable is refused before recording with “Cloud speech needs a backup model on this Mac” and
  **Speech Models…**. While cloud speech is unavailable, no cloud model is current and a saved choice blocks
  nothing: the delete uses the on-device wording, and the saved choice stays for when the feature is back.
- **Saved choices outside the cloud screens:** picking a local model, in Speech Models or the menu, clears the
  current cloud choice and keeps the model in the Cloud list. Changing a connection's service type or Base URL
  removes its saved cloud model (a typed model's name stays as a draft for a new test) and, when it is current,
  switches speech to the Backup. Deleting the connection removes its cloud model. These hold whether or not
  cloud speech is available. While it is available, the editors say so once, under the destination fields:
  “Changing where this service connects removes its speech model, and speech switches to <Backup> on this
  Mac.”, or, when that model is not current, “Changing where this service connects removes its saved speech
  model.”

### Dictionary and Replacements

Both screens prioritize fast correction over configuration theory.

**Vocabulary** is the management home for both global and mode-only vocabulary. It uses the shared
Settings list/detail layout: **Global** is first and applies everywhere; enabled modes follow; disabled
modes remain visible in their own group so their existing vocabulary and pre-enable setup never disappear.
Plain Dictation is not listed: it always uses Global. Voice Commands has its own scope, and the correction
shortcut can add to it.
Selecting a scope edits only its own words and replacements. A mode detail states whether it also includes
Global vocabulary, rather than mixing inherited entries into its editable lists.
Modes and shared vocabularies may have the same name; each remains a separate selectable row and opens
only its own entries.

**Shared vocabularies** are named sets of words and replacements that selected modes use together
(mode-only overrides shared, shared overrides Global). Someone who never creates one sees the pane as
before, plus one **Add Shared Vocabulary…** action at the foot of the list. It creates an empty vocabulary
used by no mode under the first free placeholder name (**New Vocabulary**, **New Vocabulary 2**, …) and opens
its detail with the **Name** field focused, so it is named in place the way a blank mode is; leaving
without renaming keeps it, as a blank mode is kept. Shared
vocabularies are listed in a **Shared** group after Global, each with the usual count summary, or **Not used
by any modes** / **Used only by disabled modes** when no enabled mode uses it, so saved entries are never
mistaken for active ones. A detail's header names what it is — **Shared vocabulary** or **Mode
vocabulary** — so a shared vocabulary and a mode with the same name are never confused. A shared detail
starts with its **Name** field in an untitled group: Return or leaving the field saves a valid name,
Escape restores the saved one, a problem (empty, Global, or a name another shared vocabulary uses) shows
beside it, and a save that fails — such as a name another vocabulary took meanwhile — keeps the typed name
and says why beside it. **Choose Modes…** saves a typed name first, so its sheet shows the new name, and
stays closed with the problem beside the field when the name cannot be saved. Renaming keeps the
selection and every mode's connection; there is no rename dialog. Next comes **Modes using this
vocabulary**: the mode names, a disabled one marked
(“Email (disabled)”), then what that means (“Changes here apply to both modes.”, “Changes here apply to
Code now, and to Email when it is enabled.”, “Used when these modes are enabled.”, or “Not used by any
modes. Choose modes below to start using it.”), with **Choose Modes…**, then the
usual composer and lists; it ends with the standard trailing red **Delete Shared Vocabulary**, whose
confirmation names the modes it stops applying in and says Global and mode-only entries remain.
**Choose Modes…** lists every mode with its own vocabulary, disabled ones marked, and explains that
selected modes use its words and replacements and future changes apply to them; **Use in Selected
Modes** applies, **Cancel** changes nothing, and an empty choice is allowed. A new mode is never added
automatically; a duplicated mode keeps its choices. Removing a mode from it applies immediately and
keeps every entry; both choosers say so as soon as a mode or vocabulary is unticked (“Markdown will stop
using Programming. Global and mode-only entries will still apply.”), since a choice saved to settle a
disagreement is the mode's own and keeps working. A mode detail edits the mode's entries, not the mode:
its header offers **Edit Mode…**, which opens the mode in Modes, where its name and other settings live.
It then says what the mode uses (“Uses Global and Programming. Entries added below apply only to
Markdown.”); once a shared vocabulary exists, that line heads **Shared vocabularies used by this mode**,
listing each one it uses with **Edit…**, which opens that vocabulary's own detail, plus **Choose Shared
Vocabularies…**, whose sheet is titled for the mode (**Shared Vocabularies for Markdown Mode**) so the
destination stays clear when a mode and a vocabulary share a name. Headings name a group's purpose; none classifies settings as basic. The vocabulary sheets
(**Choose Modes**, **Shared Vocabularies for … Mode**, **Move to Shared Vocabulary**) take the same title,
description, validation, and trailing **Cancel** / primary action treatment as the other Settings sheets. Every change that could leave the shared vocabularies a mode uses disagreeing — attaching,
adding or editing a shared entry, or moving an entry into one — is checked against the state it would
leave, in every mode it reaches, before anything is saved. Saves from outside Settings (the Add to
Vocabulary panel, History's replacement review) pass the same check; a save there that would leave a new
disagreement is refused and says which vocabularies disagree about which phrase in which mode, and where
to settle it — the panel offers **Open in Settings**, which opens that shared vocabulary with the
correction already in its composer, so only the choice is left to make. Where two replace the same phrase or spell the
same word differently, the change shows **“pain” in Code** with one stacked choice per distinct entry: its
full output (**Replace with “pane”** or **Spell it “Kubernetes”**), its sources, and for a replacement
where it acts (**Anywhere in a sentence** or **Only when said alone**), so entries with the same output
but a different scope stay distinct. The chosen entry is saved whole, as an entry of the mode's own that
stays when the shared vocabularies change, together with the change itself; the change's one action
(**Use in Selected Modes**, **Use Selected**, **Move**, **Add**, **Save Changes**) stays disabled until
each disagreement has a choice. A chooser reopened over a disagreement left unsettled shows it again.
Attaching also describes, as a secondary line, any word or replacement that will replace Global's. The
choosers' lists and these choices share one area that grows with its content up to a bound, then
scrolls. A chooser or move saves its whole change in one step or nothing: if it cannot be saved the sheet
stays open with its choices and shows the standard failure notice — which file needs fixing, **Show in
Finder**, and technical details — and, only when putting back an already-written file also failed, says
which ones kept the change instead of claiming nothing changed. Editing a shared replacement that changed
elsewhere since the editor opened keeps the editor and its draft open and says so. There is no priority order to manage. A mode may still add its
own spelling of a word it inherits (**Overrides the spelling “Quorlan” from Programming in this mode.**).
A shared detail's rule preview, rule
check, and **Review mishearings…** run over the dictations of the modes that use it. A shared entry that
does not take effect in a mode using it says so beneath it — **Overridden in Markdown: there it becomes
“panel”.** (or the spelling, or where it acts, whichever differs) — with **Show in Markdown**, which opens
that mode's vocabulary with the overriding replacement's editor open, so a shared change that seems to do
nothing explains itself. A mode detail ends with a collapsed **Included Vocabulary** disclosure listing,
read-only, the words and replacements it inherits that are in effect there. Each source name (Global or
the shared vocabulary's) opens that vocabulary; each replacement says where it acts, and one too long for
its row offers **Show All** to read it whole in place. A mode's own word or replacement offers **Move to
Shared Vocabulary…** in its context menu and as an accessibility action, and the replacement editor shows
it beside **Cancel** (disabled, with a reason, while the editor holds unsaved changes). Its sheet picks an existing shared vocabulary or names a new one, then says
“Move this replacement to Programming?”, who uses it (“Programming is used by Agent and Markdown.
Future edits will apply to both.”), and what else the mode starts using; the mode is attached to the
vocabulary so it keeps the entry. A different entry already in the destination blocks **Move** and is
never overwritten. A vocabulary created for a move that then fails is removed again. Mode editors keep an
always-visible **Recognition and replacements** summary with an **Edit Vocabulary…** action; the full
composer and lists do not live inside the mode editor. That summary's help names the shared
vocabularies the mode uses.

- Add to Vocabulary: one compact composer with two labeled fields, **Word or heard phrase** (with an
  in-field example prompt) and **Use instead (optional)** — each field carries exactly one label, in
  Global, a selected mode, and the standalone panel. Leaving **Use instead** empty adds a
  dictionary word; filling it in creates a replacement. Adding a heard phrase that already has a
  replacement updates that rule in place — never a silent drop or a duplicate row. Entering a
  dictionary word that differs only in casing updates that existing word in place; the composer names
  the current spelling and uses **Update** rather than **Add**. The first field keeps focus after
  adding so repeated entries are fast. The composer's first level is just the two
  fields, the leave-empty hint, and the Add button; **Match heard phrase as a regular expression**
  lives behind the composer's **Advanced** disclosure (regex stays fully available, one disclosure
  away). When regex is on the first label becomes **Heard pattern**, **Use instead** is required, the
  composer can create only a replacement — the leave-empty hint disappears and only the regex help
  shows — and the disclosure stays open so an ON regex toggle is never hidden.
  **Use instead** grows from one line to a few on every surface. Global and mode Settings place **Open
  in a larger editor…** directly beneath the field for deliberate macro authoring; quick corrections
  in History and the standalone panel stay compact. A saved rule opens the **Edit Replacement** sheet with
  its multiline replacement editor already visible. Replacement content is
  stored exactly as authored (only the heard phrase is trimmed); the editor caps a single replacement at
  **65,536 characters** and refuses to save an over-limit draft rather than silently truncating it.
- **What a rule will do, before it is saved.** Where a rule acts is a default, not a question asked of
  every rule: an ordinary replacement fixes words inside sentences, and a new rule whose replacement
  ends in `<CR>` matches only when said alone. Existing rules keep what they do; editing one never
  changes it. The explicit override (**Anywhere in a sentence** / **Only when said alone**) sits
  under **Advanced**. When the composer or the Edit Replacement sheet holds a replacement, it shows, in
  order:
  - one sentence when the rule is not an ordinary word fix: **Matches only when said alone. Presses
    Return.** (or without the second sentence);
  - in the composer, for a new one-word rule that writes a lowercase word and whose plural has no rule
    yet, an unchecked **Also replace “pains” with “panes”** checkbox; checked, Add saves the plural as a
    second, ordinary rule that appears in the list. Rules are never widened at dictation time;
  - an advisory when a Return-pressing rule can act mid-sentence (**This rule also replaces words within
    sentences, where Return is skipped.**), shown whether or not History has an example, with **Only
    Match When Said Alone** beside it. That repair changes where the rule matches — the same setting as
    under Advanced — and takes effect on save; it never runs anything. It is distinct from **Match Whole
    Words…**, which stops the rule changing parts of words;
  - an advisory when the rule changes text inside other words, naming one example. For a regex rule,
    **Match Whole Words…** first shows the rewritten pattern, and **Use This Pattern** puts it in the
    draft. It is an advisory, not an error: a substring rule can be intended;
  - **Try a sentence**, directly below, which shows the result and whether the rule would press Return or skip
    the AI rewrite, so a rule can be checked with no History;
  - the rule replayed over the user's recent dictations in that scope, as one collapsed line that
    expands to the examples. An edit is compared with today's saved rules (**Saving this changes N of M
    recent dictations**), so a repair shows the damaged text coming back; a rule opened unchanged is
    compared with the scope without it (**Changes N of M recent dictations**). Warnings stay above the
    line, never inside it. A change in behaviour (Return, skipping the AI rewrite) counts as a change even when
    the words are the same. Each example names its mode and time, lists every changed span, and expands
    to the whole dictation; the first few show, and **Show All N Changes** lists the rest. It is labelled
    as local processing with today's settings, because an AI rewrite can still change the result. With
    History off it says there is nothing to check against.
- Dictionary: edit/remove saved words, import/export later only if needed. The first scan says only
  that terms use the intended spelling; a visible caption under **Words to Recognize** says recognition
  support varies by speech model and that the terms also guide a rewrite. Dictionary and replacement rows use the shared red
  trash action; deleting either opens an item-specific confirmation that distinguishes global entries
  from mode-only entries.
- **Find replacements in History.** Each Words to Recognize row lists the spellings the word already
  corrects (**Also corrects Cryden, Crayton**) and offers **Review mishearings…**, so teaching a name its
  next mishearing has one obvious place to return to. The action appears when readable saved History
  exists. The action moves below the word when they cannot fit on
  one line; long words wrap, and delete remains at the trailing edge. There is no word-selection state or separate launch
  button below the list. Availability follows saved records, independently of the History recording
  toggle or History pane filters, and refreshes while Vocabulary is visible. Without readable saved
  History, dictionary rows retain their ordinary text and independent delete controls.
  The action opens a compact editable sheet titled **Mishearings of “{word}”** and searches automatically across all saved History,
  all modes, and all speech models. Period and speech-model filters live in a collapsed **Search
  options** disclosure; changing them searches again on the same surface. Refreshing or narrowing a
  search preserves chosen edits and manually entered phrases. Search filters affect discovery, never
  the destination or the current speech model.
  **Use instead** is always editable and starts with the launching word. Edits change the proposed
  replacement text and previews; they do not rename the saved dictionary word or change the discovery
  target. The launching scope is shown once as **Add to**, with a short explanation of where it applies.
  Adding a dictionary word, from the Vocabulary composer or from History, runs this search at once and
  opens the sheet only when it finds likely mishearings, so a new name is taught in one step. Opened
  that way, the sheet is titled **“{word}” added** and its dismiss button reads **Not Now**, because the
  word is already saved. A single suggestion is asked as one question — **Also correct “Cryden” to
  “Kryten”?** with its sentence and **Correct “Cryden”** — rather than a list to tick. Suggestions lead
  the sheet, followed by one line, **Selected spellings will always become “Kryten” in this scope.**;
  the replacement text and its scope sit in a collapsed **Replacement and scope** disclosure below, which
  opens itself when the text has a problem, and **Search options** follows it. With nothing found the
  sheet says **No other spellings found in saved History yet.** and how to teach the next mishearing.
  Discovered phrases start unchecked. An unchecked suggestion shows its Heard sentence context and how
  many times it matched **in search**, straight from discovery; more examples expand in place. Checking
  phrases builds one combined replacement-stage preview over all saved Heard text, and each checked row
  shows its own share of that preview; changes that cannot be tied to a single phrase stay visible in
  **Combined preview**, which appears for several checked phrases or for any such change. A checked row
  whose changes all overlap other phrases points to **Combined preview** instead of claiming no matches.
  Examples outside
  the search filters are labeled. Editing **Use instead** rebuilds only the preview, never the search.
  Each discovered row offers **Edit heard phrase**, which opens an in-place editor and focuses it once;
  focus moves only on that action or on **Add a phrase manually…**, never because a row scrolls into view.
  A manual row stays inactive while blank: it is not counted, previewed, validated, or saved, and it never
  disables Add for other phrases. Typing a phrase includes it; unchecking it afterwards is respected. A
  checked phrase that is invalid shows its error beside the field and blocks Add. Conflicts, existing
  rules, and Global overrides appear beside the affected phrase, outside disclosures, whether or not it is
  checked. **Use instead** may be whitespace or line breaks; it is saved exactly as typed, with the same
  advisory the replacement composer shows. **Add a phrase manually…** remains available when no similar
  phrases are found. Empty results distinguish no possible mishearings from phrases already corrected
  automatically by existing replacements or dictionary recovery.
  **Add {n} replacements** saves the previewed rules in one write to the launching scope and closes the
  sheet; **Cancel** always closes without saving. Add stays disabled while the preview is updating or a
  checked phrase is invalid, and the footer says what is needed. Conflicting or already-saved rules are
  called out and excluded from the save. If words or replacements changed before saving, nothing is
  written: the preview is rebuilt against the current vocabulary, a notice says it changed, and Add must be
  clicked again. If History changed, nothing is written and **Refresh Search** is offered. If the word or
  the destination was removed, nothing is written and the first Add says which. Success appears in
  Automatic Replacements as **Added {n} replacements**. Searching never contacts a network service and
  never changes saved History or the dictionary word. Replacement text remains subject to a later AI
  rewrite unless it consumes the whole utterance.
- **History's Add to Dictionary never dead-ends on a known name.** When the selected words differ from a
  term already in Words to Recognize (select “Crayton”, enter “Kryten”), the sheet offers **Correct
  “Crayton” to “Kryten” from now on** with the one-line scope warning, and saves that literal correction
  through the same path as History's other corrections, instead of a disabled Add.
- **Set expectations honestly in the Dictionary copy** (do not overstate — say what actually
  happens). Recognition bias is a best-effort hint that only some models can take, so let each
  model's own capability drive the copy rather than naming engines here. A model that supports it
  offers a per-model switch for using the dictionary during recognition; a model without it should be
  labeled **No recognition bias**. Independently of the model, KeyScribe repairs near-misses right
  after transcription whenever the mode's dictionary is non-empty — that is always on, so never
  present it as something the user can turn off — and dictionary terms always help the optional
  rewrite. Never imply guaranteed recognition.
- Replacements: human-readable `When heard`/`Use instead` rows, separated by a hairline divider. The
  heard phrase and the `Use instead` value are both primary text (a one-character value such as `.`
  must not read as a disabled hint); a regex pattern is shown monospaced so backslashes, brackets, and
  punctuation stay inspectable. The `Use instead` value shows as
  exactly **one bounded preview line** (line breaks and tabs rendered as `\n`/`\r`/`\t`, a
  whitespace-only value showing its spaces as `␣` so it never looks empty, capped so a row
  never grows with the replacement body); the full value stays available in the larger editor. Regex
  rows use `Pattern` and retain a visible `Regex` badge. Rules match the heard text once and replacement
  output is never matched again. When rules overlap, the longest actual match wins; equal matches prefer
  the selected mode's rule over Global, then the topmost rule within the same scope. The list explains
  that replacements happen before any AI rewrite, which may still adjust the result; a longer phrase wins
  when two rules could match; and, when multiple rules are listed, the higher rule wins if two match the
  same words. Each row has a subtle drag handle and uses the platform table-reordering interaction. The
  system insertion marker appears only at positions that would change the order, never immediately above
  or below the row's current position. A context menu and accessibility actions provide **Move up**/**Move
  down** without permanent arrow-button clutter. The list expands to fit its rows and relies on the
  Settings pane's scrollbar instead of introducing nested scrolling.
  A trailing pencil (and **Edit Rule** in a rule check) opens one **Edit Replacement** sheet, presented by
  the Vocabulary pane rather than anchored to the row, in the same treatment as the voice command editor
  sheets' title and padding, and is laid out so an ordinary short rule fits without scrolling: one compact
  group (**Heard phrase**, **Use instead** — one line that grows for multiline text, with **Open in a
  larger editor…** — and beneath them **Plain phrase · Use a regular expression**, or **Regular
  expression** with its capture help), then the rule preview above, then **Advanced** (the scope
  override). Fields span the sheet's width. The sheet is as tall as its content, so a short rule leaves no
  gap above the buttons; expanded examples scroll within a bounded height instead of growing the sheet,
  and **Cancel** / **Save Changes** stay fixed at the trailing edge below it. The character count appears only near the limit.
  **Save Changes** applies the fields atomically and preserves the rule's position; **Cancel** leaves the
  rule unchanged. If the rule changes or disappears outside the editor before saving, the sheet stays
  open and explains that it must be reopened instead of pretending the stale edit saved.
  Mode rules with the same identity override their included Global counterpart. Reordering changes only
  the tie priority between rules in the displayed scope.
  Each row's label line carries a right-aligned, single-line secondary-text usage caption (it truncates
  rather than wrapping, so it never adds height) so the user can see which rules earn their place:
  `Used in 14 dictations · last used Oct 19` (`today`/`yesterday` when recent), `Not used since added Aug 2`, or
  `Added today`. A rule that already existed when counting began has no known add date, so it never
  claims one: it reads `No uses recorded since <the day counting began>` (`No uses recorded yet` on that
  day). It counts dictations that reached their destination and that the rule actually affected — a
  match that left the words and the behaviour unchanged is not a use, and neither is one that changed
  only text inside other words — independent of History. It is
  read-only: rows keep the user's order because order is tie priority, and nothing is ever removed
  automatically. Below the row, an advisory names problems the rule caused as it is now: `Changed text
  inside other words in 6 dictations`, `Did not press Return in 2 dictations, because it matched
  mid-sentence`. Editing the rule starts these counts over (`Since you edited it: …`), so a fixed rule
  never carries an old warning; the use count carries over. These describe what happened when the
  dictations were made.
- **Check Rules Against History** (Automatic Replacements, when History exists) reads History again on
  every click, replays every rule in the scope over recent dictations with today's rules, says how many
  dictations it checked, and lists each rule that changes text inside other words or would drop its
  Return (even where the words come out the same), with one example and **Edit Rule**, which opens that
  rule's editor. With no dictations in scope it says there is nothing to check. It is labelled as what
  today's rules would do, not a record of what happened, and covers rules edited by hand. A hand-edited rule that cannot run at
  all (a pattern that does not compile or could take too long, or `<CR>` not at the end) is reported as
  a config advisory naming the file and rule; the rest of the file keeps working.
- **The composer says what Add will do before it is pressed in Settings, mode settings, and the standalone panel.** A live status directly below the relevant fields covers
  the non-obvious cases: a duplicate word ("Already in Words to Recognize", or "…already included from
  your global vocabulary" in a mode), an identical replacement, and an update. The button always says
  what it will save — **Add Word**, **Add Replacement**, **Update Word**, or **Update Replacement** — and
  an update's caption names the current output ("…“foo” currently becomes “barn”"). Duplicates
  disable the button but keep the composer populated (a clearly visible existing-entry status, never an error);
  a mode-local rule that overrides a global one adds normally with a caption naming the overridden
  output. Nothing here blocks — deliberate re-entry is answered with facts, not warnings.
  In the standalone correction panel, an already-saved replacement still allows **Add & Replace Selection**;
  the existing rule needs no write, but its correction is still applied to the selected text.
- **The standalone Add to Vocabulary panel is the quick correction surface, with the same behaviour as
  Settings and History.** It keeps two fields, the **Save to** destination, and the action row, with one
  hint beneath **Use instead** (**Leave Use instead empty to add a word.**) and no repeated explanation.
  Regex and the where-it-acts override sit under **Advanced**; the matching defaults, behaviour sentence,
  and Return advisory with **Only Match When Said Alone** are the composer's. A replacement shows one
  summary line (**Replace “Cryden” with “Kryten” in modes that include Global vocabulary.**), and the
  destination reads **Saved on this Mac.** followed by **Applies in modes that include Global
  vocabulary.** or **Applies only in {mode}.** Shared vocabularies follow the modes under a **Shared**
  heading; one reads **Applies in {modes}.**, adds **and in {disabled modes} once enabled**, reads **Saved
here. Applies once {modes} is enabled.** when only disabled modes use it, or **Saved here, but not
currently used by any mode.** The
  default destination is unchanged, so a correction never reaches more modes than before unless the user
  picks a shared vocabulary. It has no History preview. A word already added never
  dead-ends: it offers **Review Mishearings…**, and when the panel opened on selected words that differ
  from it (“Crayton”), **Correct “Crayton” to “Kryten”**. Adding a word runs the same mishearing review
  as Settings: it opens over the panel only when History holds likely mishearings, offered unchecked;
  otherwise the word is saved and the panel says **“Kryten” added**, that no other spellings were found
  yet, and how to teach the next one, with **Done**.
### AI Services

An AI service is a named connection, not a global provider choice. The persistent list is **Your
Services** only: each row shows its name, health, and provider · model. A service a cloud speech model
uses shows two lines instead, `Speech: <model>` and `Rewrite: <model>` (`Rewrite: not set` when it has
none); a service used only for speech is not incomplete, so its status follows its sign-in, never
`No model set`. **Unused** appears only as a subdued advisory when multiple saved services make it useful,
and a service a cloud speech model uses is never unused. The bottom **Add AI Service…** action
opens a compact provider chooser for hosted providers and **Custom (OpenAI-compatible)**; it previews
the selected provider before adding a seeded service and opening that service’s editor. The chooser has
a visible **Cancel** action as well as the Escape shortcut.

Selecting a **saved** service opens its **live editor directly** — no summary, no *Edit Connection*
step. The editor is immediate-apply and carries **Test Connection** and the trailing-red **Delete AI
Service** in place. Selecting a **provider starter** shows a read-only preview (endpoint known?,
sign-in, model default) with one CTA, **Add Service**: it persists a connection seeded from the preset
immediately, in an honest `No key set` state, selects it, and drops into that editor where the key is
pasted and the connection is Tested. The service is never presented as usable until it passes a Test,
and a failed Test surfaces in the editor rather than removing the row.

Onboarding keeps the stricter **test-then-save** flow: its **Connect** button
tests the endpoint with the key as typed and only then stores the key and the service, so a failed or
cancelled test leaves the Keychain untouched — that surface has one shot to produce a working service. The Settings pane deliberately relaxes this so
`Add Service` behaves like `Download`/`Add Mode`. The status vocabulary and error strings are shared
across both surfaces.

The editor answers the ready path first: its header shows the service name, provider, and latest status;
**Connection** holds credentials, then **Model** leads directly to **Test Connection** and its result.
**Connection options** and **Rewrite settings** follow, then **Used by** and the separate delete action.
The latest test result remains in the header and beside the test action.

For a service a cloud speech model uses, **Model** becomes **Models**: **Speech** names its model, with
“Used for every dictation. Change or test it in Speech Models.” (or “Saved in Speech Models, not in use.
Change or test it there.”), then **Rewrite** holds the model field. An empty rewrite model is a neutral
caption, “Not set. Choose a model to use this service for a mode's rewrite.”, not the required-field
advisory, and the disabled test says “Tests rewrite. Choose a rewrite model first; speech is tested in
Speech Models.” **Used by** lists `Speech (every dictation)` first while it is the current speech model, and
its caption then says every dictation's voice goes to the provider while it is the speech model. Deleting
such a service warns first: “Your speech model uses this service; speech switches to <Backup> on this
Mac.”, or, when its cloud model is not current, that the cloud model is removed too.

- Known providers keep their type, endpoint, and authentication mechanism out of the first scan.
  **Connection options** reveals changing the service type; Custom then exposes the endpoint and
  **No Auth**, **API Key**, or **Command** mechanism. Hosted presets pin their own URL and use API keys.
- API key state is singular: **API key saved** + **Replace key…**; no saved key + field + **Save key**;
  or an unsaved key + enabled **Save key**. Command shows its field and an inline required-state message.
  Generated tokens stay in memory only.
- **Model** — model id is always visible. Fetching models is a helper; when fetched models exist, a
  visible picker selects one while the chosen id remains visible in the model field. Find models never
  replaces a model already set, listed or not; it fills in the first one found only when the field is empty.
- **Connection test** — user-initiated only, disabled until the visible prerequisites are met. A passed
  test adds one secondary line naming where reasoning landed for this model (“Reasoning: Off”,
  “Reasoning: Low — the lowest this model accepts”, “Reasoning: Off — requested; the service doesn't confirm it”), so
  a model that would not lower its reasoning is visible before the first dictation. The test first
  saves every field still being edited, and a field that cannot be saved stops the test and says why.
  A model ID enables the test as it is typed; other required fields enable it once saved. When saving
  crosses into another service and asks to confirm, the test does not run; cancelling restores the
  saved values in every field. A failure the model could cause names the model the test used. When the
  service refuses a model that its own list offers, the message says so and points at the service's
  documentation for the form of the ID to use.

Keep API parameters out of the first scan. Endpoint and authentication configuration live under
**Connection options**. **Reasoning** and **Minimum output allowance** live under **Rewrite settings**;
its summary names the reasoning choice. They
are not gated on a passed test, because a model that reasons too much is exactly the case where the
connection only half works.

- **Reasoning** — **Recommended — least reasoning** (the default) asks for the least reasoning the model accepts and
  may land on a low level rather than off; **Model default** sends no setting. Between them, only the
  levels the service lists for the selected model, when it publishes that (fetched with the models);
  otherwise the full vocabulary, with the row reading “Supported levels unknown” and help saying that a
  level the model rejects stops the rewrite and says so. A chosen level is used exactly or the rewrite falls back with
  that reason — it is never silently swapped for another level. A stored level the model does not list
  stays selectable and reads “Not listed for this model”. A model that always reasons says so.
- **Minimum output allowance** — the base room for the rewritten text, a whole number of at least 256,
  with **tokens** beside the field. The caption explains that the app increases the allowance for longer
  dictations and reasoning, and suggests increasing it when rewrites are cut off.
  Long dictations are given more, and extra room is added whenever the model may reason; a ceiling the
  service publishes for the model is shown and never exceeded. A ceiling saved for one model or endpoint
  is dropped when either changes, rather than applied to the new one. An entry that is not a valid number
  marks the section like any other error, and the caption names the value rewrites still use.

### Modes

The Modes pane’s persistent list is **Your Modes**: Plain Dictation — the Direct floor — plus every
materialized mode. **Add Mode…** opens a compact chooser with **Start from a template** and **New blank
mode**; templates are reusable starting points, so the chooser always shows the full starter catalog and
each template keeps its read-only preview there. The chooser has a visible **Cancel** action as well as
the Escape shortcut, and its preview scrolls only when a smaller window needs it. Pressing **Add Mode**
materializes a fully editable mode, added **Disabled**, keeps it selected, and opens its editor. The
first instance created at a template's free catalog id keeps its seed identity, so it continues to
receive starter updates until the user edits it; adding the same template again creates a fresh,
distinct instance (**Email 2**, **Email 3**, …) with no seed identity. This differs from **Duplicate
Mode**, which copies the selected *customized* mode rather than the pristine catalog template. Existing
installs keep their previously-seeded starter files unchanged.

The Modes list shows the user-visible summary of each mode:

- name and enabled state (a disabled mode reads "Disabled");
- one routing fact and one processing fact, such as `Right-⌥ · On this Mac`, `Safari · Cloud rewrite`,
  or `Say “as an email” · Cloud rewrite`. While a cloud speech model is current, a mode without a rewrite
  reads `No cloud rewrite` instead of `On this Mac` (also in the Add Mode preview's **Runs**), since its
  audio leaves the Mac. The Agent mode's processing fact names where its words go, `Sends to
  agent` (or `Cloud rewrite, sends to agent`), never `On this Mac`, since the agent passes them to its own
  provider. Wherever a mode's shortcuts are shown, several are joined
  with “or” (`Fn (Globe) or Mouse Button 4 · On this Mac`), and a shortcut that repeats an earlier
  one on the same mode is not listed. Stop-only shortcuts are omitted from these start/routing summaries.

When a mode's file has an error, its editor is **read-only** and a notice above it names the file and the
parser message, with **Show in Finder**: the mode is running on its last working version, and saving from
Settings would replace the user's broken edit with that version. A key in the file that the app does not
read is named in an advisory above the editor, with a suggestion when it is close to a real key, since
editing it has no effect. Saving from the editor is refused until that key is fixed or removed in the
file, since the save would otherwise delete it; every other in-app save to such a file is refused the same
way, with a notice naming the file and key, and a sheet that refused keeps its draft open.

While a cloud speech model is current, a line above **Your Modes** reads “Speech: <service> (cloud), every
mode” with a **Speech Models** link that opens that pane, and every mode's summary card, Plain Dictation's
included, gains a **Speech** fact: “Your voice is sent to <service> to transcribe”. Its **Text goes** fact
then reads `No cloud rewrite` for a mode without a rewrite. With an on-device model current, none of this
shows and every surface reads as before.

The editor presents a short **Mode summary** at the top. The editor is divided into progressive
sections:

1. Name and **Enabled**, together in an untitled group directly under the summary. (There is no "default mode" — the **Direct** system mode is the
   floor and owns Fn; bind Fn to another mode to change the everyday default. Direct's own editor is a
   reduced, mostly-locked form: shortcut + result handling only.)
2. **How to start this mode** — keeps the shortcut and **Press behavior** together, followed by an
   optional **Spoken phrase**. The combined press behavior is titled **Hold to talk; tap to toggle**,
   presenting the two supported actions in parallel. **Double-tap to start** is selectable only while the
   shortcut is a single modifier key; for any other shortcut it stays listed but disabled, labeled
   **(single modifier keys only)**, and changing the shortcut to such a key returns the press behavior to
   the default. A mode file pairing it with another key shows the default behavior in the picker, with an
   advisory caption naming the requirement and a **Use Hold to talk; tap to toggle** button that writes the
   default. While the press behavior is double-tap, the shortcut menu adds **Either ⌘**, **Left-⌘**,
   **Either ⌃** and **Left-⌃** (a lone tap of these does nothing under double-tap, so they are safe only
   there) and drops ⌃⌥⇧⌘, which double-tap cannot use. During a double-tap take the recording HUD does
   not take key focus; typing reaches the app, and Escape still cancels. The phrase explanation says what the feature does
   and that the phrase is removed from the result. Add controls precede saved phrases. Plain Dictation
   uses the same shortcut structure and adds one concise explanation of its special fallback role.
   The shortcut well edits the mode's **first** shortcut and preserves any others. Additional
   shortcuts written in the mode's file appear here as a read-only **Also starts with …, configured in
   its TOML file.** note, naming an extra shortcut's press behavior when it differs from the first; a
   stop-only shortcut is listed as **Stops with …** instead. The `start` and `stop` press styles are
   TOML-only: an existing value appears as read-only **Start only · configured in its TOML file** or
   **Stop only · configured in its TOML file**, replacing the press-behavior picker while leaving the
   shortcut well editable. The same
   note says when a later shortcut is ignored because it is the same press as an earlier one, or
   is listed twice. The conflict caption beside them names the shortcut it concerns whenever that is
   not the first, so a warning under the well is never misread as being about the well's key. A
   shortcut another mode already claims is reported as never firing, in red, even while the mode's
   other start shortcuts keep it reachable; an unshadowed stop shortcut does not make a mode reachable
   from a start key. A shared shortcut with opposing start/stop actions gets its own advisory: the
   first registered binding determines the action, and the user should choose different shortcuts.
3. **Where it works** — states whether the mode is available everywhere or only in listed places.
   **Add app or website…** precedes saved places and offers running apps (with their icons), Choose from Applications…,
   Enter Bundle ID…, and **Website…**. Window-title regexes and raw URL patterns live under
   **More precise matching**. Availability is separate from the ways a user starts or selects a mode.
4. **What it does** — live edits (a caption naming two of the phrases, with **What can I say?** opening the
   full list), spoken symbols, numbers (inverse text normalization), and an
   always-visible **Recognition and replacements** summary. Whether the mode dictates, replaces the
   selected text, or answers about it is fixed by its template and shown read-only on the summary's
   **Does** line, never as a control here. Its
   **Edit Vocabulary…** action opens Vocabulary with that mode selected. (Dictionary recovery is not
   a setting anywhere — it runs automatically whenever the mode's dictionary is non-empty.)
5. **Improve with AI** — disabled by default; connection, plain-language instruction, and the
   mode's **reusable writing instructions** (fragments): listed by name directly under the
   instruction they extend, reorderable (they append in order), edited in place in a popover, and
   added from a single menu of existing instructions or a new one. They appear only once an AI
   service is selected, since a fragment is appended to the rewrite instruction. Under them, one caption
   (“Reuse writing instructions across modes.”) and **About reusable instructions**, a help dialog with
   examples, the order they apply in, that they win over the mode's own instruction when the two conflict,
   and that editing one changes it for every mode that uses it. The service row's caption follows the
   choice: with no service it says no text is sent for rewriting (or, for an answer mode, that nothing is
   sent and a service is needed to answer). In an enabled mode, a rewrite with no service chosen, one that no
   longer exists, or one with no rewrite model (set up only for cloud speech) shows an `IssueText` above that
   row, and the summary's **Text goes** line and the mode's row in the list say so. A dictation in a mode whose
   service has no rewrite model sends nothing: the local text goes in with the usual rewrite fallback notice.
6. **Data sent with AI** — visible only after AI rewrite is enabled. Privacy and context are
   mutually exclusive by design; the UI makes the tradeoff explicit before allowing either. While a cloud
   speech model is current, the redaction switch's caption adds “This hides text only; your voice is sent
   as audio.” (the Agent mode's switch too).
7. **Result handling** — history exclusion, trim trailing punctuation, ending spacing, and read-only
   notes when TOML-only behavior such as a custom insertion method or submit key is active. While a cloud
   speech model is current and the mode is kept out of History, the exclusion's caption adds “Your voice
   still goes to <service>, so the HUD is then the only record of where it went.” (every mode's exclusion,
   Plain Dictation, Agent, and Voice Commands included).

Plain Dictation stays deliberately small: the same header card as other modes (name, **Built in**, its
shortcut), then **How to start Plain Dictation**, **What it does**, and **Result handling**.
Its spoken-editing control's caption names phrases such as “insert new line” and “scratch that”, and
**What can I say?** lists the rest; it
does not imply an AI rewrite or a separate expert mode. What it does also carries the vocabulary row,
which says Plain Dictation uses Global vocabulary and whose **Edit Vocabulary…** opens Global.

**Voice Commands** is a built-in mode. It ships
with no shortcut, and its list row reads `Off — no shortcut` until one is set. Its shortcut is never
shared with another enabled mode. Recording one that another mode uses — for Voice Commands, or Voice
Commands' shortcut for another mode — changes nothing until the user confirms “Use [shortcut] for
[mode]?”. The confirmation names every mode that uses it, says whether the press will run commands or
type speech afterwards, names a key given up under a different name (moving ⌘ takes Left-⌘), and says
which modes are left with no shortcut. On the first Voice Commands shortcut it also carries the
voice-command notice below. **Move Shortcut** removes only the clashing shortcuts from those modes,
keeps their others, and assigns it to the destination in one write; **Cancel** keeps everything. The
check is repeated against the files before writing, and if the modes using the shortcut changed in the
meantime, nothing moves and the pane says to try again. A failed write restores what it had already
written; if a restore also fails, the pane names the modes that could not be put back and shows the
files as they now are, instead of claiming nothing changed. After a move the pane shows “Moved
[shortcut] to [mode] from [modes].” with **Undo**, which stays only until one of those modes changes or
the pane is reopened. Undo rereads the files first and changes nothing if those modes were edited
outside Settings or if another mode has since taken a shortcut it would restore; undoing the repair of
a clash written by hand puts that clash back. Only a newly added
shortcut asks: an unrelated edit to a mode whose shortcut already clashes saves as before, but
recording a different taken shortcut on it still asks. A mode left without a shortcut is
not marked as needing attention; its row already says how it starts. Enabling a mode whose shortcut
clashes is still refused. A clash written into the files leaves the press with the other mode; the
Voice Commands editor says so and offers **Move Shortcut to Voice Commands…**, the same confirmation.
Speech on its shortcut is
never typed: a command it understands runs, one that matches more than one destination asks which one
(§5), and anything else shows an Error naming what was wrong (a command it did not recognize, with what was
heard; no match; or too many matches) and changes nothing.

When you first give Voice Commands a shortcut, a notice titled **Using Voice Commands** explains
that the assigned shortcut switches apps and windows by voice, and users can add commands that run scripts
or Shortcuts. It explains that recognition can get a name or input wrong, bringing an unintended window
into view during screen sharing or starting an unintended saved action. Scripts and Shortcuts run by
voice may act without asking for confirmation and, depending on their steps, can change files, send
messages, or share information.
**Set Shortcut** accepts it; **Cancel** leaves the shortcut unchanged. App names already work without
adding a command, so this notice does not wait for **Add Command…**. That acknowledgment
is remembered for this configuration across launches; resetting onboarding or configuration clears it.

Each command sheet carries guidance written for what that kind of entry can do,
weighted by what it risks. An app, link, or tab search opens apps and links or switches windows and tabs, so its sheet ends
with a brief, neutral **If a name is misheard** help link (the wrong app, link, tab, channel, or mailbox
can open, which can bring the wrong content into view while sharing the screen) and never opens with a warning. A script runs
with your account's permissions and can change or delete files; a shortcut can send messages, change or
delete files, or send its input to online services, depending on its steps. A new script or shortcut sheet
opens with that warning expanded, each time, and also says a misheard name can start it; editing one shows
it collapsed below the editable fields and preview.

The editor uses the same grouped form, shortcut controls, vocabulary row, and Result handling vocabulary
as other mode panels. Copy leads with what to say and what will happen. Technical details stay in
collapsed disclosures. Add/edit sheets use a scrollable form with a fixed footer so validation and
Save/Cancel remain visible, even with an expanded notice or a long command. Add actions sit in normal form rows before saved entries, matching Triggers and
Where it works. Vocabulary likewise puts its composer before saved words and replacements. Persistent
master lists (Your Modes and Your Services) keep their bottom action bar.
Its sections are, in order:

1. **Start with a shortcut** — the same shortcut structure as Plain Dictation, labeled **Start shortcut**
   to distinguish it from actions in the Shortcuts app. There is no caption under it: the empty shortcut
   well already asks for one, and the header says what the mode does. Its shortcut can never be shared with another mode: recording one that another
   enabled mode uses (or giving another mode this one's) asks to move it, with Undo afterwards (see the
   Voice Commands paragraph above), and a shared shortcut written by hand shows a red caption here (“…
   also uses this shortcut, so it does not start Voice Commands”) with **Move Shortcut to Voice
   Commands…**, and marks the list row and the menu-bar badge as never firing.
2. **What you can say** — one line (“Open apps by name, with nothing to configure. Commands you save below
   add places, scripts, and shortcuts.”) and **What can I say?**, a help dialog built from the same rows the recording HUD shows:
   **Commands** with two fixed example apps, Safari (as the browser) and Notes, named once in its
   opening line (the recording HUD is where the user's own running apps show), in the HUD's order, including “open Safari …”
   while **Find items in apps** is on and the reply commands while Read Agent Replies Aloud is on; the one
   distinction a user must know (“Open” can start an app. Use “switch to” to stay with what’s already running.);
   **Saved commands**: how a saved command is reached (“open” and its name for a place, or “run” and its name for a
   script or shortcut), followed by every command the user has saved, as the HUD lists them; and that “what can I
   say” while recording shows the list with the user's running apps. There is no expanded phrase guide here. Spoken input is explained beside the script and
   shortcut input controls; choosing a match is explained in the choice panel when it appears. The cheat sheet
   carries the fuller phrase reference, with the other ways to say each phrase. Alternative verbs
   and their common mishearings still work in live commands and Preview
   a command without changing the original heard text or action input. A saved name never acts on its own:
   a place, link, or tab search follows “open” or “switch to”, and a script or shortcut follows “run”, so a
   name that starts with a verb or matches a built-in phrase cannot take it over. A saved name said alone
   runs and opens nothing and says the phrase to use (“Say “run new note buy milk” to run it.”). A take that
   is only “cancel” or “never mind”, or ends with it as its own sentence, runs nothing and says “Cancelled. Nothing ran.”, and an optional
   “please” before or after a recognized command (“please open Mail”, “repeat that, please”) changes nothing,
   except that a closing “please” stays in the words a script or shortcut that takes words receives. A name a
   place and a script share offers both verbs (“Say “open docs” to open it or “run docs” to run it.”), and a
   bare saved name while a numbered choice waits keeps the choice and asks again. **Find items in apps**
   is a toggle in this section, on by default. Its help says how to ask, what is read on demand, and that
   apps such as Slack may use more memory after turning on their accessibility support.
3. **Preview a command** — a field that shows what a typed phrase would do, live, without running anything (a script
   shows the exact command line it would run, a shortcut its name and input). A result is two short lines: the
   outcome (“Switch to Gmail”, “Open Example Page”, “Run Deploy”) and what kind of thing it is and where (“Window
   in Brave Browser”, “example.com in Google Chrome”). An app reads “Open Slack” / “App · starts it if needed”
   only when the phrase would start it; a running app, or any app after “switch to”, reads “Switch to Slack” /
   “App”. “Switch to” naming something that is not open shows “Nothing to switch to” with the phrase that
   would open it. “Open” searching a browser that is not running cannot be checked, since the preview starts
   nothing: it reads “Open Chrome and find “github”” / “Chrome isn’t running, so the preview can’t check its
   tabs.”, never a missing tab. Window and tab titles carry whatever their app appends, so
   the outcome names the parts of the title that hold the words the phrase used. A script's or shortcut's command is
   shown in full. When the outcome shortened a title or a saved page shows only its site, a collapsed **Details**
   disclosure under the result holds the full title or address, reachable by keyboard, and only then is the outcome
   cut to one line; otherwise it wraps, so every name stays readable without hovering. A phrase that would ask which one
   says so neutrally (“Would ask “Which one?””) and lists the numbered choices one per line, each name in full
   (wrapping when long) beside the context that tells it apart (app, browser, or site); it never invites an answer,
   since a preview creates no question to answer. It sits beside the phrases it
   tests and re-checks the typed phrase whenever a place, an action, or the vocabulary changes. When the mode's vocabulary changed the
   phrase, it shows `Read as “…”` above the result. The introduction explicitly says nothing opens or
   runs. **What the preview checks** is collapsed with a visible “May ask for browser access” summary;
   its content explains that matching windows and tabs reads titles, and checking tabs reads addresses
   and may request permission to control the browser.
4. **Commands** — every saved command in one list, in file order, whatever it does. A short introduction
   says a saved command is a name of your own for an app or link, or a script or shortcut to run; the empty
   state reads “No saved commands yet.” **Add Command…** offers outcome-named starting points: **Open
   Current App (name)** and, when that app is a browser that can list its tabs, **Open Current Browser Tab**
   (both read from the app that was frontmost when Settings opened); then **Open an App…**, **Open a Link…**,
   **Run a Shortcut…**, **Run a Script…**, a divider, and **Find a Browser Tab…** (a saved tab search, in any
   browser or one chosen). The outcome is chosen
   once, here: no sheet asks it again, and editing a command opens the sheet for its kind. Until the browsers
   on this Mac have been checked, a disabled **Checking browsers…** item stands where **Open Current Browser
   Tab** would be. Every starting point opens a normal command sheet that saves an ordinary entry in this
   list, edited from its row; there is no separate template lifecycle.

   Every sheet shares one shape: a script or shortcut's warning, **What should happen?** (the app, link, tab search's browser,
   shortcut, or program), **What will you say?**, then the optional input or arguments, and **Preview**; the
   technical details sit last. The target comes first so choosing it can suggest the spoken name, which
   follows the target until the user types their own.
   **What will you say?** has **Spoken name** with a caption saying what saying it does, and a collapsed
   **Other names (optional)** disclosure whose summary shows the names already set (or “None”), holding the
   comma-separated field and a caption suggesting one for a word that is often misheard; it opens itself when
   one of those names has an error. The tab search's spoken-name placeholder is “tabs”, since a browser's
   own name already finds its tabs. There
   is no setting for whether a name works on its own: none does, since every saved name follows its verb
   (“open” for a place, “run” for a script or shortcut, which the field captions say). Any phrase can be a name,
   including one that starts with a command word (“go home”, “open notes”). Below the fields, orange
   advisories name concrete outcomes among commands reached by the same
   verb: a phrase another command already answers to (saying it will ask which one), a longer saved name that
   takes over some of what this command would receive (“run slack joe” reaches Slack Joe instead), and a
   longer name that takes words away from an existing command that takes them (adding Note work beside Note).
   **Preview** is an example card, “You say” → “What happens”, for a sample utterance (“buy milk” for words,
   “inbox” for a tab search), read through the mode's replacements and checked against the other saved
   commands exactly as a live command would be. When a replacement or another
   command would send the sample elsewhere, or it would ask which one, the card is replaced by an orange
   advisory saying so, quoting what the replacements read it as. It shows only once the draft is
   valid. The same check runs on each **other name** the replacements rewrite, and a lost one is listed
   with the advisories below the fields. A sheet's title names the starting point when adding (**Open an App**, **Open a Link**,
   **Run a Shortcut**, **Run a Script**, **Find a Browser Tab**) and reads **Edit Command** when editing; its buttons
   are **Add Command**, and **Delete Command** in red at the trailing edge, with a confirmation.

   Each row leads with an icon: the app's own for an app, the chosen browser's for a web page or tab search
   (a globe for **Any browser**), a terminal for a script, the Shortcuts icon for a shortcut, and a generic
   symbol when that app is not on this Mac. Icons come from the installed apps only; no site icon is
   fetched. Each row's `Say:` line shows its spoken names, with `…` when it takes words (“Mail”, “web hooks”,
   “chrome …”, “deploy …”), then where it goes or what it runs,
   then a badge: **App**, **Web page**, **App link**, **Tab search**, **Script**, or **Shortcut**. A script row
   shows its command line and an orange advisory when the program is missing or not executable; a shortcut
   row shows the shortcut's name and input, and an orange advisory when that shortcut is no longer in
   Shortcuts. Any row also shows an orange advisory when your replacements send one of its names to
   something else, so a rule that takes a name away is visible without opening the command. Under the list sit the **Using Voice Commands** help link, then one caption (“Actions start without an
   extra confirmation. macOS or the action itself may still ask for permission.”) and a **Permissions and
   confirmations** help dialog explaining that macOS may request access when an action first controls another app or
   accesses protected data; Shortcuts can offer **Allow Once** or **Always Allow**, and actions can include
   confirmations on every run. A macOS dialog may name the app even when a script triggered it, and a
   permission granted through Terminal may not apply to a run here. The copy distinguishes those prompts
   from the app's own behavior: it starts actions without adding a confirmation, and some actions run
   immediately. An action that seems to be waiting may have an approval dialog open.

   **Open an App** has an **App** row; the app
   is chosen with the same app chooser as a mode's **Where it works** (running apps with their icons,
   **Choose from Applications…**, **Enter Bundle ID…**). The name follows the chosen app or page until the
   user types their own; for an app it is the name shown in the Applications folder, whichever way the app
   was chosen. **Open a Link** has a **Link** field: a web address or a link that opens an app (a chat channel or note link). For a web
   address the caption says it switches to an open tab whose address starts with it or opens the page, and a
   **Browser** picker follows; for an app link the browser picker and **Finding open tabs** are hidden, the
   caption names the app that opens it (“Opens this link in …. Open tabs are not checked.”), and an orange
   advisory says when no app on this Mac opens it. If the current tab cannot be read, the sheet opens on a
   link with that browser chosen and an orange advisory asking for the address. **Find a Browser Tab**
   says to say “open” and the name, then words from the tab's title or site, and has the
   **Browser** picker. Tabs that match equally well in one browser always switch to the leftmost match in its
   frontmost window that has one; only ties across browsers offer a choice. Navigation keeps the choice list to
   a minimum: sidebar items tied by name open the first in sidebar order, and a sidebar that could not be read
   in full still opens its match. Finding items inside an app needs **no
   setup** and has no control in the sheet: while **Find items in apps** is on,
   an **Open an App** command's caption reads “Say “open” and this name to open the app. Add more words to find a tab, channel,
   mailbox, or other item in it.” (and “Say “open” and this name to open it.” while the setting is off). The same works for
   any app's own name after “open” with nothing saved. There is no item list or read button in Settings; the sidebar is read only when such a phrase is spoken, and a failed lookup says what was searched
   and how to reveal more (expand a section or scroll the sidebar). **Preview** never reads a sidebar: it
   says the phrase would look in that app's sidebar, opening the app first if needed. The phrase fields
   also carry an orange advisory when a spoken name is also an installed app's name (a command named
   “sublime” that opens TextEdit while Sublime Text is installed), since the saved command silently wins.
   A spoken command whose sidebar open cannot be confirmed shows an orange advisory naming the item instead
   of the usual confirmation. Older sidebar commands open as ordinary app commands. The **Browser** picker lists every
   app that opens web links, including ones whose tabs cannot be read (their pages open directly), plus
   **Any browser**. While browsers are being checked, a caption says **Checking browsers…**, and **Any
   browser** or a saved browser stays selected; a refresh never changes a choice the user made. Entering
   Voice Commands, opening the sheet, or returning to KeyScribe while either is open re-checks the browsers
   once the last check is older than the installed-apps refresh window, so a browser installed moments
   earlier can still be missing until that window passes. **Finding open tabs** is a collapsed disclosure
   with a visible permission summary. It explains that it reads open tabs' titles and addresses, that **Any
   browser** checks every running browser that can list tabs, including private windows, and that macOS may
   request permission the first time a browser is checked. A field's problem shows beside that field, and
   **Add Command** stays disabled until the command is valid.

   **Run a Shortcut** is organized into **What should happen?** (the shortcut), **What will you say?**,
   **Input (optional)**, and **Preview**. The shortcut is picked from the user's shortcuts (stored by
   identifier, so renaming it in Shortcuts keeps it working); the name follows the chosen shortcut until
   the user types their own. The optional **Input** uses `{text}` to mark the spoken words. The preview shows the actual input, with and without spoken words. The picker includes
   **Refresh List** and **Open Shortcuts…**; empty and unavailable states explain how to recover. A caption
   says a shortcut may open an app or ask a question, advises checking for a dialog if it is waiting,
   and says its final result appears in History when saving is enabled for this mode. An existing
   shortcut's sheet holds the red **Delete Command** action, with a confirmation saying the shortcut
   itself stays in Shortcuts.

   **Run a Script** is organized into **What should happen?** (the program, a path
   field plus **Choose…**), **What will you say?**, **Arguments (optional)**, and **Try it**. Arguments go one per line, with
   `{text}` marking where the spoken words go. Beside the arguments it says the script should treat
   those words as input, not as code to run; the finer rules (blank lines, when words are
   needed) sit in a collapsed **How scripts run** section. The full-path field says pipes and redirects
   do not work there; the disclosure explains that the program runs without a shell or Terminal window
   and may need full paths or PATH set inside the script. **Try it** combines editable **Sample words**,
   a compact preview of what the person would say and what would happen, and **Run Once** in that order.
   The sample starts as “buy milk” and updates the preview as it is edited; the preview still checks spoken-name
   conflicts and replacements. Long command text is limited to two lines, with the full text available on hover
   and the program path still editable above. The preview itself never runs anything. **Run Once** runs the draft as a spoken run would — the same program, arguments, environment, working folder, report window,
   choice handling, and choice limit — with the same **Sample words** standing in for the spoken part
   (required, and the button stays disabled without them, when the arguments use `{text}`). Its caption says
   plainly that the program really runs and that closing the sheet does not stop a script still running.
   The result shows what the HUD would: the done or info message, the failure, “Started, still running”
   followed by the late result, or the offered choices as buttons that run it again with that choice. Results
   appear below the run button and scroll into view when they arrive, without moving keyboard focus. A
   collapsed **Details** section always holds the program, working folder, PATH, exit status, and the
   script's output and error streams, each capped separately and marked when cut; they are kept in memory
   only. Each result belongs to the draft and sample words that produced it: any edit clears it, along with
   its choices, even while the run is starting. **Run Once** stays disabled until the script it started
   ends, even when an edit cleared that result, so one press never overlaps another script's side effects;
   a script that never ends keeps it disabled until the sheet is reopened. Details give the exit status, or
   “Not started” when the program never ran. **Add Command**
   and **Save** stay disabled until
   the name, program, and arguments are valid; an incomplete or conflicting entry explains what prevents
   saving. A program with a known interpreter file name (a shell or `env`, for example), or a wrapper such
   as `nice` around one, cannot take `{text}` in its arguments; the issue names the interpreter and points
   to choosing an executable script file instead. Saving an edit to a command that was
   deleted elsewhere is refused with a message, and the sheet keeps the draft; a rename elsewhere does not
   refuse it. A program that is not installed yet remains an advisory. An existing script's sheet holds the
   red **Delete Command** action at its trailing edge, with a confirmation.
5. **Recognition and replacements** — the same vocabulary summary and help as other modes, with
   **Edit Vocabulary…** opening Vocabulary on Voice Commands. Its caption says replacements apply
   before a command is read.
6. **Result handling** — the same **Do not save this mode in history** toggle as other modes, off by
   default. Its caption says History otherwise saves what was said, what ran with its input, and any error,
   which may include text from a script or shortcut.

**Agent** starts without a shortcut and has one home: the Agent mode in Modes, built like every other mode editor (grouped
form, the same header, sections and shared components). There is no separate Agent pane, no tabs, and no
master/detail conversation list. Its everyday view is, in order:

1. **How to start Agent** — the shortcut and press style, as in other modes.
2. **Where instructions go** — guidance only, with no destination control: one line (“Instructions go to the
   conversation focused when you start speaking. Say a conversation’s name or number to send that instruction
   there instead. Without either, nothing is sent.”) with **What can I
   say?** under it, then the data boundary in one line (“Instructions go to the agent and its AI provider
   without {appName}’s best-effort redaction.”) with **What the agent receives** under it. That dialog says the
   agent sends each instruction to its own AI provider under its own settings, that a rewrite before sending
   goes to the chosen rewrite service (redacted when that is on) while the agent still receives the rewritten
   text in full, and what Read Agent Replies Aloud sends to a summary service. It never says “On this Mac”.
3. **Connections** — one grouped section with one compact `DisclosureSection` per supported integration, drawn from
   the build's integration inventory, separated by the form's native
   separators; no card or section per integration. Each row has the integration's name and, under it, a
   short status line: what is available (N conversations available; when none is, how many
   are open (“2 open, none connected”), or No conversations open when none is). A failing status or a lifecycle step in progress always leads; Not set up or the agent's own turned-off
   wording leads only when no conversation can receive ( a healthy installed connector or a host
   that is on says nothing about setup, since its folders already show it), then, only when more than one
   configuration folder is listed, how many (“2 configuration folders”). Beyond that open count, conversations that are not
   available are not counted here: ones that need a step are handled inside the expanded row (below), and
   the rest (last seen, disconnected) are counted under **Manage…**. The status wraps rather than
   truncating the name or squeezing the action. The whole header expands management inline, with a trailing
   chevron; there is no Manage dialog or separate Learn more action on the collapsed row. **Connect…** stays
   directly available beside the header while nothing is set up and the default setup can be installed,
   opening the consent sheet (below). Expanding a row changes no connection and sends nothing. A real
   failure auto-expands the row to its setup's `IssueText`; manually collapsing it leaves the header's red
   dot and the failure's `IssueText` visible under the row. A problem finding its conversations stays visible as an advisory `IssueText`. Updates,
   reload advice, folders, repair, uninstall and a **How {agent} connects** help link live in the expanded content, so optional
   maintenance never reads as a failure. The expanded content is the agent's configuration folder list (below). The section ends with a **Conversations** row: how many can receive
   (conversations that can't are explained by the agents'
   warnings and the list itself, not counted here) and **Manage…**, the one permanent entry to the
   conversation list (below), then any problem with saved conversation names or disconnections.
4. **Replies** — **Read Agent Replies Aloud**, then its everyday settings while on, with **Customize replies** collapsed (below).
5. **Advanced** — one collapsed `DisclosureSection` (“Vocabulary, rewriting before sending, and history”)
   that, when open, shows **Words**, **Rewrite instructions before sending** (an optional AI rewrite with its
   **Rewrite service** and instruction), **Data sent with AI** (best-effort redaction of that rewrite request,
   only while a rewrite is set), and **History** (**Do not save this mode in history**). It opens by itself
   when the rewrite's service is missing or has no rewrite model.

Until any integration is set up (no connector setup enrolled and no host turned on),
**Connections** comes before **Where instructions go**, since setting
one up is the first step; after that the daily control leads. The order does not move while Settings is open. When `connectors.json`
cannot be read or the build's integrations conflict, those problem sections (below) appear just above both.

Nothing in Settings chooses where instructions go: each recording goes to the conversation it names, else
the conversation in front when it started (§5 states the routing). The **HUD**'s **Agent Settings…** opens
this editor, and opens the conversation list when the notice names conversations, with the **Not available**
group open and the first of them scrolled into view.

The **conversation list** is a sheet for managing conversations, never for routing: title “Conversations”,
one line saying it manages conversation names and connections and sends no instructions; when opened from a
warning's link, a line naming the filter (“Showing Claude Code conversations that need the connector loaded.”)
with a **Show All** link, the **Not available** group open, and only those conversations listed, a filter
that ends when the sheet closes; any saved-names problem
with **Try Again** and **Details**, and a search field over a list. The list starts with conversations that can
receive, without repeating the sheet title as a section heading, then a collapsed **Not available (N)** group (`DisclosureSection` header, open while searching)
holding conversations found without a working connector and the ones the user disconnected. Rows are ordered
by name, so a status change never moves a row; a found
conversation that later identifies itself keeps its row, and live updates never move focus, the search, the
open group, or the scroll position. Each row is two lines: the name (truncated in the middle, never crowded
by status), then agent · project · live state (orange semibold only when it waits on the user); when the
agent has more than one configuration folder listed, the row's folder joins that line before the state, and
its details always name it, so otherwise identical conversations can be told apart. Search also matches the
folder, titles and other spoken names; a match outside the visible name and context adds that matching
detail to the row and its VoiceOver label. Rows carry no
checkmark and clicking one does nothing. Each row has a **⋯** menu with **Rename…**, **Show Conversation**
(connected rows; brings it forward), and **Details…**; a Not available row also shows its one step:
**Connect…**, **How to Connect…** (its details, with the reload step), or **Reconnect**. The sheet's footer
has **Check Again** and **Missing one?** leading, and **Done** trailing. Rename, Details, and connection
consent open over the list, so closing them returns to it exactly as it was. Rows carry no numbers: row
numbers appear only on the recording HUD, where they are said. An empty list explains how to open a
conversation instead of inventing a name.

**Rename…** shows the editable spoken name and live example without a scrolling form. Naming provenance
and the rule for future conversations live under **About this name**; validation and read failures remain
visible.

**Details…** is a sheet with the conversation's name, agent and state, **Show Conversation**, the one thing it
needs or an example under **Say**, **Location and details** (the folder
as a `CopyableValue`, where it runs, its title, other names it answers to, start-time context for otherwise
identical rows, where its name comes from, and a note when it runs the previous connector), and **Disconnect**
or **Reconnect** alone at the trailing edge, with **Done**.

**What can I say?** opens a help dialog built from the same phrases the recording HUD uses,
with one fixed example name, “Backend”, introduced once (“These examples
use a conversation named “Backend.””), never a real conversation's name: the recording HUD is where real names
help. Then **Commands**, in the HUD's order, each with what it does, renaming included (“rename this conversation
to …”); **Where instructions go**: an instruction without a name goes
to the conversation focused when the user starts speaking and nothing is sent with none focused, the fixed
example (“tell Backend run the unit tests” sends only that instruction to Backend), leaving numbers to the
“tell conversation one …” row; and **While recording**: “what can I say” shows the list with the user's own conversations and
vocabulary. Every example is one a take reads as described.
Conversation titles remain available to the recording HUD: the title is the one the user gave the
conversation, reported by the connector, else the title Claude Code generated, read best effort from the end
of the session's own transcript (only the title is kept, and it is never logged); a brand-new conversation has
neither yet.

**Replies** keeps its everyday controls and the summary service's data boundary in view. Advanced
customization is collapsed by default. **Read Agent Replies Aloud** is its own switch, off by default.
Its caption says what it does while off ("Get replies to messages you dictate or ask the agent to report, and
know when it needs you.") and, while on, the current voice in one line ("Read aloud with the Heart voice.
Longer replies are summarized by {service}." or "Shown as text, not read aloud. …"). While the switch is on, the
section shows **Summary service**, **Voice** with Preview, and **Say when a long turn
is still working** (off by default; its caption "After a minute, then every five minutes, unless the conversation is in
front."): a turn a dictation started gets a "{name}: Still working." notice once it runs past a minute and again every
five minutes until it ends, skipped while that conversation is in front, while it waits on a prompt, or when
anything else is speaking, waiting to speak, or held back by a recording; it is never queued, and a dictation that
cuts it off does not bring it back. The summary
service is separate from the Agent mode's rewrite service, with a different name, so the service that
rewrites what the user says is never mistaken for the one that summarizes replies; its row's caption is the data
boundary in one line. **About reading replies aloud**, under the switch, opens a help dialog in three parts: **What
you get** (the agent's reply to a dictated message, its reply to work the user asked to hear about, a short notice
for an approval request, a question or a disconnection, that a reply is skipped while its conversation is in
front, the still-working notice, and "read the whole reply"), **Read aloud or shown** (each reply and notice is shown and read aloud unless the voice is **Off — text
only**; speech is made on this Mac), and **Summaries and what is sent**, one short paragraph each for short
replies, longer replies, waiting prompts, redaction, and History (replies are saved, notices are not). The dialog
and every caption call what the feature gives a reply, a summary or a notice, never an update: the user receives an
answer to something they asked, not a stream of progress. Whether a reply is spoken or only shown is the
shared voice choice below; the rules in this section apply the same way to both, and "read" here means given
either way. It reads a reply or summary when a turn
the user's dictation started finishes, or a turn the user asked from inside the agent to hear, and a notice when it
needs attention (below). Replies waiting together are read in the order the turns were asked for, not the
order their summaries finish. A turn that ends with an error is announced as "Ended with an error.", one the agent declines
as "Couldn’t complete the request.", and one that ends without a reply, or ends while its connector is away, as
"Replied. Open the conversation for the result."; a turn the user interrupts is not announced.

A request to read a reply aloud comes from the agent's connector: a tool the model calls when the user explicitly asks
for it, or the connector's own command (`/keyscribe`, `/keyscribe cancel`, named for the connector). bb gives a plugin no
command of its own in the message box, so in a bb thread the same two requests are "Read this thread’s reply aloud" and
"Don’t read this thread’s reply aloud", in the message box's `+` menu and bb's command palette, where they can be given a
shortcut; the answer the terminal command shows appears in a small popup above the message box. It covers the turn
running, or the next one when the agent is idle, and only that turn. A requested turn that finishes with no text to
read is announced as "Finished without a written reply. Open the conversation for the result." Asking to hear a turn
whose wait was skipped because the conversation was in front announces that wait then; one already queued or heard
is not repeated. The app answers whether Read Agent Replies Aloud is on, so
the agent never claims a request that was not accepted; with the switch off nothing is armed for later. The request
is kept in memory only; a reconnect that reports the same running turn keeps it, as it keeps a dictated
turn's, and turning the switch off, disconnecting, or quitting drops it. A reconnect from a new connector instance
never carries a request over. While a request stands, and until
its reply is given, the conversation's Details sheet shows "Reply will be reported." ("Next reply will
be reported." while it waits for the next turn) with a **Cancel** link; cancelling there or with the command drops any
summary being made, waiting, or handed to the voice but not yet audible, but not audio already playing. A requested
reply is superseded only by another requested reply from the same conversation, which also stops one handed to the
voice but not yet audible; a later automatic reply queues behind it. The command's answer is shown to the user, never added to what the model reads. Turning it off stops
playback, cancels any summary being made, and drops spoken replies still waiting, while the chosen service,
speaker and instruction are kept; turning it back on applies to the next reply and replays nothing.
The **Read Agent Replies Aloud** item in the menu bar menu (§6) is the same switch. The rest
of the section shows only while it is on.

A spoken result that names its conversation says the name first, then a short pause before the rest, so the
name stands apart from what follows; an answer
about a conversation names it inside its own sentence instead. A notice is a fixed sentence after the conversation's name, in the session list's own words: "Waiting for
approval." and "Waiting for an answer." when the agent's own state says so, and
"Disconnected before it finished." when the connector, or the conversation itself, stays gone for
a grace period, so a reload does not announce itself; a conversation that vanished is still
named, and its earlier notice is withdrawn at once since nothing is left to answer it. A notice needs no AI
service and sends nothing anywhere, except a Pi prompt's: Pi says only that an extension prompt is open, not
whether it asks for approval or an answer, so the connector reports what it can see: the prompt's kind and title, the
most recently started tool call still running (its name and capped arguments), and a capped tail of the agent's
last words before it asked. Pi runs each tool's approval gate in start order before running any of them, so a
gate's prompt belongs to that latest tool; a question tool's own arguments are the only place its question and
options exist. Attribution is best effort: a dialog opened by a shortcut while a tool runs, or by a question tool
running beside another tool, can be reported with the wrong tool, and the instruction tells the model the tool
call may be unrelated and that the title wins. With a service chosen that context, redacted, becomes one spoken line saying what it asks,
under a budget shorter than a summary's so a slow service does not hold the
notice; without a service, or when that fails or runs out of time, it follows the prompt's kind: "Waiting for
approval." for a confirm, "Waiting for an answer." for a select, input or editor, and "Waiting for you." otherwise. A
prompt's context is forgotten once its session is no longer live. A bb thread's prompt comes from bb's plugin, which reports
what bb records for it (`waitingFor`): an approval as a confirm, with its reason or a fixed title and the command,
tool, plan or folder it asks about; a question as a select naming its options, or an input; anything else as custom
with its title. bb names the exact request, so no attribution guess is involved, and no last words are sent. The
plugin clears it when it is answered or the turn ends, and the
thread then reads as working; a clear
that was lost never outlives the turn. A Codex
conversation's prompt comes from the plugin's hooks: a permission request as a confirm naming its tool and command,
and the plan-mode question tool as a select titled with its first question; no last words are sent. An OpenCode
prompt comes from its service: an approval names what it is for, a question uses its text, and the agent's last
words are included if the app saw them. OpenCode can announce a subagent's prompt that was already open when you
dictated, because the conversation is still waiting on you. A waiting prompt shows in the conversation list as a dialog. Each is spoken once when the state begins; a notice whose state ends (the
approval was given, the connector or the conversation came back, the turn finished) before it is audible is withdrawn rather than
played late, even while the voice is still preparing it, and a finished turn's summary replaces it. A new
notice supersedes an earlier turn's summary still being made for that conversation. A
Claude Code user dialog, or a turn the user typed without asking for it to be read aloud, is never announced. Notices share the summaries'
queue, in-front skip and speaking panel, and "repeat that" replays them too; a replay the user asked for plays
even if its state has since ended.

**Summary service** picks **None** or one of the saved AI services, used for summaries and for describing a Pi prompt. No
service is ever chosen for the user. With **None**, a short finished reply is still read as it is, a longer one is
announced as "Replied. Open the conversation for the result.", and a Pi or bb prompt is said by its kind as above; the row's caption
says so. A chosen service that no longer exists or has no rewrite model is an `IssueText`, and a longer reply
is then spoken as unavailable. With no saved services, an advisory saying summaries need one and what plays without it,
and **Open AI Services**, take its place. While a service is chosen, the row's caption
states the data boundary in one line, naming the service ("Long replies, the dictation they answer, and waiting
prompts go to {name} after best-effort redaction."); **About reading replies aloud** adds that short replies are read without any service and that the app
saves what was read aloud in History only while History is on, with no claim about what the provider keeps.

**Voice** is one row, with **Preview Voice** beside its control, wrapping below it only when the pane is too
narrow. Its picker's first choice is **Off — text only**, which shows answers, replies and notices on the panel (§5, The
speaking panel) without reading them aloud; it is stored as its own setting beside the chosen speaker
(`text_only`), so choosing a speaker again turns speech back on with that speaker. While it is chosen, **Preview
Voice** and the macOS-voice advisories are hidden. The same picker shows whether or not the voice is installed;
before it is, a chosen speaker is read by the macOS voice. A caption under the row states the shared effect: in
the Agent mode's **Replies** section, "This choice also applies to Ask modes’ answers."; in an Ask mode's **Answer** section, "This choice also applies to Read Agent Replies Aloud, so
changing it here changes it there." Preview speaks a sample in whichever voice would read a summary now, never while recording, and
interrupts a summary rather than overlapping one. Before the voice is installed, the row's caption reads
"Using the macOS voice. Download the natural voice for better speech." and its prominent button names the
language and download size; enabling the switch never downloads anything. While installing, the row's status
reads "Downloading N%" and then "Testing…" with the phase beside a spinner. After **Off — text only**, the
picker lists the voice's speakers by name and accent with the recommended speaker first and
marked "(Recommended)"; only English speakers the voice's authors grade C+ or better are offered, every one
downloaded with the voice. A voice that makes no sound, whose files went missing (found at launch or when a
result fails to speak), or whose delete removed only some files reads "Needs attention" with an `IssueText`
and **Reinstall voice** in the row. When an installed voice fails to read a summary and the macOS voice reads
it instead, an advisory under the row says so, with the reason ("The macOS voice read the last reply because the
natural voice took too long."), until the natural voice plays again. It covers replies, notices and repeats; a
**Show in History** link appears only once History has saved the very reply it describes, and opens that entry. A
**Preview Voice** that falls back says so on its own line ("The preview used the macOS voice because …") and never
changes that advisory. That includes audio the voice made that is
unusable (invalid samples, none, or no audible level): it never plays, and the reason names what was wrong with it,
never that garbled speech was detected. A step of the voice that still returns an empty result after it is run again
reads "because the natural voice returned an empty step result". A reply or a preview that arrives while
earlier audio is still being made, for example just after a stop, waits up to two seconds for it before the macOS
voice reads it instead. A macOS voice that is cancelled, or
never finishes, ends playback; one that never reports finishing is ended after a limit
that grows with the text, so the speaking panel and its Escape are never held. An installed voice still
preparing its audio after that same limit hands the text to the macOS voice, and new speech skips the natural voice
while stalled preparations are still running. Progress, failures and that
advisory always sit at the Voice row, never with the voice files below it.

A collapsed **Customize replies** disclosure holds the **Summary instruction** prompt editor, shown only
with a chosen summary service, seeded with the default instruction, and **Reset to Default**, enabled only
once it was changed. It also holds the voice's language and size on this Mac once it has files to delete, a note that
deleting returns playback to the macOS voice until it is downloaded again and keeps the speaker and summary
settings, and the red trailing **Delete Voice**, which confirms first and stops anything the voice is speaking.
A missing voice file is never fetched in the background: only **Download** or **Reinstall voice** downloads.
Speech is made on this Mac; only summarizing may use the chosen service. The voice's speakers are English, so
a non-English summary is read by an English speaker or the macOS default voice.

Every summary starts with the exact name of the conversation that produced it, even with only one open, and
the default instruction asks for one or two short sentences, about 25 words in all, leading with anything that failed, is
unverified, or waits on the developer, wherever the reply states it, else the main result, and leaving out everything
else. It keeps to what the reply says, and names a link, path, file, hash, ID, or address only by its kind ("the
issue"), since a listener cannot use one read aloud, even spelled out; what is spoken also drops an issue or pull
request number written with "#" and any word holding five or more digits in a row, whatever the summary says. A
failure in a list near the end of a long reply, a request repeated back, and a number read out are measured with
`KeyScribe --spoken-eval evals/spoken` (its README). When the reply came
right after the user's own dictation and the user has moved on from it (a couple of minutes have passed, they dictated
to another conversation since, or other replies are waiting), the summary is asked with that dictation and, when the reply does what it asked, opens with
two to five words naming that task; a dictation that only adds a note, such as something to ask for later, is not
mentioned, and the request is never repeated back as part of the answer; a reply while they are still on that request needs no cue and is summarized alone, within the same length, while the order above still decides what follows; when it came after a message someone else sent, the name is joined by who, in a few words and
no new sentence ("{name}, answering another agent:", "{name}, after a background task:", "{name}, after a scheduled
prompt:", "{name}, answering someone else:"), even for a short reply read as it is. When the connector cannot say which
message the reply answers, it names neither: a cue that names the wrong request is worse than none. It gives no example: a
small model copies an example's facts into the summary. The instruction alone sets the length: there is one request
and its summary is read as written. Only a runaway summary, over
a word limit, is cut, at the last sentence end that keeps at least half of that limit, or at the limit
with a trailing ellipsis, and History keeps the full text (§8). A summary that cannot be made (the service fails,
times out, returns nothing or cannot be used) is spoken as "{name}: No summary of the long reply. Open the conversation
for the result.", never a guess, and History says why. Unavailable summaries waiting together are read as one notice
naming each conversation ("{name} and {name}: No summaries of the long replies. Open the conversations for the
results.") in the place of the first, ahead of summaries that finished between
them, so an outage does not repeat the same sentence once per result. A conversation named twice is named once,
and one whose name is gone is left out of the list. A reply the user asked to hear is never merged:
its notice is read on its own, so cancelling it stops only that conversation's notice. One
summary plays at a time and only the latest waiting one per conversation is kept. Nothing plays while a
recording is open or the dictation HUD shows: summaries wait and play once it has hidden, and starting a dictation stops playback and any audio
being prepared; the interrupted summary is not resumed. While a summary is audible, the speaking panel (§5)
shows it. Only turns the user's own dictation started, or that the user asked to hear, are spoken; another typed prompt's reply is
not. A conversation that is in front when its turn finishes is neither summarized nor read: the user is already looking
at the reply. Leaving it afterwards does not bring the reply back. When History keeps the dictation that started the
turn, its “What happened” steps say so (“Not read aloud: docs was in front when it finished”), so a reply the user
expected to hear can be explained. Every other reply dropped before it was heard says why the same way, such as
“Not read aloud: something newer from docs replaced it” or “Not read aloud: a dictation started before it played”,
so no reply the user waited for disappears without a trace. A reply replaced by a newer one for the same dictation is not reported, since that dictation is still answered aloud. A turn the user asked to hear is the exception, with its notices: the user asked, and may have stepped
away with the terminal still in front. When what is in front cannot
be confirmed, the summary plays. This check never asks for Automation access: a terminal whose permission is undecided or
unknown counts as unconfirmed. Agents
finishing never delay a voice command's terminal read. The row's help says the
summary plays when the front cannot be confirmed. A value
redaction hid from the service is spoken as "a hidden value", never read aloud.

Each agent host has a row in Connections, named by the host. A host
whose integration brings its own connector (bb's plugin) has no switch: its
expanded content is that connector's configuration folder list: for bb, one row per bb build
found on the Mac (each build's data folder, found from the command and runtime record bb writes there, from a
running app's launch environment, or from `BB_DATA_DIR` in the user's login shell), named by its app's file name
(the app whose launch environment names the folder, when there is one, even after that app quits),
as Finder shows it, beside its folder, so two copies of one app read apart. **Add Folder…** accepts a folder only when it holds bb's command and its runtime record or
thread storage, and is otherwise refused as not a bb data folder. The folder a build that is
open uses is the default, which **Connect…** offers; otherwise the usual folder. For Codex, one row per Codex home: `~/.codex`
and any folder `CODEX_HOME` names in the login shell, with **Add Folder…** for others. Its consent sheet says the
install adds the `thread-id` item to the home's terminal title. Its row reads
**Not working**, with the reason, while Codex has not trusted the plugin's hooks: the reason says how to trust them in
`/hooks`, and the action is **Check Again**, never Repair, since only the user can grant that trust and reinstalling
does not; startup upkeep leaves such a row alone. It reads broken, with the reason, while the title
item the install added is missing (**Update** puts it back; nothing else does), or while `config.toml` cannot be
read; Codex's app server not running reads as that, never as no conversations. A host with a connector is on exactly while any of
its setups is enrolled; its id in `agents.hosts` is ignored. **Install…** shows the connector consent sheet in its host form (**Connect {host}?**, what the host
integration does, that it installs the plugin and keeps it up to date, and that uninstalling stops all of it);
**Connect {host}** turns the host on and installs, and Cancel leaves it off. While the host is off, a caption under
the expanded row says what the plugin gets you. **Uninstall Plugin…**, after its
confirmation, removes the plugin and turns the host off. A failed install, or a plugin the host itself lost,
leaves the host on and reads **Not installed** with **Reinstall**, which installs again without the consent sheet;
Uninstall stays offered for any enrolled setup. A plugin the host reports as
installed but failing reads **Not working**, with the host's reason as an `IssueText` and a **Repair** action that
installs the current files again; Uninstall stays offered. A host without its own connector has one `SettingRow`
switch inside its expanded row instead, **Reach conversations in {host}**, off by default. Its caption is “Sends what
you say to {host}’s conversations through {host} itself. {appName} doesn’t contact {host} until this is on.” Turning
it off closes its event stream immediately and removes its conversations on the next scan. OpenCode has nothing to install;
its row says if OpenCode isn't installed, is too old, isn't running, or didn't answer. The header may still say
“No conversations open.” While the host is on, a reason the host's list is missing (the tool isn't installed or isn't
open, no app is known to use one of bb's data folders — “Open the copy of bb that uses ~/.bb-work to reach its threads. If it’s
already open, {appName} can’t tell that it uses this folder.” — or its list couldn't be read) stays visible below its header as an advisory `IssueText` that says what to do next,
whether or not other conversations are listed. A host with several copies names the copy each problem belongs to, and a closed
copy is a problem only while no copy lists. A host's conversations count under that host whichever agent runs inside them.

An integration's expanded row holds its setup and repair in place; ordinary management opens no sheet.
Its expanded content is a **Configuration folders**
list (singular when there is one): the folders the agent loads its configuration from (Pi's agent folder,
Claude Code's config folder). The folders shown are the default one, as an ordinary row, the ones a connector
is installed in, the ones open conversations were found using, so a Finder launch and a terminal
launch show the same folders, the one the user's login shell names (`CLAUDE_CONFIG_DIR`, `PI_CODING_AGENT_DIR`),
and any the user added this session; finding a folder never installs into it. Each folder is one compact row: the shortened path (full path on hover), its
status word, at most one lifecycle action, and a **⋯** menu with **Show in Finder**, **Copy Path**, **Copy
Details**, for an agent run through its own command **Choose {command} Command…** and, while one is chosen,
**Find {command} Automatically**, **Uninstall {Connector or Plugin}…** (red) while there is something to
uninstall, and **Remove from List** for a folder the user added that was never installed.

The agent's command is looked for, per folder, in a fixed order: a command the user chose for that folder (then
nowhere else, so a chosen command that has gone missing reads as not found rather than quietly replaced), the
command a running conversation using that folder runs, the `PATH` the user's login shell sets, the app's own
`PATH`, then the usual install folders (including mise and asdf shims, and the agent's own extras). The login
shell is read in the background after a quiet period only when an agent is connected. Opening Agent settings
or a missing agent command can also prompt a read. Nothing waits for it:
the rows show what the last answer gives and update when a new answer changes it. It keeps only `PATH` and each integration's folder variable, and a failed read keeps the last good
answer. The command found must answer `--version` with a version in time; no minimum
version is imposed beyond the agent's own floor. A folder whose command is missing reads **{agent} not found**
with advice that names the places looked and that the command can be chosen; one whose command fails reads
**{agent} not working** with the distinct reason (did not finish in time, exit code with what it printed, stopped
by a signal, printed no version, could not be started). Both are advisories, not errors, and offer **Choose…** as
the row's action; unless a command is chosen (the line under the row already names it), a collapsed **Where {app}
looked** `DisclosureSection` under the row lists every path checked with where it came from, and says when the login
shell could not be read. The manual uninstall commands below are offered only while the command is not found, never
for one that is found but not working, whose fix is to choose or repair the command, and only after the user chooses
Uninstall there. Uninstall first undoes in the app whatever needs no command (Codex's title item); if that fails, the
setup is left exactly as it was and the reason shows, with no commands, since following them would strand an edit the
app made. Only then is the folder disconnected and the commands shown. Before that the row says the command wasn't found and
that Uninstall gives the commands to finish; an enrolled folder whose command
is not working still offers its Uninstall action. A chosen command shows under the row
(“Uses the command you chose: …”) and is saved with that folder's enrollment, or held until it is installed.
**Copy Details** copies the folder, the command search and its result, the `--version` result, the login
shell's answer for those keys, every configuration folder listed with why, and the processes seen that
are or resemble that agent, by process id, name and program paths only: never other environment values,
arguments that are not paths, or conversation content. It says which locations are never looked at (privacy-protected
folders and other volumes) and marks such a path "not looked at", so an agent started from there is not taken for a
bug in matching. A folder's problems, its manual uninstall commands and a
removed-outside-the-app warning sit directly under its row, so a failure is beside the folder it concerns.
The list is labelled **Configuration folders** however many it holds. One **Add Folder…** follows the list: it opens the native folder
picker, starting beside the default folder with hidden folders shown. A folder already listed, by any
equivalent path (symlink, trailing slash, the default), is refused with an advisory naming it; a folder that
does not look like that agent's configuration folder is explained the same way; any other opens the consent
sheet, and cancelling leaves it listed as Not installed with **Install…**. An open conversation in a folder
that has no connector is covered by that folder's **Install…**. Open conversations in a folder whose connector
is installed but that have not connected (just after an install, or after the connector was updated or
reinstalled) get one advisory with their count and the step (“8 conversations need the connector loaded. Run
/reload-plugins in each, or restart them.”) and, under it, a small **View affected conversations…** text
link that opens the conversation list filtered to exactly those conversations; the advisory goes away as
each one connects. No second button leads to the unfiltered list, which stays **Manage…**'s. A conversation still
running the previous connector keeps working and is noted only in its details. Last, a **How {agent}
connects** `DisclosureSection`, collapsed, holds the agent's help, the general reload advice and how
configuration folders are found. Which conversations use a folder is not
counted here; the conversation list names each conversation's folder whenever the agent has more than one.
Installing, updating or uninstalling one folder's connector never disconnects another folder's or another
agent's conversations. When an agent's conversations cannot all be checked, its section says so as an
advisory and the conversations last seen stay listed rather than vanishing; only those are marked Last
seen. When `connectors.json` cannot be read, a **Connectors** section above the agents says no connector
can connect, shows why, explains that removing the file means installing every connector again, and offers
**Try Again**, which reads the file again, and **Show in Finder**. When the build's own agent
integrations conflict (two terminals or multiplexers with one name, two terminals claiming one app, or two
multiplexers claiming one process), an **Integrations** section above it says agents are off, names the
conflict, and says the fix belongs to whoever made the build; nothing in Settings can fix it, so it offers
no action.

**Install…** on a setup and **Connect…** on a conversation open the same consent sheet, presented like the
Rename sheet: the title "Connect {agent} conversations using this folder?", then the open conversations it
affects by name and that future conversations using the setup connect too ("Atlas, Build API, and future
conversations using this folder will connect to {app}. You can disconnect individual conversations later."),
a `DisclosureSection` for a longer list, the conversations that stay disconnected (one being reconnected is
listed with those that connect), that other setups are
unaffected, that the app keeps this connector up to date and open conversations keep the version they loaded
until they reload, the folder it installs in as a `CopyableValue`, and the reload advice when conversations
are already open. The details grow only to a bounded height and then scroll, while the title and
**Cancel** and **Install and Connect** remain visible. When the installation changes an agent setting, the
sheet explains what changes before the user confirms. The buttons carry the standard cancel and default shortcuts.
Opening the sheet changes nothing, and Install and Connect is the consent: there is no second confirmation
and no result sheet. Progress and the outcome appear in the folder's row and the conversation rows.

A setup's status says what its files show: **Installed**, **Update available**, **Not installed**, the
agent's own turned-off wording when the agent's configuration turns the connector off, **Uninstall not
finished** with **Finish Uninstalling**, or a failure with what went wrong and **Try Again**, which repeats
the step that failed. A bb copy whose app is closed and whose server does not answer reads **Not open**, never an
error, since its plugin can be checked only while that copy runs. A failed install is not Installed: its conversations still offer **Connect…**. A setup
that is enrolled (its consent was given) but reads **Not installed**, because its files went missing outside the
app, offers **Reinstall**, which installs again without the consent sheet; and any enrolled setup that reads
failed, unknown, not open or not installed still offers its Uninstall action, so a consent can always be taken back. Installed is
never Ready: a conversation is Ready only when its own connector has connected. When the app starts it
updates the connector in every setup it is installed in, never one it is not installed in or one the agent
has turned off; a conversation still running the previous connector says so under its row, and that
connector keeps working until the conversation reloads.

Failed connector operations and unreadable or unsaved conversation choices use the same error-marker
chain as other Settings failures: the connector label where applicable, the dot on the affected
integration's row under Connections (or the saved-choices problem under its Conversations row), “Needs attention” on the Agent mode's row in the
Modes list, Modes in the sidebar, and Settings in the menu. Not installed, Not connected and deliberate disconnections
do not create errors. Lifecycle and help buttons retain their own action names in accessibility.

**Uninstall Connector…** asks for confirmation first, which says that conversations using this setup
disconnect at once, new ones will not connect, work already sent may still finish, each open conversation
unloads the connector with its agent's reload command (`/reload-plugins` in Claude Code, `/reload` in Pi) or
a restart, and that the folder itself, its conversations, and the app's names and disconnected conversations are
kept; nothing is deleted but the connector. For Claude Code, the uninstall is done only once Claude Code no longer
lists the plugin or its marketplace in that setup; a step that reports something already gone is not a
failure. A setup that is not installed but still has a connected conversation warns that the conversation
keeps receiving instructions until it reloads, which happens when the connector was removed outside the app.
An uninstall that did not finish shows **Uninstall not finished** as soon as it fails, with what the agent
said, explains that its conversations no longer connect, and offers **Finish Uninstalling**; finishing never
lets them connect again. When the agent's command cannot be found but the connector's files are still in
place, the folder's row keeps **Uninstall Connector…** and lists the terminal commands that finish the job, each
copyable, named for this copy of the app and its setup. A copy of the app that is missing its connector shows
the connector as Unavailable, with guidance to reinstall the app; nothing else in the app is affected.

The Pi connector is files only: Install writes an extension folder into the setup's `extensions/` folder,
which every Pi using that setup loads on its own, and Uninstall deletes that folder; Pi is never asked to run
a command. Because Pi is only consulted for its version, a Pi older than the oldest version the connector
supports shows **Pi too old** with that version and advice to update, and offers
no Install; when the folder is in place it still offers Uninstall Connector…, since removal needs nothing
from Pi. A `settings.json` whose `extensions` setting is not a list shows **Something went wrong** with the file named
and **Try Again**, never Ready, because whether Pi turned the connector off is then unknown; a file Pi cannot read
at all is ignored, as Pi ignores it.

The omp connector works the same way, in an omp setup's `extensions/` folder, with three differences that
follow from omp itself. omp has no command that reloads an extension, so wherever Pi's copy says `/reload`,
omp's says to quit the conversation and reopen it with `omp --resume`, which keeps the conversation; the
Conversations row offers `omp --resume` to copy, and the label's update step reads “restart with omp --resume”. Whether omp turned
the connector off is asked of omp (`omp config get disabledExtensions`), never read from its files, and shows
**Turned off in omp**; when omp cannot answer, the folder shows **Something went wrong** with omp's own reason
and **Try Again**, which asks omp again, never Ready and never Repair, since reinstalling cannot fix omp's
configuration. An omp below the oldest version the connector supports shows
**omp too old**, with the version it needs, why that is the floor (no older omp has been checked with the
connector), and advice to run `omp update`. Its **Configuration folders** help says that a conversation
started with `--profile` uses that profile's folder, learned once it connects, and that when another agent reads
the same folder each agent's connector works only in that agent.

The GitHub Copilot CLI connector needs experimental features. The consent sheet says installing turns them on
if they’re off, and that Copilot asks whether to launch the connector. Approving for “any repository or folder”
applies to future conversations across folders. The configuration folder help explains that choosing **No** keeps
that conversation from connecting; **Not connected** alone doesn’t diagnose why. If Copilot has experimental
features, extensions, or this connector turned off, Settings shows **Turned off in GitHub Copilot** and advises
using `copilot config experimental on`, with `COPILOT_HOME` set to that folder, or `/extensions` as appropriate. If the settings cannot be checked, the
folder is unconfirmed and offers **Try Again**. Reopen open conversations with `copilot --resume` after an
install, update or removal. If the app turned on experimental features, uninstall also offers **Uninstall and
Turn Off Experimental Features**, which tries the setting change once and removes the connector regardless
of the answer. Plain **Uninstall** leaves the setting as it is. The confirmation notes that other extensions
need the setting and gives commands to check or turn it off, with `COPILOT_HOME` set to that folder. Uninstall never removes approval that Copilot
saved. Renaming a connected Copilot conversation also sets its name in Copilot. The connector never reads or
joins a draft in Copilot’s prompt box.

**Conversation rows and their connection.** Besides the conversations whose connectors connected, the list
shows agent processes found without one, described honestly ("Pi in atlas", Not connected) with no Rename
until the agent identifies the conversation; when it does, the same row is updated in place, and focus and position stay put. Otherwise identical process-only rows add their
start date and time for recognition, including in the consent list; this context never becomes a spoken
name. A row whose setup has no connector offers
**Connect…**. A row whose setup has a connector but which has not connected says "Connector installed. Run
/reload in this conversation." with the command as a `CopyableValue`, **Show Conversation** (which only brings
it forward and never types) when it can be located, and **Try Again**; the app never infers a reload is needed
from process age or a missing hello. A conversation's details name the place it runs in
when it has a label ("Ghostty · herdr workspace cos", naming the multiplexer once), so a name that came from the place matches
it, and a name that won over the place still shows where it runs. A connected conversation offers **Rename…** in its conversation list menu and **Disconnect** in its details.
Connecting never changes where instructions go or sends anything.

**Disconnect** takes effect at once without confirmation: the conversation can no longer receive, leaves the
recording HUD's numbered list, and its held hand-offs and waiting spoken replies are dropped; work the agent
already accepted may finish. A recording made while it is in front, or that names it, sends nothing and says it
is disconnected. It then appears in the conversation list's **Not available** group, and its details say
"Disconnected. It stays disconnected when reopened; new conversations connect normally." with
**Reconnect**, which takes effect at once without a reload, or opens the consent sheet when the setup was
uninstalled and reconnects the conversation once the install succeeds. A disconnected conversation keeps
its name, and no other conversation takes it. A disconnection that could not be saved stays in effect for this session, with "Disconnected for
now. Couldn't save this choice for the next launch." and **Try Again**. While the saved choices cannot be
read, no conversation connects, the names problem says so, the list says "Conversations stay disconnected
until names.json can be read.", and nothing is offered for Reconnect.

**Missing one?** in the conversation list's footer opens a popover with a plain account of what discovery can miss
(agents started through unusual wrappers or hosted inside other programs) and says that an agent using another
configuration folder is added with **Add Folder…** in that agent's row under Connections; the list has no folder
chooser of its own. **Check Again** beside it looks again. With nothing found the list says "No open conversations found.", and
when some conversations could not be checked it says so instead; neither claims no agent is running.

**Rename…** opens a compact sheet, focused on the existing name, with a live spoken example. When fewer of
the name's leading words already reach only this conversation after “tell”, the example offers them as well (“Say “fix
authentication retries, run the unit tests.” “tell fix authentication, …” also works.”): the shorter form is
checked the way a take is matched, is never offered when another conversation shares it, and never
ends on a connecting word such as “the”. The available
conversation title and abbreviated directory provide recognition context above the field, with their full
text available on hover and selectable for copying. Empty,
reserved, too-long and already-used names are explained beside the field before submission. A save failure
keeps the sheet and draft open for correction or retry, with the diagnostic reason under Technical
details; Cancel makes no change. Under the field a quiet line says where the name comes from (“This name
comes from its herdr workspace.”, “from its herdr pane title.”, or “from its bb title.”); when the conversation has a KeyScribe name, it names the name it would
have without one, with any distinguishing word it would need (“Default name: cos claude, from its herdr
workspace.”). When the conversation has a KeyScribe name, **Use Default
Name** leads the action row: it drops that name, saved first, and closes the sheet; a save failure keeps
the name and the sheet open with the same explanation as a failed rename. When the conversation runs in a
herdr pane, labelled or not, the sheet adds “This name follows this conversation, including when you resume it. To name
future conversations in this pane, rename the pane in herdr.” When the name is a title the surface shows (a
herdr pane title, a bb thread title), it says instead that the name is that title, so it changes when the
surface changes it (“This name is the title bb shows, so it changes when bb changes it. Rename it here to keep
a name of your own.”). Renaming changes the
name used in KeyScribe. A connected agent that supports renaming can update its own title too; if it cannot,
only KeyScribe's name changes. A chosen name stays with its session
across restarts of either app, also while it is closed, but an open conversation can have the same name then: its own
title keeps the plain name, and it can be renamed to it. When the closed one returns, its chosen name wins over
a title, which gets a distinguishing word; a rename to the name of a closed one adds that word to the closed one's name. A name KeyScribe gave a session
stays with it across KeyScribe restarts while that session keeps running, and is free once it closes. If those names
cannot be saved, the Conversations row shows an orange advisory that they may change when the app restarts, with
the reason beneath it; saving is retried and the advisory clears once it succeeds. The name is saved before it takes
effect. It overrides subsequent native renames; without a KeyScribe override the native conversation
name is used automatically.

If saved names cannot be loaded, the Conversations row says so, and the conversation list explains what still
works and offers **Try Again**.
The diagnostic reason and **Show in Finder** live under **Details**; removing the file is explicitly
described as forgetting the chosen names. Rename is unavailable, and a take starting with “tell” that
is not a row number (“tell session 2 …”) is held instead of sent, including prose such as “tell me …”.
A take starting with a name but no “tell” cannot be recognized and goes to the conversation in front.
The HUD offers row numbers while names are unavailable, and the Settings example is hidden then, since the
conversation list and the recording list are ordered differently. Renaming or opening a conversation never
retargets a take already recording: its list and the conversation captured at its press stay frozen.

When privacy is enabled, context controls remain visible but disabled with the exact reason:
`Off while best-effort redaction sends only the redacted dictation for rewrite.` The user should not have to
wonder why a selection/context option disappeared. Redaction governs the rewrite request only; the audio a
cloud speech model receives is never redacted, and the redaction caption says so while one is current.

### Permissions

Permissions appear where their capability is enabled and in their own unobtrusive Settings section
near the bottom of the sidebar. Each permission row states why it is needed, what works without it, and a direct
repair action; a missing permission makes that action the prominent trailing control. KeyScribe requests permissions just in time, never in a blanket
first-launch wall.

Accessibility's **Allow** (first run: **Grant**) first resets the app's own Accessibility entry, then
requests access. A grant made by a differently signed build of the same app stays displayed as on in
System Settings but no longer applies, and macOS will not prompt while that entry exists; the app cannot
see the entry, so the row says what the button does rather than diagnosing it: “If System Settings
already shows KeyScribe turned on, Allow resets that entry so you can turn it on again.” The reset runs
only on the click, only while access reads as not granted at that moment, and at most once per launch —
a later click only requests, so it can never delete a grant the running process has not observed yet.
If the reset fails, the row says to remove the entry by hand and offers Open System Settings. After a
reset, while access still reads as not granted, Settings offers Quit & Relaunch.

Once first run is complete, a launch that finds Accessibility missing when the previous launch had it
opens Settings on this pane. Without Accessibility the app cannot do its main job, and the red dot alone
does not say so; landing here is the whole remedy, not a wizard or a dialog. The rule keys on the grant,
never on the event tap: Accessibility granted but the tap not yet active is the just-granted state, and
the relaunch banner above already explains it, so nothing opens for it. It opens once per loss, not on
every launch: a launch whose previous launch also lacked Accessibility opens nothing, and the app cannot
tell whether that person declined the permission or has simply not repaired it yet — the menu-bar badge
and status line keep saying so either way. That is the accepted tradeoff against opening a window at
someone who chose clipboard fallback. A launch with no recorded verdict (an install upgraded from a
build that never recorded one) counts as lost and opens the pane once. Onboarding, not this rule, owns
a launch before first run is complete.

### Advanced

Holds what most people never need: configuration, diagnostics, interface repair, the choices to try
unfinished work (experimental features and beta updates), and the destructive reset. (Notices live in the
separate **About & Notices** window, not here.)

- **Reveal Config in Finder** opens the support folder (`~/Library/Application Support/KeyScribe/`,
  `config_schema.md`) so a user can read, edit, back up, or version the plain-TOML config
  directly. This is the answer to "where does my config live" — the files are hand-editable on
  purpose, and revealing the folder removes any need to know the hidden `~/Library` path. The caption
  under the section also says an agent opened in that folder can build or edit modes, guided by the
  folder's `AGENTS.md` (`config_schema.md` "Directory layout").
- **Reload Configuration** re-reads the config from disk on demand (edits are also picked up
  automatically). Below it, each problem file gets its own entry: a title naming the file by its path
  (`Couldn’t read settings.toml` in red, `modes/notes.toml has a key nothing reads` in amber), a
  plain-language explanation by kind of failure (a formatting mistake near a line and column, a file that
  couldn't be opened as text, a newer version's file, a missing `schema_version`, otherwise a neutral
  "isn't valid for this app"; for an advisory, the unread keys themselves), what is running meanwhile
  (`The previous version is still in use.` / `Default settings are in use until it’s fixed.` / `It’s
  ignored until it’s fixed.` — and, for `settings.toml`, that app-wide settings changed meanwhile
  are not saved yet: they are saved once the file is fixed, unless the fixed file sets something else, which
  replaces them and says so on the HUD; modes and vocabulary save normally), **Show in Finder** selecting
  that file, and a collapsed **Technical details** with the parser's message as selectable text. A
  `settings.toml` the app could not write gets its own entry (`Couldn’t save settings.toml` in red): the
  changes made in Settings are in use, and are saved the next time a change saves or the configuration
  reloads; the HUD announces it once.
- **Copy Diagnostics** puts a redaction-safe summary of the install on the clipboard for a bug
  report: version and revision, granted permissions, speech model, each mode's delivery settings,
  and the most recent dictation outcomes. It carries **no transcript text, clipboard contents, or
  API keys**. The same report is available headless as `KeyScribe --diagnose` (see
  `docs/troubleshooting.md`). A transient caption confirms the copy; there is no separate window.
- **Experimental features** lists the opt-in features still under development. This section
  only enables experiments: there is no setup button here.
- **Updates** follows Experimental features and holds the beta switch, shown only when the build's updater
  offers one, which also supplies the switch's label and caption; a build whose
  updater offers none shows no section. The public build's switch is **Get beta updates**, and its caption
  says betas may have rough edges, that every release still arrives, and that turning it off keeps the
  installed beta until a release replaces it, because an update never moves to an older version. It sits
  here, beside the experiments, because both opt in to unfinished work; the destructive reset stays last.
- *(Parked, not v1:)* a dedicated diagnostics/migration-error surface and a separate `models/`
  weights-folder reveal (the folder is reachable via Reveal Config today); plus an optional
  `KEYSCRIBE_CONFIG_DIR` override for users who keep config in a dotfiles directory — added only if
  asked for (`design.md` keeps Application Support the default; YAGNI).

---

## 8. History

History is a **Settings pane**, not a separate window — it is the audit,
correction, and diagnostics surface, reached via the menu "History…" / ⌘Y (which opens Settings
on the History pane) and the sidebar. It uses the same list/detail pane layout as Modes: a
left column with one compact History section for enablement and retention (moved out of General), a search field,
the day-grouped list, and the storage-truth statement pinned at the bottom; the right column is
the entry detail. The section uses the shared uppercase **History** header, followed by **Keep history
on this Mac** (its caption: transcripts and final text stay on this Mac, recordings of the user's voice are never
saved; **What History keeps** opens the rest) and the subordinate **Keep for** menu. These controls live only here — General has no
History section. **"Navigated away" equals "closed"**: leaving the pane (or closing Settings)
releases all parsed transcripts and the search cache, and re-entering reloads. History offers copying for reuse; it does not paste into other apps.
**Paste Last Dictation** remains available from the menu, shortcut, and HUD.

History uses the standard immediate-apply Settings model. Retention is a menu of readable periods from
days through one year, so common choices such as two weeks or two months do not require repeated stepper
clicks. A shorter period confirms once only when it would remove existing day files; canceling keeps the
previous period selected. A longer period, an empty history, or a change that removes nothing applies
immediately without confirmation. Opening History and changing the period each delete what the period has
expired; when that leaves expired history on this Mac, an issue line under **Keep for** says so until a later
attempt deletes it. Deleting history cannot be undone, so it follows only a period `settings.toml` holds: while
a change is not saved, nothing older than the saved period is deleted, and while defaults stand in for an
unreadable `settings.toml`, nothing is deleted. The issue line says older history stays until the setting is saved,
or until `settings.toml` can be read. Once either happens, the next save or reload deletes what the period has expired.

### List view

The list is grouped by day and supports search over locally stored text. Without a search it shows the newest
dictations up to the list's load limit and, when it reaches it, says so beneath the stats
line and that search finds older ones, since search reads everything stored. While a search is active the footer shows
the number of matches in place of the stats, a clear button (**Clear Search**) sits at the end of the search field,
and the export menu reads **Export Matches…** (off
when nothing matches); without one it reads **Export All…**. Each row contains:

- final inserted text preview — or, when nothing was inserted (an edit-in-place take stopped by the
  recording limit), what was heard, in secondary text, so the entry the error pointed to is
  recognizable without opening it;
- time and mode;
- outcome (`Inserted`, `Copied`, `Local fallback`, `Rewrite skipped`, `Rewritten later, not inserted`, or `Failed`; a voice command reads `Command`,
  `Command failed`, `Command started`, `Needs a choice`, or `Cancelled`);
  an entry that recorded its own summary shows that instead, so an agent take reads `Sent to backend`,
  `Queued for backend`, `Opened backend`, or why nothing was sent, never a generic `Inserted`;
- data-boundary badges relevant to that dictation;
- no audio indicator because audio is never stored.

### Detail view

The detail follows the user’s mental model:

```
Heard → Transformed → Result
```

It shows the mode, insertion outcome, correction actions, and a `Result` view with a separate
`Details` view for processing details. The comparison names its result by what happened to it (**Inserted**,
**Copied**, or a neutral **Result** for anything else), never **Inserted** for text that was not inserted, and drops
its own heading when the stage picker already names it. A failed dictation or voice command does not show a
comparison: its Result view leads with why it failed, in large red type (the recorded reason, or the outcome when none
was recorded), then what was heard, and the result only when there is one.
Details reveal the exact connection/model when used, where its reasoning setting landed
(**Reasoning**, the same words as the connection test), and, when any field the entry recorded shows an AI service was
used (a connection, cloud involvement, redaction, or context sent — older entries may lack the connection), whether
best-effort redaction was enabled and which context categories were sent; an entry with none of these says **AI
rewrite**: None — local only when audio did not leave, or None when audio was sent or may have been received.
Every entry's details show **Audio** (`On this Mac`, or, for a take a cloud speech model could take,
`Sent to <host> · 12 s`, `May have been received by <host>`, or `Not sent — <reason>`) and **Text from** (the
cloud model, `<model> (on this Mac)`, or No text), both from the take's one audio record, which also gives the
entry its `Cloud transcription` badge when the audio was sent or may have been received.
A textless audio receipt also identifies the AI rewrite service and what kinds of context were shared once
a rewrite request was made, without keeping the prompt or reply, and offers no rewrite comparison.
A speech record says **Text from**: No text only when neither speech model produced text. An older entry that
recorded cloud use but not the connection says an AI service was used and that which one was not recorded, never
"local only". Then the raw cloud exchange
as sibling disclosures:
**Show exactly what was sent** (the stored prompt) and **Show exactly what was received** (the
provider's reply, verbatim — before any output enforcement, so model misbehavior stays visible
rather than silently corrected). Whenever local text was kept, even if delivery later failed, the received view notes the reply was
not used. Redaction maps are never shown or persisted; an entry that used redaction says so beneath the details.

An **answer about selected text** is recorded as **Answered**, with a `Cloud answer` badge. Its detail shows
two plain panels, **Request** (what was heard) and **Answer** (the answer as shown), with no comparison,
change count, or highlighting: an answer is not a correction of the request. Corrections and mishearing
hints apply to the Request panel only. **Answered** means an answer was produced, not that it was heard to
the end.

The detail's action buttons wrap onto another row when the pane is narrow rather than truncating their
names.

A **voice command** entry reuses the same detail: the comparison reads **Heard → Command**, where
Command is what ran — a script's exact command line, quoted the way a shell would so it can be copied
into a terminal, the shortcut and its input, or what a switch did. An action still running when it was
recorded reads **Command started** until it finishes, when the entry is updated to **Command** or
**Command failed**. An open History pane refreshes when that happens and keeps the entry selected, and
the entry can be deleted whether or not the pane saw the update. A command that asked which one is
recorded as **Needs a choice**, its result listing the numbered rows. A spoken answer is its own entry —
heard “two”, its result beginning “Selected Work Mail for “open mail”:” followed by what ran — so
the pair reads correctly even when other entries fall between them or a filter hides one. A spoken
cancel reads **Cancelled**, and a reply that was not an answer reads **Needs a choice** with the
standard instruction for answering (“Choose 1–2, say “cancel”, or give a new command.”), even when the
HUD showed what was heard instead. Clicking a row completes the question's own entry instead, since nothing was spoken; the
Cancel button marks it **Cancelled**. A take that ends with “cancel” or “never mind” as its own sentence, in any
mode, and in Voice Commands a take that is only that phrase with no question waiting, records its own **Cancelled** entry with
what was heard and “Cancelled. Nothing inserted.”, “Cancelled. Nothing ran.”, “Cancelled. Nothing sent.”, in a mode that
edits the selection “Cancelled. Nothing changed.” or, in a mode that answers aloud, “Cancelled. Nothing asked.”, so a cancel never looks like a take that went missing. A cancel said last keeps
the words for Paste Last Dictation; a Voice Commands “cancel” said alone does not. The entry follows the History choice of
the mode the take ended in, including a mode its words switched to by a spoken phrase, and a Voice Commands cancel is a
command entry while any other is not, so its words can be corrected like a dictation's. An Agent cancel also records the
conversation in front. An idle timeout records nothing. A failed command adds a **Why it failed** row in Details explaining the
failure, and a script that reported a result adds a **Reported** row with the message the HUD showed. That row can say more than the compact HUD: an unrecognized command keeps the full “Not a
command. Say …” guidance there while the HUD shows only “Command not recognized” and what was heard.
**Copy Result** stays available for commands. **Add to Dictionary** and **Create Replacement** on a command entry write to the
Voice Commands vocabulary, not the global one, since that is what reads commands. The Voice Commands
editor carries its own **Do not save this mode in history** toggle.

An **Agent** entry is an attempted action, not a text transformation, so every one of them (Open, a sent, queued, kept or refused message) uses one presentation instead of the
comparison. Its Result view leads with the outcome in large type, red when it failed (*Sent to backend*,
*Opened backend*, *No conversation focused. Open one, or name a conversation in your instruction.*). The header carries no outcome badge or
second copy of it. Below it come what was heard, on its own and selectable for corrections, then the
**Message** that was sent or kept when it differs from what was heard. **What happened** follows:
labelled lines recorded when the take happened (the command, the spoken address, the conversation, or
*None resolved*, how it was chosen, and the conversation in front at the press), then, once a queued
or uncertain message settles, a timed line for each result in order. Those lines are as they were at the
time, so a later rename or reorder does not change them. When an AI rewrite ran, **Compare with the AI
rewrite** offers the usual comparison, collapsed, with the final text called **Result**. A message whose
rewrite fell back or was skipped stays **Local fallback** or **Rewrite skipped** after it is sent. The
text and Markdown exports carry the same summary and lines, and say why local text was kept.

What an agent reply (§7 Agent) gave is kept as it was heard or seen, once it was audible, or, with the
voice set to **Off — text only**, once its panel was on screen: never a reply
withdrawn or skipped before it played, and never a second copy for “repeat that”. A reply to a message the user
dictated joins that message's entry, and only when that entry was kept; a reply the user asked for from inside
the agent is an entry of its own under the Agent mode, reading *Reply from backend*, kept only while
History is on and the mode is not left out of History. A notice (an approval or a wait) is not kept: a long
session would fill History with them, and the agent's own screen already shows them. Either way a
**Reply** section shows the line, selectable, then **From** with the conversation it came from and when it was
given, **Answers** with what the reply answered when the connector said so (*This dictation*, *Another agent*,
*A background task*, *A scheduled prompt*, or *A message from someone else*; no row when it is not known), and, for a
summary, **Summarized by** and the service; for a summary cut short, a caption under the line says it was shortened for reading, and a collapsed
**Full summary** disclosure below the playback control holds everything the service returned, selectable; a missing one shows **No summary** with
a sanitized reason (the service failed, timed out, returned nothing, or could not be used), never the service's own
error text. Search matches both, and the text and Markdown exports carry them; the entry's badges add **Reply summary** and **Best-effort redaction**. The line is never
offered for corrections, since it is the agent's words, not the user's. Search finds it, and the exports carry it. An entry that is only a reply is not a dictation: the History stats, the mishearing search and its count, and
the diagnostics report leave it out, and its export has no Result line. Its Copy menu offers **Copy Reply** in
place of Copy Result and has no Copy Report. A dictation with a reply joined to it offers **Copy Reply** alongside
Copy Result, and its **Copy Report** says it includes the reply.

The **Reply** section has one playback control, **Play**, which replays what the user heard: while the natural
voice's audio for that reply is held, the exact audio the app generated; otherwise, including when the macOS voice
read the reply, the macOS voice reads the line again, for as long as the entry exists. A caption beside it says which:
"Original audio · kept until 4:12 PM at most" while the audio is held (the hour is an upper bound, since older audio
can be dropped sooner), or, for a reply the natural voice read, that the original audio is gone and Play uses the
macOS voice. Play turns into **Stop** while anything from this section is speaking; choosing another entry or closing
History stops it. Playback goes through the same rules as any speech (dictation stops it; while dictating it plays
nothing and the status line says why) and records nothing. Play is disabled while the held audio is still being read
aloud, and a player that refuses the audio says "Couldn't play the generated audio." rather than showing Stop.

Everything else about the playback is for troubleshooting a reply that sounded wrong, so it sits in a collapsed
**Playback details** disclosure: which voice read the line (**Read by**: Natural voice or macOS voice) and why the
macOS voice read it (**Why**), both kept with the entry; while its audio is held, its playback (**Playback**: Not
started, Playing, Played to the end, Stopped before the end, or Failed); and the actions Play does not cover, each
disabled while something is speaking. **Read with macOS Voice** appears when Play would replay the original audio.
**Play Generated Audio** appears for a reply the macOS voice read while the natural voice's rejected take is held,
and a caption says it is that rejected take. **Save Generated Audio…** appears only while the audio is held.
Save asks for a folder, then writes the audio and a report (the text read, the voice and its details, how playback
ended) there as two files named for when the reply was read, in local time, numbering the name ("… 2") rather than
replacing a file already there; if either write fails it removes what it wrote, so a retry starts clean. It then
selects the audio in Finder, says so in the status line, and sends nothing anywhere. Once the audio is gone, save is
not offered, since making the audio again would not be the audio that played. The disclosure is absent when there is
nothing to put in it (a reply shown as text only).

A reply is kept for diagnosis only when the user asks: by **Sounded Wrong**, beside Play, or by saying "that sounded
wrong", which keeps the reply just heard and names its conversation (or says that reply was not saved in History).
While the reply is still being read, Sounded Wrong, Check Audio and Save Generated Audio… are disabled, since its
audio is whole only once playback ends. Keeping writes the held audio of every sentence played
and a report beside the History entry, where they stay until the entry is deleted or retention drops its day. With the
audio already gone it keeps the report alone, and Sounded Wrong's help says so before it is chosen.

Once kept, Sounded Wrong gives way to Play's caption, which confirms it in place: "Kept for diagnosis with this entry",
adding "text and report only; the audio was gone" when that is so. Play plays the kept original audio when the natural
voice read the reply. When the macOS voice read it, Play keeps the macOS voice, and **Play Generated Audio** plays the
kept take that was not played.

Playback details offers **Check Audio** while generated audio is held or kept, and each saved render has its own
**Check** beside its Play. A check runs on-device speech recognition on that audio once, only when chosen; nothing is
checked in the background. While one runs, every check button is disabled and the one that started reads
"Checking…". The status line then says, in one sentence, how much of the reply's text was heard, or that the speech
model is busy with a dictation and to check again in a moment; a check never waits for a dictation. A dictation committed while a
check runs keeps its recording and waits for the check (the HUD's "Waiting for Check Audio" state), then transcribes
on its own; Discard Dictation or Escape discards the take. The message
appears only if the same entry is still selected, and closing History cancels the check without a message. A check of
the reply is kept with the entry and, for a kept reply, in its report; a check of a render goes into that render's
report. A mismatch from a calibrated checker shows in the reply section: the
advisory `IssueText` "The generated audio may not match the reply." and what was heard, with the share heard. A
pass, or a mismatch from a checker not yet calibrated, shows only in Playback details as **Check**, naming the
speech model. A check keeps nothing by itself.

Playback details also offers **Render Again** while the natural voice is installed. It renders the same sentences with
the same voice, taken from what the entry recorded when the reply was kept, once the held audio is
gone. An entry without one is rendered whole with the current voice, and the status line and report say so. Each
sentence has a deadline. The new audio and its report are saved beside the original as "Render 2", "Render 3" and so
on, unless the entry was deleted meanwhile, and the new audio plays. The status line says "Saved Render N." Render
Again does not check the new audio; its Check does. Playback details also holds **Show in Finder** for a kept reply
and a list of the renders, each with its own Play and Check.

A dictation in which live edits ran, including an agent message (beside its conversation lines), adds a
**What happened** row, **Spoken edits**, with the same words as the completion HUD (“new line ×2, scratch that”), so the user can tell afterwards whether a spoken edit fired.

Under the comparison of a dictation (not a command or an agent message), a line names each likely
mishearing of a dictionary word that applied to it and that no rule or near match already fixes:
**“Cryden” may be “Kryten”**, with **Review Mishearings…**, which opens the **Mishearings of “Kryten”**
sheet in the scope the word lives in (Global, or the mode whose own dictionary holds it). One line per
word, its likeliest spelling. It uses the History finder's scoring on that one dictation but, because nobody asked
for it, only a close match is named (stricter than the finder's own threshold): as
measured on 2026-11-12 over 224 dictations and a 29-word dictionary, real mishearings scored 0.9 and up while the
highest-scoring ordinary word ("be able" for "Fable") scored 0.82. The Mishearings sheet keeps the finder's broader
discovery. The user judges a hint, and nothing is changed or sent anywhere.
The line goes away once a rule fixes the phrase.

Correction actions are directly beside the relevant text:

- **Add to Dictionary** for a term that should be recognized as written.
- **Create Replacement** for a repeated heard-to-intended correction.

Both sheets name where the correction is saved: the global vocabulary for a dictation, the Voice Commands mode's for
a command. A sheet opened with nothing selected does not flag the empty field until the user edits it, and Return
performs whichever action the sheet's default button shows.

A **Copy Result** button at the bottom left of the detail copies the result in one click (**Copy Reply** for an
entry that is only a reply), and its arrow holds the other copy actions for the selected entry, such as **Copy
Reply** and **Copy Heard**. The destructive delete action stays separated at the bottom right, on the same row.
Status messages appear above this footer, in space kept for two lines so a message never moves it. On a dictation whose rewrite fell back
or was skipped (not an agent message, which was already sent), **Rewrite Again** appears above the
Result/Details picker. It runs the AI rewrite again, with the
mode as it is now, on what was heard (less the spoken phrase that chose the mode), without context: the
original take's context was never stored, and the screen now is not what was dictated into. Redaction
stays on when the original take had it, even if the mode has turned it off since, and is always on for a take that
was never sent, whose entry cannot say what the mode had. It shows a small
spinner while it runs, Delete Dictation is unavailable until it finishes, and it inserts nothing. On success the entry is updated in place to **Rewritten later, not inserted**, its Result is the
new text, and the status line says which service rewrote it and to copy the result. When it
cannot run (the mode is gone or has no AI service, the dictation inserted the clipboard, a rule took the
whole dictation) or the service fails again, the entry is unchanged and the status line says why. If the
dictation was deleted meanwhile, the rewrite is dropped and the status line says so; if History could not
save it, **Copy Rewrite** appears in the Copy menu so the text is never lost and the clipboard is
changed only when the user asks. An entry that is only a reply offers no corrections, since it holds no words of the
user's, and its delete action reads **Delete Reply** ("Delete this reply?").
**Copy Report** appears in the Copy menu and copies that one dictation for a bug report: every field the
entry recorded, including what was said, the request sent to an AI service and its reply, plus the install
summary Copy Diagnostics produces. Nothing is redacted. The report's first lines, the button's help, and
the confirmation after copying all say it includes what was said and any AI request and reply (which can
hold selected text or text from the app), so the user can remove anything private before sending. The destructive **Delete Dictation** follows the shared delete convention: it sits alone at the
trailing edge of a footer at the bottom of the detail, in red with a trash icon, and opens a confirmation
("Delete this dictation?" — "This dictation will be removed from local history. This cannot be undone.")
— the same trailing-edge, red, confirmed pattern as the Modes, AI Services, and Speech Models editors.

### Empty state

One centered state when there are no entries: `No dictations yet` with `Future dictations appear
here.` — and, because the enable toggle is inline in the same pane, **no navigation action**; when
history is off the description appends `History is currently off.` and the inline toggle is the
affordance. The storage-truth statement stays pinned regardless.

### Storage truth

The History pane and its empty state must state: `History stays on this Mac. Recordings of your voice
and password-field dictations are never saved; a spoken reply kept for diagnosis keeps its generated audio.
Stored transcripts and final text can still contain sensitive information.` Retention and per-mode exclusion are reachable from the pane's inline
controls and each mode's Result handling.

---

## 9. Accessibility and keyboard behavior

- Every action is usable by keyboard and reachable through standard SwiftUI/AppKit accessibility
  semantics. The Voice Commands choice (§5) is answered by voice or a click; it has no keyboard selection,
  so it never takes typing away from the app the user was in.
  Its question, numbered rows with their details, status, and Cancel all carry accessibility labels,
  and a new question is announced once with its rows; a retained list is not announced again.
- Status uses text labels in addition to color, glyphs, and motion.
- HUD content has stable VoiceOver announcements: recording started, processing path, inserted,
  copied instead, and failure. Do not announce continuous input-level changes.
- Expanded help is keyboard reachable and does not steal focus from the active setting control.
- Do not rely on hover for required information.
- Respect Reduce Motion, Increase Contrast, and Dynamic Type/system text sizing where the
  platform supports it.

---

## 10. Implementation acceptance checklist

A UI change is not complete until it satisfies these checks:

- The normal dictation loop works without opening Settings.
- A user can determine the actual data boundary of a cloud rewrite from the HUD and History.
- Every consequential setting has in-place, plain-language help and states its limit.
- Advanced configuration is absent from the first scan of the relevant screen.
- Selecting a menu mode affects exactly one next dictation and is acknowledged by the HUD.
- Disabled controls explain why they are disabled.
- All outcome paths report truthfully: inserted, copied, fallback, or failed.
- New UI uses components and semantic terms from `ui_components.md`; it does not introduce
  competing badges, help affordances, or status vocabulary.
