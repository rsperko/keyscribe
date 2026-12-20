import Foundation
import KeyScribeKit
import Synchronization

// The development / administration CLI surface. Lives in the library (not the executable) so a
// downstream host that supplies its own entry point inherits every flag through one call.
public enum DevCLI {
    // Handles any dev/admin flag present in the process arguments and exits; returns only when the
    // invocation is a plain menu-bar app launch.
    public static func handleFlags(agentIntegrations: AgentIntegrations) {
        handleFlags(agentIntegrations: agentIntegrations, cloudSpeech: nil)
    }

    public static func handleFlags(
        agentIntegrations: AgentIntegrations = .builtIn, cloudSpeech: CloudSpeechUploader? = nil
    ) {
        CohereModelProfile.applyRevisionPins()
        PasteboardReader.serveIfAsked()
        PasteboardReader.helper = Bundle.main.executableURL
        // `--help` / `-h`: print the CLI surface and exit. No arguments launches the menu-bar app.
        if CommandLine.arguments.contains("--help") || CommandLine.arguments.contains("-h") {
            let cloudHelp = KeyScribePaths.allowsDevelopmentTools && cloudSpeech != nil ? """
              --cloud-transcribe <wav> --connection <id> --model <name> [--json]
                                      Send one WAV to a saved cloud speech service and print its transcript and duration.
            """ : ""
            print("""
            \(Branding.appName) — privacy-first, local-first voice dictation for macOS.

            Usage: KeyScribe [flags]
              Run with no flags to launch the menu-bar app. The flags below are for
              development and administration; run the binary directly from a terminal:
                KeyScribe.app/Contents/MacOS/KeyScribe [flags]

            Flags:
            \(cloudHelp)
              -h, --help              Show this help and exit.
              --check-config          Check the config folder the way the app reads it, print each problem
                                      (or OK), and exit non-zero if there is any. Honors --config-dir.
              --reset <target>        Clear local state and exit. <target> is one of:
                                        onboarding   Clear the first-run flag.
                                        modes        Re-seed the starter modes (discards edits to defaults).
                                        config       Wipe config/modes/fragments (keeps models) + first-run flag.
                                        permissions  Remove TCC grants (Mic/Accessibility/Automation) so macOS re-prompts.
                                        all          Wipe the whole support dir + first-run flag (shared models kept).
                                        eraseAll     Like all, plus erase the variant's BYOK Keychain keys (TCC grants kept).
              --agent-take <text>     A build with the development tools, while it runs: make a real take of <text> in the
                                      Agent mode, as if spoken (macOS speaks it into the clip; the take hears
                                      exactly <text>), print what the take did, and exit non-zero if refused.
              --agent-take-wav <file> The same with a recorded clip, which the take's speech model hears.
                --mode <name>           Use this mode instead of the first Agent mode (any mode only in the
                                        dev build or with --dry-run; elsewhere, a mode that sends to agents).
                --dry-run               Report the resolved mode, engine, destination and text without delivering it.
                --engine <id>           Use this installed speech model for this take only.
                --timeout <seconds>     How long to wait for the take (default 120).
                --json                  Print the result as one JSON object: outcome, receipt and its kind, the
                                        conversation, agent and request it was for, what the HUD said, and any problem.
                                        With --dry-run, include the destination and final text.
                --wait-reply <seconds>  After a delivered take, wait this long for the reply to it and report the reply's
                                        kind, length and SHA-256 (or how the turn ended), never its text.
              --benchmark <dir>       Run the STT benchmark over recordings in <dir> and exit.
                --engines <a,b,...>     Limit the benchmark run to these engine ids, including installed models marked failed.
                                        Benchmark-only ids: qwen3-asr-0.6b@en, qwen3-asr-1.7b@en,
                                        cohere-transcribe-2@en, cohere-transcribe-2-nano@en, whisper@no-fallback.
                --raw                   Emit raw per-clip benchmark output.
                --fuzzy                 Apply the post-STT fuzzy corrector (dict = clip bias terms) before scoring.
              --commands-check <dir>  Exercise every spoken command (scratch that, verbatim, insert new
                                      line/paragraph/tab, insert clipboard contents, whole-utterance
                                      replacements) across every installed engine on the recordings in <dir>
                                      (manifest.json), then exit. Honors --engines. Informational by default.
                --baseline <file>       Gate against a per-engine known-good baseline: if <file> is absent it is
                                        established from this run (exit 0); if present, exit non-zero when any
                                        engine cleans fewer clips than its baseline (a command-pipeline
                                        regression) or the clip count changed (re-baseline). Ground truth, not
                                        an absolute pass-rate — the clips are transcription-sensitive.
              --alias-discovery <path> Measure the History phrase finder that suggests replacements for a dictionary
                                      word, then exit. <path> is a recordings dir (manifest.json; each clip is
                                      transcribed by every installed engine) or a JSONL of {heard, reference,
                                      terms} transcripts. Each clip's terms are the dictionary; the reference
                                      text labels which Heard phrases were misses. Reports occurrence and form
                                      recall, wrong suggestions per 100 negatives, and top-three precision.
                --engines <a,b,...>     Limit a recordings run to these engine ids.
                --threshold <x>         Score cutoff (default \(AliasDiscovery.defaultThreshold)).
                --cohort <a,b,...>      Limit a JSONL run to rows whose `cohort` is listed.
              --prompt-runner [--connection <id>] render|run --inputs FILE --variant V --stage raw|shipped --out DIR [--reply FILE]
                                      Build one rewrite case's request through a prompt variant, the runner side of
                                      an app prompt suite (evals/rewrite/README.md). render writes request.json and
                                      settings.json and calls nothing; run also calls the connection, or reads the raw
                                      reply from --reply, and writes reply.txt at the stage and checks.json. Writes no
                                      key. A provider failure prints HTTP <status> on stderr.
              --spoken-eval <dir>     Summarize each long agent reply in <dir>/cases.json the way Read Agent Replies Aloud
                                      does, and check that what would be spoken says what the case needs, avoids what it must not say,
                                      and reads no number out. Exits non-zero when any attempt falls short.
                --connection <id>       Saved connection to call (required when more than one is saved).
                --repeat <n>            Attempts per case (default 1).
                --prompt <file>         Use this summary prompt instead of the built-in one.
              --download-check <scratch-dir>
                                      Download, load, verify and self-test catalog speech models in a new or empty
                                      scratch folder, then exit non-zero on any failure. Run the built app binary.
                --engines <a,b,...>     Limit the check to these downloadable engine ids.
                --voice                 Also download, load and verify the reply voice.
                --keep                  Keep the scratch model files (otherwise deleted after each check).
              --warmup-probe          Per installed engine: load time, then the bundled warm-up clip transcribed
                                      three times, then the model self-test verdict.
                                      Honors --engines. Run the built app, which bundles the clip.
              --vad-probe <dir>       Run the no-speech VAD gate over the recordings in <dir> (manifest.json)
                                      and exit: per clip verdict (speech/noSpeech), max probability, and gate
                                      latency, plus the minimum take-level max probability over speech clips
                                      (the safety margin above the gate threshold). Downloads the VAD model if
                                      missing. Headless: no mic/insertion. Add --chunks to dump each clip's
                                      per-chunk probability vector plus how many chunks clear the threshold and
                                      the longest consecutive run — the inputs a duration-aware rule is tuned on.
                                      A clip the model did not score is marked model=false.
                --rate <hz>             Hand the gate audio at this capture rate, as an engine recording at it would
                                        (default 16000).
                --wav-only              Hand the gate no samples, as a WAV-only engine does.
                --cold                  Skip the model prewarm, so the first clip pays the load.
                --deadline <s>          Override the gate's time limit, to time a clip past it.
              --voice-sweep <file>    Synthesize each line of <file> with the installed natural voice, write every take
                                      as a WAV plus results.jsonl (length, level, rejected-audio checks, stage timings,
                                      and each take's similarity to the line's first take), then exit. Plays nothing.
                                      For comparing repeat takes and compute routes; similarity only points at takes
                                      to listen to. Keep private text out of committed files.
                --out <dir>             Where to write the takes (default: a new folder in the temporary directory).
                --takes <n>             Takes per line (default 2).
                --route <r>             default, gpu or cpu: where the noise and tail stages run (default: the app's route).
                --voice <id>            Speaker (default: the recommended one).
                --stop-first            Before each line, start it and cancel after --stop-after ms, then go at once.
                --stop-after <ms>       Default 150.
                --overlap               Make each line's takes at the same time on one loaded voice.
              --samples-parity <dir>  Verify the in-memory samples transcription path matches the WAV path for
                                      every installed sample-capable engine over the *.wav files in <dir> (P2-1).
                                      Exits non-zero on any mismatch. Honors --engines.
              --diagnose              Print a redaction-safe snapshot of this install (version, permissions,
                                      speech engine, each mode's delivery settings, and the most recent
                                      dictation outcomes) and exit. Paste it into a bug report. Contains no
                                      transcript text, clipboard contents, or API keys.
                --dictations <n>        How many recent dictation outcomes to include (default 10, 0 for none).
              --voice-command <text>  Resolve <text> as a spoken voice command ("switch to ghostty", "go back")
                                      against this Mac's running and installed apps, open browser tabs, and
                                      the saved commands, print what it resolved to, and exit. Never opens an
                                      app or runs a script or shortcut: only your shortcut runs commands.
                                      Also lists any rule or file it read that is ignored, and why. Exits
                                      non-zero when it does not resolve.
              --windows-probe         List every regular app's Accessibility windows (subrole, id, minimized,
                                      whether a document is reported, title) with per-app read latency, then
                                      exit. Read-only; prints window titles to this terminal only.
                --focus <pid>:cg:<id>   Instead, bring that one window forward the way a voice command does.
              --connector <action> <agent>
                                      Install, uninstall or report (status) an agent's connector in one configuration
                                      folder the way Settings does, enrolling or removing that setup, then exit. <agent>
                                      is the agent's id; an unknown one lists the known ids. Honors --config-dir;
                                      install and uninstall refuse while the app using that folder runs, because it
                                      reads its connectors only at launch. Exits non-zero unless the connector ends
                                      ready (install) or gone (uninstall).
                --folder <dir>          The agent's configuration folder (default: the agent's usual one, never the one
                                        the login shell names, so a shell setting cannot redirect what gets installed).
                --tool <path>           The agent's command, when it is not where it is usually found.
              --discovery-report <agent>
                                      Print how this app finds <agent> (the report Settings copies with Copy Details):
                                      the command it would run and why, the login shell's answer, the configuration
                                      folders it knows, and the running processes it saw. Changes nothing.
                --folder <dir>          Report for this configuration folder (default: the one the login shell names
                                        for the agent's configuration folder, else the agent's usual one).
              --title-probe           List every running agent process with the title of the terminal tab or
                                      pane it runs in, as Open and in front read it, then exit. Read-only;
                                      never asks for Automation access.
              --front-probe           Print the terminal pane in front (app, tty, multiplexers, the processes on
                                      that pane) and how long the read took, then exit. Read-only; may ask for
                                      Automation access to the front terminal.
                --after <s>             Wait this long before the first read.
                --samples <n>           Read n times, a second apart (default 1).
              --route-probe <pid>     Print how Open would reach the agent running as <pid> (its process
                                      chain, each multiplexer and terminal step) and the places it reads, then
                                      exit. Runs each route's planning and place reads (the built-in ones only
                                      list), never a step of the plan, a terminal's place script, or a place
                                      source with its own reader. Exits 1 when <pid> is not running.
                --read-places           Also read the agent's place the way the app does: through every place
                                        source and the terminal's place script. May ask for Automation access.
                --agent <id>            The agent id a place source matches by: the id the agent's connector sends
                                        in its hello, which for the built-in agents is their command name
                                        (default: the process name).
                --session <id>          The agent's own conversation id, for a place source that matches by it.
              --list-engines          Print each shipped catalog engine and whether it is installed
                                      (installed / missing / system), then exit — coverage for the release gate.
              --mlx-smoke             Run a tiny MLX computation on the GPU, then exit 0. A missing or unloadable
                                      shader library terminates the process instead — the build and release gate.
              --capture-probe         Drive the real capture path (record → drain → teardown) and score the
                                      result for dropped/corrupted audio you cannot hear. Feed a pure tone into
                                      the input (e.g. via a loopback/Aggregate device) for the SINAD and glitch
                                      scores; any live input still exercises the drop counters and the in-memory
                                      vs WAV match. Needs Microphone permission. Exits 0 when clean, 1 when it
                                      measured something suspect (glitches count, and mean nothing without a
                                      tone), 2 when it could not measure.
              --hud-preview <state>  Render a stable HUD fixture for visual review without starting dictation.
                                      States: ready, recording, loading-model, transcribing, rewriting,
                                      redacted-rewrite, rewriting-with-local-transcript, inserted, copied,
                                      no-speech, failed, rewrite-fallback, rewrite-fallback-reasoning,
                                      rewrite-fallback-copied, reasoning-notice, microphone-error,
                                      accessibility-error (HUDPreview.names lists every fixture).
              --hud-appearance <a>   With --hud-preview: render under system, opposite, light, or dark.
              --hud-hint <text>      With --hud-preview: offer mode guidance below the status.
              --hud-escape-unavailable
                                    With --hud-preview: simulate an unavailable global Escape shortcut.
              --hud-unfocused       With --hud-preview: release the HUD's keyboard focus.
              --hud-anchor <a>       With --hud-preview or --speaking-preview: place it at this anchor (topLeft …
                                      bottomRight) without changing the saved position.
                --seconds <n>           Record for n seconds (default 5).
                --tone <hz>             Expected input tone in Hz (default 440).
              --mem-probe             Measure each installed engine's in-memory footprint (phys_footprint) on the
                                      real load/transcribe paths, reporting per-phase deltas. No mic/network. Run
                                      one engine at a time for clean absolute numbers. Honors --engines.
                --clip <wav>            Transcribe this recording instead of a synthesized tone (more representative
                                        working set).
                --seconds <n>           Length of the synthesized probe tone (default 5).
              --keep-capture <dir>    Save a copy of each committed capture WAV to <dir> for offline inspection
                                      (off unless set). Rides `open --args`, so it survives a LaunchServices
                                      launch (which Microphone TCC needs) where an env var would not. Equivalent
                                      env var: KEYSCRIBE_KEEP_CAPTURE=<dir>.
              --apple-model <model>   Run the Apple Speech entry on a specific Apple model: speech or dictation.
                                      For measuring the Apple Dictation fallback on a Mac that would otherwise
                                      use Apple Speech; applies to the app and to --benchmark/--commands-check.
                                      A model this Mac or language cannot run still falls back. Equivalent env
                                      var: KEYSCRIBE_APPLE_MODEL=<model>.
              --apple-assets [<locale>] [--install]
                                      Check Apple Speech's language files (default: current locale).
                                      With --install, ask macOS to install them and check again with a fresh engine.
              --config-dir <path>     Use <path> for config/modes/history instead of Application Support
                                      (downloaded models stay shared). Pair with --first-run to test
                                      onboarding without touching your real configuration.
              --no-input              Launch without registering hotkeys or mouse triggers, so a second
                                      instance (with --config-dir) runs beside your own without taking your presses.
                                      Passively observes input to confirm a take's foreground conversation.
                                      Drive it with --agent-take.
              --first-run             Replay the full onboarding wizard, ignoring the completion flag.
              --setup-permissions     Present the permissions-only setup flow.
              --resume-onboarding     Resume the full onboarding wizard after the permission relaunch
                                      (set automatically by that relaunch; not meant to be run by hand).
              --open-settings         Open the Settings window on launch (used by the UI test suite to land
                                      in a known state instead of driving the status-bar menu).
            """)
            exit(0)
        }

        // `--config-dir <path>` points config/modes/history at a throwaway directory (models stay shared). Parsed
        // first so every path below — including --reset — honors it.
        if let i = CommandLine.arguments.firstIndex(of: "--config-dir"), i + 1 < CommandLine.arguments.count {
            KeyScribePaths.configDirOverride = URL(fileURLWithPath: CommandLine.arguments[i + 1], isDirectory: true)
        }

        if CommandLine.arguments.contains(CloudTranscribeCommand.flag) {
            guard KeyScribePaths.allowsDevelopmentTools, let cloudSpeech else {
                print("Cloud transcription is not available as a development command in this build.")
                exit(2)
            }
            Task { exit(await CloudTranscribeCommand.run(CommandLine.arguments, uploader: cloudSpeech)) }
            dispatchMain()
        }

        if CommandLine.arguments.contains(ConfigCheck.flag) {
            exit(MainActor.assumeIsolated { ConfigCheck.run() })
        }

        // `--keep-capture <dir>` mirrors the KEYSCRIBE_KEEP_CAPTURE env var. A LaunchServices launch (`open ...`,
        // required so microphone TCC attributes to the app not the terminal) starts with a clean environment, so a
        // shell env var never reaches the app; a flag rides `open --args`. Sets the same env the read path uses.
        if let i = CommandLine.arguments.firstIndex(of: "--keep-capture"), i + 1 < CommandLine.arguments.count {
            setenv("KEYSCRIBE_KEEP_CAPTURE", CommandLine.arguments[i + 1], 1)
        }

        if let i = CommandLine.arguments.firstIndex(of: "--apple-model") {
            let arg = i + 1 < CommandLine.arguments.count ? CommandLine.arguments[i + 1] : ""
            guard let model = AppleSpeechModel(argument: arg) else {
                FileHandle.standardError.write(Data("""
                Usage: KeyScribe --apple-model <model>
                  speech     Apple Speech (the default wherever this Mac and language support it).
                  dictation  Apple Dictation, the compatibility-mode fallback.\n
                """.utf8))
                exit(2)
            }
            setenv(AppleSpeechModel.overrideEnvironmentKey, model.rawValue, 1)
        }

        if let i = CommandLine.arguments.firstIndex(of: "--apple-assets") {
            guard #available(macOS 26, *) else {
                print("Apple Speech language files require macOS 26 or later.")
                exit(0)
            }
            let args = CommandLine.arguments
            let locale = i + 1 < args.count && !args[i + 1].hasPrefix("--")
                ? Locale(identifier: args[i + 1]) : .current
            Task { @MainActor in
                let engine = AppleEngine(locale: locale)
                await engine.checkLoadsWithoutDownload()
                print("installed: \(engine.loadsWithoutDownload)")
                if args.contains("--install") {
                    await engine.downloadIfMissing()
                    print("installed after request: \(engine.loadsWithoutDownload)")
                    let fresh = AppleEngine(locale: locale)
                    await fresh.checkLoadsWithoutDownload()
                    print("installed in fresh engine: \(fresh.loadsWithoutDownload)")
                }
                exit(0)
            }
            dispatchMain()
        }

