# What a bridge message can make KeyScribe do

The agent bridge is how agent connectors (the extensions and hooks KeyScribe installs into coding agents) talk to the
app. This page states, for a reviewer, what a message arriving on it can cause, and which of those effects need a
gesture from the user. The message kinds are defined in `AgentBridgeCodec` (KeyScribeKit) and handled in `AgentHub`;
read those for the current set. Every kind falls under one of the rules below, and a new kind must too.

## Who can send one

- The bridge is a Unix socket in the `agents/` folder of the app's support directory. The folder and the socket are
  readable only by the user. It is never a network port.
- Every request must be a `POST` carrying the bridge token, compared in constant time. The token lives in the same
  folder, readable only by the user. A request without it is answered 401 and has no effect.
- A report (`/report`) must also name an agent and an installation that the user installed from Settings. Any other
  is refused.
- A request whose headers have not ended once more than 16 KiB has arrived is refused, and so is one that declares a
  body larger than the frame limit. A cut-off request waits for the rest and does nothing until it is complete. A
  message that does not decode into a known kind is refused and has no effect.

## What a message can change

Effects are grouped by how far they reach.

| Effect | Example messages | Needs a user gesture |
|---|---|---|
| **What the app knows about a conversation**: that it is connected, its title, whether a turn is running, whether it waits on a prompt, what a page shows, how many prompts were typed | hello, title, turnStarted, waiting, shown, typed | No. Settings, the HUD and “who needs me” show the new state. The app keeps its own record of conversation names and recent use in its support folder. To learn more, it may look again at terminals and hosts with the read-only commands its terminal routes already use (a multiplexer's list of panes and titles, a host's own record of a waiting prompt). |
| **The outcome of a take the user already made**: delivered, refused, kept in the prompt box, or in doubt, and the History entry and HUD line that say so | ack, submitted, checked, refused, absorbed | The take itself was the gesture. A message can release a take that was queued behind a running turn, or, when the connector reports the take was left in the prompt box, have the app press Return in that conversation once it has confirmed the conversation is in front. A message can never start a take or change its text. |
| **A reply read aloud**: the agent's final reply, or the description of a prompt the turn waits on, is spoken; a long one is first summarised by the service the user chose | turnComplete, waiting, notify | **Read Agent Replies Aloud** must be on. Beyond that, the turn must follow the user's own dictation, which the app saw, or be one the connector says the user asked to hear from inside the agent (its read-aloud tool or command); the app cannot see that request and trusts the installed connector for it. Text sent to the service goes through the same redaction as a rewrite. |

A command the app sends in answer to a message never carries text the message supplied. Any text it carries is the
user's own take, unchanged, for the conversation the user chose.

## Conversations that share a process

- Hello's `pid` is the agent process in the terminal. When the connector runs separately, `connectorPid` names
  its own process. A hello can replace an earlier listing from that connector process, not from other connectors
  in the same agent process. Both processes must still run for the listing to remain.
- Hello's `port` is the port on this Mac where a host's connector answers the app (Pi Roam). The app calls
  there only to list the host's conversations, to read the one its page shows, to turn a page to one and to rename one,
  with the bridge token.
- `front` (`id`, `expectedSession`, `expiresAt`) asks a connector that announced `front` which conversation its
  agent is showing, even when the pane has only one listed match. The read cannot change focus. `show: true`
  also asks the agent to show `expectedSession` first;
  only a user's Open action sends it, after selecting the pane. `fronted` answers with `request` and an optional
  native `session` (absent when not known). The bridge namespaces it; the answer can resolve the existing take's
  destination or report how far Open got, but does not itself move focus or cache what the pane shows.
- `rename` (`id`, `expectedSession`, `text`, `expiresAt`) asks a connector that announced `rename` to set that
  conversation's own title. The text is the name the user just chose, not text supplied by the connector. It
  cannot send a prompt. `renamed` (`request`) confirms the command; it does not change KeyScribe's saved name.
- Both can answer `refused` instead. The connector checks the current connection, session and expiry before
  acting. A late answer is ignored, and the app does not retry after the wait ends.

## What a message can never do

- Start a take, supply text for an agent to act on, or focus a conversation. A submit or focus begins only with
  something the user does: an Agent take, a voice command such as “open …”, an action in Settings.
- Choose a program to run, open a file or URL, or change the user's configuration.
- Send content off the machine except the reply summary above. The rule for outbound calls is in `AGENTS.md`, *Hard
  invariants*.

## How this is tested

- `UntrustedInputFuzzTests` (KeyScribeKit) feeds the request parser, the message decoder and the command decoder every
  truncation of real requests, messages and command lists, and thousands of mutated and random ones. None may crash,
  a truncated request must wait, a truncated message or command list must not decode, and random bytes must be none
  of them.
- `make test-kit-asan` runs the KeyScribeKit tests, these included, under AddressSanitizer.
