# Privacy in KeyScribe

KeyScribe is built local-first. This document describes precisely what stays on your Mac, what can
optionally leave it, and the limits of those guarantees. It describes how the software behaves; it is
not a legal privacy policy.

## Summary

| Data | Where it goes |
| --- | --- |
| Audio from the microphone | Stays on your Mac unless you pick a cloud speech model. Then eligible dictations are sent to that service. |
| Plain Dictation text | Processed and inserted on your Mac without a rewrite request. Speech model choice is separate. |
| Optional rewrite text | Sent only to the provider or endpoint configured for that mode. |
| Clipboard text inserted by voice | Tokenized before rewrite and restored locally; not sent as clipboard text. |
| History | Local JSONL files under `~/Library/Application Support/KeyScribe/`. |
| Saved API keys | macOS Keychain. The config stores only a key reference. |
| Command-generated bearer tokens | Memory only, with expiry honored when present. |
| Speech model weights | Downloaded on demand, cached locally, and reused offline. |
| Spoken replies voice | Downloaded only when you choose Download, then runs on your Mac. Nothing it reads is sent anywhere. |

## What never leaves your Mac

- **No telemetry, no analytics, no crash reporting.** KeyScribe does not collect speech,
  transcripts, usage data, or diagnostics. There is no account and no sign-in. The source has a hook another
  build made from it can use to count usage, such as how many dictations used each built-in mode, how they were
  started, how long they took, which settings are on (your modes and vocabulary only counted in ranges), and
  whether a reply was read aloud; it never carries your words, audio, the apps you dictate into, your microphone's
  name, or the names you give your own modes and AI services or the model names you type, and the KeyScribe
  published here leaves it empty.
- **History stays local.** Past dictations are stored as plain JSONL files under
  `~/Library/Application Support/KeyScribe/` and KeyScribe never uploads them. History is on by default and
  keeps a limited number of days, which you can change or turn off in Settings. Older days are deleted only
  under a period your settings file has saved, so a change Settings couldn't save never deletes history. The history folder is
  excluded from Time Machine backups. Other programs you run can still read it: if you open an agent
  in that folder to edit your modes, it can read your history and send it to its AI provider. The folder's
  `AGENTS.md` tells agents not to open history, but that is an instruction, not a lock.
- **Your saved API keys stay in the Keychain.** BYOK provider keys are stored in the macOS
  Keychain. The on-disk config holds only a reference to a key, never the key material itself.
- **Command-generated tokens are not persisted.** OpenAI-compatible endpoints can use a command that
  prints a bearer token. KeyScribe keeps generated tokens in memory only, honoring reported expiry
  when present.

## The only things KeyScribe itself sends

KeyScribe itself sends content off your Mac only on the paths below, all **optional, bring-your-own-key (BYOK)
LLM calls** to a service you configured, and all off unless you turn them on:

- **LLM cleanup**, which rewrites a transcript (removing filler, fixing grammar, reformatting). It runs only
  for a mode you enabled it for. When a rewrite falls back, **Rewrite Again** in History sends that
  dictation's transcript to the mode's service, with no context. It is redacted if the original
  dictation was, if the mode is now, or if that dictation was never sent for a rewrite, so turning redaction
  off later never sends that dictation unredacted.
