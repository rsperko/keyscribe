# Voice commands

Read before changing voice-command resolution, execution, choices, previews, or their settings
(`VoiceCommandResolver`, `VoiceCommandSystem`, `VoiceCommandChoice`, `VoiceCommandPreview`, the
Voice Commands settings pane, `VoiceCommandCLI`). A spoken phrase becomes a side effect on another
app — a launch, a focus, a keystroke, a script — so these mistakes reach the user's desktop, and
review keeps finding the same few of them.

## Cancellation and supersession

- **Check `stillWanted` immediately before every side effect** — launch, activate, focus, keystroke,
  script, delivery — not once at the start of resolution. A cancel, timeout, or newer take can land
  during any `await`, and work that resolves after it must not act.
- **A late completion must not overwrite newer state.** When an async result arrives, confirm it still
  belongs to the current request (its id or counter) before it touches the HUD, a pending choice, or an
  editor. Every stop path goes through `VoiceCommandOutput.stop` (AGENTS.md).
- **Previews, trials, and the CLI run without side effects by construction**: they take an explicit
  no-side-effect path, never the live executor with a flag checked late.

## Failure is not absence

- **Keep missing, unreadable, timed out, and uncertain as distinct states end to end.** A browser-tab
  read that times out is not "no matching tab"; a file that fails to decode is not a missing file; an
  unconfirmed action is not a success. Collapsing them turns a transient failure into a wrong action
  or a destructive write.

- **Never ask the app's own process for accessibility off the main thread.** macOS answers a request to our own
  process inside this process, on the thread that asked, and SwiftUI traps there. Every application element comes
  from `AXApplication`, which refuses our own process off the main thread; a read that must see our own window
  (the press snapshot, the text before the caret) runs on the main actor instead. A take pressed while our own
  window is in front reads no conversation in front, from the press-time app rather than whatever is in front
  later, and names our own window as the reason.

## Targets

- **Address a target by a stable identity captured when the decision is made, and recheck it right
  before acting.** Never act on a positional index, a PID, or a display name alone — windows, tabs,
  and apps reorder between resolution and execution.
- **An unresolved target holds and asks; it never falls through to the current, first, or default
  target.** A tie is different: asking interrupts, so a tie takes a predictable order (an agent
  recipient tie goes to the closest conversation, then the first name alphabetically, unless the name is a place label several
  conversations share, a sidebar tie to the first in sidebar order) and
  asks only when no such order exists or a wrong guess would run the wrong action: different apps,
  places, or windows, or tabs in different browsers, tied for a switch are offered as a choice (`ui_design.md`, *Voice command
  choice*; `config_schema.md` has the full order).

## Spoken grammar

- **Find items in apps is on by default.** The Voice Commands editor saves that choice in global settings;
  command execution, the editor preview, and the CLI honor it. Lookups read tabs or sidebars on demand,
  never as a background scan.

- **A saved name acts only after its verb.** A place, link, or tab search follows a focus verb; a script or
  shortcut follows `run`. A saved name said alone acts on nothing and answers
  with the phrase to say, which is what keeps a saved name from ever taking over a built-in command or
  ordinary speech, so never reintroduce a bare-name match.
- **Nothing a take says outlives the take.** A name or number sends that one take there; without one, the take goes
  to the conversation captured in front at its press, and with none it is held. The front read lands after the press,
  so it counts only when no key press or click happened between the press and the read, by each event's own time:
  an event that arrives late clears it when its time falls in that window, and input after the read never does. A
  host's report counts by one rule wherever it reaches the take: it stands while no click or key came after the
  earlier of the report and the press. The host hands its report over as soon as it has verified the page, before it
  asks the page anything, so the HUD shows it at once and a slow page still gets the take; input during the recording
  drops it, and input after release does not. A host whose page can say what it shows now is also asked (Ultimate's
  `read` action), and that read only catches a change: a verified fresh answer in the take's window replaces the
  report. A read has three outcomes: answered; declined, when the page cannot read (an older page, or none
  reporting), which leaves the report as the answer; and silent, when it did not answer in time (as is a failed
  terminal read), which never clears the report. A visible page that reports but does not hold focus (its window in front
  while the document lacks focus, as observed downstream for 10 to 90 s at a time, 2026-12-08) is not a decline: the
  read waits for it to report focused and asks it then, within the read's own wait, and the take holds for it as for a
  slow page. Such a page reports again only when its shown-conversation lease renews, so the connector keeps it for that
  lease's lifetime rather than the short silence after which a hidden or closed page is forgotten; a read that runs out
  with no such page left is silent, not unfocused, and one that runs out with the page still unfocused counts as silent
  too, so the take asks again while it holds. The read names the conversation in the front window's address (an empty
  one when the address names none; an older app names nothing and is never held), and only an unfocused page showing
  that conversation holds it or gives its view, so another window's page never stands in for a front page that is not
  reporting. When a take settles with no recipient, the host's latest word on the page in its window replaces any
  page-level reason the take saw earlier (nothing shown, not reporting, not focused), so a page that reported focused
  after a read ended unfocused is not called unfocused; if another window is in front by then, a not-focused reason is
  dropped, since it can no longer be confirmed. Each connector report
  lists every visible page that reports but lacks focus, by the conversation its address shows (the newest page when two show one), with that page's own
  view (whether the document has focus, its visibility, the focused element's tag and role, never its text). The app
  replaces the list with each report and uses only the entry for the conversation in the front window's address, so
  with several windows open the view is never another window's. A take that runs out says the page is not focused,
  with how to fix it, rather than that the page is not reporting; while it holds, the HUD says to click in the page's
  message box; History's "Page focus" fact shows the view. A host that can read is asked again after input during the
  recording even when its first read was silent. The take waits for an answer while the user speaks and through the
  release cutoff. A page read still out at the cutoff holds the take a few seconds more, to a deadline fixed from that
  cutoff, with the HUD saying so and Escape cancelling. It holds only while the copy the read went to is connected at
  that moment, nothing else (a standing report, a new-conversation page) gave the take its front, and no click or key
  came after release, which ends the hold at once, unless the page said during the take that it is not focused: then a click or key after
  release (the click in its message box the HUD asks for) asks the page again once the read out ends, and the take
  still holds to its deadline: a slow page under load answers late, and every other take keeps its
  one cutoff. A fresh answer that lands before that deadline counts whether or not transcription has finished; past
  the cutoff a passive report never does. The read itself is asked to wait (Ultimate's `read` action takes how long
  to wait, and a newer read or a caller that left ends an older one; a connector that ignores it answers within half a
  second, as before). During the hold the take asks again after input that came while the user spoke, and, paced,
  when a read comes back silent, so a read that ran out still gets its page's answer. History's
  "Front read" says how long the take was held, beside the read when one landed. When a take, `check on` or rename ends with no front, input that could not be observed speaks
  first, then a specific problem with the host's copy (not connected, not set up, a page reporting but not focused, and
  the like), then a read still
  out or silent: "<host or app> didn't answer in time", with the words kept, and only then the page's own state or
  nothing focused. Input during the recording while a read is out asks again once that read ends, if the host can
  read the front. A page says in its report that it answers reads, so an older page is never asked. At the press the
  take asks the focused page to read its boxes again, and the answer is resolved the same way as the page's own
  report, so an unlisted conversation is a problem, and a page that lost focus before answering is waited for again
  like any unfocused page. A fresh recipient is
  final. A fresh answer without one (a composer not ready yet, a conversation not listed yet) waits as the last
  report did, for the page's next report or the press's own refresh, and asks the page again each time, so no older
  report ever replaces a fresh answer. Every answer, at the press or later, is accepted by one rule: it is dropped
  after the cutoff or once input followed the release; input after the ask reads again rather than taking an answer
  the input may have changed; a recipient must be in the window the take started in, and so must a problem that
  clears it. A window counts as an app's only when the window server says that app's process owns it: an installed
  web app's process can name its browser's window as the focused element's window, so the press then walks the
  on-screen windows front to back and takes the first ordinary-level one when the app owns it. When that window
  is not the app's, or the foreign window itself comes first, the press window stays foreign: insertion still
  compares it, and the take checks only the process. The dropped read's fact names each window's owning pid and
  marks a foreign press window. During an Agent take, input while the user still speaks reads again, one read at a time; a read that
  does not answer (another app in front, no answer in time) keeps the target it had, and input after release reads
  nothing. A take that ends with nothing focused, when the last read answered for another window than the take
  started in (the host's window check, or the take's own window check, dropped it, or its page problem came from that
  window), says the window changed after the press; an unanswered read or unobservable input still speaks first.
  History's "Front read" fact says whether the front came from the host's report before the press (and its
  age) or from a read (when, and whether input made it read again). A take, `check on` or rename that ends with no
  conversation in front after a fresh read, or that names its conversation while a front read was dropped or never
  judged, also records the page's last report (with the `seq` and choices the page pushed, as a read answer carries) and the window's address, what the read
  answered (with the page's `seq` and choices, when it was sent after the press and how long it took) and the check
  that dropped it ("Front read dropped by": the host's page-address match or window check, the hub's `inFront`
  guard, a hold reason, a restarted copy's recovery, the take's input and timing checks, or its window and listing
  check). Each read keeps its own record and a drop is written on the read it judged, never over an earlier reason;
  the take shows the last read that answered with a conversation (else the last read) and how many reads there were,
  so a later read that goes unanswered or finds several boxes never hides the answer that was dropped; a read that
  was taken and then cleared by a later read's hold reason is marked with that reason. A read whose answer arrived
  while the host was still re-checking the window when the take stopped waiting is recorded as pending, from the
  host's latest read when the take ends before its reader does; such a read that the host finished checking is
  marked as never judged by the take. The host's address-match and window drops, the hub's `inFront` drops of a fresh read,
  and the take's window and listing drops log one line each at default level. Unobservable input confirms nothing, and every
  path that needs the front (delivery, `check on`, rename) says so with the Accessibility action. The HUD, help and
  delivery read the same captured value. A keyDown a Carbon hot key consumes never reaches the app, so it is not
  input. There is no remembered recipient: `open`, `check on`, and rename change nothing about later takes, and
  `select`/`choose` are ordinary message words. An address alone, or followed only by `please`, holds. `ask` always
  sends, so a question put to the agent never becomes a local status answer; an unknown name after `ask` followed by
  a question holds rather than falling to the conversation in front, except after `the`, where a word that names no
  conversation is message text by design.
- **A status check is an explicit command, never a question.** Only a whole take starting with `check on`
  (or exactly `who needs me`) checks status; every question is a message, because
  questions are what people say to agents. Focus never decides whether a take is a check or a message. An
  unknown target after `check on` holds like any unknown name when it is no longer than a name can be,
  or when, longer, it begins a known name or a title shown only after a verb, such as an
  Ultimate sidebar title; any other longer target is a message.
- **Local controls are whole utterances.** `go back` and `repeat that` act only as the
  whole take, with an optional `please` around them; inside a longer take they
  are text. `cancel`/`never mind` is the other way round: it discards a take, in every mode, only as the take's last
  sentence after other words (`VoiceCommandGrammar.endsWithCancel`), and alone it is ordinary text, except as the
  answer to a waiting choice and in Voice Commands, where nothing is ever typed. A closing `please` is part of the words a text-taking script receives, and is dropped everywhere
  else. A cancel records a Cancelled History entry with what was heard and keeps the words for Paste Last Dictation, so
  it never looks lost.
- **`conversation` and `session` are one word** wherever the grammar takes either.

## One rule, one function

- **Previews, advisories, examples, and uniqueness checks call the same matching function execution
  uses.** A second implementation drifts (word boundaries, case, normalization), and the preview then
  promises something execution does not do.
- **Strip parsed parts out of the original text; never rebuild the remainder.** Re-casing, re-joining,
  or re-normalizing the leftover corrupts content the user dictated (`npm test` must stay `npm test`).

## Agents

The agent bridge (the agent hub, the bridge, the outbox, the terminal routes, the agent adapters and their
connectors) delivers dictated text to another program, so every rule above applies to it, with these sharpenings:

- **Measure the host before designing against it.** Before writing code that calls into a host, try the call
  against the real host: what it does while a turn is running, while a dialog is open, when it is cancelled, and
  whether it can be withdrawn. Write the dated result into this guide, then design. Host behaviour found after the
  code is written is what drives most review rounds here.
- **The main thread waits on the bridge, so a burst across every conversation stays cheap.** The hub reads
  liveness from the bridge synchronously, so the bridge's work per command or per request may grow with the number
  of conversations at most once, never with that number multiplied by itself. A Mac remembering about 1,060
  conversations froze for about 90 s at every launch when each enqueue reassessed every waiting command against
  every registration (downstream, 2026-12-01). After the fix, in a debug test build at 1,000 conversations sharing
  one poll, a burst of 1,000 labels took 0.11 s, the poll that collected them 0.015 s, and no liveness read waited
  longer than 0.11 s (2026-12-01).
- **An Agent take sends; it never leaves words for the user to send.** The whole act is: press the Agent
  key, speak, release. The user does not see the text and does not press Return, and they rely on that.
  Whether the conversation is in front or behind, has a draft in its box, is mid-turn, or has no thread
  yet (a fresh new-conversation page), the take is submitted for them, as close to the same experience as
  the agent allows. A path that fills a box and waits for Return is a defect to fix, not an option to
  offer: someone who wants to read before sending uses an ordinary dictation mode, after “open …” when
  the conversation is in the background. Only when sending is impossible does a take read as waiting in
  the prompt box, and the HUD says so.
- **Work with agents, terminals, and multiplexers as people normally start them.** Never require a
  launch flag, a wrapper, an environment variable, a named session, or an edit the user makes to
  their own configuration; only what installing an integration sets up itself, and removes again, is
  in bounds. Find each fact from what is already observable (processes, sockets, the tools' own
  read-only commands). A route that only works for one startup style is a bug for every other style;
  where nothing observable identifies a session, say unknown.
- **A host server is not its conversations' terminal process.** Ultimate keeps its server PID for
  project liveness, but its browser conversations have no terminal PID. Reading terminal places for
  that server borrows the launcher's names and delays new conversations. Codex threads can carry their
  actual command-line process, so they still take terminal places.
- **Ultimate's file index is partial.** It omits owned subagents. While the installed connector answers, its `list`
  action is the roster and the one listing rule: the app takes each row as given, with its handle, sidebar title,
  folder, last activity, and whether it is a standing agent or hidden, and keeps no rule of its own. Every writable
  conversation is listed, so a turn in a subagent the user looked away from still reports its reply, but only the
  conversations the user can see are names: the top-level conversations Ultimate's sidebar lists (no
  `parentConversationId`, not in the `ext.conversations.concluded` UI state), and any conversation a page shows a
  message box for, wherever an extension draws it. The listing's `hidden` is only the sidebar's rule; what a page
  shows travels apart from it. Each page report carries the ids it shows. A visible page without focus renews what
  it shows through its existing heartbeat, which runs only while the page is visible, so a background tab and a page
  that died without leaving both lapse. The app reads that set at the take, counting only conversations whose host
  connector reads live, so a project whose connector stopped shows nothing while a sibling project keeps its own. It
  drops a host's copy when the host is turned off, and a conversation from it when it is disconnected, its
  installation retired, or it ended. Settings is told when the set changes which conversations are hidden. A lapse
  past due never re-arms while the app is away, and an older report from a page stays refused after the page's focus
  record is forgotten. A hidden conversation that no page shows is left out of the take's names, shared names and
  rows, of “who needs me”, and of Settings, so a role name dozens of subagents share never reaches the name tables;
  its native address still reaches it. A conversation concluded since the last listing stays a name until the next
  one. The same rule gives the reason a page showing an unlisted conversation cannot take a take. When the connector
  is not installed, is turned off in Ultimate, or has not opened yet, the app lists from the file with only the root
  and the lander left out, so the project stays listed, and hides the conversations that have a parent, since it
  cannot see the page. Once the connector has listed a project, a list call that fails keeps that list and says the
  project did not list, rather than swapping to the file's names for a scan. A conversation the page shows before the
  file has it is listed by the connector, bounded and expiring, so the app keeps no copy of it.
- **Every way of reading the conversation in front keeps one contract.** It holds for each terminal, multiplexer
  and agent app, and a surface that breaks a part of it is a defect in that surface, not an accepted difference:
  - *Ask what draws the screen.* The answer comes from whatever draws the screen the user is looking at, read at the
    press. A server's focus, a remembered report, or a last-focused pane may describe a view nobody is looking at
    (another client, another window, another machine) and never stands in for that answer.
  - *Unknown is not a guess.* A read that fails, times out, or finds more than one candidate is unknown, and the
    take sends nothing. It never falls through to the current, first or last conversation, and no later read
    from another source turns it into one.
  - *Say why, and what to do.* An unknown front ends in “Nothing sent.” after a line that names the app or
    multiplexer and the cause, and History keeps the same line under “Conversation in front”.
  - *Recheck before sending.* A window change or input after the press drops the take rather than redirecting it.
  - *Bound the read.* Every read has a time limit, and running out of it is unknown.
  `RouteConformance` checks the parts a fake process table can show for every terminal and multiplexer route;
  the rest are each surface's own tests.
- **herdr's server cannot see what its window shows, so ask it which window it draws.** herdr's multi-machine view
  selects another machine inside the client: the local server's `pane list` and snapshot still report the last
  local pane as focused, and herdr's own guide says selecting a machine does not retarget commands. The client
  records the selection in `$XDG_STATE_HOME/herdr/client/endpoint-selection.json` (`selected_profile`, the id of a
  profile in `endpoints.json` beside it), but every client shares that file and it changes before the switch
  completes, so it only names the machine; it never decides. What decides is herdr's own published
  `client.window_title.set`: the server sends an API title only to the client drawing its panes, and answers
  `no_foreground_client` when none is. While a remote bridge (an `ssh … remote-client-bridge` child of the client)
  runs, the client's children cannot be read, or the selection names a machine (herdr keeps showing a machine whose
  connection dropped, with no bridge left), the read sets this window's own title plus an invisible code
  (zero-width characters, so the title looks unchanged), waits briefly for the code in the focused terminal
  window's title, and clears it whatever the answer: herdr stores the API title even when no client takes it. One
  check runs at a time per herdr server, because the API title is one server-wide value and a second check would
  overwrite the first one's code; waiting for another check counts against the same time limit as the
  check itself, and a check that cannot start in time is unconfirmed, never a reason to trust herdr's focused pane. herdr keeps the first 200 Unicode scalars of a title, so the title is cut to leave room for
  the whole code. Match the code by its Unicode scalars, not by characters: a zero-width
  character joins the letter before it into one character, so a character search missed the code about half the
  time. Remove any code still at the end of the title before adding a new one: a press reads twice, and a check that
  copied the previous check's code before it was cleared never saw its own. Remove only that trailing code: a
  zero-width non-joiner inside the title is part of its text (Persian uses it). `no_foreground_client` is another machine, named from the
  selection when it names one; a code that never appears in this window is unconfirmed, not another machine, since a
  slow or fixed terminal title looks the same, and its line names the selected machine as the one this window may
  show instead; both send nothing. The code in this window lets herdr's focused pane
  stand. When the socket or the window title
  cannot be read, only a selection naming a machine refuses. Measured on herdr 0.9.3 in Ghostty, 2026-12-11: the
  code appeared in the drawing window on every try (89 to 213 ms with `osascript` reads), never while the window
  showed a remote machine, herdr answered `no_foreground_client` there in under 1 ms, and the invisible code left
  the visible title unchanged. In the app the same day, with a machine connected, a press on this Mac's panes took
  about 280 ms (two checks) and found the pane every time, and a press on the remote machine refused in 32 to
  196 ms, naming it. The API title is server-wide, so the clear also drops a title a herdr plugin set.
