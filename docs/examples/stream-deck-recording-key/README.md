# Stream Deck: recording key

A small Stream Deck plugin that shows a red key while KeyScribe is recording and a grey one otherwise.
It reads the [recording-state socket](../../control_state_socket.md) and nothing else; pressing the key does
nothing. It is a sample: KeyScribe does not install it.

To start a dictation from the same key, add a Stream Deck **Hotkey** action with your KeyScribe shortcut
to a multi-action, or place it on a neighbouring key.

## Install

You need Elgato's Stream Deck CLI; its [install page](https://docs.elgato.com/streamdeck/cli/intro/) lists the
Node.js and Stream Deck versions it requires. The plugin itself runs on Node.js 20 or later.

```sh
cd com.keyscribe.recording.sdPlugin
npm install
streamdeck link .
streamdeck restart com.keyscribe.recording
```

Then drag **KeyScribe → Recording state** onto a key.

The plugin listens to the production KeyScribe. To follow another build, such as the development build,
change `const app` at the top of `plugin.js` to that build's folder name under `Application Support`
(for example `KeyScribeDev`), then run `streamdeck restart com.keyscribe.recording`.

## Remove

```sh
streamdeck unlink com.keyscribe.recording
```