        if let i = CommandLine.arguments.firstIndex(of: "--reset") {
            let arg = i + 1 < CommandLine.arguments.count ? CommandLine.arguments[i + 1] : ""
            guard let target = ResetTarget(rawValue: arg) else {
                FileHandle.standardError.write(Data("""
                Usage: KeyScribe --reset <target>
                  onboarding   Clear the first-run flag (replays the wizard only if a TCC permission is missing).
                  modes        Re-seed the starter modes (discards edits to default modes).
                  config       Wipe config/modes/fragments but keep downloaded models, and clear the first-run flag.
                  permissions  Remove the app's TCC grants (Microphone, Accessibility, Automation) so macOS re-prompts.
                  all          Wipe the whole support dir and clear the first-run flag (shared models are kept).
                  eraseAll     Like all, plus erase the variant's BYOK Keychain keys (TCC grants kept).\n
                """.utf8))
                exit(2)
            }
            let actions = ResetTool(supportDir: KeyScribePaths.supportDir, defaults: .standard).run(target)
            for line in actions { print(line) }
            if target != .modes && target != .permissions {
                let granted = Permissions.microphoneStatus() == .granted
                    && Permissions.accessibilityStatus() == .granted
                if granted {
                    print("Note: TCC permissions are all granted, so the first-run wizard will be skipped. "
                        + "To replay it, revoke a permission first: tccutil reset Accessibility com.keyscribe.app")
                }
            }
            exit(0)
        }