- **Read Agent Replies Aloud**. Notices that a conversation is waiting for you or
  lost its connector are fixed sentences and send nothing, with one exception: when a conversation you
  dictated to opens a prompt, or you check on one and its prompt has no short
  question to read as it is (whoever started that turn, you typing included), the prompt's kind and title, the tool call it seems to be about (its name and up
  to a thousand characters of arguments, such as the command it asks you to approve), and the agent’s last words before it asked
  can go to the service you chose, after best-effort redaction, to say in a sentence what it asks. What can be
  sent depends on what the agent reports. For Pi and omp, which tool call a prompt belongs to is a best guess, so another tool's arguments can be
  sent; for a bb thread it is the request bb itself is waiting on, along with a question's options or a plan's text.
  GitHub Copilot CLI can report the question or what an approval is for, the tool call it names, and the
  agent’s last words before it asked.
  A Codex conversation's prompt is handled the same way: what can be sent is the tool and command an approval is
  for, or the question's text. For OpenCode it can include what an approval is for or the question's text, and the
  agent's last words if available. This includes an OpenCode prompt a subagent already had open when you dictated.
  For an Ultimate or Pi Roam conversation it is the question it asks you and its options, and in Pi Roam also what an
  approval is for, such as a command to run, and why it is asked.
  When an agent finishes an instruction you dictated, or work you asked it to have KeyScribe read aloud, a longer
  final reply is sent to the service you chose
  under Replies, only to be summarized into a sentence or two to read aloud or show, together with the words you
  dictated when the reply came right after them and you have since moved on (a couple of minutes have passed, you
  dictated to another conversation, or other replies are waiting), so the summary can open by naming what you asked; a short reply is read without it,
  a longer one is only announced when no service is chosen, and nothing is sent for a dictated reply's
  conversation KeyScribe can confirm is in front of you when it finishes. When it can't confirm that, such as
  in a terminal it can't read, the reply is sent as usual. Agent replies often contain code and command output, and the
  redaction described below is tuned to dictated speech, so it catches less there. Choose a local service
  such as oMLX if replies must stay on your Mac. Choosing **Off — text only** as the voice changes only how an
  update or answer reaches you (shown instead of read aloud); what is sent, and when, stays the same.
- **Answers about selected text**. When you use a mode that
  answers, the text you selected and the request you spoke are sent to that mode's service, after best-effort
  redaction when the mode has it on (the starter mode does). Nothing else from your screen is sent, and the
  selected text is not changed. Values redaction hid are put back on your Mac, so the answer shown and read
  aloud can contain them. The answer is kept in History like any other dictation, unless the mode is excluded.

