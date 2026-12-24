# Troubleshooting

For first-run blockers (no menu-bar icon, permission prompts, the Globe key opening Emoji), start
with the [FAQ](../FAQ.md). This page is for the harder case: dictation ran, but the text did not end
up where you expected.

## Collect a diagnostic snapshot

Open **Settings ▸ Advanced ▸ Diagnostics** and click **Copy Diagnostics**. That puts the whole
snapshot on your clipboard, ready to paste into a bug report.

If you prefer the terminal, or want to hand the output straight to a script, run the app binary with
`--diagnose`:

```bash
/Applications/KeyScribe.app/Contents/MacOS/KeyScribe --diagnose
```

If you installed the development build, use `KeyScribeDev.app` instead. Add `--dictations 25` to
include more history, or `--dictations 0` for none.

The output covers the version you are running, which permissions macOS has granted, your speech
model, every mode's delivery settings, and how your recent dictations ended. Paste it into a bug
report — or hand it to whichever agent you use, which saves the back-and-forth of being asked
for your version and settings one at a time.

One caveat on the permissions it reports: macOS attributes microphone access to whatever launched a
process, so running the binary from a terminal can report the microphone as denied even when the app
itself has access. Accessibility is reported accurately. If the microphone line looks wrong, trust
KeyScribe's own Settings screen.

**What it does not contain:** transcript text, clipboard contents, or API keys. Dictation rows carry
only the mode, speech model, microphone, outcome, and the names of the connection and model used.
The full local history — which *does* contain what you said — stays on your machine unless you
choose to share it. See [Privacy](../PRIVACY.md).

## Report one dictation that did not work

When a particular dictation went wrong, open it in **History** and click **Copy Report**. That copies
everything History recorded about it, plus the snapshot above:

- what you said, what was inserted, and, for a mode that uses an AI service, the request and the reply,
  which can include your dictionary words and text you selected or that the mode read from the app;
- the app the text was meant for, the microphone used, the delivery method that was attempted (paste, typing, or a copy to
  the clipboard instead, and why), how long each step took, and any error;
- which other modes share that shortcut and why they did not run, which explains a press that started
  the wrong mode;
- the version and macOS release it ran on.

**This report is not redacted.** It contains what you said and, for an AI mode, the full request and
reply, which can include text you had selected or text from the app you were typing in. Read it and
remove anything private before you send it.

## "It said it worked, but nothing appeared"

Read the outcome of the dictation in the `--diagnose` output. It splits the problem in half.

### `inserted`

KeyScribe posted the paste keystroke. On the default `paste` insertion method, the only thing
verified is that the text reached the clipboard — not that the target app accepted it. So `inserted`
means "delivered as far as we can see," not "landed."

If nothing appeared, the text was almost certainly on your clipboard for a moment. Check where focus
actually was at the end of the dictation: the paste goes to whatever window is key, which may not be
the window you were looking at. Apps that intercept or delay ⌘V — terminals with paste protection,
remote-desktop and VM clients, some Electron apps — can swallow it.

Two things to try, in order:

1. Set that mode's `insertion = "insert"` in its TOML. This uses Accessibility to write the text
   directly and verifies it by reading the field back, falling back to paste when it cannot. It
   works in native Mac fields and is a no-op elsewhere.
2. Set `insertion = "type"`. This types the characters instead of pasting, which gets through most
   apps that block synthetic paste. It is slower and does not undo in a single ⌘Z.

See [Advanced Configuration](reference/advanced_configuration.md) for where these go.

### `copied`

KeyScribe deliberately did not insert, and put the text on your clipboard instead. Paste it where
you want it. This happens when the app or window you started dictating into is no longer the one in
front, when the target could not be identified, when Accessibility is not granted, or when the field
is a password field.

The history record does not currently say which of those it was. To see the reason, watch the log
while you reproduce it:

```bash
/usr/bin/log stream --predicate 'subsystem == "com.keyscribe.app" && category == "insertion"'
```

### `local_fallback`

The AI rewrite did not complete, so the transcript before rewrite was kept. The `fallback:` line beneath the
row gives the reason. Note that this outcome replaces `inserted`/`copied`, so it does not tell you
how the text was delivered — if the text also never appeared, treat it as the `inserted` case above.

To try the rewrite again, open the dictation in History and click **Rewrite Again**. It runs the
mode's AI rewrite, as the mode is set up now, on what was heard, and keeps redaction on if the
original dictation had it. A dictation that was never sent to an AI service, because the recording
limit stopped it or the service had no rewrite model, is always redacted here. Nothing from the screen is sent and
nothing is inserted: the entry becomes `rewritten_later`, and **Copy Result** lets you copy the
new text and paste it where you want it.

### `rewritten_later`

The rewrite fell back when you dictated, and you ran it again from History. The result is the
rewritten text, which was never inserted for you. The text inserted at the time is still shown as the
text before the rewrite.

### `failed`

KeyScribe tried to deliver the text and nothing landed. The transcript is not lost: it is still the
most recent result, so **Paste last dictation** — from the menu bar, or its shortcut — will insert
it. Unlike `local_fallback`, this row carries no reason line. If it keeps happening in one app, try
the `insertion` alternatives described under `inserted` above.

