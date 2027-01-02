# KeyScribe FAQ & Troubleshooting

## First-run fixes

### I launched KeyScribe but do not see a window.

KeyScribe is a menu-bar app. Look for the waveform glyph in the macOS menu bar. Open the menu from
there to reach Settings, History, speech models, and mode choices.

### I cannot find the KeyScribe icon in my menu bar.

**Double-click KeyScribe in Applications.** It is already running, so this opens Settings rather
than starting a second copy — that works no matter why the icon is missing.

The usual cause is that the menu bar has run out of room. On a Mac with a notch, icons that do not
fit disappear behind it — and because the frontmost app's own menus take the space on the left,
switching to an app with a lot of menus can push icons under the notch that were visible a moment
earlier. Quitting another menu-bar app, or switching to an app with fewer menus, brings it back. A
menu-bar manager such as Bartender, Ice, or Vanilla may also be hiding it — check that app's own
settings. Dictation keeps working the whole time; the trigger key does not depend on the icon being
visible.

### The Globe (Fn) key triggers Emoji or Apple Dictation.

The Globe key is mapped to a system action. Either set it to **"Do Nothing"** in **System Settings >
Keyboard**, or pick **Right Option** as the trigger key in **KeyScribe > Settings**. Trigger keys are
per-mode.

### I granted a permission, but KeyScribe still says it is missing.

Quit and relaunch KeyScribe after changing macOS permission toggles. macOS caches permission
verdicts for the life of a running process. If it still does not take effect, remove KeyScribe from
that permission list and re-add it, or reset it with `tccutil reset <Service> com.keyscribe.app`.
For Accessibility, clicking **Allow** in **Settings ▸ Permissions** does that reset for you.

### My dictation went to the clipboard instead of being typed in.

That is the focus-race fallback. If focus changes during dictation, KeyScribe copies the result
instead of inserting it into the wrong app. Paste it where you want it.

### Can KeyScribe preserve my clipboard while inserting or editing a selection?

The default `paste` insertion method briefly uses the macOS clipboard to stage the text, then restores
what was there. Edit Selection modes also briefly use normal copy/paste to capture the selected text.
This is usually safe for ordinary text and small rich clipboards, but very large, non-text, or unusual
clipboard contents can degrade to plain text or be cleared if KeyScribe cannot snapshot and restore
them.

If preserving the clipboard matters more than insertion speed, set that mode's TOML to
`insertion = "type"`. This types characters directly instead of staging text on the clipboard. The
`insert` method can also avoid the clipboard in native Mac fields when Accessibility insertion works,
but it falls back to paste when that direct insert cannot be verified.

### Selecting a Qwen3-ASR model crashes in a source build.

The Metal Toolchain was not installed when the app was built. Run
`xcodebuild -downloadComponent MetalToolchain`, then rebuild with `./make-app.sh`. Packaged
downloads include the required bundled artifact.

## Using KeyScribe

### Does any of my speech or text get sent anywhere?

Your audio stays on your Mac unless you pick a cloud speech model. **Cloud transcription** is
experimental and off by default. If you pick a cloud model, your dictation audio goes to that service,
including for voice commands and agent requests, except in confirmed password fields. Redaction can
hide patterns in text sent to an AI service, not in audio. AI rewrite and agent reply summaries are
separate opt-ins. See [Privacy](PRIVACY.md) for the full picture.

### Which speech model should I pick?

**Settings ▸ Speech Models** lists on-device models with
each model's accuracy (Top, High, Good, or Lower), processing speed, size, and language coverage. Both
labels compare a model with the current models on the list (models marked Legacy aside), so "Top
accuracy" means no current model does noticeably better. Within one accuracy label, choose by
speed, languages, punctuation, or dictionary use. What to look for:

- **Good default:** the one marked **Recommended** — accurate, fast, and multilingual. Start there
  and switch only if something specific pushes you off it.
- **Lots of names or jargon:** a model whose accuracy says it is *better with names and jargon you add
  to your dictionary*. Those models use your dictionary while recognizing speech, so once you add the
  words it keeps missing, they get them right more often. They use more memory. Every other model still
  uses your dictionary to fix near-miss spellings after transcription.
- **No download:** Apple's built-in speech works immediately, but it is labeled Lower accuracy — fine for
  trying things out, not the best choice for everyday dictation.
- **Punctuation without AI rewrite:** one English-only model writes punctuation and capitalization
  for you; its description says so.
- **Noisy places:** in our tests the Cohere Transcribe models lost the least accuracy to real background
  noise, and the built-in system model's older fallback lost the most.
- **Legacy:** a model marked Legacy still works but is being phased out; switch to the recommended
  model when convenient.

You can switch models anytime in **Settings ▸ Speech Models**. Once set up, an on-device model can
transcribe offline. KeyScribe checks for speech on your Mac so a silent recording inserts nothing.

### How do I try cloud transcription or switch back?

Turn on **Cloud transcription** under **Experimental features**, then go to **Settings ▸ Speech
Models ▸ Cloud ▸ Add Cloud Model…**. Adding a model does not make it current. Pick it in **Speech
Models** or in the menu bar's **Speech Model** list, where it is marked **(cloud)**. The choice applies
app-wide, not per mode. Choose **Use On This Mac** or pick an on-device model to switch back.
See [Adding a cloud speech model](docs/getting_started.md#add-a-cloud-speech-model-optional) for setup.

### Can I dictate in a language other than English?

Yes, with one setup step. Pick a speech model that covers your language in **Settings ▸ Speech
Models** — each model lists the languages it handles, and several are broadly multilingual. The
English-only models will not transcribe anything else, and the default model's languages are all
European, so check the list before assuming your language is covered.

If you also use AI rewrite, it writes back in whatever language you dictated — there is no language
setting to find, and you can switch languages between dictations without changing anything. Mixing
languages in one sentence works too: English product and technical terms stay in English inside an
otherwise non-English sentence. If you want a mode to always produce one language, or to translate,
say so in that mode's writing instruction (Settings ▸ Modes ▸ AI rewrite) — for example "Always write
the result in English."

### How do I make KeyScribe spell my names and jargon correctly?

Add them to the **Dictionary** (Settings ▸ Vocabulary, or the on-the-spot correction shortcut). When
you say a term you added, KeyScribe prefers your spelling — the way you wrote it. That works on every
speech model: some models can also steer recognition toward your terms as they listen — **Settings ▸
Speech Models** says which — and on every model KeyScribe fixes near-misses right after
transcription. The fix sticks for next time.

Words and replacements that belong to several modes, but not all of them, can live in a **shared
vocabulary**: Settings ▸ Vocabulary ▸ **Add Shared Vocabulary…**, type a name such as Programming in its
Name field, then **Choose Modes…**. A correction made there applies in every mode that uses it, and a mode's own entries
still win. The correction shortcut can save straight to one under **Shared**, and a word or replacement
already in one mode moves there with **Move to Shared Vocabulary…** (Control-click the entry).

A plural is fixed too: with `Metafield` in your dictionary, "meta fields" becomes Metafields. That only
applies to names of five letters or more, so "marks" never turns into Marks because you added Mark.

A near-miss fix only reaches spellings a letter or two away. A name your speech model hears as a
different word (Kryten as "Croydon") needs a replacement. When you add a word and your History already
holds likely mishearings of it, KeyScribe offers them straight away, unchecked, each with the sentence
it came from: tick the ones that really were your word. A mishearing that turns up later is pointed out
in History: open the dictation, and a line under it says "Cryden" may be "Kryten", with **Review
Mishearings…**.

A replacement changes only the words it names, so `pain` → `pane` leaves "pains" alone. When you add a
one-word replacement, Settings offers to add its plural as well (`pains` → `panes`): tick **Also replace
“pains” with “panes”**.

If a word comes out correctly spelled but mis-capitalized or punctuated (say `pi` → `Pi.`), see
[Tips & Tricks](docs/tips.md) for how to pin the exact output.

### How do I check that a replacement does what I meant?

The replacement editor shows it before you save. Type into **Try a sentence**, and the editor replays
the rule over your recent dictations; expand the line under it to see the ones it would change. It warns
when a rule changes text inside other words ("copy" → "copi") and offers **Match Whole Words…**. It
also warns when a rule ends in `<CR>` but can act mid-sentence, where it presses nothing, and offers
**Only Match When Said Alone**. A new rule ending in `<CR>` already matches only when said alone;
**Advanced** lets you change where any rule acts. After saving, a rule's line in Vocabulary says when it changed text inside
other words or dropped its Return, and **Check Rules Against History** replays every rule in a scope,
including ones you edited by hand in the files. A hand-edited rule that cannot run at all is reported
as a config problem. These checks show what KeyScribe does locally; an AI rewrite can still change the
result afterwards.

### What does the dictionary do — and not do?

One thing, honestly: when you say a term you added, KeyScribe writes it your way. It is best-effort,
not a guarantee — a phrase the model badly mangles belongs in **Replacements** instead, which changes
it exactly, every time. That includes short names: a four-letter name is fixed for capitalization only, never for a near-miss
spelling, because it sits one letter away from everyday words (Mike and "make"), and a name of three
letters or fewer is left as heard. A dictionaried compound also snaps its spoken form ("text field" →
"TextField") whenever you say those words; if you only *sometimes* want that, add the term to a
**per-mode** dictionary so it applies only in that mode. And when a mode runs an AI rewrite, your
dictionary terms are shared with your own AI service — marked as intended spellings, not typos, so it
does not "fix" them — including in privacy modes, which turn context off but still send that term hint.

### How do I see what I can say?

Start a recording in any mode and say **“what can I say?”** or **“show commands”** as the whole
dictation. Nothing is typed or sent: the panel lists the phrases that work in that mode, using your own
conversation names, saved commands, and replacement rules, with what each does. It closes by itself after
a short while (not while the pointer is over it), with Escape or its close button, or when you start the
next recording. If a voice command is asking which one you meant, the answer is how to choose instead.
Outside Voice Commands, to type the words themselves, choose **Paste Last Dictation** right after, or say them as part of a
longer sentence. In a mode that answers questions about selected text, such as Ask About Selection,
“what can I say?” is asked as your question; say **“show commands”** there to see the list.

### How do I move the HUD?

Choose **Move HUD…** from the KeyScribe menu, just above Settings, then click where you want it: a corner,
or the middle of any screen edge. The position is saved at once and used from the next dictation on. Press
Escape or click anywhere else to leave it where it is.

You can also drag the HUD, or the panel that reads a reply aloud, while it is showing; when you let go it
snaps to the nearest of the same positions. One position is kept and used on every display, and both panels
use it. **Reset HUD Position** under Settings ▸ Advanced puts it back at the bottom center.

### Can I switch apps or run actions by voice?

Yes. Assign a shortcut in **Settings ▸ Modes ▸ Voice Commands**. It can't
be shared with another mode: if you pick one that a dictation mode already uses, KeyScribe asks before
moving it, names the modes that lose it, and offers **Undo** afterwards.

Use that shortcut, then say “open” and an app, window, or tab: **“open Mail”** works with nothing saved.
“Open” starts an app that isn't running. To use only what's already open, say **“switch to”** instead
(below). To reach something inside an app, say the app, then what you want in it. **Find items in apps**
is on by default; you can turn it off in **Settings ▸ Modes ▸ Voice Commands**.

- **“open Slack general”**, **“open Mail sent”**: opens the channel, mailbox, folder, or person shown in the
  app's sidebar. Only items the sidebar currently shows can be found, so expand a section or scroll if one is
  missing. When two items have the same name, the one higher in the sidebar opens; say “go back” if it was the
  wrong one. It was tried in Slack, Mail, and Notes
  (2026-10-25); other apps may not work.
- **“open Chrome github”**: switches to the Chrome tab whose title or site best matches.

With “open”, an app that isn't running is started first. For anything else, save a command under **Commands ▸ Add
Command…**, then say “open” and its name for a place, or “run” and its name for a script or shortcut:

- **“open work general”**: choose **Open an App**, pick Slack, and name it `work`. A saved app name works like
  the app's own, with or without words after it.
- **“open web hooks”** for a chat channel: choose **Open a Link** and paste the
  channel's app link (for one chat app, `slack://channel?team=…&id=…`, built from the IDs in the channel's
  details). Name it `web hooks`; the link opens in the chat app.
