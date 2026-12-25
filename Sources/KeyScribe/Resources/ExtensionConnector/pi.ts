import type { ExtensionAPI } from "@earendil-works/pi-coding-agent"
import type { Host, Settings } from "./core.ts"
import { nodeHost } from "./node-host.ts"
import { hostedByOmp, piFamily } from "./pi-family.ts"

const configPath: string | null = null
const loadedFrom: string | null = null
const builtVersion: string | null = null

export function connector(pi: ExtensionAPI, host: Host, settings: Settings): void {
  if (hostedByOmp(pi)) return
  const family = piFamily(pi, host, settings, {
    agent: "pi", version: () => "", title: () => pi.getSessionName(), idleDelivery: "followUp",
  })
  const { c } = family

  pi.on("session_start", (event, context) => {
    if (context.mode !== "tui") return
    family.start(context, event.reason)
  })

  pi.on("session_shutdown", family.end)

  pi.on("input", (event) => {
    if (event.source === "extension" && event.streamingBehavior === "steer") family.accepted(event.text || "")
    if (event.source === "interactive") c.typed()
  })

  pi.on("agent_start", () => c.turnStarted())

  pi.on("agent_settled", (event) => c.turnFinished(!!event.aborted))

  pi.on("message_end", (event) => family.assistantEnded(event.message))

  pi.on("message_start", (event) => family.messageStarted(event.message))

  pi.on("session_before_compact", () => c.compacting(true))
  pi.on("session_compact", () => c.compacting(false))
  pi.on("session_compact_failed", () => c.compacting(false))

  pi.on("session_info_changed", (event) => c.titled(event.name || ""))

  pi.on("tool_execution_start", (event) => c.toolStarted(event.toolCallId, event.toolName, event.args))

  pi.on("tool_execution_end", (event) => c.toolEnded(event.toolCallId))

  pi.on("ui_prompt_start", (event) => c.waitBegan(event.kind, event.title, true))

  pi.on("ui_prompt_end", () => c.waitEnded(true))
}

export default function (pi: ExtensionAPI): void {
  connector(pi, nodeHost((command, args, timeout) => pi.exec(command, args, { timeout })), { configPath, loadedFrom, builtVersion })
}
