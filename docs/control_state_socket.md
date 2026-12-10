# Recording-state socket

A Stream Deck key, a menu-bar tool or a script can already start a dictation with KeyScribe's shortcut.
The recording-state socket lets the same program show whether KeyScribe is recording, without polling:
KeyScribe tells every connected program the moment it starts or stops.

There is nothing to turn on. While KeyScribe runs, it listens on:

```
~/Library/Application Support/KeyScribe/control/control.sock
```

The development build uses `KeyScribeDev` in place of `KeyScribe`, and a renamed build uses its own name.

## What it sends

Connecting subscribes. KeyScribe sends the current state at once, then one line each time it changes:

```
{"protocol":1,"event":"recording","recording":false}
```

`recording` is `true` while the microphone is live for a dictation, the same moment the menu-bar icon
turns red, and `false` otherwise. Each line is one JSON object followed by a newline.

That is all that crosses the socket. No audio, text, mode, app name or history is ever sent, and nothing a
program sends to it is read.

Try it from Terminal, then dictate:

```sh
nc -U ~/Library/Application\ Support/KeyScribe/control/control.sock
# {"protocol":1,"event":"recording","recording":false}
# {"protocol":1,"event":"recording","recording":true}
```

## Writing a client

- Read lines and act on the ones whose `event` is `recording`.
- Ignore events and fields you do not know. Later versions may add new events or fields without changing
  `protocol`, which goes up only for a change that would break existing clients.
- When the connection closes or the socket is missing, show the key as idle and reconnect every few seconds.
  A closed connection does not prove KeyScribe quit: it also disconnects a program that stops reading, and
  serves at most eight at once, so a ninth is turned away until one leaves.

A sample Stream Deck plugin is in [examples/stream-deck](examples/stream-deck/README.md): its key starts and
stops a dictation by pressing your shortcut, and turns red from this socket while you dictate. It is not
installed with KeyScribe.

## Who can connect

The socket and its folder can be opened only by your user account, and KeyScribe refuses a connection from
any other user. Any program running as you can connect, so any such program can learn when you dictate,
and nothing more.

The socket takes no commands: nothing a program sends can start, stop or change a dictation. If a command
is ever added, it will come with a setting to turn it on and a check of which program is connecting.
