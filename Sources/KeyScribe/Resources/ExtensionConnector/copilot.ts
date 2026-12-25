import { execFile } from "node:child_process"
import { core } from "./core.ts"
import type { Command, Host, Settings } from "./core.ts"
import { nodeHost } from "./node-host.ts"

const configPath: string | null = null
const loadedFrom: string | null = null
const builtVersion: string | null = null

const features = ["focus", "focusDefinitions", "readiness", "notify", "images", "check", "checkOnReturn", "steer", "front", "rename"]
const reopen = "Quit this conversation and reopen it with copilot --resume"

type Snapshot = { clientName?: string; workingDirectory?: string; workspace?: { cwd?: string; name?: string; user_named?: boolean } | null }
type UserMessage = { content: string; clientTurnId?: string; delivery?: string; source?: string; isAutopilotContinuation?: boolean }
type Request = { requestId: string; toolCallId?: string }
type Event = { agentId?: string } & (
  | { type: "session.start" | "session.resume" | "session.error" | "session.title_changed" | "assistant.turn_start"; data: unknown }
  | { type: "assistant.idle"; data: { aborted?: boolean } }
  | { type: "assistant.message"; data: { content: string; toolRequests?: unknown[] } }
  | { type: "model.call_finished"; data: { outcome: string } }
  | { type: "user.message"; data: UserMessage }
  | { type: "tool.execution_start"; data: { toolCallId: string; toolName: string; arguments?: unknown } }
  | { type: "tool.execution_complete"; data: { toolCallId: string } }
  | { type: "elicitation.requested"; data: Request & { message: string } }
  | { type: "user_input.requested"; data: Request & { question: string } }
  | { type: "exit_plan_mode.requested"; data: Request & { summary: string } }
  | { type: "permission.requested"; data: Request & { permissionRequest: { intention?: string; toolCallId?: string }; resolvedByHook?: boolean; agentMode?: string } }
  | { type: "elicitation.completed" | "user_input.completed" | "exit_plan_mode.completed" | "permission.completed"; data: Request }
)

const observed: ReadonlySet<string> = new Set<Event["type"]>([
  "session.start", "session.resume", "session.error", "session.title_changed", "assistant.turn_start", "assistant.idle", "assistant.message",
  "model.call_finished", "user.message", "tool.execution_start", "tool.execution_complete", "elicitation.requested", "user_input.requested",
  "exit_plan_mode.requested", "permission.requested", "elicitation.completed", "user_input.completed", "exit_plan_mode.completed", "permission.completed",
])

type JoinedSession = {
  sessionId: string
  capabilities: { ui?: { canvases?: boolean } }
  on(handler: (event: Event) => void): () => void
  _setOnDisconnected?(handler: () => void): void
  rpc: {
    metadata: { snapshot(): Promise<Snapshot> }
    name: { set(input: { name: string }): Promise<unknown> }
  }
  send(input: { prompt: string; clientTurnId: string; mode?: "immediate"; attachments?: { type: "blob"; data: string; mimeType: string }[] }): Promise<string>
  log(line: string, options: { ephemeral: true }): Promise<void>
  connection?: { sendRequest(method: string, params: object): Promise<{ sessionId?: string | null; success?: boolean }> }
}
type JoinSession = (options: { permissions: { onRequest: () => { kind: "no-result" } } }) => Promise<JoinedSession>

function named(snapshot: Snapshot): string {
  return snapshot.workspace?.user_named ? snapshot.workspace.name ?? "" : ""
}

function isolate(action: () => void): void {
  try { action() } catch {}
}

