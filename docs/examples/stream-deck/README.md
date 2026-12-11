# Stream Deck: dictation keys

A small Stream Deck plugin. Its keys:

- **Dictate** starts and stops a dictation in one KeyScribe mode, and turns red while KeyScribe is recording.
- **Recording state** only shows red while KeyScribe is recording. Pressing it does nothing.

It is a sample: KeyScribe does not install it.

## How it works

A Dictate key presses a keyboard shortcut for you, the same as a Stream Deck Hotkey action would, so KeyScribe
sees an ordinary shortcut press. The red light comes from the
[recording-state socket](../../control_state_socket.md), which only reports whether KeyScribe is recording.
The plugin never sends KeyScribe a command, and KeyScribe has none to receive.

There is no app name to set. The plugin looks under `~/Library/Application Support` for a running build's
socket, so it follows KeyScribe, the development build, or a renamed build without any change. It watches those
folders rather than reading them over and over, so a build that starts, quits or restarts shows on the key as it
happens; only where macOS will not let it watch does it look again every two seconds. With more than
one running, a key is red while any of them is recording.

## Give the mode a shortcut the key can press

Stream Deck can press a shortcut that ends in a function key. It cannot press a modifier on its own (`fn`,
`right_option`), a mouse button, or a double-tap, so add a second shortcut to the mode beside the one you use
by hand. `f13` to `f20` are good choices: most keyboards do not have them, so little else uses them, and they
sit in the same place on every keyboard layout.

Each mode is a file in `~/Library/Application Support/KeyScribe/modes/`; the development build and a renamed
build use their own name in place of `KeyScribe`. Open the mode's file and add an entry at the end.

For a key you tap to start and tap again to stop:

```toml
[[trigger_keys]]
key = "control+option+f18"
press_style = "tap-to-toggle"
```

For a key you hold while you talk, add two entries, one to start and one to stop:

```toml
[[trigger_keys]]
key = "control+option+f18"
press_style = "start"

[[trigger_keys]]
key = "control+option+f19"
press_style = "stop"
```

A `stop` shortcut ends whatever is recording, whichever mode started it. Add the `stop` entry to one mode only,
one that is turned on and not limited to particular apps, and type that same shortcut into every hold-to-talk
key. A mode limited to some apps registers its shortcuts only there, so a stop kept in it would not end a
recording begun elsewhere, and the same shortcut in two modes is reported as a conflict. Each mode needs its
own `tap-to-toggle` or `start` shortcut. [Config Schema](../../reference/config_schema.md) describes
`trigger_keys` in full.

## Install

From the repository, build the plugin as one file, then open it:

```sh
make stream-deck-plugin
open .build/stream-deck/com.keyscribe.dictation.streamDeckPlugin
```

Stream Deck asks whether to install it. Building the file needs npm and a network connection; the Mac it is
installed on needs neither, nor Elgato's CLI, so you can copy the file to another Mac and double-click it there.
`OUT=<path>` writes it somewhere else.

To work on the plugin instead, link the folder with Elgato's Stream Deck CLI; its
[install page](https://docs.elgato.com/streamdeck/cli/intro/) lists the Node.js and Stream Deck versions it
requires.

```sh
cd com.keyscribe.dictation.sdPlugin
npm install
streamdeck link .
streamdeck restart com.keyscribe.dictation
```

Either way, drag **KeyScribe → Dictate** onto a key, select it, and fill in:

- **When pressed**: tap to start and stop, or hold to talk.
- **Shortcut** (or **Start shortcut** and **Stop shortcut**): typed exactly as in the mode's file, for example
  `control+option+f18`.

Give the key a title, such as the mode's name, the way you would any Stream Deck key. Add one Dictate key for
each mode you want on the deck.

## Permissions

Pressing a shortcut for you is something macOS makes you allow. The first press may bring up a request to let
Stream Deck control **System Events**, and Stream Deck needs **Accessibility** access. Both are listed, and can
be turned off, in System Settings → Privacy & Security, under Automation and Accessibility.

## What the key shows

- **Red** while KeyScribe is recording. The plugin is told that a recording began, not which mode began it, so
  it goes by timing: a recording that begins within a few seconds of a Dictate key's press turns that key and
  any Recording state keys red, and any other recording turns every key red.
- **A warning mark** when a press could not work: KeyScribe is not running or started in the last few seconds,
  the shortcut is missing or is one Stream Deck cannot press, or macOS refused the press. The key's settings say
  what is wrong with a shortcut.
- A shortcut no mode uses is still pressed, and goes to the app in front. If a key does nothing, check that
  the shortcut in the key's settings matches the one in the mode's file.

Recording begins a moment after the press. From a script sending the shortcut to KeyScribe reporting that it
was recording took about half a second, measured 2026-12-10 on an Apple Silicon Mac with a built-in
microphone, without a Stream Deck.

## Tests

From the repository, `make test-stream-deck-example` runs the plugin's own tests. They need Node.js 20.5.1 or
later and GNU `timeout` (`brew install coreutils`), and no Stream Deck.

## Remove

Installed from the file: remove KeyScribe Dictation from the plugins list in Stream Deck's settings. Linked with
the CLI:

```sh
streamdeck unlink com.keyscribe.dictation
```