- **Confirm the intended session has focus, not a particular view of it.** A session visible in
  several places counts as focused when every view that could be in front shows it; when the front
  view could belong to another session, the answer is unknown, never a guess.
- **A terminal acts as the app its process runs as.** A route may claim several bundle ids; Open, the front read and
  the place script address the one the claimed process runs as. A helper process with no app of its own (iTerm's
  `iTermServer-*` after a restart) is claimed only by a route with a single app; with several, which app owns it is
  unknown, so it is not claimed rather than addressed to a guess.
- **A conversation's app is where it is shown.** The HUD's host icon for a conversation is the app its host last
  verified showing it (Ultimate answers only for the conversation its last verified front read showed, in the window
  that read verified; bb with its build's app), else the terminal the place walk reaches: the first process a
  terminal route claims, the same claim Open makes, past any multiplexer to the terminal its client runs in. It is
  read again at every Agent press, kept only when the conversation's process and environment still match the ones
  read, and forgotten with the conversation. An app with no icon is not kept, from any source. The press and the
  HUD's draw never look an icon up: an icon not cached yet is looked up just after and shows on a later redraw.
  Unknown shows no icon, never a guess.
- **What a bridge message may cause is a contract.** `docs/reference/agent_bridge.md` states it for reviewers. A new
  message kind, or a new effect of an existing one, updates that page in the same change.
- **Minimal agent impact is a release requirement** (`docs/development/principles.md` §10).
  Observation hooks never await bridge work or perform I/O. The one wait is a request the user or the model makes
  explicitly (the read-aloud tool and command): it waits for the app's answer within a bounded deadline, never for
  the turn or for speech, and a timeout promises nothing. They preserve downstream results,
  errors, cancellation, and other extensions' UI; connector failures must not interrupt agent work.
  The Ultimate connector's `KEYSCRIBE_ULTIMATE_TRACE` file trace is strictly harness-only (it uses
  synchronous `appendFileSync` inside Ultimate's server process, logs only allowlisted protocol
  metadata without user/reply/problem text, and is never set in normal operation).
- **Idle means asleep.** Background work runs only while something needs it, never on a fixed tick. A command
  waiting for a connector that is not polling wakes nothing until that connector polls, and a later label or
  quiet/admit for a conversation replaces the one still waiting, so what waits stays bounded. A parked poll keeps its
  connector live only while its connection is open: a connector whose process ends closes it, and the bridge drops
  the poll then rather than at its deadline, so a stopped bb server stops counting as holding its threads within the
  active window. Nothing touches parked connectors on a timer. A connector outside the app wakes its agent only for
  events too: no repeating timer (`SourceInvariantsTests`, which lists the page timers still allowed), and a
  ready-file folder watch rather than retries while the app is closed where the agent's runtime offers one; a tick or
  a poll does work only for sessions with a command waiting. Periodic rescans run only while Settings is open, and
  the Settings conversation list is built only then, so opening Settings lists the latest roster. Terminals are
  described only for a list being built, so on opening the rows appear first and their terminal names follow; that
  is the accepted cost of a closed Settings doing no work. Otherwise nothing wakes on a period, and a rescan asks only
  the sources the event could have changed. A hello, title, turn start, turn end or prompt in one conversation
  rescans nothing and changes only that conversation's row unless what changed feeds names; a source that cannot
  answer from memory is rescanned alone (Claude Code, whose state is its session registry), so a host's titles still
  refresh on turn events. A scan that started before an event never puts back the state the event replaced.
  A request for a rescan made while a round is starting or running is never dropped, and a press waits only for a
  round that asked every source. The hub also rescans at a press, and once a connector that hung up still does not
  read live an active window after its own hang-up (a connector that replaced its poll, as Ultimate does when its
  members change, is never reported), which also drops the cached listing of a host whose connector it was, since a
  host's conversations have no process of their own to watch; a title a source reads after the event (such as a
  title Claude Code wrote after a turn ended) changes that conversation's row without a rescan. A candidate that no
  connector announces is therefore found at the next press or while Settings is open. A connected conversation is no
  reason to scan quickly: its connector reports its turns, and a rescan every second while one was connected cost 12
  to 15% CPU on a Mac running about 980 processes (2026-11-20); a rescan every 10 seconds still cost about 0.14% of a
  core in a profile with about 430 listed conversations (2026-11-24).
  Bridge events reach the hub in batches, and a press takes in whatever is waiting before it reads the
  conversations. A burst of hellos with their titles (an app launch, a host restarting with hundreds of
  conversations) costs one roster rebuild, at most one place read and one rescan. A burst of 430 hellos with their
  shown events took about 78 ms when every event settled names on its own, and about 9 ms once they settled together
  (debug build, 2026-11-25). A prompt a connector reports is kept while that connector reads live, not only once its
  conversation is listed live, so a prompt reported in a hello, or before the conversation's first scan, still holds
  the next dictation.
  The roster is rebuilt only when its inputs, its names, or which name-remembered conversations still run changed,
  and inputs that differ only in what a row shows and no name depends on (state, generated title, setup, connection,
  host) change those rows without reassigning names. `AgentHubRowRefreshTests` replays random events (turns,
  prompts, hellos, titles, another conversation's connector going quiet, a session no scan lists, time passing) on
  two hubs, one of them always rebuilding, and compares directory, labels, attention, change notices, open prompts
  and forgotten sessions after every event; held dictation and receipts are not in it. In a debug build with the test
  transport, as measured 2026-11-27, at 800 listed conversations: a burst of 800 hellos took about 0.8 ms each (4.5 ms
  each before rows were updated alone), and a turn event that changed a state about 0.5 ms (2.4 ms before); most of
  what is left is building the liveness snapshot, which still grows with the roster. A name change still reassigns
  every name, since one conversation's new name can change another's. In a release build with 430 listed
  conversations, as measured 2026-11-25, a turn event that changed one state took about 0.50 ms (1.27 ms before
  remembered names were kept as the directory changed), and an event that also changed a name about 2.2 ms. A press
  refreshes, reads places and freezes the roster only when an agent mode is eligible for it; the refresh stays,
  because a connector that resumes polling without a hello reports no event. A press reads every conversation's
  place, and so does a timer, only while Settings is open. Otherwise a place is read only when what the read would
  ask changed: a conversation newly listed, its process, or the environment its hello reported, and only for those
  conversations, so a hello from a conversation already read reads nothing. A terminal read is AppleScript or a CLI
  per surface, measured at about 4% CPU around the clock when it ran on a timer while a conversation was connected
  (2026-11-11).
- **Bound background work across failures and reconnects.** A timed-out request still counts as
  outstanding until it settles. Idle checks, retries, queues, timers, and stored receipts must not
  grow with session age or failure count. Nor may what the hub keeps per conversation grow with how many
  conversations came and went: each refresh works out once which conversations ended, those no longer listed by
  any source (an agent hidden inside a host's conversation is still listed) and no longer connected, and drops
  what it kept for them, so a conversation is asked to say hello again at most once while it stays listed or
  connected. The conversations considered are those the hub keeps anything for, read from what it keeps rather than
  noted where each piece is stored, so one that greets and goes before any refresh, or that a late answer to an
  earlier request names, still ends. A host conversation an agent inside it waits for is kept only while that agent
  is listed or the conversation is connected. What connectors reported is filtered only when a conversation ended or
  the conversations the user disconnected changed: with 430 greeted conversations that took a turn event that
  changed one state from about 0.71 ms to 0.64 ms (release build, 2026-11-25). The directory keeps the names of
  conversations that may come back, dropping whole older departures first once they pass a limit; the newest
  departure is kept whole even past it, and a listed conversation holds no such name.
- **Validate connection identity on both sides of the bridge.** Recheck session, connection,
  expiry, and cancellation immediately before acting. Reconnection holds stale dictation for
  review; it never grants old queued commands permission to run again.
- **A connector that stops trying stops only until the app launches again.** A plugin whose hello is refused (another
  protocol, or an installation the app does not admit) goes quiet for that launch, then says hello
  once to the next launch the ready file names; only a retire, or settings that name another installation when it reads
  them, ends it until the agent reloads it. A hello answered with any other error is tried again with growing waits, except by Pi's
  connector, which takes it as a refusal. A bridge it cannot reach is retried with growing waits and at once when the ready file names
  a new launch, never given up for the rest of a launch (Claude Code's connector alone gives up on a launch whose socket
  refuses it or is missing), and a throw inside the connector's poll or send loop pauses
  and carries on rather than ending the loop (Claude Code's loops have no such guard yet). A bridge that stops removes the socket file only while it is still the
  one that bridge bound, so an earlier launch quitting after a later one started never cuts the later one off. Pi's
  connector shows each stop in the agent's status line with what to run, bb's and Ultimate's write it to their host's
  log, and Claude Code's shows nothing; the app logs every refused hello with the agent,
  session and reason. A take to a conversation whose connector is not connected names that agent's reload or resume
  step when its connector is set up, and only then, since a reload does not install a connector.
- **A conversation's label in the agent's status line clears only on events that end the connection, never because a
  request failed.** A lost poll or event, a cooldown, or a reconnect to the same app leaves the label in place. The
  label goes when the app quiets or retires the connector, when the session ends, or when the connector learns the
  app is gone: its ready file is missing or names no launch, the socket is refused or missing (bb keeps its labels then,
  until the ready file goes or names another launch), or the hello is
  refused (for Pi and Claude Code, answered with any error). Ultimate shows no label while it is disconnected for any
  reason. A read or request that fails any other way is uncertain, not gone: the connector retries with its
  backoff and keeps the label. Claude Code reports these failures only in the error's message, as `failed: ENOENT`
  for a missing file or socket and `failed: ECONNREFUSED` for a socket nobody listens on, with no `code` (2.1.334,
  measured 2026-12-02); Node puts the same names in `code`. A stop notice may replace the label. Each hello reports the label the connector still shows (`label`), and the app sends one only when it
  differs, so a reconnect redraws nothing. When the label used to clear on every lost poll, it blinked about every
  30 s in Claude Code. The Claude connector keeps Claude Code's own fetch cutoff on its poll, which ends a poll the
  app still holds after 30 s with `aborted: no complete answer within 30000ms` (2.1.334, measured 2026-12-02): that
  is a lost poll, so the label stays and the connector says hello again. The cutoff is kept on purpose: it bounds how
  long a connector that lost its connection waits on an old poll before it retries. A Node `http.request` over the
  socket waited out a 320 s hold, with only a `timeout` event at 5 s (Node 26.13.1, 2026-12-02). A connector keeps
  one poll at a time, so a hello from a connector releases a poll it left parked under another of its sessions
  (`/clear`, `/resume`): the new session is served at once rather than after the old poll's hold. One poll answer
  carries every ready command for every session the poll covers, so it is capped below the smallest answer a
  connector accepts (`AgentBridgeCodec.answerLimit`; the Ultimate connector drops one over 512 KB): commands go in
  order within each session, whole, until the next would not fit, and the rest wait for the connector's next poll,
  which follows at once. The cap leaves room under 512 KB for the answer's envelope and session ids.
- **Reply text is in memory only.** A turn's final reply crosses the bridge bounded, for the spoken result of a
  turn the user's dictation started or that the user asked from inside the agent to hear; it is never written to History or logs, and the only place it may go is
  the AI service the user chose for summaries, after redaction, together with the dictation the reply came right
  after, which the hub holds in memory for its recent deliveries only. A connector reports what a reply came after
  (`turnComplete`'s `from` and `prompt`) only from what its agent tells it; a message it cannot place or identify is
  left unnamed, never guessed. What was read aloud is the one exception, and only
  once it is audible, or once it is shown when the voice is Off — text only: History keeps that line as heard, in its
  own field, never in `heard`, `transformed` or `result`, so nothing that learns from the user's
  speech reads it. It joins the dictation that asked for it only when that dictation was kept, and otherwise stands
  alone only under the Agent mode's History choice. It is still never logged.
- **The log says what became of each reply, never what it said.** `SpokenResultOutput` notes, as public `agents` log
  lines, each reply queued, read aloud or shown, and each one not read with its reason (the same reasons History
  gives), naming only the request the take sent and the agent's kind. Conversation names, handles and reply text
  stay out of every line, so nothing private has to be hidden for the line to be read. Notices and answers to a
  check are not replies and are not noted, and a reply that arrives while reading replies is off never enters the
  queue, so it is not noted either.
- **Text only changes delivery, never the queue.** With `text_only` on, an item is shown instead of spoken and held
  as the playing item until the panel reports it closed, so relevance, order, supersession, the in-front skip and
  stop all stay the code paths a spoken reply takes. A shown item waits while dictation is busy or the panel is
  taken, and dictation becoming busy closes the one shown, because there is no synthesizer to stop. When an answer
  takes the panel, the shown item goes back to the front, so an item is never left playing where nothing shows it.
  Never advance the queue on a timer of its own, and never load the voice or lower other audio for a shown item.
- **Spoken audio is in memory only, and follows History.** Each reply the natural voice makes is held as one
  attempt: the text sent to the voice, the exact WAV handed to the player, the voice's details, and how playback
  ended. The attempt is linked to its History entry only once that entry's write reports success, which is also when
  "Last Reply in History…" moves to it; a failed write or a take deleted meanwhile links nothing. An attempt no entry
  holds is dropped when its playback ends, so repeats, notices and previews keep nothing past it. Every attempt is
  removed an hour after it began on a timer, not on the next lookup, and that is why retention pruning needs no link
  cleanup: retention drops only whole days, the shortest choice outlasts the hour (pinned by
  `TakeReporterTests.everyRetentionChoiceOutlastsHeldSpokenAudio`), and even a hand-set shorter value is bounded by
  the same timer, and count and bytes are bounded too; deleting the entry or quitting drops it at once. Nothing
  reaches disk unless the user chooses **Save Generated Audio…**, which exports the held bytes and never makes the
  audio again, or the reply is kept for diagnosis (Sounded Wrong, "that sounded wrong", or Render Again), which
  writes the held bytes of every sentence played beside the entry; History's **Play** (or **Play Generated Audio**,
  for a rejected take) plays those same bytes through the silencer, and records nothing. History playback switches
  between those bytes and the macOS voice inside the silencer's claim, so a reply queued behind it stays queued
  instead of starting and being cut off. The diagnostics report lists the recent attempts' metadata without their
  text. Why the macOS voice read a reply is fixed wording, so it is kept with the entry (`spoken_reply.reason`); the
  audio is not. Attempt text, phonemes and normalized text are content: never log them.
- **A spoken reply check runs only when asked, and never outranks a dictation.** Check Audio in History, or Check
  beside a saved render, runs speech recognition on the natural voice's generated audio; it diagnoses the voice, not
  the recognizer. Nothing checks in the background, and Render Again only renders. A check is refused while a
  dictation runs and otherwise transcribes the whole WAV in one pass, as the threshold was calibrated. A commit waits
  until the check's engine call really returns, with no cap and no fresh gate: the engine would queue the dictation
  behind the check anyway, so a cap or a new gate only turns the wait into a lost recording. The HUD shows that it is
  waiting for the check, stalled after a while, with Discard Dictation and an Escape claimed without key focus, since
  the wait can be long; either discards the take. Only a check that entered the gate holds a commit, until its work
  really ends, so a refused check never holds a later commit. A check keeps nothing by itself; only calibrated
  checkers show the advisory. In Agent mode, "that sounded wrong" on its own is a command only while Read Agent
  Replies Aloud is on and a reply has been heard; anything else, including a message addressed to a conversation,
  reaches the agent.
- **One synthesis at a time on the natural voice.** Replies, previews and the install check share one gate, held
  until the work truly returns, not when it is cancelled or times out. Anything that finds it busy (a reply right
  after a stop, or a preview) waits a bounded time for the earlier work to settle, inside its own deadline, and only
  then goes to the macOS voice; the cap on unfinished syntheses keeps a wedged one from making every later reply
  wait. Removal closes admission, including warming, before it waits. The output device is read off the main actor
  and only when the natural voice made audio. Audio with invalid samples, none, or no audible level never plays. That
  audio check cannot tell intelligible speech from right-length noise, so never word a fallback as having detected
  garbling. The voice library also checks two of its steps (postAlbert and alignment) for an empty result, an output
  more than half exact zeros: it reads the output again, then runs the step again, and only then gives up, and the
  macOS voice reads the reply. Say what that checked, an empty step result, not that the speech was garbled. Each
  render's report records the result (`SpokenStepCheck`), fixed or not.
- **Clipboard files reach an agent by path.** In an agent take, copied files become their paths, and an
  image or PDF is saved to a folder of the app's and becomes its path. Saved files past their age are pruned at
  launch, periodically, and on each save. A saved image also rides the `submit` command's `images`, and is sent only
  to a connector whose hello announced `images`; a connector reads each file just before submitting, and one it
  cannot read is left out while the path stays in the text. A send the agent rejects later is reported as refused.
- **An agent take is delivered whatever field has focus, a password field included.** The text goes
  to the agent the user addressed, not into the field, so the secure-field policy that keeps a dictation
  local does not stop it. The take is still left out of History (`design.md` §4.7), and the turn's reply
  can still go to the summary service like any dictated turn's.
- **Removal preserves user data and unrelated agent configuration.** Revoke the setup's installation
  first, retire its loaded connectors without waiting for them, verify uninstall state in that same setup,
  and keep partial cleanup safe to retry; retrying never readmits the revoked installation.
- **A connector is installed into a setup the user chose, never the app's own environment.** A setup is
  the folder an agent loads its configuration from, found from each conversation's own process, a connected
  conversation's installation (the hello's `installation` names the enrolled setup it was installed in, so a Pi whose
  process cannot be read still has its folder), the folder variable in the user's login shell, an enrolled setup, or
  a folder the user chose. A relative setup variable is resolved from that process's working folder. Every operation
  takes an explicit `ConnectorTarget`, and a command run for it gets that setup's variable set (or removed for the
  default) explicitly. Every agent and tool command runs from `ToolCLI.workingFolder`, a folder inside the
  home folder but never the home folder itself: run from home, removing a plugin from another Claude Code setup also
  removed it from the default one's `~/.claude/settings.json`, and run from a folder inside home it did not (Claude Code
  2.1.329, a throwaway home, 2026-11-20). Inside home rather than `/` keeps what a version manager's shim finds by
  walking up from the working folder, such as a `.node-version` in the home folder. Discovery never installs or
  enrolls; only the consent sheet does. `SourceInvariantsTests` pins where a setup variable may be named.
