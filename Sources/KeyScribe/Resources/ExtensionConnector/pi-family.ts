import type { ExtensionAPI, ExtensionContext } from "@earendil-works/pi-coding-agent"
import { watch } from "node:fs"
import { readFile } from "node:fs/promises"
import { request as httpRequest } from "node:http"
import { core } from "./core.ts"
import type { AgentPort, Host, ObservedMessage, ReadAloudOffer, Response, Settings } from "./core.ts"

const freshReasons = ["startup", "new", "fork"]
const markAlphabet = ["\u200b", "\u200c", "\u200d", "\u2060"]
export const features = ["focus", "focusDefinitions", "label", "readiness", "notify", "images", "check", "checkOnReturn", "steer", "merge"]

const readAloudTool = "tell_me_when_done"

export function readAloudToolName(plugin: string): string {
  return `${plugin.replace(/[^A-Za-z0-9]+/g, "_")}_${readAloudTool}`
}

export function hostedByOmp(pi: ExtensionAPI): boolean {
  return (pi as unknown as { arktype?: unknown }).arktype !== undefined
}

type Family = Pick<AgentPort, "agent" | "version" | "title" | "refreshTitle"> & {
  idleDelivery?: "followUp"
  asideWhileWaiting?: boolean
  queuedWhenSent?: boolean
  paused?: () => boolean
}

export function piFamily(pi: ExtensionAPI, host: Host, settings: Settings, family: Family) {
  let ctx: ExtensionContext | null = null
  let cwd = ""
  let stopKeys: (() => void) | null = null
  const editorText = () => ctx?.ui.getEditorText() ?? ""
  const write = (text: string) => ctx?.ui.setEditorText(text)
  const c = core(host, settings, {
    agent: family.agent, version: family.version, title: family.title, features,
    helloFields: () => ({ cwd }),
    sessionId: () => ctx?.sessionManager.getSessionId() ?? null,
    idle: () => !!ctx?.isIdle(),
    quiet: () => !!ctx?.isIdle() && !family.paused?.(),
    send({ text, ticket, images, delivery }): void | Promise<void> {
      const marked = text + mark(ticket)
      const deliverAs = delivery === "idle" ? family.idleDelivery : delivery
      const content = images.length ? [
        { type: "text" as const, text: marked }, ...images.map((image) => ({ type: "image" as const, ...image })),
      ] : marked
      const sent = pi.sendUserMessage(content, deliverAs ? { deliverAs } : {}) as void | Promise<void>
      if (family.queuedWhenSent && delivery !== "idle" && sent && typeof sent.then === "function") {
        void sent.then(() => c.accepted({ ticket, text: marked, changed: false }), () => {})
      }
      return sent
    },
    asideWhileWaiting: family.asideWhileWaiting,
    box: {
      read: editorText,
      write,
      joinable: (text) => ctx?.mode === "tui" && !!ctx.model && !runsAsCommand(editorText()) && !runsAsCommand(text),
      matchesSubmission: ({ text, ticket }) => editorText() === text + mark(ticket),
    },
    show: (line, key) => ctx?.ui.setStatus(key, line),
    offerReadAloud: (offer) => offerReadAloud(pi, offer),
    refreshTitle: family.refreshTitle,
    reopen: {
      now: "Run /reload.", connect: "Run /reload to connect again.", retry: "Run /reload to try again.",
      afterSettings: ", then run /reload.", onError: "Retrying; run /reload if this stays.",
    },
  })
  const prefix = markPrefix(c.ticketPrefix)

  function mark(ticket: string): string {
    let digits = ""
    for (let value = Number(ticket.slice(c.ticketPrefix.length)); value > 0; value = Math.floor(value / markAlphabet.length)) {
      digits = markAlphabet[value % markAlphabet.length] + digits
    }
    return prefix + digits
  }

  function observe(text: string): ObservedMessage {
    const at = text.indexOf(prefix)
    if (at < 0) return { text, ticket: null, changed: false }
    let value = 0
    let digits = 0
    for (const char of text.slice(at + prefix.length)) {
      const digit = markAlphabet.indexOf(char)
      if (digit < 0) break
      value = value * markAlphabet.length + digit
      digits += 1
    }
    if (!digits) return { text, ticket: null, changed: false }
    const ticket = c.ticketPrefix + value
    const expected = c.sentText(ticket)
    return { text, ticket, changed: expected !== undefined && text !== expected + mark(ticket) }
  }

  function end(): void {
    c.end()
    stopKeys?.()
    stopKeys = null
    ctx = null
  }

  return {
    c,
    context: () => ctx,
    start(context: ExtensionContext, reason: string) {
      end()
      ctx = context
      cwd = context.sessionManager.getCwd()
      c.start(freshReasons.includes(reason))
      stopKeys = context.ui.onTerminalInput(() => { c.keyPressed(); return undefined })
    },
    end,
    accepted(text: string) {
      if (ctx) c.accepted(observe(text))
    },
    assistantEnded(message: unknown) {
      if (!ctx || !message || (message as { role?: string }).role !== "assistant") return
      const stop = (message as { stopReason?: string }).stopReason
      const outcome = stop === "error" || stop === "aborted" ? "failed" : stop === "toolUse" || callsTool(message) ? "tool" : "final"
      c.assistantEnded({ text: outcome === "failed" ? "" : messageText(message), outcome })
    },
    messageStarted(message: unknown) {
      const role = (message as { role?: string } | undefined)?.role
      if (!ctx) return
      if (role === "user") c.userStarted(observe(messageText(message)))
      if (role === "custom") c.otherStarted()
    },
  }
}