A script or
shortcut you set up to run by voice can send what you said wherever it is built to; see
[Programs and shortcuts you run by voice](#programs-and-shortcuts-you-run-by-voice).

When it runs:

- The request goes to **the provider and endpoint you configured**, authenticated using the
  credential method you selected: a Keychain-backed API key, no auth for local/no-auth endpoints, or
  a command-generated bearer token. KeyScribe has no LLM service of its own.
- Before the request is sent, recognizable sensitive spans may be **tokenized out** of the
  transcript or reply (the redaction wedge, below). A rewrite restores them locally in the response; a
  spoken summary never reads them aloud and says "a hidden value" instead.

## Optional cloud transcription

**Cloud transcription** is experimental and off by default. Adding a cloud speech model and picking
it authorizes sending dictation audio to the host named in setup; there is no separate consent step.
The choice applies to every dictation mode, including voice commands and agent requests. Redaction
works on text only; it cannot hide anything in the audio. The provider's retention and prices apply,
and it may bill an attempted transcription even if you use the backup's text. A custom `http` server
receives audio without encryption between your Mac and that server.

KeyScribe sends the recording as a 16-bit PCM WAV in one upload attempt to the chosen host, after
the dictation HUD names it. No dictionary terms are sent with the audio. If macOS confirms a password
field when you start or finish dictating, no audio is sent. A field KeyScribe cannot check counts as a
normal field. KeyScribe may warm up the connection during recording with a HEAD request to the
speech host that carries no content or credentials.

The HUD shows `Cloud transcription · <host>` while recording when upload is allowed. Where History
is enabled for the take, **Audio** says whether it was sent (with host and duration), may have been
received, or wasn't sent (with the reason). **Text from** says which model produced the transcript or
that there was no text. History shows a **Cloud transcription** badge for sent or possibly received
audio. Cancelling after upload starts can still leave audio with the host; the HUD shows a receipt
such as `Cancelled — audio sent to <host>`. Switching to the backup during a slow reply does not
undo an upload either.

## Network use, in full

KeyScribe reaches the network for:

1. **Downloading speech models** — on-device engine weights are fetched on demand from their
   publishers (e.g. Hugging Face) the first time you select an engine, then cached locally and reused
   offline. A tiny (~1 MB) voice-activity-detection model is fetched the same way, alongside your first
   speech model; it runs entirely on-device to detect whether a recording contains any speech (so a
   silent trigger inserts nothing) and never sends audio anywhere. The spoken replies voice is fetched
   the same way, from Hugging Face, only when you choose **Download** for it. While a model that takes
   minutes to get ready after a macOS update is selected, macOS can download Apple Speech's language
   files from Apple in the background. No audio or text is sent.
2. **Your own AI service**, if you set one up — the optional LLM cleanup and the summaries
   for **Read Agent Replies Aloud**, described above, plus the connection test and model list when you add or edit a connection. All of it goes to the provider
   you configured and nowhere else. While you are recording a mode that uses it, KeyScribe may also
   open the connection ahead of time so the cleanup comes back faster, and run the connection's token
   command if it has one; neither carries content, and both are skipped entirely when you are typing in
   a password field. A field whose type KeyScribe can't tell is treated as a normal field.
3. **Cloud speech** — if you pick a cloud speech model, one upload attempt per eligible dictation
   and the connection warm-up described above. **Test Connection** in cloud model setup sends a short
   speech clip built into the app and, if it returns text, a short generated silent clip. It never sends
   your voice. The provider may bill for the test.
4. **Checking for app updates** — KeyScribe periodically fetches a small update feed to see whether a
   newer version is available, and downloads it only if you choose to install one. It asks before the
   first automatic check and you can turn it off. It carries no speech, transcript, or usage data —
   only the metadata any HTTP request unavoidably reveals (your IP address and the app/OS version); the
   updater's optional anonymous system profiling is left disabled. Updates are cryptographically
   verified before they run. Turning on beta updates changes which versions it offers from the same
   feed, not what it sends.

There is no background phone-home or license check.

## Programs and shortcuts you run by voice

With Voice Commands you can name a script or a macOS shortcut that KeyScribe runs
when you say **run** and its name, and pass it the words you say after the name. It runs whenever what
you say starts with "run" and one of its names, including a mishearing of something else. A name said
without "run" never runs one, and neither does "switch to" or "open". KeyScribe starts a script on your Mac and hands it those words
as an argument, or runs a shortcut and hands them over as its input; it does not send them anywhere
itself. What the script or shortcut does with them is up to what you chose: a shortcut can send
messages, change files, or send its input to online services, depending on its steps. Both run as you, with
everything your account can do, and a misheard command can run them, so choose what you connect this
way with care.

macOS may count a script's requests for protected access as coming from KeyScribe. A script can then use
permission you already gave KeyScribe, such as Automation, Accessibility, or Microphone, without being asked
again, and a new request can name KeyScribe even when a script caused it. This depends on what the script
does and how macOS attributes it, so not every program gets every permission this way; permission you gave
Terminal may not apply here, and a shortcut can have its own permissions and approval dialogs. Allowing
KeyScribe to control your browser, which its tab features need, lets KeyScribe control that browser, not only
read its tabs: a script you run by voice can use the same permission for something else. What the built-in
features read is described below.

Every Run a Script and Run a Shortcut sheet explains these consequences before saving, each in its own
words, and every Open an App, Open a Link, and Find a Browser Tab sheet explains that it can bring an app's
windows forward. Separately,
a notice when you first give Voice Commands a shortcut explains that recognition mistakes can bring an unintended
window into view or start an unintended saved action. It also explains that scripts and Shortcuts run by
voice may act without asking for confirmation and can change files, send messages, or share information.

To find a window you name, Voice Commands reads the titles of your open windows on this Mac, only when
no app or place matched what you said. The titles are not sent anywhere or written to diagnostic logs.

With **Find items in apps** on (the default in **Settings ▸ Modes ▸ Voice Commands**), saying an app's
name followed by more words, such as "open Slack general", reads that app only: a browser's open tab titles
and addresses, or the names listed in another app's sidebar, such as channels, people, or mailboxes. Nothing
is read in the background. After "open", an app that is not open is opened first; "switch to" never opens one. These
names are not sent anywhere or written to diagnostic logs; History records the command and what it opened,
as described below. For some apps, such as Slack, reading the sidebar first turns on the app's own
accessibility support, which stays on until that app quits.

When history is on, each voice command is saved there like a dictation: what you said, the command it
ran with those words (for a window, its title and app, and the titles in a list it offered you), and, if it failed, the error message, which can include the last line the script
or shortcut wrote to its error output. An action still running when it is saved is updated with its
final result when it finishes. Turning history off stops this along with everything else; to keep only voice
commands out, turn on **Do not save this mode in history** in the Voice Commands settings.

## The redaction wedge — and its limits

When LLM cleanup is enabled, KeyScribe attempts to keep recognizable sensitive spans out of the
request: matching spans are replaced with nonce tokens *before* the transcript is sent, and the
original text is substituted back in locally *after* the response returns. The mapping from token to
original lives in memory only — it is **never logged and never written to history**. A validation gate
checks that every token sent to the model comes back exactly once, rejects stray token-looking text,
and rejects empty responses before the result is used; on failure KeyScribe retries once more
strictly, then keeps the transcript before rewrite with a HUD notice. An answer about selected text may leave a
token out or use it twice, since a summary naturally does; an invented or altered token still fails it, and
a failed answer is reported and never read aloud.

**This is best-effort redaction, not a security guarantee.** It reduces what a third-party model
sees when a span is recognized, but it cannot promise that every sensitive span is caught. It works
on the text produced by speech recognition, so it can miss content the recognizer verbalizes or
normalizes, such as an email address transcribed as words. Treat it as a safety margin, not a
boundary you can rely on for regulated or high-stakes data. If something must never reach a
third-party provider, choose an on-device speech model and use Plain Dictation or another mode with
LLM cleanup off that places text into an app you trust with it. The Agent mode is not
one: turning cleanup off does not prevent agent instructions from reaching a provider. KeyScribe sends your words unredacted to the
agent, which uses its own provider settings.

## Privacy mode and context are mutually exclusive

Some modes can attach context to the LLM request to improve the rewrite. When a mode's **privacy
toggle** is on, those context options are forced off and locked: the transcript, after best-effort
recognizable-span redaction, is the only user content sent with the rewrite. This setting does not
change where your dictation audio goes.

## Where your data lives

Everything KeyScribe persists is a plain file under `~/Library/Application Support/KeyScribe/`, or beside it
in the same `Application Support` folder:

- **Config** (modes, connections, dictionary, replacements) as TOML.
- **History** as JSONL, one file per day. Each entry holds what you said and what was inserted, what an
  agent's spoken reply read aloud (see **Read Agent Replies Aloud** above), and,
  for a mode that uses an AI service, the request sent to it. That request can include text from other
  apps: the text you selected for a rewrite mode, and whatever context the mode attaches, such as text
  before the cursor. It is plain text, readable by anything running as you. Each entry also records
  the app the text was meant for, the microphone used, the delivery method that was attempted, how long each
  step took, how long you spoke, the error when one occurred, which modes your shortcut could have started,
  and the app and macOS versions. History's **Copy Report** copies one entry, every one of those fields
  and the text included, plus a summary of your setup, to your clipboard for a bug report; it is sent only
  if you paste it somewhere yourself.
- **What your AI service accepted**, in two small files beside that folder (named after it, ending in
  `-request-adaptations.json` and `-wire-overrides.json`): which request format and fields each connection's
  model took, so KeyScribe does not have to find out again after a restart. An update starts them over. Each entry names the connection,
  its model and its address as written in your connections. They hold no prompt or reply and no saved key or
  generated token.
- **The recording-state socket** under `control/`: a socket file and an empty lock file, no data. While KeyScribe runs, it tells
  programs on your Mac whether you are dictating right now, and nothing else (see
  [Recording-state socket](docs/control_state_socket.md)).
- **Replacement use counts** under `usage/`: for each of your replacements, how many dictations it
  changed and the day it was last used. No dictation text is stored there, and it is kept whether or
  not History is on.
- **Downloaded speech model weights** under `models/`, including the spoken replies voice and its
  pronunciation files. Versions before 0.10.8 stored those pronunciation files in
  `~/.cache/fluidaudio/Models/kokoro`, a folder other apps built on the same speech library can share.
  **Delete Voice** leaves that folder alone, because another app may be using it; delete it yourself if
  nothing else needs it.
- **Agent connection** under `agents/`: a local socket and access token for agent connectors. KeyScribe
  looks for supported agent conversations on your Mac. Installing a connector is your choice; the
  connector files and `connectors.json` record the agent folders you connected and which connector installation
  may connect from each, and `names.json`, the names you chose for conversations along with their agent
  session ids and the conversations you disconnected, and `recent.json`, which records, by
  conversation session id, when you last dictated to a conversation and when you last typed in it or opened or renamed
  it by voice; it is used only to send a name several conversations share to the one closest to you, and a time that
  is too old to count (a few days for a dictation, a day for the rest) is removed when KeyScribe starts the Agent
  feature or next changes the file. When it is first created by
  this version, it is filled from History's Agent entries of the last few days, if you keep History. A conversation's name, whether you chose it or it came
  from its folder, a terminal tab or pane label, or the title in the host app, may also be remembered there, along with the name it had just before, and
  appears in Settings, in History lines about that conversation, and in KeyScribe's logs on this Mac. The Pi, omp
  and GitHub Copilot CLI connectors' files live in the extensions folder of each folder you connected, because that is where the agent loads
  them from; they hold the connection settings. Copilot’s connector folder also records if KeyScribe turned on
  experimental features. To find the conversations on your Mac and the
  folders their agents use, KeyScribe looks at your own running agent processes: their working folder, start time,
  terminal, and a short list of environment variables (the agent's folder variable, the variables that pick an
  omp profile, which only tell KeyScribe the folder is a profile's, and the terminal and multiplexer variables its
  terminal routes use). It never reads or keeps any other variable or a full
  command line, and keeps what it found in memory only. A conversation you disconnect sends KeyScribe only
  who it is (its agent, session id, process and folder), never its title, prompts or replies. These are kept whether or not History
  is on, until you delete them. No message text is stored there. To show each conversation's title,
  KeyScribe reads the end of that conversation's own Claude Code transcript on your Mac; it keeps only
  the title, in memory, and never logs or stores the transcript. Pi, omp and Copilot titles come from the connector,
  which reads nothing on disk but its own settings. To decide when to hand over what you said, the Pi and omp
  connectors note the time of the last key pressed in that session, never which key. To tell whether you turned
  its connector off in omp, KeyScribe runs omp's own `omp config get disabledExtensions` for that folder. KeyScribe runs
  `copilot --version` to check GitHub Copilot CLI and uses `copilot config` to read or change its experimental
  setting. **Uninstall and Turn Off Experimental Features** tries once to turn the setting off. You can check it
  yourself with `copilot config --list --json`, with `COPILOT_HOME` set to the configuration folder. These commands run on your Mac and carry no dictation or conversation text. KeyScribe uses a temporary log folder for settings commands so they don’t replace
  logs from your own Copilot runs. Copilot asks you to approve the launch; KeyScribe never writes that approval.
  Copilot does not share the draft in its prompt box. When you start an
  Agent dictation, KeyScribe asks the terminal in front which tab or pane is selected and reads the same
  process details, so what you say goes to the conversation you are looking at; it never asks for permission to
  do so, and the answer stays on your Mac. When nothing is sent because of it, History records why (for example, the
  program in the focused pane, or the machine a herdr window is showing). To tell whether herdr is
  showing another machine, KeyScribe reads herdr's own files on your Mac that record the selected machine and
  your saved machines, and uses only the selected machine's id and name. While herdr is connected to or has selected another machine,
  each time KeyScribe checks which conversation is in front it asks your Mac's herdr which window shows its panes:
  through herdr's own socket on your Mac, it sets that terminal window's title to its current title plus an invisible
  marker, reads the window's title to look for the marker, then clears the title. Clearing returns herdr to its
  configured title, so a title a herdr plugin set is dropped. To tell whether you moved to another
  conversation before that answer arrived, KeyScribe notes the time of your latest key press or click in any
  app, never which key or where; it keeps only that one time, in memory, and never stores or logs it. To bring a
  conversation's terminal forward, KeyScribe reads a few terminal and multiplexer variables (such as a
  pane id) from the environment of the processes that hold it; the rest of their environment is ignored.
  If you install KeyScribe's plugin in bb, KeyScribe runs bb's own `bb` command on your Mac to list bb's
  threads, to show a thread, and to hand bb what you dictate to a thread, along with any image you pasted,
  which bb passes to that thread's agent. bb's list also carries each thread's title and opening words;
  KeyScribe keeps the ids, folders, status, start times and the title bb shows for each thread, which it uses
  as that conversation's name like a terminal tab's label (see `names.json` above). For a thread bb has not
  titled, bb shows its opening words instead; KeyScribe keeps those in memory only, to recognize them when
  you say them in full after “ask”, “tell”, “open” or “go to”, and lists them in Settings among the names
  that conversation also answers to; it never saves them, logs them, or uses them as the conversation's name. It never asks bb for a thread's prompts or replies, and runs those commands with bb's usage
  reporting turned off. Until you connect bb by installing the plugin, KeyScribe runs nothing of bb's. While bb is connected, KeyScribe also
  reads bb's thread id and thread folder from the environment of each agent process it lists, so an
  agent bb started is shown as that bb thread rather than a second time.
  The plugin runs inside bb and reports to KeyScribe, over the same local
  connection the connectors use, when each bb thread starts and finishes a turn, with the reply to that turn
  and a short fingerprint of the prompt it started with and of each message the turn took in, with the time bb
  recorded each, never the messages themselves. To make those fingerprints it reads the thread's queued message, its most recent prompts, and bb's
  record of which messages the turn took, inside bb, and keeps nothing it read. KeyScribe
  uses a reply only to read aloud the answer to what you dictated, under the same rules as a connector's.
  When a thread stops for your approval or an answer, the plugin also reports what bb records about that
  request (described under Read Agent Replies Aloud above), and while it is open asks bb every few seconds whether it still
  is. The plugin also gives the agent in every bb thread a tool for asking KeyScribe to read its reply aloud; the
  agent calls it only when you ask, and it sends KeyScribe nothing but that request.
  Each bb window also tells the plugin whether it has focus and which thread its page shows (in a split, only
  once the focused pane shows the same thread), and the
  plugin tells KeyScribe which thread the window you used last shows; KeyScribe keeps only that, in memory,
  and uses it only while bb is the app in front. While KeyScribe isn't running the plugin sends nothing and drops what it would have sent, and for a thread
  you disconnected it sends nothing but that thread's identity. To show whether the plugin is running,
  KeyScribe reads bb's list of installed plugins while bb is connected.
  If you install KeyScribe's plugin in Codex, KeyScribe connects, as a local client over a socket on your Mac, to
  the app server Codex conversations share; it adds no network connection of its own, and what Codex itself sends
  is up to Codex. From the app server it reads each conversation's id, folder, status, name and start time, and to
  confirm a message it sent, it reads that conversation's latest turns looking only for its own message, keeping
  nothing it read. It holds a message you dictate to a busy conversation in memory only, until it sends or drops it.
  Installing, checking and uninstalling the plugin run Codex's own `codex plugin` commands, and installing adds an
  item to the terminal title in Codex's `config.toml`, which uninstalling removes. The plugin's hooks report to
  KeyScribe, over the same local connection the connectors use, when a conversation starts and finishes a turn,
  with the reply to that turn and the prompt you typed, of which KeyScribe keeps only a short fingerprint, in
  memory, to tell your typed prompts from its own. KeyScribe uses a reply only to read aloud the answer to what you
  dictated or asked to hear, under the same rules as a connector's. When a conversation stops for your approval or
  an answer, the hooks also report the tool and command it asks about, or the question's text. The plugin also gives
  the agent a tool for asking KeyScribe to read its reply aloud; it sends KeyScribe nothing but that request. While
  KeyScribe isn't running the hooks send nothing. To tell which conversation is in front of you and which terminal to
  bring forward, KeyScribe looks for your running `codex` processes and reads the title of the terminal tab or pane
  each one runs in, and the focused window's title; it uses a title only to find a Codex thread id in it and keeps
  nothing else it read. When a conversation stops for your approval or an answer, KeyScribe also reads the agent's
  latest message in that turn from the app server, in memory only, to describe the prompt.
  If you install KeyScribe's extension in Ultimate, KeyScribe writes it into Ultimate's user folder, and Ultimate
  loads it into every project it runs on your Mac. KeyScribe reads, for each running Ultimate project, the files
  Ultimate keeps in that user folder that say which process serves it and which conversations it has: each
  conversation's id, folder, label, title and when it last had input or an answer. While the extension runs, KeyScribe
  asks it, over that project's local address, for the same list, which also has the subagents the files leave out.
  It keeps the ids, folders and times, uses the title of a standing agent such as @ultimate, and the name of a
  subagent, as that conversation's name, and uses the title the sidebar shows as a name after “tell”, “ask” or
  “check on”. The extension runs
  inside Ultimate and reports to KeyScribe, over the same local connection the connectors use, when a conversation
  starts and finishes a turn, with the reply to that turn and a short fingerprint of the prompt it started with,
  never the prompt itself, and the name you gave a conversation in Ultimate. KeyScribe uses a reply only to read
  aloud the answer to what you dictated or asked to hear, under the same rules as a connector's. When a
  conversation asks you a question, the extension reports the question's text and its options. It submits what you
  dictate, with any image you pasted, as your own message in that conversation. Each open Ultimate page tells the
  extension whether it has focus, which conversation's message box takes your typing, whether that box has text,
  and, when it cannot take dictation, why (such as a dialog covering it); when you
  dictate to the conversation in front, the page hands that text to the extension inside Ultimate, which sends it
  with what you said, and it never reaches KeyScribe. KeyScribe
  keeps which conversation is in front in memory only. To tell whether that page is the window in front, KeyScribe
  reads the address of the front window through Accessibility: when an Ultimate page comes to the front, when you
  dictate with an Ultimate project running, when a reply finishes while a page claims focus, and when you say “open”.
  It compares only the address's host, port, and conversation number with the project and page report, and never stores
  or sends it. To show a conversation, KeyScribe asks that project's Ultimate, over its local address,
  to switch its pages to it. While KeyScribe isn't running the extension sends nothing, and for a conversation you
  disconnected it sends nothing but that conversation's identity. Ultimate's own voice features are separate from
  KeyScribe, and what they send is up to Ultimate.
  If you install KeyScribe's plugin in Pi Roam, KeyScribe writes it into Pi Roam's plugin folder and runs Pi Roam's own
  command to load it, to check it and to unload it. The plugin runs inside Pi Roam and talks to KeyScribe over the same
  local connection the connectors use: it reports each conversation's id and name, when it starts and finishes a turn, the
  reply to that turn, a short fingerprint of the prompt it started with, never the prompt itself, and, when a conversation asks you
  something or waits for your approval, the question and its options, or what the approval is for and why. KeyScribe uses a reply only to read aloud the answer to what you dictated,
  under the same rules as a connector's. The plugin submits what you dictate as the message of the person who owns that
  Pi, with the pictures you added from the clipboard as files it names. Over Pi Roam's address on this Mac, and only with the token that protects the local connection, KeyScribe asks the
  plugin for its conversations (id, name, project and when each was last active) and for the one in front, and tells it which conversation to open in your Pi Roam page and
  what to rename one to. Each Pi Roam
  page open on this Mac tells the plugin whether it has focus and which conversation's message box takes your typing,
  and, when it cannot take dictation, why; never what the box holds. To tell whether that page is the window in front,
  KeyScribe reads the address of the front window as it does for Ultimate, and never stores or sends it. While KeyScribe
  isn't running the plugin sends nothing, and for a conversation you disconnected it sends nothing but that
  conversation's identity. What Pi Roam sends elsewhere is up to Pi Roam.
  If you turn on OpenCode, KeyScribe connects, as a local client, to the background service OpenCode runs on your Mac,
  using the address and password OpenCode writes to its own state folder (`~/.local/state/opencode/service.json`),
  and only when that address is on your Mac and the process the file names is OpenCode's service; it keeps the
  password in memory only. The connection stays on your Mac; what OpenCode itself sends is up to OpenCode. From
  the service it reads each conversation's id, title, folder and start time, which ones are working, and what each
  one is waiting on you for (the tool and what it asks about, or the question's text). For active sessions it reads
  which conversation they belong to, and reads each session's pending approvals and questions separately. While
  OpenCode is turned on, KeyScribe follows its stream of conversation events. It skips streaming text fragments and tool
  output; it uses the turn's final text for a reply to what you dictated under the same rules as a connector's, and
  the agent's latest text in that turn, in memory only, to describe a prompt. It distinguishes its own messages
  by the message ID and keeps only an in-memory fingerprint of typed prompts. After a connection gap, KeyScribe
  checks whether the turn ended while disconnected. It reads no reply text to make that check. It sends your
  dictation, any image you pasted as a file path for OpenCode to read, and a name you give a conversation. To confirm
  a message arrived, it looks for that message in the conversation or its inbox. It reads OpenCode's terminal
  settings (`~/.config/opencode/cli.json`) only for whether the window title is on, and, as for Codex, the titles
  of the terminal panes your running `opencode` processes are in and the
  focused window's title, using a title only to find an OpenCode conversation's title in it.
  The Claude Code connector reports a short fingerprint of the prompt each turn starts with, never the prompt
  itself, so KeyScribe can tell which turn answers what you dictated. The fingerprint stays in memory and is
  not stored.
  If you turn on **Read Agent Replies Aloud** and choose an AI service for it, a longer final reply to an
  instruction you dictated, or to work you asked the agent to have KeyScribe read aloud, is sent to that service, after best-effort redaction, only to be summarized
  into a sentence or two; when the reply came right after words you dictated, those words go with it, redacted the
  same way; a reply of a few words is read as it is without any service. KeyScribe keeps
  the full reply in memory only and never writes it to History or logs; what the service you chose keeps
  is up to that service. What KeyScribe actually reads aloud as a reply or a summary, or shows with the voice set
  to Off — text only, is saved in History exactly as you heard or saw it, with the service that summarized it, when History is on and the Agent
  mode is not left out of History. A reply to an instruction you dictated is saved with that
  dictation, and only when the dictation itself was saved. While KeyScribe is running it also holds, in memory
  only, the audio the natural voice generated for each reply History saved, so you can play it again or save it to
  report a reply that sounded wrong. Audio for anything History did not save (a repeat, a notice, a preview) is
  dropped when it stops playing. Saved replies' audio is dropped at once when you delete that History entry or quit,
  and otherwise an hour after the reply, including when History's own retention removes the entry. It is written to
  disk where you choose with **Save Generated Audio…** in History, and beside the History entry when you keep a reply
  with **Sounded Wrong** or "that sounded wrong", or when you use **Render Again**. **Check Audio** in History, or
  **Check** beside a render, runs your speech model on that generated audio, on your Mac, only when you ask, and saves
  what it heard and which speech engine listened with the entry or in that render's report. A kept reply's entry also records which voice read the reply and how its text was
  split into sentences, so **Render Again** can repeat it. Kept audio is deleted with its History entry, and by History's
  retention. Each natural-voice render's report includes the conditions on your Mac at the time (how long the app and
  voice had been running, other work in the app, thermal state, memory, and timings), and a separate file keeps
  recent timings, with no text, so a report can say what is usual. A spoken reply can include text from the
  agent's output, such as a path or a command's result, as plain text. It is never written to logs.

