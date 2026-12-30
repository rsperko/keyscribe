# Dictation

Connects Pi Roam to the dictation app on this Mac, so you can talk to your conversations by voice and hear their replies.

## What you get

- Dictation that goes to the conversation you are looking at, or to one you name, including while it works: a message for
  a running turn joins it the way typing there does.
- The reply to what you dictate, read aloud by the app when the turn ends.
- A spoken line saying what a conversation asks you when it stops with a question or for your approval.
- “Open” and a conversation's name turns the page you used last to it, and a name you give it in the app is its name here too.
- Pictures you add from the clipboard arrive attached.

## How it works

The server half lists this Pi's conversations by their sidebar names and submits what you dictate as the message of this
Pi's owner. In each conversation's worker a small part reports when a turn starts, when it ends, and its final reply. They
talk only to the dictation app, over a connection on this Mac, and only while the app is running; otherwise they wait and
send nothing. The app gets the reply, a short fingerprint of the prompt that started the turn (never the prompt itself),
and the question or approval a conversation waits for.

Each Pi Roam page open on this Mac says whether it has focus and which conversation's message box receives typing. A
dialog, a new conversation's box, a subagent's box or another text box holds the dictation with an explanation. A page
opened from another device reports nothing, and one that automation drives never claims focus.

The app installs and updates this folder. To remove it, choose Uninstall under Pi Roam in the app's Agent settings;
turning it off on Pi Roam's Plugins page also works.