- **Installation authorizes a setup; exclusions take conversations back out.** Every current and future
  conversation of an enrolled setup connects, except those the user disconnected (saved in `names.json`). Check
  exclusion at the bridge (a quiet hello carries identity only, later events are
  dropped), in the connector immediately before it submits (a submission held for the keyboard is refused
  once the conversation goes quiet), in the hub before every hand-off and after every wait, and in the take
  before any rewrite. Saved choices that cannot be read admit no conversation; a disconnection that cannot
  be saved still holds for the session and says so. Uninstalling a setup silences spoken replies for its
  conversations exactly as Disconnect does.
- **A disconnected conversation keeps its name.** The directory names connected and disconnected
  conversations together, so disconnecting never renames a conversation and no other conversation takes its name.
- **A disconnected conversation in front is still the front.** Its own connector is silenced, so the host's
  connector names it through a conversation that is still connected, or the page names it when asked directly. A
  report of it stands only while a connected conversation of that copy is still live to correct it; once none is,
  the copy answers as not connected. It names the composer in front, never the page's conversation, so a side chat
  is never mistaken for its parent. Nothing is ever delivered to it: a take or `check on` says it is disconnected,
  and a rename changes the name the user says while leaving the host's own title alone. Never answer "no
  conversation" for it, and never fall to another conversation.
- **A tie goes to the closest conversation.** The parse is unchanged: the longest match wins, and a whole name wins
  over a part of one. Only when several names fit the same words does closeness decide, by one rule that sends,
  `open` and `check on` share: the conversation in front first, then one a page shows, then a standing agent, one
  dictated to lately, or one the user used lately, then the rest; within a group, the first name alphabetically.
  Because the conversation in front decides a tie, a tied take waits for the front read like an unaddressed one. The
  stamps live in `recent.json` beside `names.json`, written off the main actor. Only the user's own acts count: a
  conversation is used when the user types in it (for Codex, a turn started with a prompt the app did not send),
  opens it by voice so that it is the one selected, or renames it by voice, and dictated only once the hub accepted a
  take for it (sent or queued, including a confirmation that arrives after an uncertain receipt). A conversation an
  agent starts is never close for having just appeared; one a take started is dictated once its host matches the
  start to it, and both times follow a conversation whose id moves. A file not yet seeded, as after an update, is
  seeded once, off the main actor, from History's Agent takes recorded as sent or queued within the dictated window,
  keeping any newer time and following each id to whichever of its linked forms, hosted or standalone, is listed
  now; a History that could not be read leaves it unseeded for the next start. Times past their window are dropped at
  start and on each change. A hidden conversation sorts after the rest when names are handed out, so one the user can
  see takes a plain name before subagents that share it.
- **A spoken recipient never falls through to the conversation in front.** An unknown one holds and asks,
  like any unresolved target; one that fits several names goes to the closest of them, then the first
  alphabetically, except a place label several conversations share, which asks. The shared labels are frozen with
  the take's names and used by both the parse and the resolve, for messages, open, and questions alike, so a bare
  label said without “tell” asks too instead of becoming a message. Names a place read produced during the recording
  are added for the same frozen conversations only: they never replace a frozen name, add a conversation, or change
  the conversation captured in front and the rows. A take's name work runs on the main actor, so it must stay linear
  in the names: name tables are worked out once per take and name keys are compared as sets, never name against
  name. Pairwise comparison held the main thread 30 to 40 s per take at about 820 Ultimate conversations
  (downstream, 2026-11-27); 1,600 names now take under 0.1 s in a debug test build (`AgentSnapshotScaleTests`,
  2026-11-27). Whether a place label is qualified is decided per spoken label, across every place that has it, not
  per container. A qualified place name stays once given (`cos claude` keeps its qualifier after its sibling closes,
  and across an app restart through its remembered name), because the user may have learned it and the words after a
  name are the message.
- **A conversation's name is the one the user sees.** The order is a KeyScribe
  name, what herdr shows on its pane (its title, then its pane label), the name the user gave
  the agent in herdr (read from `herdr agent list`), the agent's own user-set name, the
  user's label for its place (read for herdr, and for tmux, Zellij, Ghostty and iTerm by a walk over the terminal
  routes; the readers are joined innermost first and any unknown answer is unknown: tab, then workspace), then the
  folder. A terminal read that fails is unknown only for a conversation that already had a place, and
  absent otherwise, so a hiccup keeps names but never holds dictation for one that had none. A terminal app
  read that fails or is not allowed (an undecided Automation grant counts as a failure) drops only that app's
  labels and reuses its last answer; it is never unknown, so an app the user
  has not yet allowed never holds dictation. The walk goes on
  past herdr through its focus route to the terminal around it. Each label carries its surface's own word. The walk
  takes the agent's environment from its connector report, because an agent that rewrites its process title (Pi)
  cannot be read from outside. A terminal app is scripted only through the passive read, which never asks
  for Automation. A label that
  cannot be said falls through to the next one. A place label is joined to its conversation by the
  session herdr reports for the pane, and only for a pane where herdr reports no session, by the pane id in
  the agent's environment; a pane id is only meaningful with its server's socket, so every place is keyed
  by socket. The environment's pane id is resolved through herdr's own `pane current` with that id as the
  caller's pane, because herdr gives a moved pane a new id and resolves the old one only for its caller.
  Labels are read off the main actor, each command under a timeout, and never awaited by the agent. An unknown
  answer keeps the labels last read, so a name is never lost to a failed read, and records when reads stopped
  working, from the first failure, which Settings and the Rename sheet show beside the conversation instead of
  blocking on it. A conversation never checked, with no cached place, keeps its last name, so a failed first read
  after launch keeps remembered names. A take waits briefly for a read already running only when it is resolved,
  and never for Go back or Repeat that, which name no conversation;
  if a read is still running then, or any listed conversation has no completed read yet, a
  take that would go to the conversation in front is held, because its leading words may be a name a first read
  did not deliver (a new conversation whose pane already has a label). A read that completes, even unknown,
  never holds: a pane renamed during an outage and then addressed bare is the one case left, and the receipt names
  where the take went. Holding instead would block the main path for the whole outage, and some outages are
  permanent (a herdr without `agent list`, an environment pointing at a dead herdr socket). A lookup is found,
  absent, or unresolved: two panes claiming one session, a pane claimed by another session, or an
  unreadable listing or environment is unresolved and keeps the labels last read; only a good listing with
  no pane for the session, or herdr reporting the pane gone, removes them. Unreadable never means unnamed.
- **A place reader emits only names the user can see and provably set.** Each surface gets a reader behind
  `AgentPlaceReading` that emits `AgentPlace` labels by level; the directory and the resolver stay
  surface-blind, so a reader never implements addressing. Everything one surface needs, its focus route and its
  names, lives in that surface's own `Integrations/<Tool>/` folder (in `KeyScribeKit`, and in the app for a reader
  that runs commands); only the registries and the composition root list them, and
  `SourceInvariantsTests` pins it. A label must be shown by that surface's current
  configuration (tmux with its status line and pane borders off shows none), must be one the surface keeps
  apart from the title a program writes through OSC 0/2 (which Claude Code and Pi set to generated text, so
  it is never read: herdr's `terminal_title`, and Terminal.app's custom title, assumed but not yet checked to receive it: run
  `KeyScribe --title-probe` with Codex in Terminal.app and record what it prints before relying on it), and must be
  joined to the conversation by its tty, pid or environment. An outer title that mirrors the active inner
  pane belongs to that pane alone, never to every conversation behind it. `.title` is for a separate,
  hook-set display field; `.agent` for a handle the surface's own commands target. A new reader is checked
  against the surface's real output first, then by hand: name the place and say it, let the agent retitle
  itself and confirm that is not a name, rename the place and confirm the name follows.
- **One shown name; other names by kind.** Each conversation's other names are frozen with the take, each with a
  kind that says what it may do: a pane label or herdr agent name reaches it like a name and beats a shared place
  label; a name of uncertain provenance, a pane title that lost or the agent's own name a herdr name outranked,
  reaches it only when said in full after “tell”, “ask” or “open” (and after `check on`), never in part, since such
  names are task phrases everyday instructions start with; a tab or workspace label of one conversation holds. One
  other name two conversations have asks; one equal to a shown name is dropped. A herdr agent name is grouped only
  with other agent names when deciding whether it is shared.
- **A conversation keeps answering to the name it had just before.** Whatever displaces the name it answered
  to records that name as its previous one: a rename, Use Default Name, the agent's own name, a
  place label that changes or is first read (a tmux session read once the connector reports `TMUX`), and a
  remembered name that loses to such a label on the first read after a restart. An automatic change keeps only
  the name it replaced; a rename also keeps the previous name it found unless the name it replaces is one the
  user chose, so a name the user was using is never pushed out by a label they did not set. Previous names are
  saved with the remembered name, under the same pid and start time (a host's conversation: under its id), so they
  survive a restart, an update, and a connector reinstall, and move with a chosen name when the session id
  changes. A previous name reaches its conversation only while nothing else answers to it: one that is another listed
  conversation's name, or a remembered name still held for one, is that conversation's alone; one that is a place
  label several conversations share asks, as the label does; one several conversations had is a shared name that
  asks. All of this is derived in one place, from the names, place labels and previous lists, and routing and the
  saved file read that one result, whose previous names never hold the current name.
- **A closed conversation keeps its name in the file, never from an open one.** One rule covers names the user gave
  and generated ones: an unlisted conversation's name is held only while that conversation may be open, which is
  while its process runs, or while its host has not answered yet and is neither turned off nor known not to be running
  (`AgentHost.isClosed`). A terminal session shown inside a host's conversation holds none. The saved `remembered`
  entry is the one record of that. A given name beats an agent's own whichever is listed first, and no two
  conversations are ever given one name: Rename adds a word to the closed one's at once. A closed one's generated name
  goes from the file when an open conversation takes it. So the outcome never depends on which scan answers first
  (`AgentAwayNameTests`).
- **An integration owns its own conversation ids; shared code never reads one.** An integration whose
  conversations have ids people say (a numbered branch, a ticket id) registers an `AgentNativeAddress` on its
  descriptor (`AgentHostIntegration.addresses`, or `AgentIntegration`'s for a terminal agent): a pure, synchronous
  function from the words after the verb to a native id and how many words it used, or to "mine, but no valid id".
  It never sees the roster, the command or the message. Shared code freezes the take's native roster with
  the names (connected and disconnected conversations with their current name, every
  other name that reaches them, and the same workspace the directory names them by; a workspace settled after the
  press fills in a frozen conversation's, and no conversation joins after the press) and decides everything else in
  the address parse: one conversation sends, several ask by their
  current names, none holds and is never taken for a shorter name or the conversation in front. A reading competes
  with the name match by words used: the longer wins. On a tie with an exact name, a reading that found no
  conversation yields to the name; otherwise the name's conversation joins the reading's, so a default name equal to
  another project's address asks instead of picking one. A tie with a partial name goes to the reading. Readings of
  the same length from different integrations are pooled, so registration order never matters. A leading workspace
  label narrows a reading to that workspace's conversations. A reading that ends inside a spoken word holds. The
  reading also runs on the user's replacements and dictionary (the address reader), as names do, and word by word
  only when they change the first words. A reader is active
  while its integration is turned on or its agent has a listed conversation, so an address still holds while
  discovery is empty or unreadable, and its words mean nothing to someone who never turned it on. Spoken numbers
  come from `SpokenNumber`; each integration picks the forms it accepts, and an "and" continues a number only after
  "hundred" or "thousand". Settings' shorter-name hint runs the same parse with the same roster. A conversation
  whose own default name is another project's address (an untitled branch beside a titled one with the same number)
  is named by its project, so the name it shows always reaches it.
  `SourceInvariantsTests` keeps `Int(…native)` out of shared code.
- **A title the agent generated never becomes a name.** An adapter reports what it knows to be generated as
  `AgentTitle.generatedTitle`, and a connector-reported name equal to it is ignored for naming.
- **A spoken recipient is matched as heard first, then as the mode's replacements and dictionary read
  it.** The reading only picks the name; the message after it, near misses, and ties come from the words
  as heard. A reading that covers more spoken words than the name heard as said wins, as the longest name does
  when heard (“ultimate sixty one” reaches `ultimate 61`, not `ultimate`). A correction never picks between
  names: when the words as heard sound like another live name too, the address stays as heard. A name made of the
  first words of the name read is not such a rival (the longest name decides between them), and a reading that only
  writes numbers as digits is exact, not a correction, so this check does not apply to it. A take that a whole-utterance replacement owns is never
  corrected into an address; only a name said as it is addresses it. Accepted edge: at the start of a
  longer take, replacement or dictionary output that equals a live session name addresses that session.
- **Cancel withdraws the request itself, not just its HUD.** A message the user cancelled must not
  still send, and a cancelled message must not stay visible as if it will.
- **A request that waits on one reply goes through `AgentPendingReplies`.** It routes each reply by the request's
  id (a prompt-box check by its own id), ends the wait at its timeout, and unwinds every wait when the hub stops.
  Each kind of request says at its call what a reply and a
  timeout mean for it, and one rule for a cancel and for a disconnect: keep waiting, or end, withdrawing the request
  and answering by whether a connector had already collected it. A send ends as not sent when it was withdrawn
  uncollected and as unconfirmed when it was collected, so an interrupted send is never followed by another way of
  sending it; a read-only check or a focus ends the same either way, so a late “ready” can never press Return;
  starting a new conversation through another one's plugin keeps waiting through that conversation's disconnect.
  A new kind of request adds that mapping, never its own store, timer or disconnect handling. A message's receipt
  is not one of these: it follows the outbox's own retries and hand-offs.
- **A disconnect ends every send already under way, and a reconnect never revives one.** Whether a conversation is
  excluded now loses a disconnect that a reconnect already undid, so a send carries one authorization from the moment
  the take chose its conversation: a release, a requeue after a busy refusal, a retry and
  the prompt box's Return all compare against that one value, never a fresh one read later. A send holds only while the
  hub runs, the conversation is not excluded and it has not been disconnected since. A host gets it as `stillWanted` on
  `AgentHost.deliver(…, stillWanted:)`, together with its own task's cancellation, so a timeout, a cancel or a stopped
  hub ends it too, and checks it right before each side effect (bb's CLI launch, each of Codex's `turn/steer` and
  `turn/start`), answering withdrawn when it no longer holds. Because the write or launch runs on the transport's own
  queue, the send also carries an `AgentSendAuthority`: disconnect, stop, a cancel and the receipt deadline
  revoke it, and the transport checks it under a lock immediately before each socket write or process launch. A host
  binds it around its send call alone, so a read never carries it. Every write or launch checks it afresh, so a
  second attempt under one send (Codex starting a turn after its steer was turned down) is stopped by a revoke that
  landed in between. The same token is the host's `stillWanted`. A disconnect also drops every
  per-conversation record a late answer could act on (steers awaiting their outcome, words left in the prompt box, an
  unconfirmed hosted send), and a send that lost its authorization neither follows the reply nor confirms later. A host
  that has not adopted the `stillWanted` form keeps the older `deliver`, which the default forwards to.
- **An agent that takes messages during a turn gets the dictation at once, wherever it is.** A connector whose
  hello lists `steer` (Pi's, which sends with Pi's own `deliverAs: "steer"`) and bb (`--mode auto`) put the message
  into the running turn the way typing there does, with no keystroke, so focus plays no part. It is handed
  off only while the agent works rather than waits on the user and nothing for that
  conversation is held or still being handed off; a held message is released to it the same way, oldest first,
  once the earlier one's receipt arrives, since a steer starts no turn. Pi takes a steer in only after the running
  tool calls finish, which can be minutes, so the
  connector confirms the receipt when Pi's `input` event accepts it, with no turn, and names the turn only when the
  steer enters the conversation, as `absorbed` at the `message_start` Pi emits while draining steering messages into
  the run (`agent-loop.js`). A steer Pi carries into a new run belongs to that run; a run that starts without a
  prompt digest keeps waiting for the `absorbed`. A later extension can still consume an
  accepted steer: it reads as sent, and no reply follows it. Claude Code's connector lists no `steer`, so its
  takes for a working conversation wait in the hub's queue for the turn to end (below).
- **In Pi, omp and Ultimate, input that arrives once the agent has answered starts a turn of its own, even inside one run.**
  An extension's message, another agent's, or one typed or steered in after an assistant message that ends without
  a tool call ends the running turn there, so the answer to the dictation is reported at once and is never replaced
  by the reply to what followed; that later turn reports `from: other` when an extension's message started it. Pi
  marks no difference between a message from someone else and an extension continuing the user's request (a stop
  hook, plan-mode's execute step), so a continuation of that kind also starts a turn of its own, and its reply is not
  read as the dictation's. omp tells its own continuations apart (`agent_end` with `willContinue`), and those stay
  in the turn. Input that arrives while the agent is still working (after a tool call) stays in the
  turn, and its reply names no request. The Ultimate connector applies the same rule to the entries it sees
  (`input` after `replied` with a final reply ends the turn there). Claude Code and Codex need no rule: input after
  the agent's final message starts a new turn of the host's own. bb (a Codex-style turn) can take a message into the
  turn while the final message streams; its plugin sees only the thread going idle and the last assistant text, so a
  reply there can still answer a message that came after the dictation, and the cue names that sender when bb
  records one. Ultimate names an input's sender from its entry kind: `pi.user` is the user,
  `board.*` another conversation, `automations.fired` a schedule, and anything else Ultimate submits (a subagent's
  report, a side-chat summary, a watchdog or pause note) is its own note, which never replaces the input already named
  for the turn and alone reads as someone else's. Claude Code's background-task notice (`task-notification`) absorbed into a running
  turn likewise never replaces the input already named for it; a turn it starts alone reads as after a background
  task. A note the host writes itself is never that sender: the cue looks at the last message a turn took that
  the host did not write, so a dictated turn that bb also fed
  a child thread's outcome is still read as the dictation's answer.
- **Pi, omp and GitHub Copilot share one connector core, with an adapter per agent.** In `Resources/ExtensionConnector`,
  `core.ts` handles the bridge and turn lifecycle through a typed agent port. The Pi-family code owns prompt-box
  access, keystrokes, and the invisible mark that carries the core's submission ticket. The installer writes each
  agent's own entry as `index.ts`, with only the shared files it uses, under that agent's folder in `extensions/`
  (the plugin name with the agent's id added; only Pi's keeps the bare plugin name it had first). An entry stays
  inert in the other agent, so a folder both agents load can hold both connectors. The host check takes the host
  for omp only on a positive marker of omp's extension API
  that Pi's has no counterpart for (`arktype` on the API object, as measured on omp 18.22.2 and Pi 1.5.0,
  2026-11-18). Anything else is Pi: omp is never inferred from something missing, and a name both agents' packages
  export never decides it. omp's adapter reads its version from the package omp puts on the API (`pi.pi.VERSION`)
  and reports an empty one when that is missing. When changing the core, run every connector suite that uses it;
  the suite commands are registered in `scripts/connector_checks.tsv`. omp's floor (`OmpCLI.minimumVersion`) is
  the oldest omp the connector has run against, and the copy says so when it reports omp too old. Older packages
  expose the same events and API members back to omp 18.20.1, the first with `session_clear` (packages compared, not
  run, 2026-11-21); lower the floor only after its connector suite and the live omp run pass against that version.
  omp's adapter rests on behavior observed on omp 18.22.2
  (2026-11-18), not on its docs: an idle conversation is never sent a follow-up (omp holds it until some later
  run); a steer is confirmed when its send resolves, which is when omp queues it (omp gives an extension's message no
  `input` event; an idle send resolves only when its run ends); while a tool approval or the `ask` tool is open, a
  dictation goes as an aside (Pi's adapter does not, since every Pi prompt holds
  delivery), which omp delivers at the next step without answering the prompt (a steer would deny
  or dismiss it), and is confirmed the same way; delivery holds while a plan review is open, because omp is idle then
  and any send starts a run that replaces the review; a message omp refuses (its cost cap) is put back in its editor
  by omp, so the connector swaps it for the user's own draft or clears it; a tool approval reports waiting with
  omp's reason for asking as its title when omp gives one (such as a bash safety pattern, a bash rule from the user's
  settings, or a restricted folder; an approval the approval mode alone asks for gives none), and names the tool
  being approved by its call id rather than the last tool started, because omp runs tools side by side and an
  approval arrives just after its own tool's start (an MCP tool is approved as omp's `write` to an `xd://` path);
  omp raises no event for a picker or confirm that one of its own commands or another extension opens, so those are
  not seen: the connector reports no wait and holds nothing for them; a rename raises no event either, so the
  adapter reads the name the user set (`titleSource: user`; a generated title is `auto` and never sent) at run
  boundaries, each time the core's poll returns, and once shortly after the user's input, because a typed `/rename` changes the
  name only after omp's `input` event, once its title model has put an icon on it (470–520 ms later in three
  renames); each read is a name lookup and a compare, and only a change sends anything; an image
  sent with a dictation, idle, as a steer or as an aside during an approval, reaches the model as Pi's does, but omp passes it on only to a model
  its configuration says takes images and gives any other model a note in its place; and only
  an `agent_end` without `willContinue` finishes a turn (omp reports itself idle while background work keeps the run
  open). omp also has no way to load a new connector into an open conversation: `/reload-plugins` keeps the
  loaded extension module, and an extension command's `ctx.reload()` only re-reads the conversation's file while
  aborting its running turn and dropping queued messages (omp 18.22.2, 2026-11-18). So omp has no reload step but a
  resume step, and its copy says to quit a conversation and reopen it with
  `omp --resume`, which loads the installed connector into the same conversation, history and title kept. On the
  Swift side both agents are an `ExtensionAgent` descriptor, so the agent's own folder holds only its rule, CLI
  parsing and the copy that is its own. The rule (`AgentProcesses.Rule`) is the one place an agent's command, folder
  variable and default folder are spelled; the integration, connector and discovery read them from it. The rest of
  the copy is built from the agent's name and reload command, so every agent's wording stays the same. A connector
  whose files are current but whose agent cannot say whether it is turned off is installed but unconfirmed: never
  Ready, never repaired by an update, and checked again by Try Again.