        if let i = CommandLine.arguments.firstIndex(of: "--download-check") {
            let args = CommandLine.arguments
            guard i + 1 < args.count, !args[i + 1].isEmpty, !args[i + 1].hasPrefix("--") else {
                print("Usage: \(Branding.appName) --download-check <scratch-dir> [--engines a,b] [--voice] [--keep]")
                exit(2)
            }
            let dir = URL(fileURLWithPath: args[i + 1], isDirectory: true)
            let voice = args.contains("--voice")
            let keep = args.contains("--keep")
            let only: Set<String>?
            if let e = args.firstIndex(of: "--engines") {
                guard e + 1 < args.count, !args[e + 1].isEmpty, !args[e + 1].hasPrefix("--") else {
                    print("--engines requires a comma-separated list of engine ids.")
                    exit(2)
                }
                only = Set(args[e + 1].components(separatedBy: ","))
            } else {
                only = nil
            }
            DependencyLogging.configure()
            let done = DispatchSemaphore(value: 0)
            let ok = Atomic<Bool>(false)
            Task.detached {
                ok.store(await DownloadCheckRunner.run(dir: dir, only: only, voice: voice, keep: keep), ordering: .relaxed)
                done.signal()
            }
            done.wait()
            exit(ok.load(ordering: .relaxed) ? 0 : 1)
        }