You can inspect, back up, or delete any of it with the Finder or a text editor. Deleting the history
files removes that history; removing the application support folder resets KeyScribe.

When you say “insert clipboard contents” in an agent message and the clipboard holds an image or a PDF,
KeyScribe saves it to a file in your Mac's temporary folder so the agent can open it. Once the file is a day
old, KeyScribe deletes it within the hour while it is running, or the next time it starts. The message names
that file; Pi, omp and GitHub Copilot CLI also receive the image with the message. Like anything you send
an agent, the agent may pass it to its own AI service. History and Paste last dictation keep the message as sent, so they keep the
file's path, not the image.

While you dictate, the recording is written to a temporary file and deleted once it is transcribed. If
KeyScribe quits in the middle of a dictation, it deletes the leftover recording the next time it starts,
or within a few minutes of starting for a recording left by an older version.
**Erase All KeyScribe Data** in Settings removes everything described here except downloaded speech
models and the spoken replies voice, including retained and leftover recordings, and also deletes saved API keys from the Keychain.
One exception: a leftover recording made in the last few minutes by an older version of KeyScribe could
still be in use by that version, so it is kept, and the next start deletes it. The voice's pronunciation
files an older version put in `~/.cache/fluidaudio/Models/kokoro` are never touched, since other apps may share that folder.

## What KeyScribe trusts

KeyScribe treats its own settings folder as yours. Anything that can change the files in it can change
what KeyScribe runs on your behalf:

- **A connection's token command** runs through your login shell, as you, each time a token is needed.
- **Voice commands** run the script or shortcut a command names, with the words you said.

So protect that folder as you would your shell profile.

Any program running as you can learn when you dictate, and nothing more: KeyScribe publishes only
whether it is recording on a socket in that folder, and the socket takes no commands
([Recording-state socket](docs/control_state_socket.md)).

A voice command acts on whatever the microphone hears while you are recording, not only your own voice.
Anyone audible during a dictation, especially one you have left running, can supply the words a script
receives. Keep that in mind before connecting a script that sends messages, changes files, or calls
online services.

## Open source

KeyScribe is GPLv3 and the full source is public, so these claims are auditable end to end rather
than taken on trust.
