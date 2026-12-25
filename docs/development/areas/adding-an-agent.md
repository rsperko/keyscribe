# Adding an agent

## Pick the adapter by who owns the conversations

- **Install a connector into the agent** when the agent loads an extension into its own session and exposes
  the facts and actions there. Keep its discovery and installer under `Integrations/<Agent>/`, using
  `AgentIntegration` and, for a compatible extension layout, `ExtensionAgent`. The connector talks back to
  the app over the authenticated local [agent bridge](../../reference/agent_bridge.md).
- **Call a host** when an app or service owns the roster and gives us an API or CLI to address conversations
  by its own IDs. Implement `AgentHost` and register its `AgentHostIntegration`. Key a conversation by its
  host, instance and native ID, not by a process ID. A host can also have an installed connector for facts or
  actions only available inside it; that doesn't make its roster an agent discovery.

Start with a probe of the real SDK or API in an isolated setup. Check what it can prove, when events arrive,
and which actions it can confirm. Keep agent-specific behavior in its adapter, not in the shared hub.

## What to provide

- **Discover conversations and identify the front.** Use stable identities scoped to their setup or host
  instance. Prove which conversation is in front using the agent, host, or terminal's own facts; otherwise say
  unknown. An unreadable roster is not an empty roster; an unresolved target never falls through to another one.
- **Deliver and confirm.** Submit to the addressed conversation, or join a running turn if the agent supports
  it. Confirm from evidence the agent accepted or took the specific dictation, not that it matches some text or
  that it reached an editor. Distinguish a refusal from an unknown outcome. Recheck cancellation, identity,
  connection and deadline just before acting; never replay a stale command after a reconnect.
- **Report the conversation's state.** Take turn starts and final replies, questions, approvals, and titles from
  the agent's own events or records. Preserve the beginning and ending of bounded replies, and never log their
  text. Rename only through an API that can prove the rename took effect; keep generated titles distinct from
  names the user gave. Report an unsupported action as such rather than guessing.
- **Keep setup and disconnection explicit.** Use `AgentConnector` for install, update, uninstall and health when
  there is something to install; a direct host still needs a readiness check. Work only in the setup the user
  chose. Revoke before removal and preserve user files, conversations and other setups. Disconnect stops reporting
  and delivery for that conversation; cancel pending work when it is no longer wanted, without pretending an
  already accepted message was recalled. Stop watches and outstanding work when disabled.
- **Stay out of the agent's way.** Agent hooks never wait on bridge I/O. Keep pending work bounded and idle
  event-driven. See [Voice commands and agents](voice-commands.md#agents) for the connection, consent and
  lifecycle rules.

## Reuse the connector core

For a session-oriented TypeScript extension, implement `AgentPort` in
[`ExtensionConnector/core.ts`](../../../Sources/KeyScribe/Resources/ExtensionConnector/core.ts). The core owns
hello, retry, polling, connection identity, and delivery tracking. Provide the agent's identity and current
session and readiness facts, a send that preserves the core's submission ticket until the agent reports it back,
and status and recovery wording. Map the SDK's own lifecycle and observation events to the core. Prompt-box
support, read-aloud entry points, title refresh, extra hello fields and agent-specific commands are optional;
use the `AgentPort` definition for the exact boundary. Supply a `Host` for the runtime's local I/O and clock;
use the ready-file watch when the runtime can provide it.

Advertise only features the connector actually provides. `AgentBridgeFeature` in
[`AgentBridge.swift`](../../../Sources/KeyScribeKit/AgentBridge.swift) names the wire words the app checks;
unknown words are accepted and ignored. Check the bridge reference before introducing a new effect or capability.

## Register it and verify it

- Register the adapter in the appropriate list (`agents` or `hosts`) in
  [`AgentIntegrations.swift`](../../../Sources/KeyScribe/AgentIntegrations.swift). These lists feed both Settings
  and the runtime. For a bundled connector, add its files to [`Package.swift`](../../../Package.swift) and the
  adapter's installation layout so install, health checks and updates use the same files.
- Add a connector suite and a script/Make target, using
  [`test-extension-connector.sh`](../../../scripts/test-extension-connector.sh) for the pattern. Register the check
  in [`connector_checks.tsv`](../../../scripts/connector_checks.tsv). Give the suite a fixture for the shared
  [connection contract](../../../Tests/AgentConformance/lib/connection-contract.ts), and test the adapter's own
  SDK event sequences separately. The [fake app](../../../Tests/AgentConformance/lib/fake-app.ts) supplies the
  clock, socket exchanges and files for connectors on the shared core.
- Implement an isolated live driver as described in the [conformance README](../../../Tests/AgentConformance/README.md#adding-an-agent).
  Register it in [`run.ts`](../../../Tests/AgentConformance/run.ts) and declare its requirements in
  `LIVE_PREREQUISITES` in [`verify_agents.py`](../../../scripts/verify_agents.py).
- Run the connector target and the targeted `make test-kit FILTER='SourceInvariants|AgentBridge'` and
  `make test FILTER='AgentHub|AgentBridge'` checks. Before shipping, run the new driver's live check through
  `make verify-agents CHECKS='live-<agent>'` with the agent's prerequisites in place and permission to move focus;
  use scratch profiles and never a user's normal setup.
- Update user-facing setup and support guidance in the [README](../../../README.md),
  [getting started](../../getting_started.md), [FAQ](../../../FAQ.md), and [troubleshooting](../../troubleshooting.md)
  where the new integration changes it. Update the [UI contract](../ui_design.md) for changed user-visible
  behavior, the [config reference](../../reference/config_schema.md) for configuration changes, and the
  [bridge reference](../../reference/agent_bridge.md) for new message effects. Update [PRIVACY](../../../PRIVACY.md)
  if any privacy promise changes. Follow the [writing rules](writing-docs.md): document the rule and its source of truth, not an inventory copied from code.