        // Every CLI runner below downloads weights without ever reaching AppDelegate, so the exclusion is applied
        // here — after --reset, which would delete the dir again.
        KeyScribePaths.ensureModelsDir()

        if let i = CommandLine.arguments.firstIndex(of: "--reload-stress"), i + 1 < CommandLine.arguments.count {
            let dir = URL(fileURLWithPath: CommandLine.arguments[i + 1])
            var only: Set<String>?
            if let e = CommandLine.arguments.firstIndex(of: "--engines"), e + 1 < CommandLine.arguments.count {
                only = Set(CommandLine.arguments[e + 1].split(separator: ",").map(String.init))
            }
            var iterations = 12
            if let n = CommandLine.arguments.firstIndex(of: "--iterations"), n + 1 < CommandLine.arguments.count {
                iterations = Int(CommandLine.arguments[n + 1]) ?? iterations
            }
            var bias: [String] = []
            if let b = CommandLine.arguments.firstIndex(of: "--bias"), b + 1 < CommandLine.arguments.count {
                bias = CommandLine.arguments[b + 1].split(separator: ",").map(String.init)
            }
            let done = DispatchSemaphore(value: 0)
            let ok = Atomic<Bool>(false)
            Task.detached {
                let passed = await ReloadStressRunner.run(dir: dir, only: only, iterations: iterations, biasTerms: bias)
                ok.store(passed, ordering: .relaxed)
                done.signal()
            }
            done.wait()
            exit(ok.load(ordering: .relaxed) ? 0 : 1)
        }