### No row at all

If nothing was said, or the microphone heard
nothing, the dictation stops before any text exists — nothing is transcribed, inserted, or written to
history, and the HUD tells you so at the time. If the focused field was a password field, delivery is
diverted to the clipboard and nothing is written to history by design. Otherwise, check whether
history is switched off, or whether the mode has `exclude_from_history` set — the `--diagnose` output
says which.

## Nothing happens when I press the trigger

Check the `Permissions` section of the `--diagnose` output first. Accessibility must be granted for
any trigger to work, and macOS caches permission state for the life of a running process, so a grant
made while KeyScribe was running does not take effect until you quit and relaunch it.

If Accessibility is granted and a modifier-only trigger (Fn, Right-⌥, Left-⌘, ⌃⌘, …) still does
nothing, check whether you are pressing it as part of something else. Pressing the trigger together
with another key or another modifier is treated as your own keyboard shortcut and deliberately does
not start a dictation — including when the other modifier went down first, or when it is the opposite
key of the one you bound (right ⌘ alongside a `left_command` trigger).

A trigger that carries ⌃⌥⇧ or ⌘ is also given up when you click, since a modifier-click is its own
gesture; an Fn trigger is not, because no click can be part of an Fn gesture. Once a dictation has
started, only a key or a click stops it — scrolling never does.

If a trigger records but never fires, check that you are pressing the side you recorded: `left_command`
means the left ⌘ specifically. Record it again to change sides, or edit that mode's file under
`modes/` to the sideless `command`, which matches either key.

With **Double-tap to start**, both taps must be quick, close together, and on the same key: left ⌘
then right ⌘ does not count, even when the shortcut is either ⌘. Typing, clicking, scrolling, or
another modifier between the taps starts the count over. While recording, a shortcut such as ⌘C uses
the key without stopping the dictation, and the keys you type go to the app you are dictating into;
press the key on its own to stop.

macOS Dictation can be set to the same double-tap (System Settings > Keyboard > Dictation >
Shortcut). KeyScribe only listens to keys and does not block them, so if both use the same key, both
start. KeyScribe does not detect this; change one of the two shortcuts. For Fn, also check **Press 🌐
key to** in System Settings > Keyboard, since a single Fn press there can show emoji or switch input
sources.

If two modes are set to shortcuts that overlap without being the same — one `command` and one
`right_command`, say, where pressing the right ⌘ satisfies both — only one of them can fire. Settings
flags the mode that loses, in its trigger row and in the Modes list, and the menu-bar icon carries the
error dot. Give that mode a different shortcut, or write both the same way. Two spellings of the *same*
shortcut (`hyper` and `control+option+shift+command`) are fine — they are recognized as one shortcut,
and normal mode routing decides which mode gets the press.

## An agent dictation says KeyScribe needs permission to read the terminal

Some terminals, such as Ghostty, Terminal, and iTerm2, need your permission before KeyScribe can see which
conversation they show. In one that macOS hasn't asked about yet, an Agent dictation that names no conversation (by
name or by number) sends nothing and says KeyScribe needs your permission to read that terminal. Click **Allow
Access…**, or say "open" and the name of a conversation in that terminal, then click **Allow** when macOS asks and
dictate again. Your words are kept for **Paste Last Dictation**.

If you chose **Don't Allow** when macOS asked, later dictations there say "No conversation focused". Turn
KeyScribe's access to that terminal back on in System Settings > Privacy & Security > Automation, or name the
conversation in what you say.

## An audio interface records nothing, or the wrong input

KeyScribe records inputs 1 and 2 of an audio interface and uses whichever of them is louder, the same inputs a
call app such as Zoom or Google Meet uses by default. Inputs 3 and higher are never recorded. Most interfaces put
their microphone inputs on 1 and 2, or a mix meant for calls, and keep the Mac's own playback (loopback) on higher
inputs. If your microphone is plugged into input 3 or higher, move it to input 1 or 2, or use the interface's own
software to route it into a mix that the interface sends on inputs 1 and 2 and that leaves out the Mac's playback.

## The speech model will not load

The `Model load failures` section of the `--diagnose` output lists recent failures with the model and
the error. A `timeout` entry usually means the first cold load was slow rather than broken — try
again. Repeated failures for one model are worth reporting with that section included.

## A cloud speech model is slow or the backup took over

If the reply is slow, choose **Transcribe on this Mac** in the dictation HUD. That uses your backup
for this recording only; it does not take back audio that may have reached the service. In History,
check **Audio** for what was sent and **Text from** for which model returned text. For a connection
problem, try **Test Connection** in the cloud model's settings. It sends a speech clip built into the app and, if
it returns text, a generated silent clip. It never sends your voice. To switch back for all dictations, choose **Use On This Mac** in **Speech Models**.

## Reporting a problem

Include the `--diagnose` output, what you expected, and what happened instead. If the problem is
about text not appearing, say which app you were dictating into — the answer often depends on how
that app handles paste.