- **“run note buy milk”**: choose **Run a Script** or **Run a Shortcut**, name it `note`, and give it
  `{text}`. The words after the name are passed to it.
- **“open tabs github”**: choose **Find a Browser Tab** and name it `tabs` to search the tabs of every
  browser at once. When several tabs in one browser match equally, it goes to the frontmost one; matches in
  different browsers ask which one you meant.
- **“open go home”**, **“run focus mode”**: any natural phrase can be a name. Because a saved name always
  follows “open”, “switch to”, or “run”, it never takes over a built-in command.

A saved name said on its own does nothing and tells you what to say instead (“Say “run note buy milk” to
run it.”), so ordinary speech that happens to start with a name never runs anything.

When names start the same way, the longest one that matches what you said is used, whatever their
order in the list: with `note` and `note work`, “run note work buy milk” runs `note work`. Then the words
after it are checked. If that command needs words and you gave none, or takes none and you gave some,
you are told so; a shorter command is never run instead. Names match exactly, never by a near-miss; add
an **Other names** entry for a word that is often misheard. A misheard name can still run the wrong
command, so keep names distinct, and add a confirmation step to anything you cannot undo. The editor
points out a name another command already uses and a longer name that will take over some of what you
say, before you save.

These also work without saving anything:

- **“open Safari”** brings the app forward, starting it if needed. **“switch to Mail”** uses only what
  is already running: if Mail is closed, it says so and how to open it, and starts nothing. “Go to” and
  “focus” work like “switch to”; “launch” works like “open”. App names work without setup, and so does
  the name in an app's menu bar when it differs from the one in the Applications folder (“open Code” for
  Visual Studio Code). Saved apps and links work after either word and follow it: “switch to” uses a
  saved link only when a matching tab is already open, and “open” loads the link when none is.
- **“switch to budget”** brings forward an open window whose title says Budget. With two editor
  windows or two terminals open, say a word from the title of the one you want. Only windows on the
  current desktop can be found. **“switch to home assistant”** also finds an open browser tab by its
  title, including tabs in the background. Titles do not have to be said exactly: the words can come in
  any order, and a close mishearing still finds the window or tab.
- **“run journal buy milk”** runs a saved script or shortcut.
- **“go back”** returns to the window you were using before your last switch by voice, even in the
  same app. Say it again to switch back. It never starts an app that has since quit. Running an action
  does not change that destination.