- **GitHub Copilot CLI’s extension behavior was measured on 1.0.129 (2026-12-25).** Copilot echoes the
  submission ticket as `clientTurnId` on `user.message`. Its `delivery: "steering"` joins the active turn;
  `"queued"` starts another turn, even when no idle event intervenes. `assistant.idle` ends the foreground
  reply; `session.idle` also waits for background work. Its permission handler returns `no-result` to see
  requests without ever answering them. The connector holds delivery while a plan review is open: what an
  immediate message does to that review was not measured. Several conversations in one process share the
  terminal; the connector reads `session.getForeground` through the private session connection to tell which is showing.
  Approved extensions also load in `copilot -p`, but the connector admits only `github/cli` with the UI
  `canvases` capability; `-p` had no canvases, so it never connects. Process discovery still uses the same
  terminal rule as other agents: without a terminal it doesn’t list the process; with one it can show it as
  **Not connected**. It does not list Copilot’s extension children as separate conversations.
- **A host says who delivers each conversation's dictation** (`AgentHost.deliveryRoute`): the host itself, through
  its own command or server, or the connector it installs, through the bridge `submit` path with its
  receipts, steering and checks. The hub takes the declared route and never infers it from a delivery result: a host
  that delivers and answers `.unsupported` sends nothing, rather than falling through to a connector. A conversation
  its connector delivers takes images only when that connector's hello lists `images`.
- **A host that knows which turn took a message says so** (the request and the turn,
  as Codex does from the `clientUserMessageId` it sent), and the hub follows that turn's reply by the request. A
  message sent through such a host is never matched by its prompt digest or by
  the turn running when the send returns, so a joined draft or two dictations with the same text never send the
  reply to the wrong take; the digest stays for everything else (a host that cannot tell, a new conversation started
  from a host's page, a draft joined through its plugin). A turn named after it ended still gets its reply: while a
  message sent there waits to be named, the hub keeps each ended turn briefly, with its reply text in memory only when
  nothing claimed it. When a turn ends and more than one dictation could be its answer (one already followed and another
  not yet named, or several not yet named), the hub reads the host's own record of that turn once
  (Codex's ordered `clientIds`), within a time budget, and reads the reply for the last of
  those dictations the record lists; a report arriving during that read waits for it, and a conversation
  disconnected meanwhile gets nothing read. A
  record that cannot be read in time falls back to the dictation already followed, else the first report, so a reply is
  never held longer than the budget. With one candidate the reply is read at once, and the first late report for an ended
  turn claims it. A turn named while another is awaited is followed once it starts or ends, for the message the host
  placed later when two are named into it first. In a hosted
  conversation a turn end claims only the turn it names, and an end without a turn id counts as the turn the hub saw
  start; a connector's turn end carries no turn id and claims the turn awaited. A delivery that stays
  uncertain because the host could not confirm it later is never matched by text and stays uncertain, without a reply
  read aloud.
- **Ultimate is a host whose extension delivers.** One Ultimate process serves one project and many conversations, so
  it lists them from the project's own files (the lock names the live process and
  port, `conversations.json` the writable conversations, including coordinator branches, side chats and subagents;
  the root context and lander are excluded), names each conversation's project as its workspace (a qualifier that
  tells two `@ultimate`s apart by project, never a label that names a
  conversation or answers on its own), and declares its extension the delivery route, so every
  dictation takes the bridge `submit` path with its receipts, steering and checks. The extension
  (`Resources/UltimateConnector/`) runs inside each Ultimate process that loads `~/.ultimate/extensions`, and only one
  whose state home is under the installed setup's `projects/`, so a preview instance stays silent. It
  runs on Ultimate 0.1 and on the versions before it. It ships both page facets: 0.1 loads the Solid one
  (`web.solid.tsx`) and prefers it when both are present, and an older Ultimate loads only the React one (`web.tsx`).
  The server half starts on `onOpen` and ends on whichever lifecycle the host offers: the disposable stack 0.1's
  `onOpen` passes, or an older Ultimate's `onRelease` and `onClose`. Only a checkout older than 0.1 loads or checks
  the React page, so `make check-upstream` never covers it: after changing it, run `make test-ultimate-connector`,
  `make test-ultimate-page-smoke` and `make test-ultimate-live` with `ULTIMATE_CLONE` set to such a checkout. The
  React page can be deleted once no Ultimate older than 0.1 needs supporting. An install leaves the folder holding only the files this version ships, so an
  update removes what an older version left behind.
  `make test-ultimate-connector` with `ULTIMATE_CLONE` set runs that checkout's own `scripts/check-extension.ts`
  against the folder, with the page facet that checkout loads;
  `make test-ultimate-page-smoke` loads the page in headless Chrome and checks what its page half reports
  (conversation, switching, draft, a dialog, leaving and reloading), and `make check-upstream` runs both against
  the newest commit of Ultimate's `durable` branch, with bb's newest SDK. The extension is for the app on that branch
  (`npx ultimate@1`), not for Ultimate for Pi Roam, which will take over that repository's `main`.
  Current files are not proof the extension runs: Settings reads
  an installed extension as not working when an Ultimate project under that user folder has been running past
  a startup grace and the extension's `list` action does not answer, which covers
  the server half only. The page half is judged where it matters, at a take: a project page verified in front
  that has not claimed focus lately holds the take as a page that is not reporting, not as one that shows nothing.
  The focused page keeps one `next` request held, and each one carries its full report, so a server half that
  restarted, a page forgotten during a sleep, or a report that failed is stated again by the next ask: liveness and
  state travel on the same request. The server half answers it at once when a name the page shows changes, and an
  ask whose report is older than one already taken never replaces the newer one. While no connector serves the
  project the request fails and the page backs off, briefly for the focused page so a restarted server hears from
  it at once, up to a short cap so a page is stated again soon after an outage. Ultimate signals an action when its
  request closes, which ends the hold, so a page that dies without
  `pagehide` is forgotten soon after its request closed (15.0 s, against 39.8 s with the signal ignored;
  measured against Ultimate `1c5d0565`, 2026-11-25, by `make test-ultimate-page-smoke`, which checks it). Only the
  focused page holds one, since the page's own event stream already takes one of the browser's few
  connections per origin for each open tab. Any other page reports on change, retrying a report that fails. A page
  with a request held is never forgotten; one with none is forgotten once silent, counted from its
  last report or the end of its last wait, never by a repeating sweep. It
  observes, never hooks: commits for input, reply and placement records and the task graph for busy, so nothing it
  does sits in a run's path and a crash replays nothing. It submits with `whenBusy: 'steer'` and the bridge request id
  as Ultimate's `requestId`, so a repeated command never submits twice, and emits Ultimate's `user.input` event, which
  Ultimate's automations and keep-warm count as the user's own activity. A receipt waits for the input entry Ultimate
  places; a placement and its entry can arrive in either order and before `submit` returns, so the extension matches
  them from whichever side comes last. A standing agent's handle (`@ultimate`) is its name; any other title is a name
  only when it differs from the title Ultimate's summaries generated. An untitled branch is named by the number
  Ultimate shows for it (`ultimate 61`), given as the listing's explicit name so a title the user gives still wins,
  and as the session's `alias`, so it stays one of the conversation's other names once titled.
  The current sidebar title is also an explicit address after tell, open or check on, even when generated;
  the numbered address remains stable. The address reads `ultimate`, an optional `conversation` or `session`,
  and one run of number words, whole or grouped, as a conversation number; the whole run is the number or the
  address is unreadable, so a number that names no listed conversation holds whatever follows it. The page reports the visible writable composer, including
  a side chat over its parent, Tab’s new-side-chat mode (`data-side-mode="side"`, delivered through `start` and
  `side-chat/open` so it never falls into `@ultimate`), and the page URL’s `?conversation=` id; a dialog or an editor
  that is not ready holds delivery with its reason. Focus moving from one box to another is never reported as a
  problem in between; and a page with several
  message boxes and none chosen names them in its problem by the names to say. Focus in any other place that takes typing (a question card’s note,
  the Inbox’s answer box, a search field, a `role="textbox"` editor) holds it too, even beside one
  composer, since a take never goes to a box other than the one with focus and an Agent take never leaves words in a box
  unsent. Focus inside a shadow root is read as its host, which Ultimate's page does not
  use as an editor, and focus inside an iframe is read as the iframe, which is not a text box: with a conversation's
  preview over its message box, a take without a name still goes to the conversation shown. A surface other than the
  conversation view has no message box and says so; the
  page reads the surface Ultimate shows (`useSurface`, `useUltimate().surface`), which a project's `defaultSurface`
  can make the Inbox without the user choosing it. The page reads a draft from the box, or from Ultimate’s
  `ultimate.draft.<id>` storage when the box is not drawn, rather than a page-SDK call some supported Ultimate versions
  lack. Both page facets share their DOM readers through `page.ts`. It reacts to
  focus, typing, composer or dialog elements appearing and any change that moves focus, and re-reads the composer at each heartbeat, so a dialog
  shown by a style change alone is reported within one heartbeat.
  A page in a browser that automation drives (`navigator.webdriver`) or that runs headless never reports focus,
  so a page an agent opens with a browser tool never becomes the page in front, and while the user
  is in another app no page claims focus and reply checks read no window. A visible browser launched by automation is
  therefore never in front either; the user names the conversation there. A page that hides both signals is not caught;
  the host's address check still keeps a take from the wrong conversation, but its reply is read aloud.
  The host keeps only what the connector reported (conversation, page conversation, whether a page is focused or in
  new-side-chat mode, the hold reason) and pairs it with a window at use time through one async path:
  it reads the front window's document address off the main actor, revalidates the front window afterward, and matches
  both the project's loopback port and the URL's `?conversation=` parameter against the report (no cached URL across
  reads). The window matched last is the one “open” raises, remembered asynchronously when a page comes to the front so
  it is known before any press. Reply checks read no window while no page claims focus; press checks still read the
  front window so a delayed first focus report arriving after refresh finishes is waited for within the grace window.
  Chromium browsers expose the
  address on the window and Safari a few levels inside it; Firefox exposes none, so a Firefox page is never in front
  (measured 2026-11-20, Chrome, Brave, Safari and Firefox 155). A take checks what is in front through one host focus
  check, including a host's
  new-conversation page, before it waits for anything. It then waits, rather than polling, for a report from the copy
  whose page is in front, a listing that changed a host's conversations, or the press's own host refresh (a report
  that arrives during the check still wakes it), until the
  release cutoff, or one front-reading grace after the press while the user
  still speaks; a slow or hung host listing never holds it longer, and a stopped hub ends the wait. Reports about
  other agents and other copies do not wake it. A copy in front that is not answering is the exception: when a scan
  first finds a running Ultimate project gone, the host keeps it for a while, with the last report its page sent
  claiming focus (kept across a blur, since the box cannot change without the page reporting again), so its page in
  front while that project's server restarts reads as not answering
  rather than as nothing in front. Once a take has seen that, it waits until the release cutoff whatever the copy
  passes through on its way back (listed, connected, reporting, in any order), since the user is still speaking.
  Only that host is re-read while it is not answering, backing off; a report from the copy re-reads it
  at once, and the re-read's own listing never does, or the loop would scan back to back. The take goes only to the
  conversation that last report named for the same page address (the box, not the address: a side chat over a
  parent is its own conversation), and holds with “<name> restarted while you spoke, and {appName} couldn’t confirm
  the conversation in front. Nothing sent.” when the page comes back on another one. A page with no such report
  (it never claimed focus), or a page whose project is not listed (an `ultimate.localhost` address, only while the
  integration is turned on, since a host that reads the front is never read at all while it is turned off), is waited for until the cutoff and re-read the same way when its address names a conversation, and the take
  goes only to that conversation: of that project when the project is known, and when not, to that conversation
  number on the same page port; a report from
  any copy of the host wakes a take waiting on an unknown project. The restart's own report travels with the verified
  page, so an expired one is never read. A page that had moved to a new side chat or a problem is not
  recovered, and a loopback page that is not Ultimate's is not taken for it. A copy still not
  answering at the cutoff holds the take with “<name> isn’t answering. Nothing sent.”
  Instance paths use the filesystem's canonical path on both sides.
  “Open” switches Ultimate's shared UI state through its loopback `/api/ui` and raises the window last matched, and
  each write carries the change both as `ops` (what current Ultimate reads) and as `set` (what an older one reads), since
  each version ignores the other's field (pinned against both shapes by `UltimatePageChangeTests`).
  A write Ultimate refuses says so with Ultimate's own error, trimmed and cut short, or with
  its HTTP status when it gives none, rather than reading as nothing found. The write also clears
  `ext.side-chat.front`: Ultimate covers `@ultimate`'s own box with the side chat that key names, so leaving it would open
  the side chat instead, while a side chat opened by its own name is the conversation shown. “Open” then
  reads as opened only when that window, once raised, still shows this project's page: a
  tab closed since then leaves a window that shows something else. A window whose page cannot be read, or that is not
  yet in front after raising, is not the same as one showing something else: it reads as requested and opens nothing,
  since the page was already told to switch and a new tab on every open would pile up. Only with no remembered window,
  or one that positively shows something else, does it open the conversation's page (the
  `ultimate.localhost` address Ultimate prints) in the default browser, and read as requested. A window that moved on
  to another site reads as showing something else, not as unreadable. That new page is
  remembered the same way as any other, once it reports from the front, so the next open raises it instead of adding a
  tab. A rename in KeyScribe retitles a branch through the conversations
  extension's `rename` action on the same loopback API; a standing agent's `@name` title is
  fixed in Ultimate, so its rename stays in KeyScribe. The extension takes `label` and shows the name to say in
  `composer.status`, which the answers to the page's reports and to its held `next` request carry for the visible
  message boxes' conversations, the one shown first. The held request is answered as soon as one of those names
  changes, so the focused page never polls for it; a page without focus updates its names with its next report, at
  the latest when it gains focus. Measured against Ultimate `1c5d0565`
  (2026-11-19); `make test-ultimate-live` drives a real headless Ultimate through all of it.