export async function copilotConnector(session: JoinedSession, host: Host, settings: Settings, exit: () => void = () => {}): Promise<(() => void) | undefined> {
  let stopCore: (() => void) | undefined
  let unsubscribe: (() => void) | undefined
  let ended = false
  let buffered: Event[] | undefined = []
  let observe: ((event: Event) => void) | undefined
  const end = () => {
    if (ended) return
    ended = true
    buffered = undefined
    isolate(() => unsubscribe?.())
    isolate(() => stopCore?.())
  }
  try {
    unsubscribe = session.on(event => isolate(() => {
      if (ended || event.agentId !== undefined || !observed.has(event.type)) return
      if (!buffered) observe?.(event)
      else if (buffered.length < 256) buffered.push(event)
      else end()
    }))
    session._setOnDisconnected?.(() => {
      if (ended) return
      end()
      isolate(exit)
    })
    const snapshot = await session.rpc.metadata.snapshot()
    if (ended || snapshot.clientName !== "github/cli" || session.capabilities.ui?.canvases !== true) {
      end()
      return
    }
    const events = buffered ?? []
    const lifetime = events.findLast(event => event.type === "session.start" || event.type === "session.resume")
    const cwd = snapshot.workspace?.cwd ?? snapshot.workingDirectory ?? ""
    let title = named(snapshot)
    let titleRead = 0
    let runOpen = false
    let lastNotice: string | undefined
    const waits = new Map<string, string>()
    const idle = () => !runOpen
    const commands = new Map<string, (cmd: Command) => Promise<Record<string, unknown>>>([
      ["front", async ({ show }) => {
        const connection = session.connection
        if (!connection) throw new Error("Foreground is unavailable")
        if (show) {
          const { success } = await connection.sendRequest("session.setForeground", { sessionId: session.sessionId })
          if (!success) throw new Error("Could not show the conversation")
        }
        const { sessionId } = await connection.sendRequest("session.getForeground", {})
        return { op: "fronted", session: sessionId || undefined }
      }],
      ["rename", async ({ text }) => {
        const clean = (text ?? "").replace(/[\p{Cc}"]/gu, "").trim()
        const name = Array.from(clean).slice(0, 100).join("").trimEnd()
        if (!name) throw new Error("A conversation name is required")
        await session.rpc.name.set({ name })
        return { op: "renamed" }
      }],
    ])
    const c = core(host, settings, {
      agent: "copilot", version: () => host.env("COPILOT_CLI_BINARY_VERSION") ?? "", features,
      title: () => title || undefined, sessionId: () => session.sessionId, idle, quiet: idle,
      helloFields: () => ({ connectorPid: process.pid, cwd }),
      explicitTurnBoundaries: true, commands,
      async send({ text, ticket, images, delivery }) {
        await session.send({
          prompt: text, clientTurnId: ticket, mode: delivery === "idle" ? undefined : "immediate",
          attachments: images.length ? images.map(image => ({ type: "blob", ...image })) : undefined,
        })
        if (delivery !== "idle") c.accepted({ ticket, text, changed: false })
      },
      show(line) {
        if (ended || !line || line === lastNotice) return
        lastNotice = line
        isolate(() => { void session.log(line, { ephemeral: true }).catch(() => {}) })
      },
      reopen: { now: `${reopen}.`, connect: `${reopen} to connect again.`, retry: `${reopen} to try again.`, afterSettings: `, then quit the conversation and reopen it with copilot --resume.`, onError: `Retrying. If this continues, quit the conversation and reopen it with copilot --resume.` },
    })
    stopCore = c.end

    async function retitle() {
      const read = ++titleRead
      try {
        const next = named(await session.rpc.metadata.snapshot())
        if (ended || read !== titleRead || next === title) return
        title = next
        c.titled(title)
      } catch {}
    }

    function openRun() {
      runOpen = true
      c.turnStarted()
    }

    function closeRun(aborted: boolean) {
      if (!runOpen) return
      runOpen = false
      for (const _ of waits) c.waitEnded(false)
      waits.clear()
      c.turnFinished(aborted)
    }

    function beginWait(event: string, requestId: string, kind: string, heading: string | undefined, toolCallId?: string) {
      if (waits.has(requestId)) return
      waits.set(requestId, event)
      c.waitBegan(kind, heading, false, toolCallId ? { id: toolCallId } : null)
    }

    observe = event => {
      switch (event.type) {
        case "user.message": {
          const { content, clientTurnId, delivery, source, isAutopilotContinuation } = event.data
          if (delivery !== "steering") closeRun(false)
          const ticket = clientTurnId?.startsWith(c.ticketPrefix) ? clientTurnId : null
          const typed = !ticket && !isAutopilotContinuation && (source === undefined || source === "user")
          if (typed) c.typed()
          if (!runOpen) openRun()
          if (!ticket && !typed) {
            c.otherStarted()
            break
          }
          const sent = ticket === null ? undefined : c.sentText(ticket)
          c.userStarted({ ticket, text: content, changed: sent !== undefined && sent !== content })
          break
        }
        case "assistant.turn_start":
          if (!runOpen) { openRun(); c.otherStarted() }
          break
        case "assistant.message":
          if (runOpen) c.assistantEnded({ text: event.data.content, outcome: event.data.toolRequests?.length ? "tool" : "final" })
          break
        case "session.error":
          if (runOpen) c.assistantEnded({ text: "", outcome: "failed" })
          break
        case "model.call_finished":
          if (runOpen && (event.data.outcome === "error" || event.data.outcome === "rejected")) c.assistantEnded({ text: "", outcome: "failed" })
          break
        case "assistant.idle": closeRun(event.data.aborted === true); break
        case "session.title_changed": void retitle(); break
        case "tool.execution_start": c.toolStarted(event.data.toolCallId, event.data.toolName, event.data.arguments); break
        case "tool.execution_complete": c.toolEnded(event.data.toolCallId); break
        case "elicitation.requested": beginWait("elicitation", event.data.requestId, "select", event.data.message, event.data.toolCallId); break
        case "user_input.requested": beginWait("user_input", event.data.requestId, "select", event.data.question, event.data.toolCallId); break
        case "exit_plan_mode.requested": beginWait("exit_plan_mode", event.data.requestId, "confirm", event.data.summary); break
        case "permission.requested": {
          const data = event.data
          if (!data.resolvedByHook && data.agentMode !== "autopilot") {
            beginWait("permission", data.requestId, "confirm", data.permissionRequest.intention, data.permissionRequest.toolCallId ?? data.toolCallId)
          }
          break
        }
        case "elicitation.completed":
        case "user_input.completed":
        case "exit_plan_mode.completed":
        case "permission.completed":
          if (waits.get(event.data.requestId) === event.type.split(".")[0] && waits.delete(event.data.requestId)) c.waitEnded(false)
          break
      }
    }
    c.start(lifetime?.type === "session.start")
    buffered = undefined
    for (const event of events) isolate(() => observe?.(event))
    return end
  } catch {
    end()
  }
}

export default async function start(joinSession: JoinSession): Promise<void> {
  try {
    const session = await joinSession({ permissions: { onRequest: () => ({ kind: "no-result" }) } })
    const host = nodeHost((command, args, timeout) => new Promise(resolve => {
      execFile(command, args, { timeout }, error => resolve({ code: error ? 1 : 0 }))
    }))
    const exit = () => process.exit(0)
    const end = await copilotConnector(session, { ...host, pid: process.ppid }, { configPath, loadedFrom, builtVersion }, exit)
    if (end) process.once("SIGTERM", () => { end(); exit() })
  } catch {}
}