function runsAsCommand(text: string): boolean {
  return /^[/!]/.test(text.trimStart())
}

function markPrefix(ticket: string): string {
  let prefix = ""
  const end = ticket.indexOf(".")
  for (let index = 0; index < end; index += 2) {
    const byte = parseInt(ticket.slice(index, index + 2), 16)
    for (let shift = 6; shift >= 0; shift -= 2) prefix += markAlphabet[(byte >> shift) & 3]
  }
  return prefix
}

function offerReadAloud(pi: ExtensionAPI, offer: ReadAloudOffer): void {
  pi.registerTool({
    name: readAloudToolName(offer.command),
    label: offer.label,
    description: offer.description,
    promptSnippet: offer.promptSnippet,
    parameters: { type: "object", properties: {}, additionalProperties: false } as any,
    async execute() {
      return { content: [{ type: "text", text: await offer.tool() }], details: undefined }
    },
  })
  pi.registerCommand(offer.command, {
    description: offer.commandDescription,
    handler: async (args, context) => {
      const answer = offer.run(args)
      context.ui.notify(typeof answer === "string" ? answer : await answer, "info")
    },
  })
}

function callsTool(message: unknown): boolean {
  const content = (message as { content?: unknown }).content
  return Array.isArray(content) && content.some((part) => part && typeof part === "object" && (part as { type?: string }).type === "toolCall")
}

function messageText(message: unknown): string {
  const content = (message as { content?: unknown }).content
  if (typeof content === "string") return content
  if (!Array.isArray(content)) return ""
  return content
    .filter((part) => part && typeof part === "object" && (part as { type?: string }).type === "text")
    .map((part) => String((part as { text?: unknown }).text ?? ""))
    .join("\n")
}

export function nodeHost(pi: ExtensionAPI): Host {
  return {
    pid: process.pid,
    now: () => Date.now(),
    env: (name) => process.env[name],
    read: (path) => readFile(path, "utf8"),
    readBase64: (path) => readFile(path, "base64"),
    after: (ms, fn) => {
      const timer = setTimeout(fn, ms)
      if (typeof timer.unref === "function") timer.unref()
      return () => clearTimeout(timer)
    },
    exec: async (command, args, timeoutMs) => {
      const result = await pi.exec(command, args, { timeout: timeoutMs })
      return { code: result.code }
    },
    watch: (folder, changed, broken) => {
      try {
        const watcher = watch(folder, { persistent: false }, () => changed())
        watcher.on("error", () => {
          watcher.close()
          broken()
        })
        return () => watcher.close()
      } catch (err) {
        return null
      }
    },
    post: (socketPath, path, body, token) => {
      let cancel: () => void = () => {}
      const response = new Promise<Response>((resolve, reject) => {
        const req = httpRequest({
          socketPath, path, method: "POST",
          headers: { authorization: "Bearer " + token, "content-type": "application/json", "content-length": Buffer.byteLength(body), connection: "close" },
        }, (res) => {
          const chunks: Buffer[] = []
          res.on("data", (chunk: Buffer) => chunks.push(chunk))
          res.on("end", () => {
            const status = res.statusCode || 0
            resolve({ status, ok: status >= 200 && status < 300, text: Buffer.concat(chunks).toString("utf8") })
          })
          res.on("error", reject)
        })
        req.on("error", reject)
        cancel = () => req.destroy(new Error("cancelled"))
        req.end(body)
      })
      return { response, cancel: () => cancel() }
    },
  }
}