- **Pi Roam is a host whose plugin delivers, and Ultimate for Pi Roam is Pi Roam.** `RoamHost` and `UltimateHost` share
  `PageHost`, the host for an agent people use in a browser page: whose window is in front, what its page last said, and
  the fresh read at a press. Their plugins share `Resources/PageConnector/`: the bridge connection and the page's reports.
  What only one of them needs stays with that one, so the older Ultimate can go without touching Pi Roam. A page belongs to
  the host whose server's port its address names, so both connected at once never claim each other's window.
  - **Each running Pi announces itself.** Its hellos carry the port it serves on (`port`), and the instance is its data
    folder, so the app needs no file of Pi Roam's and no fixed port, and several Pis on one Mac stay apart.
  - **The plugin has a part on each of Pi Roam's hosts.** The server part lists conversations from a Selection of
    sessions, follows open requests in the owner's Inbox, and submits through the sessions plugin's `AgentConversation`
    as the Pi's owner, so a dictation is placed exactly as typing is. The worker part reports each conversation's inputs,
    replies and busy state from the harness's commits, in their order. A dictation is matched to its message by its
    request id, which Pi Roam keeps on the submission and not on the message. The page part finds the message box with
    focus through a composer part, hidden in each message box, that names its conversation.
  - **It relies on Pi Roam's `/v1` entry points, on five things they do not promise:** the request id's form
    (`sessions:<person>:<id>`), the composer panel's `data-composer` attribute, the workspace ids in a page's address
    (`/w/<id>/…`), a conversation's arrival address (`/at/w/<id>`), and the name of the file mention (`pi.files.file`).
    `make test-roam-live` covers them, but for opening the arrival address in a new page. `make test-roam-plugin` with `PI_ROAM_PACKAGE` type-checks
    the plugin against an installed version.
  - **The plugin's own route answers only this Mac's app.** It lists conversations, reads the page in front,
    turns a page to a conversation and renames one, for a
    local request carrying the bridge token, and refuses relayed ones. A page opened from another device reports nothing.
  - **“Open” turns one page, the one used last.** Unlike Ultimate's pages, each Pi Roam page shows its own conversation. A
    page reports when it last had focus, the server part sends the go to the newest of them as an event, never kept, and
    counts it done once that page says its address names the conversation. A page that never had focus, such as one that
    automation drives, is never chosen. With none, or none that answers in time, the app opens the conversation's address
    in the default browser, at the host Pi Roam was last seen at, since a sign-in belongs to one host. The window raised is
    the one matched last; it counts as opened only when its address names the conversation, since two windows can show the
    same Pi.
  - **A picture goes along as a mention of its file on this Mac**, which Pi Roam gives the model as a picture, as for a file
    dropped into its message box. A conversation whose agent may not work on this Mac gets the mention without the picture.
  - **A question or an approval holds dictation; a to-do does not.** A request that carries a question is one; any other open
    request the owner can answer is an approval, except
    the types that ask for something to be done or read without stopping the agent (`noWait` in the plugin's server part).
    It holds only while the turn that asked it runs: a card can stay open for days after that, and typing there is not
    held either. The plugin tells the two apart by when the card was raised and when the run began, as the
    worker sees it in the harness's commits, since one run can begin in the commit that ends the last. A worker that
    restarts in the middle of a run takes the run's start from its first message. The plugin reads the Inbox again before it
    reports a turn's end, and gives a card as the reply when the turn ends on it without other words, so the question is
    still read aloud.
    Pi Roam's list carries no state (`listsStates`), so only the plugin's reports open and close a question.
  - **Install writes the plugin folder and runs `pi-roam apply` for each running Pi**, which reloads without a restart
    and exits 0 even when a plugin does not build, so the connector reads the plugin's state after it. The folder is
    written under the app's own slug, so two builds of the app never share a plugin.
- **A dictation for the conversation in front is typed into it, so it is the user's own prompt.** A connector's own
  prompt runs once the agent is idle (Claude Code queues a plugin's prompt behind the turn; measured on 2.1.325,
  2026-11-14), and only a prompt the user enters is recorded as theirs. So for the conversation in front,
  while its agent works rather than waits on the user, the policy enters it, ahead of steering: the connector adds
  the text to the empty prompt box, never replacing what is there, and the take presses Return
  only after three checks, in order: the conversation is the one in front; the
  connector answers that the box holds exactly the text and takes the keys; and, read again
  after that answer, the same conversation is still the one in front
  in the same window, since switching tabs or panes keeps the app and window. The `typed` count confirms it
  afterwards. Ask the engine whether a dialog holds the keys, with an empty append (`fill` refuses `dialog`):
  measured on 2.1.325 (2026-11-15), it refuses within about 120 ms of an approval or question opening and accepts
  again the moment it is answered, including while an approved tool runs, which tracking `tool.check` verdicts
  cannot match. A box answered as ready arms a guard for up to a second, until the user's prompt arrives: an
  approval or question decided meanwhile and an MCP input request (`Elicitation`) wait in the connector's hook, so
  the dialog is drawn after the Return lands, never under it (measured on 2.1.325, 2026-11-15: a held `ask` drew
  nothing until released). That covers a `tool.check` verdict of `ask` and any check of a tool that always puts
  its dialog to the person (a question, a plan to approve), whose dialog opens whatever the verdict.
  A box is not ready within half a second of any of these, which may not be drawn yet (draws took 120–360 ms). This bends “hooks never wait”: the wait
  is local, bounded, and happens only right after a steered dictation. A dialog that comes through neither hook
  is not held. Never fill
  text that starts with `/` or `!`: Return runs them as a command or in the shell, and the box drops the invisible
  character that keeps a submitted slash from running (measured on 2.1.325, 2026-11-15). The connector puts the same
  character before a submitted `!`, and checks both after leading spaces; that a submitted `!` would otherwise run in
  the shell is not measured (`claude -p` on 2.1.328, 2026-11-19, passed a leading `!` to the model as words). A steered take,
  or a prompt-box take whose Return lands while a turn runs, follows only a turn that read it: the running turn once
  the connector reports it absorbed (for Claude Code, the queued input a later model step carries, read from the
  conversation and reported as `absorbed`), or the turn the message starts when the running one ended
  first, matched by its prompt digest. It never claims a turn that did not read it, so its reply is
  heard once. A turn that takes in several dictations, whether one started it and others joined it or all joined it,
  answers the last one it took in, for every agent and whatever order their reports arrive in:
  the user asked that one last, so its answer is the one they wait for. The dictation that opened the turn never takes
  the reply from one taken in later, however late its receipt arrives; takes in a running turn are ordered by the
  agent's own reports of taking them in: a connector's `absorbed`, which names the request it took (`request`, the
  submit's id), so two takes with the same words are never confused; or a host's own record of the turn, whose position
  for each message (Codex's `clientIds`) orders them however late its
  report arrives. A take's words are matched only for an `absorbed` from a connector older than `request`, oldest
  waiting take first. A message for that conversation
  already held or still being handed off keeps the hold; an attached image, a connector without `box`, a
  conversation not confirmed in front, or text the box will not take goes to the agent as a steer when its
  connector lists `steer`, and otherwise keeps the hold.
- **A dictation for the conversation in front joins text already in its prompt box.** Only the take knows the
  conversation is in front, and asking costs time on every take, so it asks only once
  there is a draft to join: a connector that lists `merge` is sent the take without it
  first, and only a `draft` refusal, which the connector decides from the box it reads anyway, has the take ask
  what is in front and send it again with `merge`. bb's plugin reports the draft ahead of time, so for bb the take
  asks only while the hub knows the thread's box has text. A conversation not in front
  keeps the `draft` refusal, since text left in a box nobody is looking at may be stale. Each connector joins it the way its agent
  sends typed text, and none joins when the dictation or the draft starts with `/` or `!` after leading spaces
  (the same in each), since the send would run it with the other as its arguments. The joined
  text is built the same way in each, with no space after an empty draft or one ending in whitespace. Claude
  Code's appends to the box and answers `joined`, or `joinedMidTurn` when its own turn runs, so the
  connector, not the hub, decides whether the take follows an `absorbed` turn; the take sends either with Return,
  as it does a filled box. Pi's has no call that sends its editor, so it reads the
  editor, clears it and sends the joined text in one synchronous block after its last wait, so no key lands
  between them; it never joins where a send could fail after the clear (no terminal of its own, no model,
  compacting), and puts the draft back, unless the user typed meanwhile, when the send throws or rejects or when
  Pi has not taken the message by its receipt deadline, since Pi's extension `sendUserMessage` reports most later
  failures only to Pi's own error display. A send Pi takes after that deadline clears the draft put back again,
  only while the editor still holds exactly that text, so it is never sent twice. A joined take reads “Sent to docs
  with the text in its prompt box” and its Delivery line says so. bb's goes through its plugin (below). A connector
  filed under a hosted conversation is never asked: only the host's own plugin joins there.
- **Claude Code's busy takes wait for the turn to end and go in as the user's own prompt.** Claude Code gives a plugin
  no way to put the user's words into a running turn: `$.prompt.submit` waits behind the turn, and what a plugin
  appends with `$.session.append` is held as that plugin's note (`plugin_note`) and reaches the model framed as
  “Note from the … plugin, not from the user” (read from the code of 2.1.326 and 2.1.330, 2026-11-23). In
  downstream's live run on 2.1.326 (reported 2026-11-23) the model ignored such a row, saying it came from a tool result rather than from
  the user. The earlier measurement that a dictated approval appended this way was taken as the user's, idle and
  mid-turn, was made on 2.1.325, before that run. So the connector lists no `steer`, and every busy take waits in
  the hub's queue: a take for a working conversation that is not in front reads “Queued for …”, and
  a `submit` that still meets a running turn (one that raced the turn's start, a `/` or `!` the box must not take,
  or text the box will not take) is refused as `working`, which the hub queues the same way, back ahead of takes
  said after it. The refusal leaves the connector before that turn's
  `turnComplete` does, so the hub never misses the end it waits for; a fill that fails after the turn ended submits
  instead. The queue releases one take per turn end, oldest first. The user's Esc (`turnComplete` with reason
  `aborted`) or a message the user sent meanwhile (`typed`) keeps a queued take for review rather than sending it
  (read as “didn't take that: its last turn was stopped” or “you sent it a message since”). A draft
  in the box refuses a take as `draft`, or joins it for the conversation in front, as at idle. Nothing is added to
  the running turn, and the connector holds nothing. Because a Claude Code turn can run for minutes, that review
  rule now covers every take to a busy Claude Code conversation that is not in front: typing in it or pressing Esc
  before the turn ends keeps the take rather than sending it after. Only a Claude Code connector from before this
  rule still reports a held take late as `filled` or `added`, and the code that handles those two outcomes serves
  nothing else. An app update reinstalls the connector, but a Claude Code session keeps the one it loaded until it
  restarts, so that code can go once a release after this one has shipped; the other late outcomes still serve Pi's
  steered takes.
- **Claude Code's connector takes its facts from Claude Code's own events, not its classic hooks.** An organization's
  plugin in the `prepend` tier may continue an event past every personal plugin (`next.to`), and Claude Code then tells
  the model, in every session, that the personal hook was skipped; one did so for `classic.SessionStart`,
  `classic.UserPromptSubmit` and `prompt.attachment` (2.1.329, 2026-11-20), and for `session.append`
  (2.1.330). The notice is Claude Code's own and nothing a personal plugin does turns it off: as read from 2.1.331's
  code (2026-11-24), any personal hook an outer plugin passes by is reported to the model once per session for each
  event and plugin that passed it by. Only core and managed plugins are exempt, and a user setting that would seat the
  connector innermost (`appendPlugins`) is ignored on a machine with managed settings. A hook that is passed by also
  never runs, so the feature it serves stops there too. The connector therefore hooks only events no managed plugin
  has been seen passing by, all listed in `managed-plugin.test.ts`, so adding one is a deliberate choice. Classic
  hooks are the ones managed plugins pass by, so a fact is taken from a classic hook only when Claude Code reports it
  nowhere else. So the session is `$.session.id()` read when
  the poll loop starts and after every `command.run`, since a `/clear`, `/resume` or `/branch` ends the old session and
  switches the id inside its own command (measured on 2.1.329: the id is still the old one after `session.end`'s
  `next`, and the new one after the command's); the next prompt reads it again for a switch that came another way. A
  session is fresh when its conversation holds no rows yet (`$.session.messages`), as a launch or `/clear` leaves it,
  and a resumed or branched one is not; its turn is known idle when it is fresh or when a command just switched to it,
  and unknown after a plugin reload. Mid-turn input is read when a main-loop model step starts (`turn.step`), and
  only while an input noted since the turn began (`prompt.submit` carrying the turn's id) is still unmatched, so a
  turn nobody typed into reads nothing. The hub needs the report during the turn, not at its end: an `absorbed` take
  is followed from then on, so an approval the agent asks for afterwards is announced for it. The read is the
  conversation as the model gets it (`$.session.messages` with `as: 'api'`, since the plain read leaves out the
  `queued_command` rows), awaited for a bounded time; one that takes longer lets the step go on and is
  dropped, as is one that finishes after its session or turn changed. On 2.1.330 (read from its code, 2026-11-23)
  `as: 'api'` converts the whole conversation and only then applies `last`, so a read costs more as the
  conversation grows, which is why it is gated and bounded; `last: 1` starts at the last user row that carries no
  tool result, normally the turn's opening prompt, so the read spans the turn. Queued input is merged into the user
  row that carries the step's tool results, one text block per input in its origin's frame, so the user text after
  the last assistant message is what that step newly carries. The turn's first step reads nothing
  when no assistant message precedes it, since that tail is the opening prompt. A tail read before (a retried step)
  is skipped. Input that matches nothing noted counts as someone else's only when it carries Claude
  Code's frame for queued typing (copied from 2.1.330; a Claude Code that rewords it needs it copied
  again). Inputs are matched in the order they were
  submitted: Claude Code hands queued input to the model in submit order, and a prompt-box
  dictation joins that order only when its Return is submitted, and only the newest fill can own a submission, so a
  message with the same words queued earlier, or a fill left unsent and replaced, is never reported as the dictation. It
  reports no title, since Claude Code gives one only to classic hooks: a name the user sets reaches the hub through
  Claude Code's session registry, which it watches, and a generated title through the transcript. After each turn end
  the app watches that conversation's transcript for a bounded time, with a bounded number of watches at once, and a
  burst of writes costs one title read after it. It asks for a rescan of Claude Code alone only when a read changed
  the title, and a scan that started before the read can never bring back the older title. The watch ends at its
  deadline, when its conversation leaves the list or is retired, when the hub stops, and at once when the transcript
  cannot be found, or after one read when it cannot be watched (Claude Code writes it before a turn can end; the next
  turn end tries again). A turn end that arrives before the conversation's first scan starts its watch at that scan.
  Nothing runs on a period, and the title cache's lock is never taken on the main actor. `classic.Elicitation` is the
  one classic hook left: Claude Code reports an MCP server's request
  for input nowhere else, it runs only when one asks, and it only holds a prompt-box Return during the moment the dialog
  may not be drawn yet, which the box's own readiness check covers once it is. `managed-plugin.test.ts` loads a
  `prepend` plugin that passes those events by.
- **A steer confirmed and then not delivered is reported late, against its take.** A connector that lists `steer`
  confirms a take before the agent reads it, so one that does not go through after all is reported with a late
  `refused` for the same request (`draft`, `filled`, `added`, `stopped`, or the agent's own reason), which the hub
  turns into a late notice for the take it had already reported sent. A Claude Code
  connector from before it stopped listing `steer` still does this until its plugin reloads, leaving takes in the
  prompt box after Esc; takes left in one box are one press: every later fill for that conversation joins the press
  already under way and they all settle with its outcome, and Return is pressed through the same in-front checks as
  any prompt-box take, never while a recording is open. Like a steer Pi has accepted, a confirmed take is the
  agent's, not a queued command: a lost connection to the app does not cancel it. The take's History entry follows
  it while the hub says it can still change, and the hub forgets it once a turn reads it, its conversation goes, or
  it is the oldest past the bound. A late notice for a hub that has restarted since is not recognized, so History
  keeps “Sent” then.
- **A lost receipt is not a lost message.** A connector keeps the receipt of a submission the agent already
  has across a lost connection and sends it on the next one, and a deadline overrun by the agent's own stall
  is restarted, not counted as a lost connection. The match is the connector's own mark, never the text or
  the input that came before it. Before the hub reports a take as uncertain it asks the connector where the
  submission is (the `check` command); a refusal the check finds goes through the same path a direct one does. A
  take whose connection to its instance dropped after it was handed over (the instance went quiet, said hello
  again after a gap, or the answer was cut) is asked about at once, pinned to the instance that held it, when that
  instance listed `checkOnReturn`. The queue keeps that check, while it is not yet collected, until the instance
  polls again in that conversation or the hand-off limit passes. The instance keeps its records for as long as it
  runs, so its "no record" means the take never arrived and it is reported as not sent, words kept; its "handed"
  keeps the take waiting while the hand-off is open. An older connector cleared its records on a session change,
  which omp's one instance outlives, so the feature gates it. A new instance (a restarted connector or a reloaded extension) starts with no records, so it is never
  asked and the take stays uncertain. Pi loads its extensions again on every session change (`/new`, `/resume`),
  so its instance changes with the session; omp keeps one instance across them (Pi 1.5.0 and omp 19.0.1). A
  take left uncertain follows a turn's reply only
  when the turn reports the take's own prompt digest, at its start or, where the connector learns a turn's words
  only after it starts (Pi and omp), in the opening-input report it sends once the input that opened the turn
  arrives (never for a message added while the turn runs): never a turn whose
  digest is another prompt's, never a turn
  that reports no digest (the order of turn and typing reports cannot show whose words started it), never a
  turn that ended before the doubt, and never once a check (even a late one) said the message had not entered
  the conversation. A retried hand-off goes out under its own wire id, since a
  connector only acknowledges an id it has seen. Each hand-off keeps a delivery record, written to the take's History
  entry as its Delivery fact and logged at notice level when a receipt is missing or late; it holds times
  and fixed wording, never content.
- **A connection that fails says why, at both ends.** The bridge never turns a request away without logging, at a
  level the system keeps, the status it answered and a fixed reason that carries no content; a source test
  refuses an error answer sent any other way. A connector's "lost the connection to the app" line names the call
  that failed and how: the status it was answered, no answer, a host error, or an answer it could not read.
  Downstream once lost an Ultimate connection for about two and a half minutes after its extension was rewritten,
  each retry failing within 50 ms, and neither log said why (2026-12-01).
- **One conversation's failure never drops the others.** A connector keeps its connection while any of its
  conversations has said hello or is still saying it, and retries only the ones whose hello failed, each on its own
  clock: a second later, then on its backoff. A retry that fails leaves the others' poll as it is, and a hello still out
  when the connection drops is ignored when it answers and said again once the connection is back. A connection lost within moments of becoming usable is tried
  again after about a second, once; the quick retry, and the backoff's first step, come back only after a connection
  has stayed up or the app starts anew, so an app that keeps refusing is never retried in a tight loop and its retries climb the backoff. The
  Ultimate connector follows all of this. bb's plugin follows it except in how it returns from a lost poll: it
  has no quick retry, and each reconnection starts the backoff over unless every hello said in it failed. A new app launch, or a connector starting fresh after its extension is
  rewritten, says hello again for every live conversation.
- **A bridge answer arrives whole or not at all.** The bridge's sockets are non-blocking and a Unix socket's send
  buffer is small (8 KB here), so an answer larger than that is finished as the reader drains it, on the bridge's
  queue without blocking other clients, and closed unfinished after a deadline; the client
  then sees an aborted answer, never a short one. Each answer being written has one owner, ended in one place. A
  command counts as handed off only once the answer carrying it
  is written whole: until then it is neither requeued nor on its acknowledgment clock,
  and every conversation of that poll stays live; an answer that finishes writing whole renews that liveness, one
  that is cut while writing does not. A cut answer is logged once with its byte counts, time and cause, never its
  content: a state command it carried is retried like one whose acknowledgment never came,
  and a newer state replaces one never delivered, even mid-write; an action no earlier answer delivered whole was not sent ("The connection to
  docs dropped while sending. Nothing sent.", with Paste last dictation), and one an earlier answer did deliver is
  checked with its connector like a connection gap. The bridge closes an answer itself, as such a cut, when the
  connector is retired or sent back, or a hello replaces or resumes its connection, before the queue sweeps; what the
  queue then refuses while still in flight may have arrived. When the bridge stops it closes answers without
  reporting them. A take larger than a size limit is refused before the
  hand-off, so a submit always fits the connectors' own answer limits.
- **A receipt timeout is "unknown", not "failed" or "gone".** A request that may still be delivered
  stays tracked until the connector settles it or it expires. Each hand-off is in one phase:
  handing, waiting, or in doubt. Silence is not evidence: a connector that has not answered, has not acknowledged,
  or holds the message leaves it waiting ("docs hasn’t confirmed it yet; still waiting", and "docs is busy; still
  waiting" only while the conversation runs a turn); a connector that went away, restarted
  while holding it, or does not know the message puts it in doubt ("May not have reached docs"), from handing or
  from waiting, and History records that last step. It holds later dictation for that
  conversation, so nothing overtakes it, but only for a bounded time, which is also
  the submit's deadline. At that limit the hub withdraws the message from the bridge: when no connector had
  collected it, nothing can arrive later, so it is not sent ("Nothing sent.", with Paste last dictation, which
  then pastes that take's words, kept apart from History so it works with History off);
  when a connector had collected it, the app cannot know, so it is in doubt. Whichever way a take reached doubt and
  whatever reported it first, the queue moves on at the limit and the take stops following a turn, and the request
  alone stays tracked for one more limit, where a late receipt still settles it through the ordinary confirmation.
  Any confirmation follows the turn it names only while no other turn has started in that conversation since,
  so reply-following never moves back to an older turn. That rests on what every connector's
  receipt names: the turn the message entered, or none for a steer, never a turn queued behind a running one; a
  connector that assigned a turn up front while another runs would have its reply left unfollowed. Then it is
  forgotten everywhere that tracks it, so tracking never grows with session age. Evidence of loss that arrives
  while a check is out waits for the check's answer.
  A connector refuses a submit past its deadline at the last moment before the agent takes it (Ultimate checks
  again after its own conversation lookup, `stillWanted`). What a connector reported for a session (its features,
  environment, title, prompt count, and label) is dropped once the session is neither listed nor
  connected, and its bridge registration goes with it, so the connector's next poll is refused and its
  hello reports everything again; metadata never outlives the registration that would let a connector
  skip that hello. A receipt
  within the hold settles the earlier take alone; a refusal after the hold keeps its text for review rather
  than queueing it behind newer takes.
- **Act on the turn or session captured at decision time.** Stop, open, and deliver recheck that
  handle right before acting, so they never hit a newer turn or a renamed or reordered session.
- **No speech means no message.** A silent or empty take never submits to an agent; every output
  branch keeps the gates the insert path applies.
- **Connectors name no terminal.** A connector reads only the environment keys and runs only the focus commands
  written into its configuration from the resolved routes. A surface only the agent's own
  process can select declares a `FocusDefinition` and has Open ask the connector for it by id; the connector
  runs it without a shell, with each value a whole argument, after the expiry and session checks. A connector
  without the named command is outdated, never a silent fallback to another surface's focus.
  `SourceInvariantsTests` keeps surface names out of both connectors' sources. A connector's version covers
  its script and the focus commands, not the environment keys: a route that only adds keys rewrites the
  installed files on the next update without asking open conversations to reload, and a conversation still on
  the older key list keeps working, reporting only the keys it already reads, so Open for the new terminal only
  brings it forward until that conversation reloads. This relies on Claude Code loading a plugin from a local
  marketplace's own folder, not from its version-keyed cache: measured on Claude Code 2.1.325 (2026-11-13),
  `claude plugin list --json` reports `readFromFolder` for it, and `claude plugin update` with the version
  unchanged reports that edits in that folder take effect at the next session start or `/reload-plugins`. If
  a later Claude Code loads the cached copy instead, a keys-only change needs its own Claude version.
- **One agent, one adapter.** Everything particular to an agent (how its sessions are found, how its
  connector is installed and checked, its names, its reload command, its copy) lives in that agent's own
  `Integrations/<Agent>/` folder, behind `AgentDiscovery` and `AgentConnector` for an agent, or `AgentHost`
  for a host. Shared code never branches on an agent's name. Register the adapter in `AgentIntegrations.agents`
  for an agent or `AgentIntegrations.hosts` for a host; both feed Settings and the runtime. See
  [Adding an agent](adding-an-agent.md). `SourceInvariantsTests` pins the boundary.
- **A terminal pane can show a conversation that has not connected.** Each connector announces its own process if
  separate; a conversation is listed while both processes run. When all matches for the front pane share one agent
  process, a connected connector that offers `front` is asked which conversation is shown, even when only one is
  listed. The app confirms that the pane is still in front and accepts only a timely answer naming a match; a
  disconnected match can still be in front. If it names another conversation, the app says the one in front is not
  connected; if it doesn't answer, that the app can't tell. Either way an unnamed take sends nothing. Without a
  connector offering `front`, a lone match still counts and a tie does not. Open selects the pane first and, when the
  connector offers `front`, confirms the requested conversation separately. If that fails it reports only that the
  window came forward; if cancelled it claims no result. Rename saves the app's name first. Only the latest waiting
  name is offered, and only to a connector that is connected and offers `rename` when asked. A refused or lost rename
  is not retried.
- **A host owns conversations that have no process of their own.** An app that runs agent conversations
  itself is an `AgentHost`: its conversations are listed with a host location (`AgentHostLocation`: host,
  instance, native id) and no pid. The conversation id comes from the location alone, so the same thread id on two
  instances is two conversations. A host makes no call at all until the user turns it on in Settings and its own
  `isEnabled`, a filesystem-only check that the tool is installed, agrees; turning
  it off drops its conversations on the next scan. A host turned on whose tool is not installed lists nothing
  and says so beside its switch; a host whose list could not be read keeps what it last listed and says so too,
  each with what to do next. A host is asked for its list
  only when the user may need it (a press for which an agent mode is eligible, Settings open, Check
  Again, turning it on), at most once per short interval, and otherwise once per longer idle interval; a
  list that could not be read is asked again after the shorter interval. Another agent's hello or title never
  asks a host: a host's list is a separate program, and asking it on every event costs a run each time. The
  host's own connector greeting a conversation the host has not listed yet asks it once for that conversation,
  so a new thread has its name by the time its first reply is read. A host id must not repeat an agent's
  or another host's. Each capability a host's API lacks answers unsupported, never a guess.
- **A hosted conversation is reachable through its host.** It reads as Ready or Working rather than Not
  connected, offers Disconnect like any connected conversation, and Settings names it by the host. While its
  connector reports turns, a turn's start or end shows at once rather than at the host's next list,
  until a host list read after that report says otherwise. Only a connector whose
  hello says it reports turns (`notify` and `readiness`) moves the row, and a turn that ends while a prompt was open
  reads as idle. Its
  remembered name is kept until the host has answered once, so a refresh before the first scan never drops it.
- **A host call is bounded and never retried.** Delivery is one call with the request id: accepted reads as
  sent, queued as queued, and an uncertain or late answer as uncertain, never as not sent, with one exception: a
  host that answers withdrawn has proved it sent nothing, so that answer, on time or after the
  receipt deadline, reads as not sent (expired, or disconnected once the send no longer holds). Open and in-front
  wait at most a bounded deadline; a late open is not opened and a late in-front is unknown. A
  cancelled call is abandoned at once and its work cancelled, and Open hands the host its `stillWanted` check,
  which the host makes again after its own work and before it brings anything forward. A host
  that cannot take messages says so by name. A clipboard image reaches a host with its file path in the text,
  and as an attachment too when the host says it takes images; the receipt says which.
- **An agent running inside a hosted conversation is filed under it.** A host names the environment keys
  that place a process in one of its conversations.
  While the host is turned on, an agent process whose environment places it in a conversation the host
  lists, and whose parent process is not placed in that same conversation (so only the agent the host
  started, never one that agent started), is not listed on its own. The hosted row keeps that agent's kind,
  setup and live state, so connector updates, reload steps and setups still
  name the agent and an approval or dialog reads as it does in a terminal. Its connector is filed under the hosted
  conversation's id, decided on each hello and keyed by the connector's instance, so the same connector moving to a
  new session stays filed; its events also reach its own agent's discovery
  under its own session id, so an agent whose state comes from those events stays current. A connector filed in place of an earlier one
  sends the earlier one back to say hello. A connector that said hello before its host listed the
  conversation, or one filed under a host turned off since, is answered with a conflict
  so it says hello again and is filed afresh; a process placed in a conversation
  its host does not list yet has that host asked again at once, once per conversation. A second connector
  claiming a conversation another live connector instance holds is not filed. When an agent moves into its
  host's conversation, and back out when the host stops listing it, its Disconnect, chosen name and last use move with
  it. The two ids stay linked for the rest
  of the run, so Disconnect and reconnect on either one apply to both, in either direction. An agent's process environment, and its parent's, are
  read only for the host's keys, once per process, and only while a host that names keys is turned on.
- **A reply is followed only into the turn that carries the dictated text.** A dictation delivered through a
  host is followed when the conversation's connector is live and reports `promptDigest`: its `turnStarted`
  carries the digest of the prompt the turn started with, and the hub follows the earliest unmatched
  dictation with that digest. One the host queued waits however long the host keeps it, until the
  conversation is no longer listed; one the host took at once, or answered unclearly, waits only a bounded time,
  so a later prompt with the same text is not taken for it. A reply that arrives
  while the host has not answered yet is held until it does: a refusal, or a Disconnect meanwhile, drops the
  dictation, the held reply and any turn already followed for it. A wait is checked when a turn starts, not
  only when the list is refreshed. A matched turn proves arrival, so an unclear answer is then reported
  as sent. A turn with another prompt, or none (a message the host itself injects), is never followed;
  messages the host merges into one turn match none and are sent without a spoken reply. Without a
  connector reporting digests, a hosted dictation is sent and never followed.
- **A host that names what each turn took has one attribution source: the turn's end.** Its plugin advertises
  `accepted` and lists, in `turnComplete`'s `accepted`, every message the turn took, in order, from the host's own
  record of the turn: each message's digest and the time the host recorded it. For such a conversation nothing binds
  a dictation to a turn earlier: a turn's start, or a dictation delivered into a running turn, only proves arrival (a
  matching start reports an unclear delivery as sent) and lets an approval or question in that turn be described.
  At the end each listed message takes the oldest waiting dictation that carries it: the same digest, recorded while
  that dictation was being sent (from the moment the send began to the moment the host answered, within a small
  allowance; a send the host queued has no end), and a wait that had not run out when the turn started. So the same
  words typed in the host, before the
  dictation or after its turn ended, never take its reply; two dictations with the same text are each read for the
  turn that took them; a long turn still takes a dictation it took at its start. The reply is read once, for the
  dictation the turn took last, or for none when the agent's read-aloud tool asked for it; a turn that took none
  leaves them waiting. The host's send command gives no request id to match on (bb 0.49's `thread tell` answers only
  `sent` or `queued`, and records no sender for a message it sends; checked 2026-11-19), so the time the host recorded is the identity
  available. The window rests on where bb stamps that time (read from bb 0.49's server source, 2026-11-19): a message
  it sends at once is recorded inside the send request, before it answers; one it queues is recorded when it
  dispatches it, which is why a queued send has no end; a retry keeps its original's time (`retryOf`, followed by
  the plugin); and it emits `thread.idle` only after the turn's `turn/completed` is stored, so the record is complete
  when the plugin asks. Each turn end logs how long after its send began bb recorded each message it claimed, which is
  the measurement to check when the window is in doubt: 0.25 to 0.29 s, both into an idle thread and steered into a
  running turn (bb 0.49, `thread tell --mode auto`, measured 2026-11-19). A list that is absent (the host could not give its record)
  and one that is empty mean different things: an empty list takes nothing, while an absent one falls back to the
  digest of the prompt the turn started with plus every dictation the host took at once (not queued, not answered
  unclearly) after the turn started, which is a guess, and the log says the record was
  missing. Part of the guess: a dictation sent after the host ended the turn but before that end reached the app
  (at most the plugin's deadline for the record) is taken for the turn that ended, not the one it started.
  A turn whose record is present and empty is one the agent started without a message: it carries on the work of a
  turn before it, such as reporting a background command that finished, or answering a message bb recorded for the
  running turn that the agent took in only after it ended (seen with Claude Code in bb 0.49, 2026-11-19). Such a turn
  is read for the dictation the conversation's last dictated turn took last, so each
  dictation's answer is heard however many turns the agent takes to give it. A turn that takes any other message
  (typed, or from another agent or bb itself) or a turn without its record ends that, and none is read once
  a set window has passed since that dictated turn ended, however often the agent wakes itself, so a
  typed request's follow-ups and a scheduled wake-up long after are never read as the dictation's. The record cannot
  say which earlier request such a turn carries on, so work started by a typed message that finishes inside the
  window after a dictated turn is read as that dictation's. The take's History entry keeps the latest reply read
  for it.
- **Agents and setups are isolated at the bridge.** Each enrolled setup has its own installation id,
  and retiring one installation's connectors leaves every other setup's and agent's
  sessions connected. Inside the app a conversation id is
  `agent:nativeId`; the bridge is the only place that translates, namespacing every
  event by the hello's agent and handing connectors their native id back, so two agents may reuse an id
  and never meet. Saved names carry the namespaced key; a legacy key gets the agent the composition root
  names. A connector advertises what it can do
  on its hello (`features`); a missing feature reads as an outdated connector only when the connector that said
  hello is not the one the app bundles for that agent, and as unsupported otherwise. One check decides that, for
  focus, the footer's update step and Settings alike. It compares the hello's
  `codeVersion`, which the installer writes into the connector's code, never the settings file's
  version, which an older connector reads again after an update; a hello without `codeVersion` is from before the
  field and so older, and a host's own connector is never compared.
- **A connector already running keeps the code it loaded, so every bridge change works with either side older.** An
  update reinstalls connectors, but an agent or host keeps the copy it loaded until it reloads, so each change to the
  wire is negotiated rather than assumed:
  - A poll states how long its connector waits for it (`wait`, in seconds), and the bridge holds it just under that
    wait, at least a second and at most a cap; a poll that states none is held as long as the connectors before
    `wait` were built for. A new connector polling an older app is answered at that app's
    shorter hold and simply polls again.
  - A hello's answer says `"acks":true` when the app takes acknowledgments on the next poll; only then do bb and
    Ultimate list handled commands as `acks` in their next poll, kept until a poll carrying them is answered, so a
    replaced or cancelled poll hands them to the next; against an app that does not say so they post an `ack` event
    each, as before. A lost connection drops them, and the bridge sends an unacknowledged command again.
  - Pi, omp and Ultimate watch the app's bridge folder while the app is closed: they set the watch before reading
    `ready.json`, so a start between the two is never missed, and read again when the folder changed during a read;
    a watch the runtime cannot set, or one that breaks, returns them to their timer. The folder removed and made
    again while the app is closed still reports the app's next `ready.json`. The connector suites run under Node and
    pin that there; omp runs its connector under Bun, where it was checked by hand (2026-11-25). Claude Code's plugin runtime
    has no file watch, so its connector keeps its backoff.
  `AgentBridgeServerTests` crosses the poll and acknowledgment changes with connectors from before and after them.
- **Discovery failure is not an empty roster.** A scan that cannot read its source says so, the hub keeps
  the sessions last seen for that agent, and Settings shows the problem beside that agent's connector. A
  scan that read only part of its source keeps what it last saw from the unread part
  and returns the rest fresh; only carried conversations are labeled Last seen.
- **An agent without a registry is discovered through its connector and its processes.** Every session event
  reaches the adapter of that event's agent, with the native id,
  so an adapter may build its roster from hellos, turn and title events; its scan then keeps only sessions
  whose process still runs, and retiring an installation's connectors forgets them. A running agent process no
  hello has identified is a candidate: listed so the user can connect it, never a recipient, and matched to its hello by
  process id and start time, never the process id alone. Processes that could not be read make the scan
  partial, never empty, and only when the process's own name is the agent's (a wrapped `.pi-wrapped` counts);
  a candidate whose process could not be read stays listed. The process table is listed once for every agent's
  discovery and listed again once the last listing is too old. The one
  exception is a scan an event asked for that says nothing about processes: a title, a turn event, or a hello from a
  process a scan already listed. Such a scan reuses the listing however old, and a round that merges it with any other
  request does not. A scan still running past its deadline keeps its own choice. A later round that takes over that
  scan's answer while wanting more (a fresh listing, or titles read again) is owed that: once the running scan ends,
  one more scan with the stronger choice follows on its own, with no new event, and still only one scan per agent
  runs at a time. So every other cause of a scan, and every other table, still lists
  by age, and an agent process started with no connector appears at the next scan for any other reason.
- **An agent process is recognized by what it runs, never by a fixed process name.** `AgentProcesses.Rule`
  matches the program (its name with wrapper dots and `-wrapped` removed, or an install path the rule names) or, for a
  known runtime or shell, only the script in its interpreter slot (the first argument that is not a
  flag, after a subcommand such as `run`), and only when it is a regular file that is the agent's executable or lies in
  its install path. A program that merely opens or names the agent's file (an editor, a pager) is not the agent. A
  wrapper script run by a shell that stays running is not the session when any process below it runs the agent, however
  many wrappers or other programs sit between: that process is, so its pid and environment (a folder variable the script
  exports) are the ones used. The wrappers are found from one snapshot of the matches, so the result never depends on
  the order processes are listed in. Paths behind a
  privacy prompt or on another volume are never looked at, so a scan cannot raise a
  permission prompt or wait on a mount; a symlink outside them that leads into them is resolved, which is the one
  remaining way a scan could touch one. Every process of the user is read in one bulk call, and arguments only for
  processes not seen before (keyed by pid, start time and name), outside the lock, so the steady cost stays near the
  old name-filtered scan. Measured on an M5 Pro with 762 user processes
  (2026-11-17): the name-filtered scan 0.6 ms, arguments for every process about 18 ms with one sysctl per process
  and 6 ms after the bulk listing, the bulk listing alone 0.1 ms. A matched process reports the command it runs
  (through its wrapper when one sits beside it) and its runtime. A process started by an
  agent is still not a session. Processes that resemble an agent but do not match are kept, by path and name only,
  for Settings' Copy Details, after the matched ones, as program paths and argument paths of existing files only.
- **A connector that runs no program never searches for one** (`AgentConnector.findTool` answers nil, as for Ultimate's
  extension, which only writes files): Settings installs, checks and removes it against its setup folder alone, never
  shows it as not found, and Copy Details leaves out the program search.
- **A tool is chosen in one order and must answer.** The order (`ToolSearch.places`): a
  command the user chose for the folder (stored on its enrollment, and then the only place looked), a running
  conversation's command for that folder, the login shell's `PATH`, the app's `PATH`, the usual folders. The login
  shell runs in the background after a quiet period only with an agent connected, and waits for an in-progress
  take to end so a prompt a startup file raises cannot take focus mid-dictation. A read can also run on
  Settings refresh or after a miss, throttled, even without a connection. A Settings refresh or
  miss while the user dictates is not held back: the user is in Settings, or acting on a missing tool, then. It runs off the main thread in its own
  process group (a timeout kills the group, so nothing an rc file started outlives it), with stdin closed, stderr
  dropped, an output cap and per-run markers. It keeps only `PATH` and the folder variables the integrations declare, and a failed run keeps the last good answer.
  Nothing waits for it: Settings shows rows from the answer in hand, and Settings and connector maintenance refresh
  when the answer changes. The command then runs with its own folder (and its runtime's) ahead of the shell's
  `PATH`. Working means `--version` printed a version in time; each failure keeps its own reason
  (timed out, exit code, signal, no version, could not start), and a result is cached until the file changes; a failed one is
  also forgotten on each Settings refresh. Output on the error stream is kept for `--version`, since that is where a
  missing runtime says so. A connector's folder variable from the shell lists that folder for discovery and Settings; it is never
  installed into.
- **bb is a host reached through its own `bb` command.** A bb build is found from what it publishes, never
  from a fixed bundle id, app name or folder: a data folder holds the command bb writes
  (`bin/bb`) and its runtime record or thread storage, and is the usual folder, a hidden folder in the home folder,
  the `BB_DATA_DIR` a running app declares in its launch environment, the `BB_DATA_DIR` of the user's login shell, or
  a folder the user adds that passes the same check. The app it runs from is, in
  order: a running app whose launch environment's `BB_DATA_DIR` names the folder; the app the runtime record's entry
  path or the command's runtime path names, while it runs; an app seen naming the folder since launch that still does,
  so a copy keeps its name after it quits; else that recorded app. Ties go by path. A server bb started outside any
  app can write both records and an app then attaches to it; no app is then guessed from what an app bundle contains,
  since a wrapper can hand bb its folder at launch without declaring it, and a wrong guess would send words to another
  folder's thread. A closed folder no app is known to use asks for the copy that uses it to be opened, and says that
  an open copy that doesn't name the folder can't be matched to it; it never asks the user to edit an app's
  `Info.plist`, which would break the app's signature. The running process that is a copy's app, which Open raises
  and reopens, is first the app that owns the process its trusted runtime record names,
  since two copies can run from one app bundle with different data
  folders and then share its location too. Otherwise that app's location, not its bundle
  id, says whether it is open and which app in front is it, since copies of one app share a bundle id; any running
  app whose launch environment names the folder also counts as it being open. An app in front whose launch
  environment names a folder is that folder's copy, even when another app also names it. When the recorded location is stale,
  the data folder the running app uses (its launch environment's `BB_DATA_DIR`, else the usual folder) decides,
  never the bundle id alone, so a copy without the plugin is never taken for another copy of the same app that has
  it. Each copy keeps its own last report of what it shows, so
  switching between copies needs no new report. The app's file name, as Finder shows it, is what Settings and every message call it. A take with
  nothing in front while a copy of bb is the app in front says why, from that copy's own data folder,
  naming the copy, with **Agent Settings…**. An app whose launch environment
  names a bb data folder counts as a copy even when that folder is not one bb has set up; that take says the folder
  isn't set up and offers no Settings button, since Settings lists only set-up folders. Otherwise the plugin is missing when
  the copy's folder is not enrolled; otherwise the copy is not connected, and Agent settings, which checks the
  plugin when it opens, shows why. Only the copy's own plugin connects it. An agent running inside one of its threads
  keeps that thread reachable through the agent's own connector, but says nothing about the plugin, so everything only
  the plugin reports — the copy is connected, the thread it shows, the threads on screen, its New thread page — is
  believed only while the plugin's own connection is live, never because the
  thread is. Each hosted row carries that fact, so the plugin dropping or returning
  while the thread stays live changes the row and tells Settings, whose reload hint reads it.
  A connected copy names the first step still missing, in the order a send needs
  them: Accessibility is off, so its window can't be read (with **Accessibility Settings…**); its window in front
  can't be read; it hasn't shown a conversation (a page with no thread, such as settings, or a window its plugin has
  not reported yet: the plugin reports on load, on focus and blur, and every few seconds while visible, so this
  passes on its own); it shows a thread its list doesn't have yet; or it shows its New thread page but its plugin can't
  start a conversation. Only the plugin steps offer **Agent Settings…**. The step is
  read once, when the take starts, and says why that take found nothing; each line says what to do before trying
  again, since the state can change while the user speaks. The take never checks the plugin itself, since enrollment outlives a failed
  install and a removal inside bb and only that check could tell them apart. Telling which copy is in front uses
  the front app's own details, never its window. Finding the thread in front reads bb's focused window once; which
  copy owns that window is decided from the app in front first, so a
  copy whose app opened after its folder was last described is still found, and a send reads it again right before sending, never reusing it.
  A scan reuses each folder's description. It describes a folder again while its app is unknown or its copy is
  launching, after its copy launched or quit, and after a press or Settings wanted a fresh list. A
  change that arrives during a description is kept for the next scan, and a description started earlier never
  replaces one started later, whichever finishes first. Each enrolled data folder is its own instance:
  its threads are keyed by that folder, and every call for them runs that folder's own command with that folder as
  `BB_DATA_DIR` and a fixed environment that turns bb's telemetry off, never the app's own. The one value taken from
  the folder is the server its runtime record names (`serverUrl`), as `BB_SERVER_URL`, only when that server is on this
  Mac (http or https) and only while the process that wrote the record still runs: the record's
  process must be the user's own and must have started no later than the record's `startedAt`, so a process id reused
  after a crash, which starts later, or one belonging to another user, never counts. bb's command
  otherwise goes to the default port, which for a copy started on another port is a different copy's server. A record
  left behind by a crash names a port another copy may now hold, so it is ignored while its process is gone, and bb's
  command finds its server as bb's own `bin/bb` would. A record without `startedAt` is never trusted. bb 0.49.0's record carries `pid`, `serverUrl` and `startedAt`
  (ISO 8601 with milliseconds), and its process started under a second before that time (measured on 2026-11-17). A failed match for an app that names a folder is never cached, so a folder set up while
  that app is in front is found on the next take. When an app that is one of bb's copies launches or quits, the host
  says its list changed, and the hub scans it again at once instead of at its next interval. A
  copy that just launched may not be serving yet, so until its folder lists the host asks again a bounded number of
  times a few seconds apart; the other copies' listings never hold it back. The hub stops watching when it stops. Each
  app path's resolved form is kept for the life of the app, so a symlink retargeted while it runs keeps its old
  answer until relaunch. A build that is closed or
  could not be read keeps the threads it last listed, as Last seen, while the others are listed fresh;
  only when no build could be read is the list unreadable, and then its problem
  names a closed build whose threads were listed this run before one that never had any. A closed build is
  not a problem while another build lists, since a copy the user is not running is not a fault; a build that could
  not list is, and its problem names that build. A carried thread is not counted as available in Settings, since
  its build cannot be reached. Delivery uses `--mode auto`, which steers a
  running turn and starts one when the thread is idle, as typing in bb does. The hub holds nothing back for an open
  approval: bb queues the message itself and answers `queued` (measured with bb 0.49.0 on 2026-11-15, Claude Code in
  a thread stopped on a command approval). The approval stayed open, the message sat in bb's queue as
  `waitingOn: interaction`, and once the approval was denied bb delivered it into the same turn. If a later bb
  steers into an open approval instead, the hub must hold the take as it does for a terminal agent. A queued
  answer's receipt names what the thread waits on, from the thread's state in bb's list or, once the plugin has
  reported the prompt, from that prompt's kind (as for any dialog: a confirm is an
  approval, a select, input or editor a question, anything else a dialog). bb's `sent` reads as sent, and a
  dictation it steers into a running turn follows that turn's reply, `queued` as
  queued, its error envelope as refused in plain words, and anything else as uncertain; bb's error code goes to
  the log as public and its message as private, since a message could echo what was sent. Open only asks:
  bb's answer counts the clients it broadcast to, not a window that showed the thread, so it reads as requested, and bb is brought forward only when some client took it and the open is
  still wanted. On macOS bb keeps running with every window closed and makes a new one only when reopened, as a Dock
  click does (read from bb 0.49's desktop source, 2026-11-21), so an open first checks that copy's app for a window
  (bb's answer counts every
  client, not windows: 4 with one window open and 3 once it closed, measured on bb 0.50.1, 2026-11-21). A window on
  screen is used as it is. A window that exists but is not on screen, minimized or on another Space, is brought back
  rather than treated as closed: the one window bb lists first, through the same window focus voice commands use,
  which checks that the open is still wanted before each step. The open goes ahead even if
  it is still not on screen after the wait. With no window at all it reopens that copy and
  waits for its window before asking. When bb does not say which windows it has (Accessibility unanswered or not
  granted), that stays its own state: the copy is reopened the same way, and if no window appears the open says bb
  did not say which windows it has, not that it has none. The wait polls only the on-screen window list. The app all
  of these act on is the first regular app above the process bb's runtime record names, never a helper process,
  which has a bundle id of its own. The reopen goes through
  `open -a` with the copy's own location: `NSWorkspace.openApplication` picks a running app by bundle id, so with two
  copies of bb running it reopened the other one. An open bb does not take says
  why, and that reason is the HUD line and the History
  summary, never “Nothing showing … was brought forward”.
  Open has its own deadline, which each host states from the steps its open takes, so the
  hub's cutoff never comes before a step the host is still allowed to finish; bb's adds its window wait to its
  command's timeout. A host that refuses an open says why and is not followed by focusing a terminal: only a
  conversation with a process is focused that way, and host conversations have none.
  In-front comes from bb's plugin (below), since bb's command reports no focused thread. While neither bb's app runs
  nor the process its runtime record names serves on this Mac, its command is not run at all; a server left running
  after its app quits still lists, takes
  messages and renames, but Open needs a window, so it waits for the app. The command never starts bb's server either (it fails at once, measured with bb
  0.49.0 on 2026-11-14). Its data folder is not watched: bb writes its database every few seconds even while
  idle (measured 2026-11-14), so a watch would run its command constantly. A thread nested under another
  is listed like any other: bb's `parentThreadId` is where the thread sits in its sidebar, which the user can
  rearrange by dragging, so it does not by itself say an agent started the thread. A thread's title is the label bb shows for it, so it names the
  conversation as a herdr pane title does: a `.title` place label the scan carries
  (kept through an unreadable list like any place), outranked only by a
  KeyScribe name, after which it still reaches the thread said in full after a verb. bb does not record
  whether the user or its title service wrote it, the same uncertainty a hook-set herdr title has; the
  agent never writes it. For a thread with no title bb shows its opening words (`titleFallback`) instead;
  they are what the user sees, so they reach the thread, but only said in full after a verb and never as its
  shown name, since they are a
  task phrase everyday instructions start with. A name the user gives a hosted conversation (spoken or in
  Settings) is also written to the host (for bb, `bb thread update --title=`), so the
  thread's bb title says what to call it; the write runs after the name is saved, never delays the rename,
  and a failed write leaves the KeyScribe name in place. KeyScribe never writes a name it made up, so an
  untitled thread keeps showing its opening words. The bb plugin advertises `label` and draws the name it
  is sent on the thread's sidebar row, only when bb's title says something else, through bb's
  experimental row metadata slot. bb draws that slot only while its `threadRowMetadata` experiment and the
  thread list's `showRowMetadata` are on, so the first install or update turns on whichever is off
  and records what it changed in the plugin folder. The record keeps it from ever doing
  this again, so a switch the user turns off stays off. When bb cannot answer, every switch is left alone and
  tried at the next update; a switch bb answers without (an experiment it has retired) is skipped while the
  others are still turned on. A failed change never fails the install. Uninstalling turns off only recorded
  switches, and only when the user picks that button. A location that is not a thread of an enrolled build's data folder is never passed to any command. A
  list longer than the command's output cap reads as unreadable, not as the part that fit. An agent bb started
  is placed in its thread by `BB_THREAD_ID` together with `BB_THREAD_STORAGE`, which must be that thread's
  folder in an enrolled build's data folder; bb passes the dictated text to the agent
  unchanged, so its digest matches (checked with Claude Code in bb 0.49.0, 2026-11-14), while bb's own
  messages to a parent thread arrive as turns of their own and are never followed.
- **One conversation per session id.** A discovery can list a session twice for a moment, for example while bb
  restarts a thread's Claude Code and the old process has not exited, so the hub keeps only the newest-started
  entry for each id as it assembles the list, before anything downstream builds a
  dictionary keyed by conversation.
- **bb's plugin is a connector for every bb thread** (sources in `Resources/BBPlugin`). It is
  installed like a connector, by the consent sheet's enrollment for a bb build's data folder, each build on its own,
  and bb is on exactly while any of those setups is enrolled, read from the enrollment itself, never copied into
  settings, and every enrollment change rescans. Enrollment, not bb's report, decides it: a failed install or a plugin removed
  inside bb keeps bb on, reads Not installed, and offers Reinstall without asking again, and an enrolled setup always
  offers Uninstall. A revocation that could not be saved still holds in memory and is written before any reload reads the
  file; a grant that could not be saved changes nothing, so the file stays in
  charge. An unreadable setups file keeps the enrollment already loaded; at a launch that finds it unreadable, nothing is
  loaded yet, so bb reads as off until the file is fixed, as every connector is refused then. KeyScribe writes its sources and settings into its own support folder,
  one copy per build (the usual folder's keeps `bb-plugin`, so an existing install stays where it is), then has that
  build's bb install it from there (`bb plugin install`, which builds a path source itself and runs `server.ts`
  from that folder, so the settings file sits beside it). An update rewrites the files and asks bb to reload the
  plugin (`bb plugin reload`), which keeps the running copy if the new one fails to load; it runs at launch while
  bb is connected. Each copy of the app installs its own plugin id, the variant's connector slug, so release and
  development builds coexist. Installed means what `bb plugin list` reports for that id from that folder (missing,
  disabled, failed, or running), read only while bb is connected; a bb that does not answer reads as unknown. The
  plugin registers its teardown with bb (`bb.onDispose`), so a reload, disable or removal stops its connection and
  timers, and it logs connecting, waiting and stopping to bb's plugin log. Without its settings it marks itself as
  needing configuration rather than retrying; refused by the app (403 or 426) it sends nothing more until the app next starts. While the app is not running
  it watches the app's bridge folder and connects as soon as the app is ready, with a capped backoff besides. It
  honours Disconnect at the source: a quiet hello or a `quiet` command stops its reports for that thread until
  `admit`. While its host is turned off the bridge answers it as it answers a disconnected conversation, and every
  change of that sends it back to say hello again, so a host turned off means it sends only identity. It greets at most a few threads
  at a time, and acknowledges commands on its next poll rather than one event each, so a large bb never overruns the
  bridge's listen backlog when the app names every thread at once. A plugin bb reports failing, or running
  an earlier version after a failed reload (bb's status detail `reload failed:` on a running plugin), is
  installed but broken: Repair reinstalls it, launch maintenance tries once, and Uninstall stays offered. Inside
  bb it says hello once per thread as agent `bb` under the hosted conversation's own id, so it needs no filing, and
  one long poll serves all of them (a poll that lists `members` is answered with every member's commands and the
  members the bridge no longer knows, which say hello again on their own). It reports only what it saw: a
  `turnStarted` whose `prompt` is the digest of the queued row bb dispatched, or else of the newest prompt in the
  thread's history that is not still queued, and none for a row bb itself queued (bb emits `message.dispatched` only
  for a row it queued, never for a message sent at once or steered into a running turn, so that prompt is a guess);
  a `turnComplete` only for a turn
  it saw start or found running when it loaded, naming the sender bb records for a row an agent, an automation or bb
  itself queued (never for one a plugin queued, since that can be the user's own dictation), and the newest row the
  running turn took in when another was dispatched while it ran; a note bb itself dispatches never replaces a message
  already named for that turn or the next one. Its `turnComplete` also lists, as `accepted`, the
  digest of every message bb accepted into the turn that ended, read from bb's own record of that turn
  (`client/turn/requested` joined to `turn/input/accepted` by request id), each with the time bb
  recorded its request (a retry's original request's, `retryOfRequestId` in bb 0.49's record), marked `host` when bb
  wrote it itself (its `[bb system]` notes, such as a child thread finishing, `initiator: system`), and a joined draft
  named by the dictation it carried; a record
  bb cannot give within its deadline, or one with a message it cannot place (no request to join, no number for its
  time), sends no list rather than an empty or shorter one. A message with no text (an image alone) is placed and
  listed, and matches no dictation. A message bb or another thread's agent sends is recorded the same way as the
  user's (read from bb 0.49's server source, 2026-11-19). Delivery stays bb's command. bb's thread events carry no turn id, so the turn that ended
  is chosen by when it started: the newest one bb records as completed (or, for a failed turn, completed or started)
  that started no earlier than the plugin saw this turn begin, give or take a moment; if none did, no list is sent
  rather than the previous turn's. The record is asked for the moment the turn ends, not after earlier reports land.
  A reply's mention of a thread (bb's `@thread:<id>`, with or without `#msg=`) is sent as the name the app gave that
  thread, or "another thread" when it has none, so an id is never read out letter by letter.
  While the plugin is live for a thread it holds that thread: an agent's own connector there is sent back and not
  filed. The plugin itself is never filed; only an agent is. Whether the plugin holds is read from its own
  connection wherever it is asked, the hand-off of the agent's read-aloud request included,
  and afresh on every pass, never remembered: a thread whose plugin holds it but
  has an agent filed is unfiled and the agent asked to say hello again, which stops once the filing is gone, and a
  thread whose plugin does not hold it and has nothing filed has its agent asked again, which stops once the agent
  files. So a thread never reports its turns twice, whatever order the plugin goes silent, the agent says hello and
  the plugin is heard from again. It lists bb's threads page by page, and a thread it had not listed says hello as
  soon as bb reports it working. Events the app cannot take are dropped, never replayed.
- **One connector holds a conversation, and everything about it comes from that connector.** What a connector can
  do is kept by its instance, never by the session id a plugin and an agent filed under it share: the host's plugin
  while its own instance is live, else the agent's live connector, else
  the one that said hello last. A hello replaces the earlier instance of the same role in that conversation, since a
  reconnecting connector comes back as a new instance, but a plugin that is only silent keeps its place, since it
  polls again without a new hello. The holder's features decide every capability (draft joining, prompt digests,
  labels, focus, steer, checks, images, starts), its version alone is compared with the bundled one, and every
  command for the conversation goes to its instance while it is live. Liveness is that instance's,
  never the conversation's, which another connector may keep up. The send line
  logs the plugin's state: no hello, not connected, or holding with or without draft joining.
- **bb's plugin reports the prompt a thread waits on, as Pi's connector does.** On bb's `interaction.pending` it
  sends `waiting` with what bb records for that request (`waitingFor`, bounded like Pi's, with a title only where bb
  gives one), and repeats it in the thread's hello while it is open. Whether a prompt is open is state, not an
  event: a `waiting` report that does not land (no connection, a failed post, or a thread disconnected meanwhile
  and let back in) has that thread say hello again, so the hello carries the current prompt or none, along with
  the turn running, so the hub keeps a reply it already promised. The hello is said again at the end of the thread's
  queue of reports, never in place of it, so a reply queued behind the failed report is still sent and is never
  overtaken by a hello saying the thread is idle. A hello the app does not take for now (no answer, or an error
  other than a refusal) leaves the thread marked to say hello again on its own retry clock. It asks bb
  whether the request is still pending only while one is open, every few seconds for the first minute and then
  less often, and a failed read keeps waiting rather than clearing; anything but pending, or the turn ending, sends
  the clear, before that turn's `turnComplete`. The hosted row reads as a dialog while the prompt is open,
  so the hub describes it like Pi's; once cleared it reads as working until bb's list is
  next read, rather than asking bb's command again for every prompt. A list whose read began after the prompt
  opened and that shows the thread idle ends the prompt too, since a finished turn waits on nothing; a working
  thread keeps it, so the row never depends on whether bb's list flags every kind of prompt. Retiring the
  connector ends it as well.
- **bb's plugin gives every bb agent the read-aloud tool.** It registers one agent tool, named for its plugin id so
  each copy of the app has its own, and selects it for every thread; bb adds a plugin tool only when an agent session
  starts, never to one already running. The tool sends `notify` for the thread's current turn, or its next when
  idle. A thread already working when the plugin loads gets a turn of its own then, with no prompt (so it never
  matches a dictation), which its hellos name and whose end it reports, so that turn can still be read aloud. The whole call, queue included, has one deadline, and the agent is told only what
  the app answered. A Claude Code thread whose connector is installed also sees that connector's own tool. That
  connector is not filed while the plugin holds the thread, so its conversation is not listed; the hub hands its
  `notify` to the hosted conversation for the turn the plugin last reported running, in a `turnStarted` or a
  hello, or its next when none runs, so either tool follows the same turn and the
  reply is read once. While the conversation works on a turn the hub cannot name, it promises nothing.
- **bb's plugin stands in for `/keyscribe` in a bb thread.** bb lets a plugin add no `/` command of its own (those
  come from skills and the agent's own commands, and both send the agent a message), so the window half registers two
  message-box commands, in the `+` menu and bb's command palette: read this thread's reply aloud, and don't. Each asks
  the server half over bb's plugin RPC (`readAloud`), which sends `notify` on or off for the composer's own thread
  exactly as the tool does, and shows the terminal command's answer in a popup in that message box,
  since a plugin's command can show nothing else. Only the latest request in a message box shows its answer,
  so a slow answer to an earlier choice never replaces a newer one, and answers are kept for a
  bounded number of message boxes.
- **bb's plugin joins a dictation to the message box of the thread in front.** bb's command cannot see a draft,
  which lives in each window, so each window also reports whether the thread it shows has text in its message
  box, and the plugin's `shown` carries it as `draft`. Only for the conversation in front with `draft` does the
  hub first send the plugin a `submit` with `merge`, waiting at most its receipt timeout; an empty box, the common
  case, goes straight to bb's command. The server half asks the window it reports as showing that thread over
  bb's realtime channel. The window must take it up within a second, before it touches the
  box, or the plugin answers `empty` and the hub delivers through bb's command, since nothing went in; a window
  that takes it up late is told not to start. That window adds the dictation at the end
  of that thread's one message box and sends it with the box's own send, steering a running turn as `--mode
  auto` does, and answers back. Empty boxes answer `empty`; two boxes for the thread, one
  with text, a draft that starts with `/` or `!`, or a box bb would not send answer `draft`; a send bb refused after
  the dictation went in answers `added`. A window that took it up and never answered leaves it uncertain, never
  sent again through the command, since the box may already have sent it. The plugin remembers each joined
  message's text, without its surrounding whitespace, and names the turn it starts by the dictation's digest, so
  its reply is followed.
- **bb's plugin says which thread you are looking at.** Its window half (`app.tsx`, an `experimental_appOverlay`
  mounted once per bb window, which bb builds when it installs or reloads the plugin) registers the focus reporter
  and the compose bridge first; every other addition (reading replies aloud, sidebar names, the read-aloud menu and
  commands) registers through `optional`, so a bb API that is renamed or removed drops that one addition instead of
  the whole window half. `make check-bb-sdk` type-checks the plugin against bb's published plugin SDK (the pinned
  version, or `VERSION=latest`). It reports over bb's plugin
  RPC whether the window has focus and which thread it shows: a thread only on a thread page, and in a split
  only once the focused pane and the page agree (they disagree for a few milliseconds during a
  switch, measured 2026-11-14), on every change and every few seconds while visible. The server half forgets a
  window silent past its heartbeat (a window reloaded with ⌘R never sends a blur), prefers a window focused now
  over focus history (a lost blur must not keep the old window), and says `shown` for that window's thread, or
  that none is shown, on one ordered path: retried until the app takes it, and said again after every connect,
  every hello and every Disconnect or Reconnect. The hub keeps one shown conversation per host, which an `on`
  replaces and an `off` clears, and forgets when that conversation is disconnected, since the plugin may have no
  connected thread left to send the clear through (a disconnected conversation's events never reach it). It hands
  it to the host only while that connector is live. The bb host answers it only while bb is the frontmost app with a focused
  window, read on KeyScribe's side like a terminal's, since a window's own focus drops whenever another app is
  key, and the take then checks that window is the one focused at the press.
- **A host's new-conversation page is a recipient only for a take that names none.** bb's window half also reports
  whether its window shows the new-thread page (no thread, a `new-thread` composer on screen), and the plugin's
  `shown` says `newConversation` instead of a thread, carried on any connected member. Besides its threads, the
  plugin always says hello as one member under its host's new-conversation key (`new conversation` at its
  instance), so the page is reported, and `start` reaches the plugin, in a bb with no thread yet. No host lists that
  key, so it never becomes a conversation, and its hello never asks the host for its list. The hub keeps that carrier
  per host like the shown thread, forgets it on Disconnect, and puts the page in front
  only while the carrier is live, its hello lists `start`, and the host's own window check
  finds the host's app in front with a window focused. The take captures it at the
  press under the same input and same-window rules as a thread, kept apart from the captured conversation, so
  rename, `check on` and go back never act on a page, and it is used only when the take would
  otherwise be held as nothing focused. Delivery reads the page again right before sending and sends only when it
  is the same app and window; the plugin checks its front window still shows the page before typing. It is a
  `start` command, never bb's command, and its answers stay distinct: `gone` (page left; nothing sent), `filled` or
  `added` (bb refused before sending: its box was blocked, or it rejected the box as empty, which the plugin
  retries for a moment while bb still says the box can send, since that is bb not yet having caught up with the
  typed words; "empty" is recognized by the reason bb gave the box before anything was typed, not by its wording; the words wait in the box, and the HUD gives bb's own reason when the refusal's `detail` carries
  one, else says to press Return), `unclear` (any failure whose error does not prove nothing was sent, which only bb's
  empty-draft refusal or the exact reason bb gave for a box blocked just before the send do; what the box shows
  afterwards proves nothing; never retried, and read like no answer), `draft`, and anything else as could not start; no answer is uncertain. A join into a
  thread's draft answers `unclear` the same way, and it is never sent again through bb's command. A new conversation's dictation is followed into the first
  turn, with the dictation's digest, of a conversation in the same copy of that host (its data folder) that was not
  listed or disconnected when it
  was sent, bounded like host follows. The plugin reports
  a turn that started before its thread's hello landed once the hello does, and never one that ended first.
- **Codex is a host reached through its shared app server.** Each enrolled Codex
  home (`~/.codex`, or the folder `CODEX_HOME` names) is its own instance. KeyScribe connects as a local client to
  that home's control socket (`app-server-control/app-server-control.sock`) and never starts, restarts or stops the
  server; a socket that does not answer reads as the app server not running, never as no
  conversations. Callers that need the server at once share one connection attempt per home, so a scan and a send
  started together never cancel each other. The full list (`thread/loaded/list` and a `thread/read` per thread) is
  read on connect, when a thread starts or closes, and at most a minute apart otherwise; status and name changes are
  applied to the last list as they arrive, so a busy conversation never makes every notification a relist. A
  list a notification arrived during is read again before it is used (a bounded number of times), since the read
  may predate it; a notification for a thread the list does not have yet makes the next scan read the list. A Codex started with settings flags that keep it off the app server, and conversations in the
  ChatGPT app, are not listed, and the codex bundled in that app is never used or counted as an install.
  Auto-generated naming threads are not listed. A conversation's title is its name, like a
  tab label, and a rename sets the Codex thread name (`thread/name/set`).
- **Codex delivery starts a turn on an idle conversation and steers a working one.** Idle sends `turn/start`;
  working reads the running turn and sends `turn/steer` with that
  `expectedTurnId`, so a turn that ended in between is refused rather than joined, and is then sent as a new turn
  only when the conversation reads idle; if it still reads busy the message was not taken, so the host answers
  `queued` and the hub holds it to try again, at each state change until the turn ends (two or three app-server
  calls a try). A message Codex did not take is forgotten as KeyScribe's own, so the
  user typing the same words later still reads as typed. Every send carries a `clientUserMessageId` KeyScribe chose, with pasted
  images as `localImage` inputs, and settles as sent once that id appears in the conversation's latest turns,
  re-read for a bounded moment because Codex records it shortly after answering; anything unread is uncertain. A message
  for a conversation waiting on an approval, a question or an unknown state is held in the hub's own queue,
  under the same rules as a connector's: released when the prompt is
  answered or the turn ends, kept for review when the user typed (Codex's own prompts arrive as `typed`) or stopped
  the turn (the hooks' `Interrupt`, or an interrupted last turn the host reads when the conversation goes idle), and
  reported not sent when the conversation is gone. Every send to such a host, new or released, holds
  its conversation's first place in that queue while it is sent, so messages leave one
  at a time in the order spoken, a new dictation waits behind it, and typing or a stopped turn while it is sent still
  marks it. One the host answers `queued` keeps its place and those marks. Every `queued` the
  Codex host gives is followed by an event: a prompt typed a moment ago is waited out inside the host,
  an approval or a question ends with a status change,
  and a running turn ends with its stop. So the hub does not poll. While the turn runs it waits for that event with no
  deadline; a message marked by typing or a stopped turn goes to review at once; in any other state (an unknown status,
  a system error), a bounded time spent outside a running turn limits it, with one last try at the deadline before
  it is reported not sent as timed out. One whose conversation was disconnected meanwhile is reported not sent instead. A release the hub stopped before is never sent. A host that answers `queued` (a prompt typed a moment ago) puts
  the message back in that queue. An uncertain send is checked once more after a short delay, looking for
  KeyScribe's own message id. KeyScribe never answers
  an approval or a question and never uses Codex's own message queue, and a held message cannot be withdrawn from
  the HUD, as with bb.
- **Codex's plugin reports through hooks, not a connection** (sources in
  `Resources/CodexConnector`). Its hooks (prompt submitted, turn stopped, interrupted, permission request, and the
  plan-mode question tool) each run `agents/codex/keyscribe-codex`, which posts the payload to `POST /report` and
  exits 0. The post is synchronous so the hub hears a turn's events in the order Codex ran them (a Stop that overtook
  its prompt would lose the reply), and bounded to half a second so a stalled app barely delays a hook. A post cut off there is lost, not retried: a lost
  prompt leaves that turn's reply unread, and a lost Stop leaves the conversation reading as working until its next
  turn or the next listing that reads it idle. A Stop or Interrupt carries its turn, and so does the interrupted turn the host
  finds on its own, and the hub drops a second end of a turn that already ended, before anything else sees it (the app
  server's turn ids are the session record's `turn_id`s, measured with codex-cli 0.170.0 on 2026-11-19); the end of any other turn is taken, since how Codex numbers a
  turn a message was steered into has not been observed. It sends nothing
  when KeyScribe is not running (config_schema.md, Agent bridge); a payload over the bridge's
  frame limit is cut to the fields KeyScribe reads, with long text shortened. A waiting prompt
  is the approval's tool and command or the question's text. The same executable serves the plugin's
  `tell_me_when_done` tool as an auto-approved MCP server; its one wait is bounded and a timeout promises nothing.
  On the default Codex model when the tool was added, it is called when the user names the app; "tell me out loud"
  alone may make the model reach for another tool. Codex runs the hooks only after the user trusts them with
  `/hooks`, and Settings reads that trust from the app server. Untrusted hooks are a step only the user can take:
  Settings offers Check Again rather than Repair, and upkeep never reinstalls
  for it. `/hooks` lists hooks by event with a review count, never by plugin name, so the copy names the keys it takes
  (measured with codex-cli 0.172.0 on 2026-11-27: `t` trusts all, Return reviews an event, and a new session asks
  at startup). Status changes, a cleared approval and the agent's
  last words for a prompt reach the hub as they happen. Each conversation is joined to the
  `codex` process whose terminal pane title carries its thread id, through the `thread-id` title item the install
  adds, so Open and in front use the same terminal routes agents use.
  Each terminal or multiplexer is read once per scan, all at once and off the cooperative pool, and the reader returns
  after a budget below the scan deadline with whatever answered; a source that failed, refused or ran past the budget
  leaves its processes unread, never titleless, so the host keeps their last known pane and reads them again on the
  next scan. The budget is an injected wait (`TerminalTitleReader.Wait`) handed a count of the sources that have
  answered, raised only after an answer is queued; production ignores the count, and tests use it to end the budget
  right after a fast source answers, so keep it even though production never reads it. Title commands read standard
  output only. A Ghostty pane the user renamed shows that name instead of
  Codex's title, so it is not joined. The install records how it changed `config.toml` (kept when Update puts a
  removed item back), and install and uninstall refuse rather than go on when the file
  cannot be read (only a missing file counts as empty) or has since changed into a shape it cannot safely edit, so the record a retry needs is never deleted. Uninstalling without
  Codex takes the item back the same way before the manual steps delete the folder holding the record.
  `hooks/list` with `cwds: [codexHome]` lists a plugin's hooks with their
  trust (measured with codex-cli 0.170.0 on 2026-11-19: `untrusted` right after install, `trusted` once trusted), and a
  running daemon lists a plugin installed after it started at once, with no restart (same version and date), so a check
  that finds none of ours says only that, and offers Update;
  the focused window's title is the fallback for a terminal without a pane title read. A title names a thread only
  when a word of it starts with the thread id, so a session file name or path that contains the id,
  as an editor or browser shows it, is never that thread, while Codex in any terminal still is. Check `CodexHost` for Stop
  before documenting it for Codex.
- **OpenCode is a host reached through its shared background service** (`OpencodeHost`, `OpencodeHTTP`, the
  Kit's `Integrations/Opencode/`). OpenCode 2 runs one service per user that every `opencode` terminal window is a
  client of; the first window starts it, it outlives the last one, and it registers its address, pid and password
  in `service.json` in OpenCode's state folder (`XDG_STATE_HOME`, else `~/.local/state`). The app reads its own
  environment, so a state folder moved with `XDG_STATE_HOME` only in the user's shell is not found. KeyScribe trusts that file
  only for an address on this Mac and only while the process it names is `opencode serve --service` that started
  no later than the file was written (`OpencodeHost.registered`), since a crashed service leaves the file behind
  and nothing restarts it (measured with 2.3.2 on 2026-11-19: a clean stop deletes the file; a restart keeps the
  port and password). It never starts or stops the service, never runs `opencode api`, which can start one, and
  installs nothing into OpenCode. A `--standalone` or `--server` window has a server of its own and is not reached.
  With no trusted service file, an installed `opencode` whose `--version` is older than
  `OpencodeInstall.firstSupportedMajor` reads as too old (`OpencodeHost.tooOld`), not as not running; that is the one
  command the host runs, and it does not start the service.
  Its local requests use HTTP Basic auth as `opencode` with the file's password and do not follow redirects.
  `OpencodeHost.callTimeout` limits silence on calls other than the event stream, not their total duration.
- **OpenCode lists what a window shows, or what works, waits or was just dictated to.** OpenCode keeps every session
  it ever had and has nothing like Codex's loaded list, so the scan reads the newest root, unarchived sessions and
  keeps only those an `opencode` pane title shows, those `/api/session/active` names, those with a pending
  permission or form, and those KeyScribe sent to within `OpencodeHost.recentDelivery`. A subagent session (one with
  a `parentID`) is never listed. A pane title is `OC | <title>`, cut to 40 characters and `…`, and `OpenCode` on the
  home page (`OpencodePaneTitle`); a title shared by sessions in the service's list names neither, even if only one
  appears in KeyScribe. The TUI setting that turns
  the window title off (`terminal.title` in `cli.json`) leaves the terminal showing the last title it set, so while
  it is off no pane title is read (`OpencodeInstall.showsWindowTitle`). OpenCode generates most titles, and a
  `session.renamed` event carries a `location` only when OpenCode generated the title (2.3.2, 2026-11-19), so a
  title is a name only once the stream saw the user set it; every other title reaches its session only after a
  verb (`shownInstead`). A rename writes the title with `PATCH /api/session/{id}`.
- **OpenCode delivery is one prompt call that steers** (`OpencodeHost.deliver`). It posts the text with
  `delivery: "steer"`, any image as a `file://` URI the service reads, and a message id KeyScribe chose
  (`OpencodeMessages.messageId`), which OpenCode keeps as the message's id; the answer naming that id reads as
  accepted, and `confirm` looks that message up, or finds it still in the session's inbox. OpenCode puts a steer
  that arrives while a permission or question is open in the session's inbox and adds it to the same turn once the
  user answers (measured with 2.3.2), so the hub holds nothing for an open prompt: the host answers
  `queued` for the recipient's own prompt and `accepted` otherwise. A child asking in the background does not hold
  a message to the parent. A prompt from the API is stored exactly as a typed one.
- **OpenCode turns, replies and prompts come from its event stream** (`OpencodeTurns`). An allowed scan opens
  `GET /api/event`; `watch` only registers a callback. Turning the host off closes the stream and drops its memory.
  A stream that closes early waits until an ordinary scan after `HostDiscovery.fallbackInterval` from opening. The
  stream task filters out deltas and tool output before handing events to the host. An execution's start begins a
  turn and ends any different turn that was still being followed for the same session. A delivery into an
  already-running turn whose start was missed names it by the delivery event instead. Its last `session.text.ended` is the reply, and `succeeded`, `interrupted` or `failed` ends only a known turn.
  When the turn takes in KeyScribe's message, the host names that turn for the request (`AgentHostChange.delivered`). It remembers
  the message before posting, since the stream can report it before the call answers. A timed-out send may be
  confirmed by looking up its id, but the lookup alone doesn't name its turn. Other user messages report `typed`.
  Each turn start, end and opened or closed prompt also reports the conversation's state without a new list.
  `permission.asked` and `form.created` open a prompt (a question's first form field carries the text) and their
  replies close it. A streamed prompt includes the turn's last text if seen; one read from the pending lists does
  not. On connect, the host reads active sessions' parents, permissions and forms. A child's prompts appear under
  the root conversation and stay there through the parent's own turns, until answered or that child ends. The
  child's turn, text and inbox events do not belong to the parent.
  After a gap, the host checks the active list and the newest idle timestamp, not reply text. A newer idle marker,
  an inactive session or an unreadable answer ends the follow as disconnected, without a reply. A turn still running
  keeps its ID but forgets pre-gap text. The buffered events then apply in order; an end without a known turn does
  not complete a reply.
- **A host's command line runs through `HostCLI.run`.** It starts only an absolute program, in its own
  process group, with content on standard input rather than in the arguments. Standard output (the only
  output parsed) and standard error are kept apart, each capped, and cut output is marked. A deadline or a
  cancelled task kills the whole group, and a descendant that holds the output open cannot hold the call
  past its grace. A failure names the subcommand, never the arguments.
- **Discovery never runs on the main actor.** An adapter's `scan` does its reading off the main actor; the
  hub waits for it under a deadline and treats a scan that does
  not answer like an unreadable one. Applying the sessions last scanned is synchronous
  and never touches a file, so a hello, a title or a turn ending is handled at once and only asks for a
  rescan afterwards. Concurrent rescans coalesce into the one in flight plus one follow-up. A scan that
  missed its deadline stays outstanding: no second scan starts for that agent until it settles, one observer
  waits on it however many rescans time out meanwhile, and when it settles with no rescan waiting, a rescan of that
  agent starts at once to apply its answer, so a finished answer never waits to be taken as current later. A
  stopped hub applies nothing and calls nothing back. A scan carries the time it began, and a title the
  connector reported after that time is never cleared by the scan's older registry name, even when the scan
  settles late.