- **“repeat that”** or **“say that again”** replays the last spoken reply from an agent (see
  [Can KeyScribe read an agent's reply aloud?](#can-keyscribe-read-an-agents-reply-aloud)).
- **“read the whole reply”** reads the last reply from an agent in full rather than its summary, even when no summary
  could be made. Its code is called a code block, a link is said as “a link”, a path as its file name, a table row by
  row, and issue numbers are left out. Nothing is sent anywhere for it.
- **“that sounded wrong”** keeps the reply you just heard with its History entry: its audio while it is
  still held, otherwise only its text and a report. They last until you delete the entry or History's
  retention removes it. In Agent mode it is a command only while Read Agent Replies Aloud is on and a reply
  has been heard; otherwise it is sent to the agent.
- **“cancel”** or **“never mind”**, on its own or as the last sentence of a command, runs nothing. A “please” before or after a command is fine
  (“please open Mail”), except that for a script or shortcut that takes your words, a closing “please” is
  passed along as one of them.

Commands never type your words. An unrecognized command shows an explanation and runs nothing, and a
command that matches more than one saved command, app, or window asks which one (below). **Preview a command** previews
what a typed command would do without running it.

Before enabling the feature, a notice explains that a recognition mistake can bring an unintended
app and its windows forward, including while sharing your screen. Cancel leaves the feature off.
The explanation remains available under Places in the mode panel.

### A voice command asked “Which one?”

Two or more saved commands, apps, or windows answered to what you said, so KeyScribe lists them, numbered,
instead of guessing. Nothing runs and nothing is typed while the list is shown, and while it waits for
your answer your keystrokes keep going to the app you were in.

Say you have two saved web pages, **Personal Mail** and **Work Mail**, each with `mail` under **Other names**:

1. Say **“open mail”** with your Voice Commands shortcut. A list of both appears.
2. Use the same shortcut again and say **“two”**, **“number two”**, **“the second one”**, or
   **“the last one”**. The list stays visible while you speak.
3. Work Mail opens. **“go back”** later returns to the app you were in when you gave the first
   command.

Actions work the same way. If two actions answer to `ship`, **“run ship staging”** asks **Which
action?**, and answering **“two”** runs the second one with `staging`, the words from your original
command. The number you answer with is never passed to the action.

You can also click a row. To dismiss the list, say **“cancel”** or **“never mind”**, or click
**Cancel**. Saying a whole new command, such as **“open Work Mail”**, replaces the list. If what you say
is neither a number in the list nor a command, the list stays and shows what was heard, so you can tell
whether your answer was misheard. The list also goes
away after 30 seconds without an answer, when you switch to another app or start a different mode, and
when you change your places or actions; after that, a number means nothing. When more than five match,
KeyScribe asks you to say more of the name instead of listing them.

To get this question on purpose, give two places the same name under **Other names**: Settings explains
that saying it will ask you to choose. If your answer is consistently misheard — “two” arriving as
“tube”, say — add a replacement from `tube` to `two` under **Vocabulary ▸ Voice Commands**.

### A voice command keeps being misheard.

Some command-word mishearings work automatically: `which to Mail` and `witch to Mail` are understood
as “switch to Mail”. The word `to` can also arrive as `two` or `too` after `switch`, `which`, `witch`,
or `go`. An app's name heard as two words that sound like it, such as `go to find her` for Finder, still
finds the app when nothing else matches. These alternatives work in **Preview a command**, too, and leave the
original words in History.

When KeyScribe does not recognize a command, finds nothing by the name you said, or does not understand
an answer to “Which one?”, it briefly shows what it heard, such as **Heard “stitch to Mail”**. That is what
your speech model wrote, before any of your replacements, and a long phrase is shortened. Other
problems, such as an app that would not open, say what went wrong instead. The heard phrase is omitted when you were in a password field. When the command is saved to History, its entry has the complete
phrase.

For voice commands, open **Settings ▸ Vocabulary ▸ Voice Commands**. Words and
replacements there apply only to commands, and run before KeyScribe reads what you said:

- **A saved command's name or other names that come out wrong:** on a speech model your vocabulary can
  steer, the names of your saved commands already steer it while you give a command, and never during
  ordinary dictation. On other models they do not, so add the misheard form as one of the command's
  **Other names**, or add a replacement as below.
- **A name that sometimes comes out wrong:** add the app's real spelling, such as `Spotify`, to the
  dictionary. This is a best-effort spelling hint, not an explicit mapping from one word to another.
  Dictionary correction applies to app and place names and to the words you say after a command's name,
  never to the command words or the command's name itself. Its fuzzy correction excludes dictionary terms shorter than four characters.
- **A phrase that consistently comes out wrong:** add a replacement for the complete command. For
  example, if you say "switch to Mail" but your speech model hears "switch to male", use these fields:

  | Field | Value |
  |---|---|
  | Word or heard phrase | `switch to male` |
  | Use instead | `switch to Mail` |
  | Match heard phrase as a regular expression (under Pattern matching) | Off |

  Another example: if "open Zoom" is consistently heard as "open soon", replace `open soon` with
  `open Zoom`. A replacement can also fix other misheard command words: `stitch to Mail` → `switch to Mail`.
  Prefer the complete command over replacing a common word everywhere: mode replacements also apply to
  words passed to scripts and shortcuts.

- **A name that needs to work with several commands:** add an app under **Settings ▸ Modes ▸ Voice
  Commands ▸ Commands ▸ Add Command… ▸ Open an App…**, choose Mail, and enter `male` in **Other names**. "male",
  "switch to male", and "open male" then go to Mail, without rewriting other uses of the word. This is also useful
  for a preferred nickname, such as `email` for Mail.
- **Your own spoken shortcuts:** saving a command is simplest. A replacement for a whole phrase also
  becomes the command, so `code` → `open Visual Studio Code` lets you say just "code".

To check a phrase, open **Settings ▸ Modes ▸ Voice Commands** and type it into **Preview a command**: it shows what
the phrase is read as after your replacements and what it would do. The preview reads what you type; it
does not listen. It works without opening an app or running a script or shortcut.
For the example above, type `switch to male` and check that it resolves to Mail.

Your Global words and replacements apply to voice commands too, so a name you already taught
KeyScribe is heard the same way here. Keep command-only corrections scoped to **Voice Commands**: a
Global replacement for a common word such as `male` would also change ordinary dictation.

### Can a voice command run my own script?

Yes. In **Settings ▸ Modes ▸ Voice Commands ▸ Commands**, choose
**Add Command ▸ Run a Script**, give it a name to say, and pick the program. Arguments go one per line, and `{text}`
stands for whatever you say after the name: a script named "deploy" with the arguments `--env` and
`{text}` turns "run deploy staging" into `deploy --env staging`. A script runs only when what you say
starts with "run" and one of its names; "deploy staging" on its own runs nothing and tells you to say
"run deploy staging". "switch to" or "open" never runs a script. If a replacement only gives a fixed
phrase another name for a script, you can add that phrase as one of the script's **Other names** instead.
A script that controls another app may need Automation permission, and macOS may ask on KeyScribe's behalf
(see [Which permissions does KeyScribe need](#which-permissions-does-keyscribe-need-and-why)).
To check a script before relying on it, use **Run Once** under **Try it** in its editor. It runs the
program the way saying "run" and its name would, with sample words in place of what you say, and shows the result,
the script's output, and the PATH it ran with, which helps when a tool works in Terminal but not when spoken.
It really runs the script, so it can do anything the script does. Keep replacements that capture variable input, as in the recipe below. The spoken
name can differ from the file name: a script named "foo" can run `~/bin/bar.sh` when you say "run foo".

For example, save this as `~/bin/note` and run `chmod +x ~/bin/note` so it can run:

```sh
#!/bin/sh
printf '%s\n' "$1" >> "$HOME/notes.txt"
```

Then add a script named "note" with the program `~/bin/note` and one argument, `{text}`. Saying
"note buy milk" appends "buy milk" to `notes.txt`.

KeyScribe starts the script in the background. The script itself may open another app. KeyScribe waits a moment: if
the script fails by then, the error shows what it printed last. A script still running after that is
shown as started and left to finish. When History is on, its entry updates when it finishes. Later
failures also appear on screen unless you are dictating. It runs without a shell, with
the environment KeyScribe started with. Opened normally, its `PATH` holds only the system folders, so call
other tools by their full path or set `PATH` at the top of the script.
Use **Preview a command** to see the exact command a phrase would run, without running it.

The dictionary never changes a script or shortcut's name or the words you pass it. If a name keeps coming out
wrong, add the misheard form as another spoken name.

Every Add Script sheet warns that recognition mistakes can start an unintended script or pass it
different words. A script runs with your account's permissions; for actions that cannot be undone, use
a script that asks for confirmation.

### How can I put spoken input in the middle of a command?

Use a replacement in the **Voice Commands** vocabulary to turn your natural phrase into a saved
command plus its input. For example, **“go to project alpha manager”** can run your navigation script
with **“project alpha”** as its input, without saving a separate command for each project.

1. Under **Settings ▸ Modes ▸ Voice Commands ▸ Commands**, add a **Run a Script** command named
   **Manager**. Choose your existing navigation script and add `{text}` as one argument. Keep any
   other fixed arguments your script needs.
2. In that mode's **Vocabulary** row, choose **Edit Vocabulary…**. Add a replacement in the
   **Voice Commands** scope, rather than Global:

   | Field | Value |
   |---|---|
   | Word or heard phrase / Heard pattern | `(?i)^\s*go\s+to\s+(.+?)\s+manager[.!?]?\s*$` |
   | Use instead | `run manager $1` |
   | Match heard phrase as a regular expression (under Pattern matching) | On |

   `(.+?)` captures the words between “go to” and “manager”; `$1` puts them after the saved command's
   name. The pattern ignores capitalization and allows extra spaces and ending punctuation.
3. Back in Voice Commands, type **“go to project alpha manager”** into **Preview a command**.
   It should show **Read as “run manager project alpha”** and your script with **“project alpha”**
   passed as one argument. The preview does not run it.
4. Use your usual Voice Commands shortcut and say the phrase. No second shortcut or confirmation
   is added by this recipe.

**“Go to reviews manager”** passes `reviews`; **“go to alpha project manager”** passes `alpha project`.
Your script handles any fuzzy or out-of-order matching of those words. KeyScribe selects the saved
**Manager** action by name; it does not guess which script to run. This rule leaves **“go to Slack”**
alone because it does not end in “manager”. Scoping it to Voice Commands leaves ordinary dictation
unchanged.

The same recipe works with a saved Shortcut named **Manager**: set its **Input** to `{text}` instead
of adding a script argument. Use **Other names** for fixed alternative phrases; use a regex replacement
when part of the phrase supplies variable input.

### Can a voice command run a Shortcut?

Yes. Choose **Add Command ▸ Run a Shortcut…**, pick one of your shortcuts, and give it a name to say. To hand it
what you say after the name, set **Input** to `{text}`: a shortcut named "journal" with that input turns
"run journal buy milk" into the shortcut receiving "buy milk" as text. It runs in the background like a
script. A shortcut that asks you something, such as Ask for Input or Choose from Menu, waits for your
answer; KeyScribe shows it as started and records its final result when History is on. A shortcut may
also open another app.
If the picker is empty, create a shortcut in Shortcuts, then choose **Refresh List** from the picker.

Every Add Shortcut sheet warns that a misheard name can start the shortcut or give it different words,
and that its steps can send messages, change files, or send your words to online services.

### Can I edit text I've already written?

Yes — select the text, trigger an edit-in-place mode, and speak an instruction. KeyScribe rewrites
the selection in place.

### I pressed a mode's shortcut and nothing happened, or it cancelled straight away.

The mode is limited to certain apps or websites, and you pressed its shortcut somewhere it does not
apply. What you get depends on which kind of rule the mode uses:

- **Limited to apps.** The shortcut does nothing, and the key behaves normally in that app. KeyScribe
  releases a shortcut in apps where the mode it belongs to cannot run, so a mode scoped to one app no
  longer takes that key away from every other app.
- **Limited to a website or window title.** You hear the start sound and then the cancel sound.
  KeyScribe cannot tell which page or window you are on until dictation begins, so it has to start
  before it can rule the mode out. Nothing is kept, transcribed, or inserted.

Two ways to change it. To dictate plainly there instead, give Plain Dictation the same shortcut — a
shortcut only falls back to Plain Dictation where Plain Dictation also owns it. To silence a website
rule outside its browser, add the browser to the same rule; see
[Pair a website rule with its browser](docs/getting_started.md#pair-a-website-rule-with-its-browser).

### Can I start talking the moment I press the shortcut?

Yes. Speech is recorded from the moment the microphone is on, not from the start sound, and the speech models
handle the start sound playing over your first word. Waiting for the sound is still the most accurate. With a
modifier key on its own
as the shortcut, such as right Option or Fn, the microphone turns on as the key goes down, unless it is a
Bluetooth headset: opening a headset's microphone switches it to call mode, which would interrupt your audio
each time you used that key in another shortcut, so a headset starts when the press is confirmed instead. That is why the
microphone indicator in the menu bar flashes for a moment when you hold that key for another shortcut, such
as Option-click. Nothing from that moment is kept.

### Is there a limit on how long one dictation can be?

Yes — 15 minutes per dictation on most speech models. A model that loses accuracy on long recordings
stops sooner (as of October 2026, the Qwen3-ASR models). Thirty seconds before the limit, the
recording indicator gets an orange ring that runs down and the HUD counts down ("Stops in 0:30"). When
time runs out, KeyScribe stops listening and inserts everything you said, just as if you had released
the key. Start another dictation to keep going.

A long dictation is transcribed after you stop, so the wait grows with its length. On the Parakeet
models it stays at a few seconds even for 15 minutes; on Whisper Large v3 it can reach a
minute or more. If a mode uses `insertion = "type"`, a long dictation also takes a while to type out.

A dictation stopped by the limit is inserted **without** its AI rewrite, even in a mode that normally
uses one. It ends mid-thought, and a rewrite would treat the fragment as a finished piece. The HUD
tells you when this happens. A mode that normally presses Return after inserting does not press it, so
an unfinished message is never sent. In an edit-in-place mode, a dictation stopped by the limit leaves your
selected text unchanged.

### Can KeyScribe answer a question about text I select?

Yes. Add the **Ask About Selection** template in Settings > Modes, choose its AI service,
and give it a shortcut. Select text in any app, use the shortcut, and ask something like "summarize this" or
"what do I need to do?" The answer appears and is read aloud; your selected text is not changed. Only the
selected text and your request are sent to the service, after best-effort redaction. The answer stays on
screen for a few moments after it is read, longer for a long answer, with a button to copy it; hovering over
it keeps it open. Press Escape once to stop the voice and again to close the answer. The voice is set in the mode's **Answer** section and is the same one that reads
agent replies.

### Can I get answers and agent replies without hearing them?

Yes. Set **Voice** to **Off — text only**, either in an Ask mode's **Answer** section or under **Settings ▸ Modes ▸
Agent ▸ Replies**. It is one shared choice, so it applies to both. Answers and agent replies then appear on
screen with their text, a copy button and a close button, and close themselves after time to read them; hovering
keeps one open, and Escape closes it. Nothing is spoken and other audio is left alone. Agent replies and notices still arrive
one at a time, in order: the next appears when the current one closes, and they wait while you dictate.
Choosing Off — text only while something is being read stops the voice and leaves the text on screen. Choose a voice again to hear them; your
earlier voice is remembered.

### Which conversation does my instruction go to?

An instruction that starts with a conversation's name or number goes there, and only that instruction does.
Otherwise it goes to the conversation you were looking at when you started speaking; switching to another one
while you speak doesn't move it. If you switch before KeyScribe has confirmed which conversation was in front,
nothing is sent, so a switch can never redirect it. If no conversation can be identified in front, nothing is sent and the panel
says “No conversation focused. Open one, or name a conversation in your instruction.” If a herdr window is
showing another machine's panes, nothing is sent and the panel says why: KeyScribe sends only to conversations on
this Mac. If herdr doesn't confirm that the window in front shows this Mac's panes, nothing is sent and the panel
says so. If you moved to another
window after starting, it says “The window changed after the press.” instead. KeyScribe never picks
another conversation instead, and never remembers one for later. Saying “open” and a conversation's name brings
it forward and sends nothing; while it stays in front, instructions without a name go there.

### How do I connect an agent conversation?

In **Settings ▸ Modes ▸ Agent**, choose **Manage…** beside **Conversations**, find the conversation under **Not available**, and
choose **Connect…**, or choose **Connect…** beside that agent under **Connections**. KeyScribe finds the folder that conversation's agent loads its
configuration from (for Pi usually `~/.pi/agent`, for omp `~/.omp/agent`, for Claude Code `~/.claude`, or whatever
folder that agent was started with), and asks before installing there. Connecting a folder connects the conversations
open in it now and future ones that use it; other folders are left alone. No flag, wrapper, or edit to your
own configuration is needed. A conversation that is already open picks the connector up when you run
`/reload` in Pi or `/reload-plugins` in Claude Code, or restart it (omp has no reload command, so quit an open
omp conversation and reopen it with `omp --resume`, which keeps the conversation); its row says so until it connects. The Pi connector needs Pi 1.4.0 or later, and the omp
connector omp 18.22.2 or later, the oldest omp it has been checked against.

For **GitHub Copilot**, use GitHub Copilot CLI 1.0.129 or later. Installing turns on Copilot’s experimental
features if they’re off. Quit open conversations and reopen them with `copilot --resume`. Copilot asks whether
to launch the connector: **No** leaves the conversation **Not connected**; **any repository or folder** approves
it once for all folders. KeyScribe never approves it for you. Copilot’s extension support is experimental, so
an update can break the connector. Copilot inside an editor is not reached.

Copilot can keep several conversations in one terminal window. Use `/new` in Copilot to start another. Say a
conversation’s name to reach it even if it isn’t the one showing.

If a conversation is not listed, choose **Check Again** below that list. KeyScribe recognizes an agent by the
program or script it runs, so a wrapper script, a Nix-style wrapped binary, or another JavaScript runtime is
found too; an agent that hides what it runs can still connect once its folder has the connector.

### KeyScribe found the wrong `claude` or `pi`, or says it is not found

Opened from Finder, the Dock or as a login item, KeyScribe does not start with your terminal's `PATH`. So it
looks, in order, at a command you chose, the command a running conversation of that folder uses, the `PATH` your
login shell sets (with an agent connected, it reads this in the background after a quiet minute and waits
until you are not dictating; opening the Agent settings or a missing agent command can also prompt a read.
Anything your shell's startup files start is stopped with it), its own
`PATH`, and the usual install folders, including mise and asdf shims. From your shell it reads only `PATH` and
the variables that point an agent at its folder, such as `CLAUDE_CONFIG_DIR`. The command it picks must answer `--version`; if it
does not, the folder reads as **not working** and says why.

When a command is not found, expand the folder under **Connections**: **Where KeyScribe looked** lists every
place it checked. Choose **Choose…** to pick the command yourself; KeyScribe remembers it for that folder, and
**Find … Automatically** in the folder's **⋯** menu goes back to searching. **Copy Details** in the same menu
copies what KeyScribe searched, what your login shell reported for those settings, and the agent processes
it saw (their paths and names only), to paste into a bug report.

KeyScribe never looks at files in Documents, Desktop, Downloads, Pictures, Movies, Music, iCloud Drive, cloud
storage folders or other volumes when it checks running processes, so checking never raises a permission prompt.
An agent started from a script kept in one of those places is therefore not recognized from its process; Copy
Details marks such paths "not looked at". Its conversations still connect once its configuration folder has the
connector.

### I run an agent with more than one configuration folder. How do I connect them all?

Expand that agent under **Connections**. Its **Configuration folders** list shows the default folder, every
folder its connector is installed in, and every folder an open conversation uses. If one is missing, choose
**Add Folder…** and pick it; KeyScribe asks before installing there. Each folder is connected and removed on its
own, and in **Manage…** each conversation shows which folder it uses. A folder set with `CLAUDE_CONFIG_DIR` or
`PI_CODING_AGENT_DIR` in your shell's startup files is listed too. An omp conversation started with `--profile`
uses that profile's own folder, which KeyScribe learns only once the conversation connects, so add that folder
yourself the first time. If Pi and omp read the same folder, each agent's connector works only in that agent. For bb, KeyScribe lists every copy of bb it
finds on your Mac, by the name of its app, including one whose data folder your shell names with `BB_DATA_DIR`;
each is connected on its own. Open a copy of bb once if it is missing, or choose **Add Folder…** and pick its data
folder. If you dictate to a copy of bb that isn't connected, KeyScribe names that copy and tells you whether its
plugin is missing or not connected, so you know which row to fix. When the copy is connected but nothing can be
sent yet, KeyScribe says what is still missing and what to do about it.
For Codex, each Codex home is listed: `~/.codex`, and a folder `CODEX_HOME` names in your shell's startup
files; choose **Add Folder…** for another. For Ultimate, its user folder `~/.ultimate` is listed; choose **Add Folder…** if you run Ultimate with
another one. For Pi Roam, `~/.config/pi` is listed, which every Pi on your Mac reads; choose **Add Folder…** for one you
run in a folder of its own with `--dir`.

### How do I choose which conversation hears me?

In the Agent mode, bring the conversation forward and speak, or say **“tell”** and the conversation's name
with your instruction, such as “tell docs run the tests”. A name sends only that instruction there; the next
one without a name goes to whichever conversation is in front then. **“Open docs”** brings its terminal
forward and sends nothing. While recording, conversations are numbered, so “tell conversation two …” and
“open conversation two” work too, and “session” means the same as “conversation”. A name said on its own sends
nothing and the panel asks for the instruction to go with it. If a message can't be delivered (an unknown or ambiguous name, a conversation that
isn't connected), nothing is sent and your words are kept: **Paste Last Dictation** pastes them.
To drop a message you've started, pause and end it with **“cancel”** or **“never mind”** as its own
sentence: nothing is sent, and Paste Last Dictation still has your words. Said on its own, “cancel” is
sent like any other message.

### What happens if I talk to an agent while it's working?

Most agents read it while they work, the same as anything you type there, wherever the conversation is. When a
Claude Code conversation is in front of you, KeyScribe puts your message in its prompt box and presses Return for
you, only while the box holds just your message and no dialog of the agent's is open. Anywhere else, KeyScribe
says the message is queued and sends it as your next message once Claude Code finishes, since Claude Code takes
a message from KeyScribe only between turns. Several queued messages go one at a time, each once the agent finishes
with the one before, in the order you said them. If you press Esc to stop the agent, or send that conversation a
message yourself before it finishes, KeyScribe doesn't send the queued message, since it may no longer fit, and
tells you why: “its last turn was stopped” or “you sent it a message since”. An agent whose connector is out of
date gets the message when it finishes.
A conversation waiting on you, for an approval or an answer, holds the message until you respond.

### Can I type part of a message and say the rest?

Yes, in the conversation in front of you. When its prompt box already has text, KeyScribe adds what you say
after it and sends the whole message, as if you had pressed Return, in Claude Code, Pi, bb and Ultimate; the receipt says
your typed text went with it. In Claude Code, if the box changed or the conversation left the front before
KeyScribe could press Return, the joined message stays in the box for you to send. A conversation that is not in
front of you never gets text you left in its box sent along. In Claude Code, Pi and omp, KeyScribe says its prompt
box already has text and sends nothing. In Ultimate, bb and Codex, whose box KeyScribe cannot see from behind, it
sends what you said on its own and leaves your text where it was. In OpenCode, it does that even when the conversation
is in front. GitHub Copilot CLI also sends only what you say, without reading or changing the draft in its box.
Nothing is joined when your message or the typed text starts with `/` or `!`.

### Can “open” select a conversation in kitty or WezTerm?

WezTerm works with no setup. “Open docs” switches to the pane docs runs in, but WezTerm cannot raise
another of its own windows, so when that pane is in a window behind the front one, KeyScribe brings WezTerm
forward and says it couldn't find the pane. A conversation running under WezTerm's own multiplexer server
(`wezterm connect`, or a domain set up in your WezTerm configuration) is not selected; KeyScribe says nothing
could be brought forward.

kitty lets other programs select its windows only when you turn on its remote control, which is off by
default. Until then, “open” only brings kitty forward and asks you to select the conversation yourself. To
turn it on, add these two lines to `~/.config/kitty/kitty.conf`, then quit and reopen kitty:

```
allow_remote_control socket-only
listen_on unix:/tmp/kitty
```

kitty then listens on a socket only your user account can open, and any program running as you can control
kitty through it, not just KeyScribe. KeyScribe never changes kitty's settings itself.

### Can “open” select a conversation in Rex?

Yes. “Open docs” focuses the block docs runs in and has Rex show that block's session. The first time you open a
conversation in Rex, macOS asks whether KeyScribe may control Rex (Automation); without that, KeyScribe
brings Rex forward and asks you to allow it, and it can't tell whether a Rex conversation is in front. Rex's Remote Control setting is not needed. KeyScribe never
changes Rex's settings and never starts the Rex server, so when the Rex app isn't open, “open” can't bring
the conversation forward.

KeyScribe finds the block from inside the agent, through its connector, because macOS doesn't show a Rex
block's environment to other programs. An agent without the connector only brings Rex forward. A conversation
that was already open when KeyScribe added Rex support does the same until you run `/reload-plugins` in
Claude Code or `/reload` in Pi, or restart it.

### Can I talk to agents running in bb?

Yes. In **Settings ▸ Modes ▸ Agent**, choose **Connect…** beside **bb** under **Connections** to install the plugin. KeyScribe then lists bb's
threads and sends what you say to them through bb's own `bb` command, whichever agent the thread runs, with
any image you pasted attached. It runs nothing of bb's until you connect bb this way, and nothing while neither bb nor its server is
running; if bb's server keeps running after you quit bb, dictation still reaches its threads. Your words reach a turn that is already running the way typing in bb would; bb keeps them in its own queue while
the thread waits on your approval, and sends them once you answer. “Open docs”
asks bb's open windows to show the thread and brings bb forward. If bb isn't installed, no copy of it is open, or
a copy couldn't list its threads, Settings says so under the plugin.

KeyScribe checks bb for new threads when you start recording with an agent mode available and while
Settings is open, and otherwise only every few minutes, so a thread you just started may need one more press
before you can say its name. A bb thread is named by the title bb shows for it, unless you give it a
KeyScribe name; then the title still works after “open”, “go to”, “tell” or “ask”. A thread bb hasn't titled
yet shows its first message instead; that works only said in full after one of those words, so “Ask what time
is it, what time it is in London” reaches the thread whose first message was “what time is it?”.

When you rename a bb thread in KeyScribe, by voice or in Settings, KeyScribe also sets that name as its bb
title, so bb's sidebar shows what to call it. Names KeyScribe picked on its own are never written to bb. A name
you give stays fixed even if bb later changes the thread's title. Under any thread whose bb title says
something else, bb's sidebar shows the name to say, while KeyScribe is running: installing the plugin turns on bb's thread row details
(**Organize ▸ Rows ▸ Metadata**, which bb still calls experimental), unless they were already on. If you turn
them off, KeyScribe leaves them off. When you uninstall the plugin, KeyScribe offers to turn them back off,
but only if it was the one that turned them on.

A Claude Code thread in bb whose connector is installed is listed once, as the bb thread, keeping the name,
and Disconnect you gave it before. When the connector is up to date, the reply to what you dictate there is read aloud as it is for a terminal, and so is
work you ask it to have KeyScribe read aloud.

Installing asks once, then installs a small KeyScribe plugin in bb with bb's own `bb plugin` command, so the
reply to what you dictate to any bb thread is read aloud, whichever agent the thread runs, and you hear what a
thread asks when it stops for your approval or an answer. You can also ask the agent in any bb thread to have
KeyScribe read its reply aloud, as in a terminal; a thread whose agent was already running when the plugin was
installed or updated gets that once bb starts its agent again. KeyScribe keeps the
plugin up to date on its own, and shows whether bb has it running, with a Repair button if bb reports it
failing. If bb loses the plugin, for example after you remove it in bb, dictation still reaches bb's threads,
but replies aren't read aloud until you choose Reinstall. Uninstalling it in KeyScribe removes it from bb and
disconnects bb: KeyScribe no longer lists bb's threads or sends to them. While KeyScribe isn't running the plugin waits quietly and picks up
as soon as KeyScribe starts. Where a thread's agent has its own connector too, the plugin speaks for that
thread. While bb is the app in front, dictation without a name goes to
the thread its window shows, the
focused pane of a split included, as it does for the terminal tab in front. On bb's new-thread page, dictation
without a name starts a new thread: KeyScribe sends what you said from that page's message box, after anything you
typed there, as if you had pressed Return, so the thread gets the project, agent and settings you picked on the
page, and its reply is read aloud like any other. This works for your very first thread too. If you leave the
page before it is sent, nothing is sent.

KeyScribe turns off bb's usage reporting for the commands it runs.

### Can I talk to agents running in Codex?

Yes. In **Settings ▸ Modes ▸ Agent**, choose **Connect…** beside **Codex** under **Connections** to install the
plugin. Each Codex home is connected on its own: `~/.codex`, or the folder `CODEX_HOME` names. KeyScribe uses the
Codex command line tool it finds on your Mac, for example one installed with Homebrew, never the copy inside the
ChatGPT app.

Installing asks once, then installs a small KeyScribe plugin with Codex's own `codex plugin` commands. It also adds
the `thread-id` item to Codex's terminal title (`[tui] terminal_title` in that home's `config.toml`), so KeyScribe can
tell which conversation a terminal shows; Settings says so before installing. Codex runs the plugin's hooks only
after you trust them: in Codex, type `/hooks` and trust the KeyScribe hooks. Settings says when they still need it.
If you remove the title item yourself, Settings says the plugin needs repair and **Update** puts it back; KeyScribe
never adds it back on its own. Uninstalling removes the plugin from Codex and only the title item KeyScribe added;
the rest of your `config.toml`, and other tools' hooks, stay as they were.

KeyScribe lists the conversations Codex's app server holds, the one Codex conversations started the usual way in a
terminal share. It never starts or stops that server: when it isn't running, Settings says so rather than showing no
conversations. A Codex started with `--no-daemon`, or one whose app server can't start, runs without it and is not
listed; to reach it, run `codex app-server --listen unix://` and start Codex with `codex --remote unix://`. A Codex
started with other settings flags that keep it off the app server, and conversations in the ChatGPT app, are not
listed. A conversation is named by its Codex title, unless you give it a KeyScribe name;
renaming it in KeyScribe also sets its name in Codex.

What you dictate to an idle conversation starts its next turn, and what you dictate while it is working joins the
turn that is running, the way Codex takes a message you type mid-turn; any image you pasted goes with it. While a
conversation waits on your approval or an answer, or you have just typed a prompt there, KeyScribe holds your message
and sends it once the approval is answered or the turn ends, the same way it holds a message for Claude Code and Pi.
If you stop the turn or type a prompt yourself before it is sent, KeyScribe keeps your message for you to review
rather than sending it, and if the conversation closes it is not sent; either way KeyScribe tells you. KeyScribe never
answers an approval or a question for you.

The reply to what you dictate is read aloud, and you hear what a conversation asks when it stops for your approval
or an answer. To hear the reply to something you typed, ask the agent to have KeyScribe tell you when it's done;
naming KeyScribe works best, since "tell me out loud" alone may make the agent reach for something else. While the
terminal showing a Codex conversation is in front, dictation without a name goes to that conversation, and “open”
brings a Codex conversation's terminal forward, in the same terminals and multiplexers it works in for other
agents. Both find the conversation's terminal from the thread id the `thread-id` item puts in its title, so a pane
whose title shows something else (for example a zellij pane started as `zellij run -- codex`) is not found.

### Can I talk to Pi Roam?

Yes. In **Settings ▸ Modes ▸ Agent**, choose **Connect…** beside **Pi Roam** under **Connections**. KeyScribe puts a small
plugin into Pi Roam's plugin folder and has every running Pi load it at once; nothing restarts. As with **Apply** on Pi
Roam's Plugins page, plugin changes still waiting there load too. **Pi Roam** also covers Ultimate for Pi Roam, the
version of Ultimate that runs inside it; the older Ultimate app has a row of its own, and both can be connected on one Mac.

Conversations are called by the names in Pi Roam's sidebar, so “tell garden plan …” reaches Garden plan. When
several share a name, such as the `@ultimate` each project has in Ultimate for Pi Roam, put the project first: “tell app
ultimate …”. Say a long name in full, or give the conversation a shorter one in KeyScribe or in Pi Roam. A name you give
in KeyScribe, by voice or in Settings, also becomes its name in Pi Roam. Subagents are not listed.
You can't dictate to threads (side chats) in Ultimate for Pi Roam yet: with the cursor in a thread's box, a dictation
without a name is not sent.

What you dictate arrives as your own message, and joins a running turn the way typing there does. Without a name, it
goes to the conversation whose message box takes your typing in the Pi Roam page in front. If that box already has text, what
you say is sent on its own and your text stays. When the page can't take it, such as when a dialog covers the box, or you
are typing in a question's answer, a subagent's box or the box for a new conversation, nothing is sent and the panel says
why. A picture you paste with “insert clipboard contents” is attached to the message. KeyScribe can tell which conversation is in front in Chrome, other Chromium browsers
and Safari, when you open Pi Roam at its address on this Mac; anywhere else, name the conversation.

“Open garden plan” and “go to garden plan” turn the Pi Roam page you used last to that conversation and bring its window
forward. With no such page open, KeyScribe opens the conversation in your default browser.

You hear the reply when the turn ends, and what a conversation asks when it stops with a question or for your approval.
What you dictate while that turn still runs waits until you answer or the turn ends. After that it is sent, as typing
there would be, so Ultimate may take it that you wrote instead of answering and close the question. You answer questions
and approvals in Pi Roam, not by voice.
Uninstalling removes only KeyScribe's plugin.

### Can I talk to Ultimate?

For Ultimate for Pi Roam, connect [Pi Roam](#can-i-talk-to-pi-roam). The rest of this answer is about the older Ultimate
app, which you start with `npx ultimate@1`. In **Settings ▸ Modes ▸ Agent**, choose **Connect…** beside
**Ultimate** under **Connections** to install the extension. KeyScribe writes a small extension into Ultimate's user
folder (`~/.ultimate`), and Ultimate loads it at once into every project it runs on your Mac; nothing restarts. If you
turn it off in Ultimate's Extensions panel, Settings says so. If Ultimate is running but the extension isn't answering,
Settings says the extension isn't working, and a dictation to an Ultimate page that isn't reporting says so instead of
sending. If the page is in front but doesn't have focus, the dictation waits a few seconds and asks you to click in its
message box, then sends once the page has focus; if it never does, the dictation says to click in the message box or
say the conversation's name.

KeyScribe lists the Ultimate conversations you can see, in every project whose Ultimate is running: the open
conversations Ultimate's sidebar lists (@ultimate and your other standing agents, branches, conversations you start,
side chats), and any other conversation an Ultimate page shows a message box for, such as a subagent you opened.
Concluded conversations, and subagents you are not looking at, are not listed and are not names, so their names never get in the way. The
project root and the lander are not listed, since you don't talk to them. A standing agent is named by its handle, so
“tell ultimate …” reaches @ultimate; with Ultimate running in two projects, each is called by its project too, such
as “app ultimate” and “web ultimate”. A subagent on screen is named by the name the sidebar shows for it. A branch is named by a
title you gave it in Ultimate, or a KeyScribe name; the titles Ultimate writes on its own are not names, but after
“tell”, “ask” or “check on”, the title the sidebar shows works too. Every conversation is also called “ultimate” and
the number Ultimate shows for it, so “tell ultimate 61 …” or “tell ultimate conversation 61 …” reaches #61, even after
you give it a title, and a number can be said in full or in groups: “two hundred fifty” and “two fifty” both reach
#250. Every number right after “ultimate” is read as a conversation number, with or without a comma after it: while
#61 is open, “tell ultimate 61 tests are failing” goes to #61, and while no #68 is open, “tell ultimate 68, reply
ready” and “tell ultimate 68 reply ready” both send nothing and say so. So does “tell ultimate two things are
broken” while no #2 is open. To start a message to @ultimate with a number, put a word or a comma first: “tell
ultimate there are 2 things broken” or “tell ultimate, 2 things are broken”. With Ultimate open in two projects,
put the project first, as in “tell web ultimate 61 …”; without it, KeyScribe asks which one you meant.

When you rename a branch in KeyScribe, by voice or in Settings, KeyScribe also sets that name as its Ultimate title.
A standing agent keeps its handle in Ultimate, so a new name for it works only in KeyScribe. While KeyScribe is
running, the line under Ultimate's message box shows the name to say for the conversation on screen.

What you dictate is sent as your own message, with any image you pasted. A conversation that is working takes it
into the running turn, the way typing there does. While an Ultimate page is the window in front, dictation without
a name goes to the conversation whose message box takes your typing, which is the side chat when one covers the
main message box (or opens a new side chat when you switched `@ultimate`'s box to side-chat mode with Tab). If its message box already has text, what you say is added after it and both are sent together.
When the page can't take it, such as when a dialog covers the message box, the page shows the lander or the Inbox,
or you are typing in another box such as a question card's note, nothing is sent and the panel says why. KeyScribe tells which page is in front from the address the browser reports for its
window, which Chrome, other Chromium browsers and Safari do and Firefox does not; in Firefox, name the conversation.
A page opened by a browser that automation drives, such as an agent checking its own work in a headless browser, never
takes over from the page on your screen, so dictation and the decision to read a reply aloud follow the page you see.
For the same reason, a visible browser window that an automation tool launched never counts as the page in front;
name the conversation when you dictate there. When a conversation asks you a question, you hear it, and what you dictate to that
conversation waits until you answer the question in Ultimate. “Open” switches Ultimate's open pages to the
conversation and brings forward the window KeyScribe last saw it in.

The reply to what you dictate is read aloud when the turn ends. You can also ask an agent to have KeyScribe read its
reply aloud, or use **Read this reply aloud when done** in Ultimate's command palette. Uninstalling removes only the
extension's folder; Ultimate, its projects and its settings stay as they were. Ultimate's own voice input, read-aloud
and narrator are separate from KeyScribe and can speak too; turn them off in Ultimate if you hear replies twice.

### Can I talk to agents running in OpenCode?

Yes, with OpenCode 2 or later. In **Settings ▸ Modes ▸ Agent ▸ Connections**, expand **OpenCode** and turn on
**Reach conversations in OpenCode**. This installs nothing and doesn't change your OpenCode settings. Start
OpenCode in a terminal as usual; a copy in standalone mode or connected to a separate server isn't listed.

KeyScribe lists conversations shown in OpenCode terminals, conversations working or waiting on you, and ones you
recently dictated to. To use a title OpenCode made for you, say the full title after “tell”, “ask” or “open”. If you
set the title while connected, you can use it as the conversation's name. Renaming in KeyScribe also sets the title
in OpenCode.

Dictation starts work in an idle conversation or joins the turn already running. If you paste an image into the
message, it goes with it. While a conversation waits for approval or an answer, OpenCode holds the message and
adds it to the turn when you respond. KeyScribe never answers for you.

With **Read Agent Replies Aloud** on, KeyScribe can read the reply to what you dictated and tell you when the
conversation needs an approval or answer. It doesn't read replies to messages you typed in OpenCode. Dictation
without a name goes to the conversation shown in the front terminal, and “open” can bring a terminal showing a
named conversation forward. For either, **Terminal ▸ Window title** must be on in OpenCode. KeyScribe can't tell
which conversation is shown if it shares its title with another one, or find one in a background tab.

### How do I rename a conversation?

In the Agent mode, switch to the conversation, then say **“rename this conversation to”** and the new
name, such as “rename this conversation to auth refactor”, as the whole dictation (“session” works in place of
“conversation”, and “rename conversation to auth refactor” works too). Only the conversation you are
talking to is renamed; the panel shows the new name, and you say that name from then on. The name can be up
to four words and 64 characters, and it can't be one another open conversation already has;
a closed conversation's name is free to use. Say the name on its own: if anything
follows it, nothing is renamed or sent, and the panel says why. You can also choose **Manage…** beside
**Conversations** in **Settings ▸ Modes ▸ Agent**, then **Rename…** from a conversation's **⋯** menu. Renaming changes the name you say to KeyScribe,
and where the app lets KeyScribe set its title, the app's title follows; otherwise the agent's own title stays as it
was. A conversation you disconnected can be renamed too, but only the name
you say changes; the panel says so. **Use Default Name** in the same sheet goes back
to the name KeyScribe would choose on its own; the name you gave it still reaches it.

Renaming a connected GitHub Copilot CLI conversation in KeyScribe also sets its name in Copilot. A name you set
with Copilot’s `/rename` is used in KeyScribe when there’s no KeyScribe name overriding it.

If it runs in herdr, a conversation is called by the name herdr shows on its pane, else the name you gave
the agent in herdr (`herdr agent rename`, or the name you started it with). Otherwise a conversation you
named in the agent itself (`/rename` in Claude Code, omp and Copilot, `/name` in Pi) is called by that name; otherwise by
its herdr tab, else its workspace, else its project folder. The other names you gave it still work: if
herdr shows “marvin” on an agent you named “cos”, both “ask marvin …” and “ask cos …” reach it. The
Rename sheet lists them. The same goes for names you give in tmux (a renamed window, a named session, if
tmux shows its status line), Zellij (a renamed tab), Ghostty (a terminal or tab name you set) and
iTerm (a tab title you set); KeyScribe reads Ghostty and iTerm only if you already let it control them; to allow it, say “open” and a
conversation's name there once, and KeyScribe asks. A title the agent made up is shown under the name and never
becomes something you have to say. After “tell” or “ask” you can say part of a name, and a word in the
singular or the plural matches either: “ask review manager …” reaches a pane named `reviews_manager_queue`.
When one workspace holds more than one conversation, each is called by
the workspace name and its agent, such as “cos claude” and “cos pi”, and saying just “cos” asks which one
you meant. When two conversations in different workspaces show the same name, such as two panes titled
“marvin” in workspaces “cos” and “web”, each is called by its workspace and that name, “cos marvin” and
“web marvin”. A conversation keeps its longer name after the other one closes, so what you learned to say
keeps working, and when a conversation's name changes, its previous name still reaches it while no other
conversation answers to that name (if a workspace it had to itself now holds another conversation too, saying
the workspace name asks which one), including after KeyScribe restarts or updates. When you rename a conversation whose
name had changed on its own (say a tmux session name replaced its folder name), both of the names it answered
to before still reach it. Name the panes in herdr to give each its own name. A new conversation started in a named pane
gets that pane's name once the old one has closed. If you say a conversation's herdr tab or workspace name
after “tell”, “ask” or “open” and that is not its name, nothing is sent: KeyScribe tells you the name to
say instead. Renaming a pane or workspace takes effect within a few
seconds; the first time you name a Ghostty or iTerm tab, it can take about ten. If you say the new name while KeyScribe is still reading it, it waits a moment. The first time
KeyScribe reads where a conversation runs, a message that doesn't start with a name it knows waits for that
read, and if it doesn't finish, the message is not sent and KeyScribe asks you to say it again. If reading
fails, the conversation keeps the names it had, messages still go through, and Settings shows since when
reading has failed.

### How do I check what a conversation needs without sending anything?

In the Agent mode, say **“check on docs”** as the whole dictation, or **“check on this
conversation”** for the one you are talking to. KeyScribe answers from what the agent reports and sends
nothing: the question it is asking when it is short, else a description (with an AI service chosen under
**Replies**), else that it is waiting for approval or an answer, with “open docs” to bring it forward.
When nothing is pending, it tells you whether the agent is working or idle. Every answer starts with
**Status** and says **Nothing sent.** **“Check on all conversations”** (or **“who needs me?”**) names
every conversation waiting for you. The answer is shown, and given like a reply when Read Agent Replies Aloud is on.

Any question you say, such as “what are you waiting for?” or “do you need anything from me?”, is a message
to the conversation you are talking to, like the rest of your dictation. “Tell docs check on the build”
sends those words to docs. If “check on” is followed by a name KeyScribe doesn't know, nothing is sent and
your words are kept for Paste Last Dictation; a conversation named with an everyday word, such as “tests”,
makes “check on tests” a status check, so start with “tell” to send it instead.

### How do I stop one conversation from receiving what I say?

Choose **Disconnect** on its row. It stops receiving dictation and spoken replies at once and stays
disconnected when you reopen or resume it; a new conversation connects normally. Work the agent already
accepted may finish. **Disconnected conversations** lists it with **Reconnect**, which takes effect without a
reload. Your disconnections are saved with your conversation names; if that file cannot be read, no
conversation connects until it can, and Settings says so.

### How do I remove a connector?

Expand the agent under **Connections**, open the **⋯** menu beside that folder, and choose **Uninstall Connector…**. Conversations using it disconnect at once, and
new ones do not connect; an instruction a conversation already received may still finish. Each open
conversation unloads the connector the next time you run `/reload` (Pi) or `/reload-plugins` (Claude Code)
in it, or quit and reopen it (use `omp --resume` in omp or `copilot --resume` in GitHub Copilot CLI). Other
folders stay connected, and your settings, history, conversation names and disconnections are kept. The folder itself and its conversations are never deleted. If the uninstall cannot finish, the folder's row says what went wrong and offers **Finish
Uninstalling**.

If KeyScribe turned on Copilot’s experimental features, **Uninstall and Turn Off Experimental Features** tries
once to turn them off before removing the connector. Plain **Uninstall** leaves the setting alone. Other Copilot
extensions need it too. To check `experimental`, run `copilot config --list --json`; to turn it off yourself, run
`copilot config experimental off`. Run them with `COPILOT_HOME` set to the folder you mean.
Copilot keeps any approval you saved by connector name, even after uninstalling. Reinstalling it, or putting
different files under that name, doesn’t ask you again if that approval still applies.

If KeyScribe cannot find the agent's command, or you already deleted KeyScribe, Settings shows the exact
terminal commands for that folder and the copy of the app you are using. For example, with the released app
and the default configuration folders:

```sh
claude plugin uninstall keyscribe@keyscribe-local --scope user
claude plugin marketplace remove keyscribe-local
rm -r ~/.pi/agent/extensions/keyscribe
```

For a Claude Code folder other than `~/.claude`, run the `claude` commands with `CLAUDE_CONFIG_DIR` set to
that folder; for `~/.claude` itself, make sure it is not set (`env -u CLAUDE_CONFIG_DIR claude …`). Removing the marketplace also removes its plugin, so a "not found" answer means that part is
already gone. Then reload or restart each open conversation.

### Does KeyScribe keep the connector up to date?

Yes, in each folder you connected. When KeyScribe starts after an update, it updates the connector there, and
never in a folder you did not connect or where you turned the connector off in the agent. In bb, Ultimate
and Pi Roam, the new version loads by itself. Open conversations in Claude Code, Pi, omp and GitHub Copilot CLI
keep the version they loaded, which keeps working, until you reload or reopen them; their row says so, and
in Claude Code, Pi and omp so does the name KeyScribe shows on the agent's status line, for example “docs” · Update: /reload-plugins.

### Can KeyScribe read an agent's reply aloud?

Yes. In **Settings ▸ Modes ▸ Agent ▸ Replies**, turn on **Read Agent Replies Aloud**. For messages
you dictate, KeyScribe reads short replies and can summarize longer ones. It also tells you when a
conversation you spoke to is waiting for your approval or an answer: KeyScribe says its name and "Waiting for
approval." or "Waiting for an answer."; if its connector goes away before it finishes, you hear
"Disconnected before it finished." These notices need no AI service, and one that is
no longer true by the time it would play is dropped. Claude Code reports approvals and questions; omp reports
its tool approvals, plan reviews and the questions its model asks, but not a dialog another omp extension opens. Pi, omp and bb report
that a prompt is open and what kind it is, and with an AI service chosen, what is known about it is sent to that service,
after best-effort redaction, to say what it asks: the prompt's kind and title, the tool call it seems to be
about (such as the command to approve, or a question and its options), and for Pi and omp the agent's last words before it
asked. For Pi and omp, which tool call a prompt is about is a best guess; bb names it exactly. Codex and OpenCode can
report what an approval is for or the question's text; OpenCode can also include what the agent said before it asked.
For GitHub Copilot CLI, KeyScribe reads replies to dictation and tells you when Copilot asks for approval or an
answer. It never answers a prompt for you. Copilot doesn’t have a KeyScribe command for reading a reply to a
message you typed.

Without a service you hear "Waiting for approval." or "Waiting for an answer." when the prompt's kind says which,
and "Waiting for you." otherwise. For summaries, also choose one of your saved AI services. When a conversation
you spoke to finishes, KeyScribe says the conversation's
name and a short summary of the agent's final reply: a longer reply goes to that service, after its
best-effort redaction, to be summarized; a reply of a few words is read as it is without any service. When the reply
came right after what you dictated and you have since moved on (a couple of minutes have passed, you dictated to
another conversation, or other replies are waiting), your words go with it, so the summary opens with a few words
naming what you asked. A reply that comes while you are still on that request is summarized on its own.
When it came after a message someone else sent the agent, the name is followed by who, such as "api, answering
another agent:" or "api, after a background task:", so a reply you never asked for is never mistaken for an answer to
you. When KeyScribe can't tell which message the reply answers, it names neither. With Pi, omp and Ultimate, once the agent
has answered you, a message that reaches it from anywhere else starts a new exchange: your answer is read right
away, and the reply to that message is not read as yours. History shows, beside each reply it keeps, what the reply
answered when KeyScribe knows: your dictation, another agent, a background task, a scheduled prompt, or a message
from someone else. With
**Summary service** set to **None**, a longer reply is announced as "Replied. Open the conversation for the result." and
nothing is sent. A reply you asked to hear that has no written text is announced as "Finished without a
written reply. Open the conversation for the result." A turn that ends with an error is announced as "Ended with an error."; one you interrupt
yourself is not announced. If the
summary can't be made, you hear "No summary of the long reply. Open the conversation for the result." rather than a
guess, and History says why. The instruction alone sets a summary's length; only a runaway one, far longer than any
instruction asks for, is cut short, and History keeps everything the service returned. Several missing summaries
waiting at once are read as one notice that names each conversation, except replies you asked to hear, which are each read on their own. For a natural voice, choose
**Download** beside **Voice**: it is a one-time download that runs on your Mac, and you can pick the speaker.
Its speakers are English only. Until it is downloaded the macOS voice reads summaries, and **Preview Voice**
lets you hear it first. The natural voice follows **Keep speech recognition ready** in Speech Models: Fastest keeps it
in memory, Balanced frees it after the same idle time, and Frugal frees it after each reply or preview, so the next
reply takes a moment longer to start. The instruction the service gets is under **Customize replies**, with **Reset to
Default** to get the original back.

While a summary plays, a small panel shows which conversation it is from, and the chevron beside the name adds
the text being read; it remembers that choice. When KeyScribe knows how to open that conversation, its name has a small
arrow: click the name to open it while it keeps reading, the same as saying "open" and its name. If only the app
can be brought forward, the panel says so. Click its stop button or press Esc
to stop it and drop any summaries still waiting; summaries stay on for the next result. While a summary is
audible, Esc goes to KeyScribe instead of the app you're in, and reaches your app again the moment it stops. If
another app already holds Esc, the panel says only "Speaking" and the stop button is the way to stop it.
Starting a dictation also stops it, and waiting summaries play once the dictation's own panel has gone.
Both only stop the speech: the agent keeps working. The
**Read Agent Replies Aloud** item in the menu bar menu turns the feature off and on. Only instructions you dictated, and
work you asked the agent to have KeyScribe read aloud (below), are spoken about. To hear the last one again, say **"repeat that"** or **"say that
again"** as the whole dictation, with either the Agent or the Voice Commands shortcut; with the Agent
shortcut, a longer dictation that starts that way is sent to the agent as usual. To hear the whole reply rather than its
summary, say **"read the whole reply"** the same way. To know a long turn is still going, turn on **Say when a long turn
is still working**: a turn your dictation started that runs past a minute gets a short "Still working." notice naming the
conversation, and another every five minutes, unless that conversation is in front of you. A conversation that is in front of you when it finishes is
skipped, since you can already see its reply, unless you asked for that reply to be read aloud. If KeyScribe can't tell what is in front, for example because
your terminal hasn't been given Automation access for voice commands yet, the summary still plays.
If a reply sounded wrong, choose **Last Reply in History…** in the menu bar menu. **Play** replays what you heard:
the natural voice's original audio while KeyScribe still holds it, otherwise the macOS voice reads the reply.
**Playback details** holds the rest: which voice read it and why, **Read with macOS Voice**, and **Save Generated
Audio…**, which saves the generated audio and a report about it into a folder you choose, for a bug report. If the
macOS voice read the reply because the natural voice's audio was rejected, **Play Generated Audio** there plays that
rejected take. Generated audio is kept in memory for at most an hour while KeyScribe is running, only for replies
History saved.
To keep a reply that sounded wrong, choose **Sounded Wrong** beside Play, or say **"that sounded wrong"** right after
hearing it. KeyScribe then keeps that reply's audio, text and a report with its History entry, until you delete the
entry or History's retention removes it. If the audio was already gone (after an hour, or after quitting), only the text and report are kept. **Check Audio** in Playback details runs your speech model on the generated audio, on your Mac, and says how much of
the reply it heard; a reply whose audio did not say its words is marked in History. It runs only when you choose it,
and not while you are dictating. **Render Again** in Playback details makes the reply's audio again and keeps it beside the original, so you can
compare them; **Check** beside a render checks that audio the same way.
With History on, what was read aloud (the summary, or a short reply as it was read) and what the service returned
are saved with the History entry, like a dictation; generated audio is saved only when you choose
**Sounded Wrong**, which keeps the reply's audio, or **Render Again**, which keeps each new render. Deleting the entry
or History's retention removes them all.
A local service such as oMLX keeps the reply on your Mac.

### Can I type to the agent and still hear when it's done?

Yes, with **Read Agent Replies Aloud** on. Ask the agent in your own words, for example "fix the tests, and have
KeyScribe tell me when you're done", or "read your reply aloud when you finish". The agent tells KeyScribe, says
whether KeyScribe accepted, and keeps working. When that reply ends you hear the conversation's name and its reply
or a summary, the same as for a message you dictated, and you hear if it stops for your approval or an answer
along the way, even while the conversation is in front of you. It covers that one reply only. The agent only does
this when you mention KeyScribe or hearing it out loud; a plain "let me know" stays in writing.

A message you type while the agent is already working may only reach it once that work ends. To ask from the
start, or while it works, run **/keyscribe** in the conversation: it covers the work running now, or your next
reply when the agent is idle. **/keyscribe cancel** takes it back, including a reply to a message you dictated and
one still being summarized or waiting to play; a reply you can already hear stops with Esc. Until you hear it, Settings
shows "Reply will be reported." (or "Next reply will be reported.") on that conversation's row, with **Cancel**.
In Claude Code the command runs while the agent works, and what it says is shown to you, not to the agent. In a bb
thread, choose **Read this thread’s reply aloud** (or **Don’t read this thread’s reply aloud**) from the **+** menu
beside the message box or from bb's command palette, where you can also give it a shortcut; it works the same way and
shows its answer above the message box. Codex has no such command; ask in your own words, naming KeyScribe.
With OpenCode, Pi Roam and GitHub Copilot CLI, KeyScribe can only read replies to dictation. A reply you asked for is
never dropped in favor of a later reply from the same conversation.

A request is kept in memory only: quitting KeyScribe, turning **Read Agent Replies Aloud** off or disconnecting the
conversation drops it, and so does reloading the agent's plugins or extensions, for example after updating the
connector; ask again after reloading. If the connection drops and the reply ends before it comes back, you hear "Replied. Open
the conversation for the result." With Read Agent Replies Aloud off, the agent says so and nothing is set to play later.

### Where are my settings and history stored?

Everything is a plain file under `~/Library/Application Support/KeyScribe/` — TOML config, JSONL
history (one file per day), and downloaded model weights under `models/`. You can inspect, back up,
or delete any of it. Removing that folder resets KeyScribe. Versions before 0.10.8 also put the spoken replies
voice's pronunciation files in `~/.cache/fluidaudio/Models/kokoro`, a folder other apps may share, so removing
KeyScribe's folder leaves them.

### Can I try new features before they are released?

Yes. Turn on **Settings ▸ Advanced ▸ Updates ▸ Get beta updates**. KeyScribe then also offers beta versions,
which bring new features early and may have rough edges, alongside every regular release. If you turn it off
later, you keep the beta you have until a regular release replaces it. Betas come only through the app's own
updates; the Homebrew cask installs regular releases.

## Permissions

### Which permissions does KeyScribe need, and why?

Two for everyday dictation, granted in **System Settings ▸ Privacy & Security**:

- **Microphone** — on-device speech recognition.
- **Accessibility** — detecting a modifier-key trigger (Fn / right-⌥ / right-⌘) and inserting
  transcribed text into the focused app. (A key+modifier trigger like ⌃⌥E is registered as a system
  hotkey and needs no permission.)

A third, **Automation**, lets KeyScribe control another app. KeyScribe itself uses it to ask your browser for
the current tab's address for a mode that routes by website, or, with Voice Commands, for the
open tabs' addresses and titles (in every window, which can include private ones) so it can switch to a saved web
page. For Agent commands, it also asks your terminal (such as Ghostty, Terminal, or
iTerm2) to select a conversation's tab when you say "open" and its name, and to tell which conversation you
are leaving so that "go back" can return to it; that request is made the first time you open a conversation
in, or from, that terminal. Once it is allowed, KeyScribe also asks the terminal which conversation is in front
when you start an agent dictation, so what you say goes to the conversation you are looking at; that check
never asks for permission itself. If macOS has not yet asked whether KeyScribe may read your terminal, an agent dictation to the pane in front
sends nothing and says KeyScribe needs permission to read the terminal; click **Allow Access…** and then
**Allow**, or say "open" and a conversation's name once, then dictate again. The words are kept for **Paste
Last Dictation**. Those reads stay on your Mac. A script or shortcut you run by voice can also cause an Automation
request, which may name KeyScribe, and may reuse a permission you already gave KeyScribe without asking
again ([details](PRIVACY.md#programs-and-shortcuts-you-run-by-voice)).

When a command fails because it was not allowed to control an app, its error offers **Automation
Settings…**. Nothing is retried; check the setting, then say the command again. If KeyScribe is missing from that
list, macOS may have tied the request to a different identity, such as an earlier build's signature, rather than
to a switched-off toggle.

KeyScribe does **not** request Input Monitoring.

### I toggled a permission on, but KeyScribe still says it's missing.

macOS caches permission verdicts for the life of a running process, so **quit and relaunch
KeyScribe** after changing a toggle. If it still doesn't take effect, the grant may be bound to an old
build signature — common after switching from a build you made yourself to a downloaded release.
System Settings keeps showing the old entry as on, but it no longer applies. When Accessibility goes
missing this way, KeyScribe opens **Settings ▸ Permissions** for you at launch. Click **Allow** there:
KeyScribe resets the old entry so you can turn it on again.
For other permissions, remove KeyScribe from that permission's list and re-add it, or reset it with
`tccutil reset <Service> com.keyscribe.app`.

## Troubleshooting

### How do I collect information for a bug report?

Open **Settings ▸ Advanced ▸ Diagnostics** and click **Copy Diagnostics**. It copies your version,
granted permissions, speech model, mode settings, and recent dictation outcomes — with no transcript
text, clipboard contents, or API keys. The same report is available from a terminal as
`/Applications/KeyScribe.app/Contents/MacOS/KeyScribe --diagnose`. See
[Troubleshooting](docs/troubleshooting.md) for how to read it.

When one dictation went wrong, select it in **History** and click **Copy Report** instead. That
report includes what you said, so check it before sending.

### My dictation said it worked, but the text never appeared.

`inserted` means KeyScribe posted the paste keystroke, not that the app accepted it. See
[Troubleshooting](docs/troubleshooting.md) for how to tell the cases apart and what to change.

### Background audio changes while I dictate.

**Settings ▸ General ▸ Other audio** decides what happens to other playback while you dictate:
**Quiet** (the default) turns it down, **Mute** silences it, and **Unchanged** leaves it alone. The same
choice applies while replies, notices, and answers are read aloud (including "repeat that"); the voice
itself stays at full level. If **Play dictation sounds** is on, the change begins *after* the start sound so
the cue isn't swallowed. Turn dictation sounds off if you want it to take effect instantly.

With headphones, other audio usually doesn't reach your microphone, so lowering it only interrupts you. When
**Other audio** is **Quiet** or **Mute**, **Keep other audio unchanged** appears below it and names the output
you are using now. Turn it on only for headphones: dictation then leaves other audio alone on that output,
while every other output is still lowered. It doesn't appear on your Mac's own speakers. Replies and answers
read aloud still lower other audio there, since the voice and your music share your ears. The choice belongs
to the output, not to what is plugged into it: if you turn it on for a headphone jack and later plug speakers
into that jack, turn it off.

### macOS re-prompts for permissions on every rebuild (building from source).

Ad-hoc signatures change each build, so macOS treats every rebuild as a new app. Create the
`KeyScribe Local` self-signed certificate (one-time) so the signature is stable across rebuilds —
steps in [BUILD.md](BUILD.md).
