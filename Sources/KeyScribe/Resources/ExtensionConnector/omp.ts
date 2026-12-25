import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent"
import type { Host, Settings } from "./core.ts"
import { nodeHost } from "./node-host.ts"
import { hostedByOmp, piFamily } from "./pi-family.ts"

const configPath: string | null = null
const loadedFrom: string | null = null
const builtVersion: string | null = null

function ompVersion(pi: ExtensionAPI): string {
  const own = (pi as unknown as { pi?: { VERSION?: unknown } }).pi
  return own && typeof own.VERSION === "string" ? own.VERSION : ""
}

type OmpEvents = (event: string, handler: (event: any, context: any) => unknown) => void

export function ompConnector(pi: ExtensionAPI, host: Host, settings: Settings): void {
  if (!hostedByOmp(pi)) return
  const on = pi.on.bind(pi) as unknown as OmpEvents
  let paused = false
  let cleared = false
  let lastStop: string | undefined
  let sentTitle = ""
  const waits = new Map<string, boolean>()

  const title = (): string => {
    const context = family.context()
    const source = context ? (context.sessionManager as unknown as { titleSource?: string }).titleSource : undefined
    return source === "user" ? pi.getSessionName() || "" : ""
  }

  const family = piFamily(pi, host, settings, {
    agent: "omp", version: () => ompVersion(pi), title: () => title() || undefined,
    paused: () => paused, asideWhileWaiting: true, queuedWhenSent: true, refreshTitle: () => retitle(),
  })
  const { c } = family

  const retitle = () => {
    const now = title()
    if (now === sentTitle) return
    sentTitle = now
    c.titled(now)
  }

  const begin = (id: string, kind: string, heading: string | undefined, holds: boolean, tool?: { id: string; name: string }) => {
    if (waits.has(id)) return
    waits.set(id, holds)
    c.waitBegan(kind, heading, holds, tool)
  }

  const finish = (id: string) => {
    const holds = waits.get(id)
    if (holds !== undefined && waits.delete(id)) c.waitEnded(holds)
  }

  const adopt = (ctx: ExtensionContext, reason: string) => {
    if (ctx.mode !== "tui") return
    waits.clear()
    paused = false
    cleared = false
    lastStop = undefined
    family.start(ctx, reason)
    sentTitle = title()
  }

  on("session_start", (_event, ctx) => adopt(ctx, "resume"))

  on("session_switch", (event, ctx) => adopt(ctx, event.reason))

  on("session_branch", (_event, ctx) => {
    const current = c.activeSession()
    if (current !== null && ctx.sessionManager.getSessionId() !== current) adopt(ctx, "fork")
  })

  on("session_clear", () => {
    for (const id of [...waits.keys()]) finish(id)
    paused = false
    cleared = true
    lastStop = undefined
    c.compacting(false)
    c.cleared()
  })

  on("session_shutdown", () => {
    waits.clear()
    family.end()
  })

  on("input", (event) => {
    if (event.source !== "interactive") return
    c.typed()
    retitle()
  })

  on("agent_start", () => {
    paused = false
    cleared = false
    c.paused(false)
    c.turnStarted()
    retitle()
  })

  on("agent_end", (event) => {
    if (event.willContinue) {
      paused = true
      c.paused(true)
      return
    }
    paused = false
    for (const id of [...waits.keys()]) finish(id)
    c.compacting(false)
    if (cleared) {
      cleared = false
      return
    }
    c.turnFinished(lastStop === "aborted")
    lastStop = undefined
    retitle()
  })

  on("message_end", (event) => {
    if (event.message && event.message.role === "assistant") lastStop = event.message.stopReason
    family.assistantEnded(event.message)
  })

  on("message_start", (event) => family.messageStarted(event.message))

  on("session_before_compact", () => c.compacting(true))
  on("auto_compaction_start", () => c.compacting(true))
  on("session_compact", () => c.compacting(false))
  on("auto_compaction_end", () => c.compacting(false))

  on("tool_execution_start", (event) => {
    c.toolStarted(event.toolCallId, event.toolName, event.args)
    if (event.toolName === "ask") begin(`tool:${event.toolCallId}`, "select", undefined, false)
  })

  on("tool_execution_end", (event) => {
    finish(`tool:${event.toolCallId}`)
    c.toolEnded(event.toolCallId)
  })

  on("tool_approval_requested", (event) =>
    begin(`approval:${event.toolCallId}`, "confirm", event.reason, false, { id: event.toolCallId, name: event.toolName }))
  on("tool_approval_resolved", (event) => finish(`approval:${event.toolCallId}`))

  on("plan_review_requested", (event) => begin(`plan:${event.reviewId}`, "confirm", event.title, true))
  on("plan_review_resolved", (event) => finish(`plan:${event.reviewId}`))
}

export default function (pi: ExtensionAPI): void {
  ompConnector(pi, nodeHost((command, args, timeout) => pi.exec(command, args, { timeout })), { configPath, loadedFrom, builtVersion })
}