        // Lets a release gate confirm which shipped catalog engines it will actually exercise vs. which are
        // missing (untested).
        if CommandLine.arguments.contains("--diagnose") {
            var limit = DiagnosticsCollector.defaultDictationLimit
            if let i = CommandLine.arguments.firstIndex(of: "--dictations"), i + 1 < CommandLine.arguments.count,
                let parsed = Int(CommandLine.arguments[i + 1]), parsed >= 0 {
                limit = parsed
            }
            print(DiagnosticsCollector.collect(dictationLimit: limit).render(), terminator: "")
            exit(0)
        }

        let takeText: String? = CommandLine.arguments.firstIndex(of: "--agent-take").flatMap { $0 + 1 < CommandLine.arguments.count ? CommandLine.arguments[$0 + 1] : nil }
        let takeClip: String? = CommandLine.arguments.firstIndex(of: "--agent-take-wav").flatMap { $0 + 1 < CommandLine.arguments.count ? CommandLine.arguments[$0 + 1] : nil }
        if takeText != nil || takeClip != nil {
            let argument = { (flag: String) -> String? in
                CommandLine.arguments.firstIndex(of: flag).flatMap { $0 + 1 < CommandLine.arguments.count ? CommandLine.arguments[$0 + 1] : nil }
            }
            let engine = argument("--engine")
            if CommandLine.arguments.contains("--engine"), engine == nil || engine?.hasPrefix("--") == true {
                print("agent-take: --engine requires a speech model id.")
                exit(2)
            }
            exit(ScriptedTakeCLI.run(
                text: takeText, wav: takeClip, mode: argument("--mode"), timeout: argument("--timeout").flatMap(Double.init) ?? 120,
                supportDir: KeyScribePaths.supportDir, allowed: KeyScribePaths.allowsDevelopmentTools,
                json: CommandLine.arguments.contains("--json"), waitReply: argument("--wait-reply").flatMap(Double.init),
                dryRun: CommandLine.arguments.contains("--dry-run"), engine: engine))
        }

        if let i = CommandLine.arguments.firstIndex(of: "--voice-command"), i + 1 < CommandLine.arguments.count {
            let transcript = CommandLine.arguments[i + 1]
            Task { @MainActor in
                exit(await VoiceCommandCLI.run(transcript: transcript))
            }
            dispatchMain()
        }

        let resolvedSurfaces = {
            do { return try agentIntegrations.resolve() } catch {
                print("agent integrations do not resolve: \(error)")
                exit(1)
            }
        }

        if let i = CommandLine.arguments.firstIndex(of: ConnectorCLI.flag) {
            let args = CommandLine.arguments
            let option = { (flag: String) -> String? in args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil } }
            guard i + 2 < args.count, let action = ConnectorCLI.Action(rawValue: args[i + 1]) else {
                let actions = ConnectorCLI.Action.allCases.map(\.rawValue).joined(separator: "|")
                FileHandle.standardError.write(Data("Usage: \(Branding.appName) --connector \(actions) <agent> [--folder <dir>] [--tool <path>]\n".utf8))
                exit(2)
            }
            let surfaces = resolvedSurfaces()
            let folder = option("--folder").map { URL(fileURLWithPath: $0, isDirectory: true) }
            let tool = option("--tool")
            Task { @MainActor in
                let agentsDir = AgentRuntime.bridgeDirectory(supportDir: KeyScribePaths.supportDir)
                await DiscoveryReportCLI.readLoginShell(keys: agentIntegrations.folderVariables)
                let outcome = await ConnectorCLI.run(
                    action: action, agent: args[i + 2], folder: folder, tool: tool,
                    connectors: agentIntegrations.connectors(
                        agentsDir: agentsDir, pluginName: KeyScribePaths.variant.connectorSlug, surfaces: ConnectorSurfaces(surfaces)),
                    agentsDir: agentsDir)
                for line in outcome.lines { print(line) }
                exit(outcome.code)
            }
            dispatchMain()
        }

        if let i = CommandLine.arguments.firstIndex(of: DiscoveryReportCLI.flag) {
            let args = CommandLine.arguments
            guard i + 1 < args.count else {
                FileHandle.standardError.write(Data("Usage: \(Branding.appName) --discovery-report <agent> [--folder <dir>]\n".utf8))
                exit(2)
            }
            let folder = args.firstIndex(of: "--folder").flatMap { $0 + 1 < args.count ? URL(fileURLWithPath: args[$0 + 1], isDirectory: true) : nil }
            let surfaces = resolvedSurfaces()
            let rules = agentIntegrations.agents.compactMap(\.rule) + agentIntegrations.hosts.compactMap(\.processRule)
            Task { @MainActor in
                let agentsDir = AgentRuntime.bridgeDirectory(supportDir: KeyScribePaths.supportDir)
                let outcome = await DiscoveryReportCLI.run(
                    agent: args[i + 1], folder: folder,
                    connectors: agentIntegrations.connectors(
                        agentsDir: agentsDir, pluginName: KeyScribePaths.variant.connectorSlug, surfaces: ConnectorSurfaces(surfaces)),
                    agentsDir: agentsDir, prepare: DiscoveryReportCLI.prepare(rules: rules, surfaces: surfaces, keys: agentIntegrations.folderVariables))
                for line in outcome.lines { print(line) }
                exit(outcome.code)
            }
            dispatchMain()
        }

        if let i = CommandLine.arguments.firstIndex(of: "--route-probe") {
            let given = { (flag: String) -> String?? in
                switch RouteProbe.option(flag, in: CommandLine.arguments) {
                case .absent: .some(nil)
                case .value(let value): .some(value)
                case .missing: nil
                }
            }
            guard i + 1 < CommandLine.arguments.count, let pid = RouteProbe.pid(CommandLine.arguments[i + 1]),
                  let session = given("--session"), let agentName = given("--agent")
            else {
                FileHandle.standardError.write(Data("Usage: \(Branding.appName) --route-probe <pid> [--read-places [--agent <kind>] [--session <id>]]\n".utf8))
                exit(2)
            }
            let surfaces = resolvedSurfaces()
            let facts = SystemTerminalFacts(environmentKeys: surfaces.environmentKeys)
            guard let lines = RouteProbe.report(agent: pid, facts: facts, surfaces: surfaces) else {
                FileHandle.standardError.write(Data("No process \(pid) is running.\n".utf8))
                exit(1)
            }
            guard CommandLine.arguments.contains("--read-places") else {
                for line in lines { print(line) }
                exit(0)
            }
            let agent = agentName ?? facts.process(pid)?.name ?? ""
            let sources = agentIntegrations.placeSources
            Task { @MainActor in
                let reader = AgentRuntime.places(surfaces: surfaces, sources: sources.map { $0() })
                for line in lines where line != RouteProbe.skipped { print(line) }
                for line in await PlaceProbe.lines(pid: pid, agent: agent, session: session ?? "", reader: reader) { print(line) }
                exit(0)
            }
            dispatchMain()
        }

        if CommandLine.arguments.contains("--title-probe") {
            let surfaces = resolvedSurfaces()
            let rules = agentIntegrations.agents.compactMap(\.rule) + agentIntegrations.hosts.compactMap(\.processRule)
            Task { @MainActor in
                for line in await TitleProbe.run(rules: rules, surfaces: surfaces) { print(line) }
                exit(0)
            }
            dispatchMain()
        }

        if CommandLine.arguments.contains("--front-probe") {
            let args = CommandLine.arguments
            let value = { (flag: String) in args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? Double(args[$0 + 1]) : nil } }
            let surfaces = resolvedSurfaces()
            Task { @MainActor in
                exit(await FrontProbe.run(after: value("--after") ?? 0, samples: Int(value("--samples") ?? 1), surfaces: surfaces))
            }
            dispatchMain()
        }

        if CommandLine.arguments.contains("--windows-probe") {
            let args = CommandLine.arguments
            let focus: String? = args.firstIndex(of: "--focus").flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
            Task { @MainActor in
                if let focus { exit(await WindowsProbe.focus(focus)) }
                exit(WindowsProbe.list())
            }
            dispatchMain()
        }

        if CommandLine.arguments.contains("--list-engines") {
            let installed = ModelInstallStore.installedIds()
            for e in SpeechModelCatalog.all {
                let state = e.systemManaged ? "system" : (installed.contains(e.id) ? "installed" : "missing")
                print("\(e.id)\t\(state)")
            }
            exit(0)
        }

        if CommandLine.arguments.contains("--mlx-smoke") {
            exit(MLXSmoke.run())
        }

        if let i = CommandLine.arguments.firstIndex(of: "--benchmark"), i + 1 < CommandLine.arguments.count {
            let dir = URL(fileURLWithPath: CommandLine.arguments[i + 1])
            var only: Set<String>?
            if let e = CommandLine.arguments.firstIndex(of: "--engines"), e + 1 < CommandLine.arguments.count {
                only = Set(CommandLine.arguments[e + 1].split(separator: ",").map(String.init))
            }
            let raw = CommandLine.arguments.contains("--raw")
            let fuzzy = CommandLine.arguments.contains("--fuzzy")
            let done = DispatchSemaphore(value: 0)
            let ok = Atomic<Bool>(false)
            Task.detached {
                ok.store(await BenchmarkRunner.run(dir: dir, only: only, raw: raw, fuzzy: fuzzy), ordering: .relaxed)
                done.signal()
            }
            done.wait()
            exit(ok.load(ordering: .relaxed) ? 0 : 1)
        }

        if let i = CommandLine.arguments.firstIndex(of: PromptRunnerCommand.flag) {
            let args = Array(CommandLine.arguments[(i + 1)...])
            let done = DispatchSemaphore(value: 0)
            let status = Atomic<Int32>(1)
            Task.detached {
                status.store(await PromptRunnerCommand.run(args), ordering: .relaxed)
                done.signal()
            }
            done.wait()
            exit(status.load(ordering: .relaxed))
        }

        if let i = CommandLine.arguments.firstIndex(of: "--spoken-eval"), i + 1 < CommandLine.arguments.count {
            let args = CommandLine.arguments
            func value(_ flag: String) -> String? {
                guard let j = args.firstIndex(of: flag), j + 1 < args.count else { return nil }
                return args[j + 1]
            }
            let dir = URL(fileURLWithPath: args[i + 1])
            let repeats = max(1, value("--repeat").flatMap { Int($0) } ?? 1)
            let prompt = value("--prompt").map { URL(fileURLWithPath: $0) }
            let done = DispatchSemaphore(value: 0)
            let ok = Atomic<Bool>(false)
            Task.detached {
                let passed = await SpokenEvalRunner.run(dir: dir, connectionId: value("--connection"), repeats: repeats, promptFile: prompt)
                ok.store(passed, ordering: .relaxed)
                done.signal()
            }
            done.wait()
            exit(ok.load(ordering: .relaxed) ? 0 : 1)
        }

        if let i = CommandLine.arguments.firstIndex(of: "--alias-discovery"), i + 1 < CommandLine.arguments.count {
            let args = CommandLine.arguments
            func value(_ flag: String) -> String? {
                guard let j = args.firstIndex(of: flag), j + 1 < args.count else { return nil }
                return args[j + 1]
            }
            let path = URL(fileURLWithPath: args[i + 1])
            let only = value("--engines").map { Set($0.split(separator: ",").map(String.init)) }
            let cohorts = value("--cohort").map { Set($0.split(separator: ",").map(String.init)) }
            let threshold = value("--threshold").flatMap(Double.init) ?? AliasDiscovery.defaultThreshold
            let done = DispatchSemaphore(value: 0)
            let ok = Atomic<Bool>(false)
            Task.detached {
                let passed = await AliasDiscoveryRunner.run(path: path, only: only, cohorts: cohorts, threshold: threshold)
                ok.store(passed, ordering: .relaxed)
                done.signal()
            }
            done.wait()
            exit(ok.load(ordering: .relaxed) ? 0 : 1)
        }

        if let i = CommandLine.arguments.firstIndex(of: "--voice-sweep"), i + 1 < CommandLine.arguments.count {
            let args = CommandLine.arguments
            func value(_ flag: String) -> String? {
                args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
            }
            guard let text = try? String(contentsOfFile: args[i + 1], encoding: .utf8) else {
                print("Could not read \(args[i + 1]).")
                exit(1)
            }
            var options = VoiceSweep.Options(
                lines: text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty },
                output: value("--out").map { URL(fileURLWithPath: $0) }
                    ?? FileManager.default.temporaryDirectory.appendingPathComponent("voice-sweep-\(UUID().uuidString.prefix(8))"))
            options.takes = value("--takes").flatMap { Int($0) } ?? options.takes
            options.route = value("--route") ?? options.route
            options.voice = value("--voice") ?? options.voice
            options.stopFirst = args.contains("--stop-first")
            options.stopAfter = value("--stop-after").flatMap { Int($0) }.map { .milliseconds($0) } ?? options.stopAfter
            options.overlap = args.contains("--overlap")
            DependencyLogging.configure()
            let done = DispatchSemaphore(value: 0)
            let ok = Atomic<Bool>(true)
            let sweep = options
            Task.detached {
                ok.store(await VoiceSweep.run(sweep), ordering: .relaxed)
                done.signal()
            }
            done.wait()
            exit(ok.load(ordering: .relaxed) ? 0 : 1)
        }

        if CommandLine.arguments.contains("--warmup-probe") {
            let args = CommandLine.arguments
            let only = args.firstIndex(of: "--engines").flatMap { $0 + 1 < args.count ? Set(args[$0 + 1].split(separator: ",").map(String.init)) : nil }
            let done = DispatchSemaphore(value: 0)
            Task.detached {
                await WarmupProbeRunner.run(only: only)
                done.signal()
            }
            done.wait()
            exit(0)
        }

        if let i = CommandLine.arguments.firstIndex(of: "--vad-probe"), i + 1 < CommandLine.arguments.count {
            let dir = URL(fileURLWithPath: CommandLine.arguments[i + 1])
            let args = CommandLine.arguments
            let chunks = args.contains("--chunks")
            let wavOnly = args.contains("--wav-only")
            let cold = args.contains("--cold")
            func value(_ flag: String) -> String? {
                args.firstIndex(of: flag).flatMap { $0 + 1 < args.count ? args[$0 + 1] : nil }
            }
            let sampleRate = value("--rate").flatMap { Int($0) } ?? 16000
            let deadline = value("--deadline").flatMap { Double($0) }
            let done = DispatchSemaphore(value: 0)
            let ok = Atomic<Bool>(true)
            Task.detached {
                ok.store(await VadProbeRunner.run(
                    dir: dir, chunks: chunks, sampleRate: sampleRate, wavOnly: wavOnly, cold: cold,
                    deadline: deadline), ordering: .relaxed)
                done.signal()
            }
            done.wait()
            exit(ok.load(ordering: .relaxed) ? 0 : 1)
        }

        if let i = CommandLine.arguments.firstIndex(of: "--commands-check"), i + 1 < CommandLine.arguments.count {
            let dir = URL(fileURLWithPath: CommandLine.arguments[i + 1])
            var only: Set<String>?
            if let e = CommandLine.arguments.firstIndex(of: "--engines"), e + 1 < CommandLine.arguments.count {
                only = Set(CommandLine.arguments[e + 1].split(separator: ",").map(String.init))
            }
            var baselineURL: URL?
            if let b = CommandLine.arguments.firstIndex(of: "--baseline"), b + 1 < CommandLine.arguments.count {
                baselineURL = URL(fileURLWithPath: CommandLine.arguments[b + 1])
            }
            let done = DispatchSemaphore(value: 0)
            let ok = Atomic<Bool>(true)
            Task.detached {
                let report = await CommandCheckRunner.run(dir: dir, only: only)
                // No --baseline: informational (exit 0). With --baseline: gate — absent file establishes it from
                // this run and passes; present file diffs and fails on any per-engine drop or a stale baseline.
                if let url = baselineURL {
                    if let data = try? Data(contentsOf: url),
                       let baseline = try? JSONDecoder().decode(CommandCheckBaseline.self, from: data) {
                        let diff = report.diff(against: baseline)
                        if diff.passed {
                            print("\nPASS — every engine held its baseline (\(diff.ranCount) ran).")
                        } else if diff.ranCount == 0 {
                            print("\nFAIL — no engine could run the checks (models/corpus missing).")
                        } else {
                            for r in diff.regressions {
                                print("\nFAIL — \(r.id) regressed: \(r.current)/\(r.total) clean, baseline was \(r.baseline).")
                            }
                            if !diff.stale.isEmpty {
                                print("\nFAIL — baseline stale for \(diff.stale.joined(separator: ", ")) (clip count changed). Re-baseline: delete \(url.lastPathComponent) and re-run.")
                            }
                        }
                        ok.store(diff.passed, ordering: .relaxed)
                    } else {
                        let baseline = CommandCheckBaseline.from(report)
                        if let data = try? JSONEncoder().encode(baseline) {
                            try? data.write(to: url)
                            print("\nBASELINE ESTABLISHED → \(url.path) (\(baseline.engines.count) engines). Re-run to gate against it.")
                        }
                        ok.store(!baseline.engines.isEmpty, ordering: .relaxed)
                    }
                }
                done.signal()
            }
            done.wait()
            exit(ok.load(ordering: .relaxed) ? 0 : 1)
        }

        if let i = CommandLine.arguments.firstIndex(of: "--samples-parity"), i + 1 < CommandLine.arguments.count {
            let dir = URL(fileURLWithPath: CommandLine.arguments[i + 1])
            var only: Set<String>?
            if let e = CommandLine.arguments.firstIndex(of: "--engines"), e + 1 < CommandLine.arguments.count {
                only = Set(CommandLine.arguments[e + 1].split(separator: ",").map(String.init))
            }
            let done = DispatchSemaphore(value: 0)
            let ok = Atomic<Bool>(false)
            Task.detached {
                let passed = await SamplesParityRunner.run(dir: dir, only: only)
                ok.store(passed, ordering: .relaxed)
                done.signal()
            }
            done.wait()
            exit(ok.load(ordering: .relaxed) ? 0 : 1)
        }

        if CommandLine.arguments.contains("--mem-probe") {
            var only: Set<String>?
            if let e = CommandLine.arguments.firstIndex(of: "--engines"), e + 1 < CommandLine.arguments.count {
                only = Set(CommandLine.arguments[e + 1].split(separator: ",").map(String.init))
            }
            var clip: URL?
            if let c = CommandLine.arguments.firstIndex(of: "--clip"), c + 1 < CommandLine.arguments.count {
                clip = URL(fileURLWithPath: CommandLine.arguments[c + 1])
            }
            var seconds = 5.0
            if let s = CommandLine.arguments.firstIndex(of: "--seconds"), s + 1 < CommandLine.arguments.count {
                seconds = Double(CommandLine.arguments[s + 1]) ?? seconds
            }
            let done = DispatchSemaphore(value: 0)
            Task.detached {
                await MemProbeRunner.run(only: only, clip: clip, seconds: seconds)
                done.signal()
            }
            done.wait()
            exit(0)
        }

        if CommandLine.arguments.contains("--capture-probe") {
            var seconds = 5.0
            if let s = CommandLine.arguments.firstIndex(of: "--seconds"), s + 1 < CommandLine.arguments.count {
                seconds = Double(CommandLine.arguments[s + 1]) ?? seconds
            }
            var tone = 440.0
            if let t = CommandLine.arguments.firstIndex(of: "--tone"), t + 1 < CommandLine.arguments.count {
                tone = Double(CommandLine.arguments[t + 1]) ?? tone
            }
            let done = DispatchSemaphore(value: 0)
            let outcome = Atomic<Int32>(CaptureProbeRunner.Outcome.unmeasured.rawValue)
            Task.detached {
                outcome.store(await CaptureProbeRunner.run(seconds: seconds, toneHz: tone).rawValue, ordering: .relaxed)
                done.signal()
            }
            done.wait()
            exit(outcome.load(ordering: .relaxed))
        }
    }
}
