import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs"
import { createServer, type Server } from "node:net"
import { join } from "node:path"
import { type AgentDriver, type AppWindow, type Message, command, removeScratch, scratch } from "./driver.ts"
import { homeChanges, snapshotHome, type HomeSnapshot } from "./home-audit.ts"
import { runOffscreen } from "./options.ts"
import { terminalWindow } from "./terminal.ts"
import { Tmux } from "./tmux.ts"
import { ensureExited, freePort, run, stopEach, until } from "./util.ts"

type OpenCodeEntry = {
  id: string
  type: string
  text?: string
  content?: { type: string; text?: string }[]
  outcome?: "succeeded" | "interrupted" | "failed"
}

type Page<T> = { data: T[]; cursor?: { next?: string } }
type Session = { id: string; location: { directory: string } }
type Service = { pid: number; url: string; password: string }

const firstAnswerSeconds = 90

export function openCodeMessages(newestFirst: OpenCodeEntry[]): Message[] {
  const messages: Message[] = []
  let turn: string | undefined
  for (const entry of [...newestFirst].reverse()) {
    if (entry.type === "user" && typeof entry.text === "string") {
      turn ??= entry.id
      messages.push({ role: "user", text: entry.text, turn, mark: entry.id.startsWith("msg_keyscribe_") ? entry.id : undefined })
    } else if (entry.type === "assistant") {
      const text = entry.content?.filter((part) => part.type === "text").map((part) => part.text).join("\n")
      if (text) messages.push({ role: "agent", text, turn })
    } else if (entry.type === "idle") {
      messages.push({ role: "ended", text: "", turn })
      turn = undefined
    }
  }
  return messages
}

export class OpencodeDriver implements AgentDriver {
  readonly kind = "opencode"
  readonly hostOnly = true
  readonly tool = command("opencode", "OPENCODE_BIN")
  readonly name: string
  readonly root: string
  readonly project: string
  readonly folder: string
  readonly environment: Record<string, string>
  readonly window: AppWindow | undefined
  private readonly tmux: Tmux
  private readonly auto: boolean
  private port: number | undefined
  private portHeld: Server | undefined
  private thread: string | undefined
  private configBefore: HomeSnapshot | undefined

  constructor(name: string, auto = false) {
    this.name = name
    this.auto = auto
    const { root, project } = scratch(name)
    this.root = root
    this.project = project
    this.environment = {
      XDG_CONFIG_HOME: join(root, "config"), XDG_DATA_HOME: join(root, "data"),
      XDG_STATE_HOME: join(root, "state"), XDG_CACHE_HOME: join(root, "cache"),
      TMPDIR: join(root, "tmp"),
    }
    this.folder = join(this.environment.XDG_CONFIG_HOME, "opencode")
    this.tmux = new Tmux(`ks-conf-${process.pid}`, command("tmux", "TMUX_BIN"))
    this.window = runOffscreen() ? undefined : terminalWindow(this.tmux, `ks-conf opencode ${name} ${process.pid}`, "sent", "alone")
  }

  get conversation() { return this.thread ? `opencode:${this.thread}` : undefined }
  get serviceFile() { return join(this.environment.XDG_STATE_HOME, "opencode", "service.json") }
  private get configFile() { return join(this.folder, "opencode.json") }

  owns(conversation: string | undefined) {
    return !!this.thread && !!conversation && conversation.includes(this.thread)
  }

  async setUp() {
    mkdirSync(this.folder, { recursive: true })
    for (const path of Object.values(this.environment)) mkdirSync(path, { recursive: true })
    const file = process.env.OPENCODE_CONFIG_FILE
    let providers: unknown
    if (file) {
      try { providers = JSON.parse(readFileSync(file, "utf8")).providers }
      catch { throw new Error("OPENCODE_CONFIG_FILE could not be read as an OpenCode JSON config") }
    }
    writeFileSync(this.configFile, JSON.stringify({ model: process.env.OPENCODE_MODEL ?? "opencode/big-pickle", providers }), { mode: 0o600 })
    this.configBefore = this.config()
    this.port = await freePort()
    this.cli(["service", "set", "port", String(this.port)])
  }

  private cli(args: string[], timeout = 30) {
    const result = run(this.tool, args, { env: { ...process.env, ...this.environment }, cwd: this.project, timeout })
    if (result.status !== 0) throw new Error(`OpenCode ${args.join(" ")} failed`)
  }

  private service(): Service | undefined {
    if (!existsSync(this.serviceFile)) return undefined
    let service: Service
    try { service = JSON.parse(readFileSync(this.serviceFile, "utf8")) }
    catch { throw new Error("OpenCode's scratch service record could not be read") }
    const url = `http://127.0.0.1:${this.port}`
    if (!service || service.url !== url || !Number.isSafeInteger(service.pid) || service.pid <= 0 || typeof service.password !== "string") {
      throw new Error("OpenCode did not record the scratch loopback service")
    }
    return service
  }

  private async api<T>(path: string, method = "GET", body?: unknown, seconds = 10): Promise<T> {
    const service = this.service()
    if (!service) throw new Error("OpenCode's scratch service is not running")
    const headers = { authorization: `Basic ${Buffer.from(`opencode:${service.password}`).toString("base64")}`, "content-type": "application/json", connection: "close" }
    const response = await fetch(`${service.url}${path}`, { method, headers, body: body === undefined ? undefined : JSON.stringify(body), redirect: "error", signal: AbortSignal.timeout(seconds * 1000) })
    if (!response.ok) throw new Error(`OpenCode ${method} ${path} returned HTTP ${response.status}`)
    return (response.status === 204 ? undefined : await response.json()) as T
  }

  async start() {
    const quote = (text: string) => `'${text.replaceAll("'", "'\\''")}'`
    const environment = Object.entries(this.environment).map(([key, value]) => `${key}=${quote(value)}`).join(" ")
    const first = "Reply with only the word ready."
    this.tmux.start(this.project, `exec env ${environment} ${quote(this.tool)}${this.auto ? " --auto" : ""} --prompt ${quote(first)}`)
    this.thread = await until("the scratch OpenCode session", async () => {
      if (!this.service()) return undefined
      const sessions = await this.api<Page<Session>>("/api/session?parentID=null&archived=false&limit=50", "GET", undefined, firstAnswerSeconds)
      return sessions.data.find((session) => session.location.directory === this.project)?.id
    }, firstAnswerSeconds, 500)
    const outcome = await this.waitForIdle(180)
    if (outcome !== "succeeded") throw new Error(`OpenCode's setup prompt ended as ${outcome}; check the scratch model and TUI screen`)
    await this.api(`/api/session/${this.thread}`, "PATCH", { title: this.name })
    await until(`OpenCode showing ${this.name}`, () => this.tmux.paneTitle() === `OC | ${this.name}` ? true : undefined, 15)
  }

  private async waitForIdle(seconds: number) {
    const thread = this.thread
    if (!thread) throw new Error("OpenCode has no scratch session")
    return until("OpenCode's recorded idle event", async () => {
      const active = await this.api<{ data: Record<string, unknown> }>("/api/session/active")
      if (thread in active.data) return undefined
      const latest = await this.api<Page<OpenCodeEntry>>(`/api/session/${thread}/message?limit=1&order=desc`)
      return latest.data[0]?.type === "idle" ? latest.data[0].outcome : undefined
    }, seconds, 500)
  }

  async idle(seconds: number) { await this.waitForIdle(seconds) }

  async messages(): Promise<Message[]> {
    if (!this.thread) return []
    const path = `/api/session/${this.thread}/message?limit=50`
    const entries: OpenCodeEntry[] = []
    let page = await this.api<Page<OpenCodeEntry>>(`${path}&order=desc`)
    while (page.data.length) {
      entries.push(...page.data)
      if (!page.cursor?.next) break
      page = await this.api<Page<OpenCodeEntry>>(`${path}&cursor=${encodeURIComponent(page.cursor.next)}`)
    }
    return openCodeMessages(entries)
  }

  async interrupt() {
    await until("OpenCode's interrupt hint", () => /esc interrupt/.test(this.tmux.screen()) ? true : undefined, 10)
    this.tmux.keys("Escape")
    await until("OpenCode's interrupt confirmation", () => /esc again to interrupt/.test(this.tmux.screen()) ? true : undefined, 2, 50)
    this.tmux.keys("Escape")
  }

  private config() { return snapshotHome(this.folder, ["opencode.json", "opencode.jsonc"]) }

  untouched() {
    return this.configBefore ? homeChanges(this.configBefore, this.config()) : ["OpenCode had no scratch config to compare"]
  }

  diagnostics() {
    return { "tmux-screen": () => this.tmux.screen(), "tmux-pane-title": () => this.tmux.paneTitle() }
  }

  private async stopService() {
    const service = this.service()
    if (!service) return
    await stopEach(async () => this.cli(["service", "stop"]), () => ensureExited([service.pid], 10_000, "OpenCode's scratch service"))
  }

  private async holdPort() {
    const held = createServer((connection) => connection.destroy())
    await new Promise<void>((resolve, reject) => { held.once("error", reject).listen(this.port, "127.0.0.1", resolve) })
    this.portHeld = held
  }

  private async releasePort() {
    const held = this.portHeld
    this.portHeld = undefined
    if (held) await new Promise((resolve) => held.close(resolve))
  }

  readonly server = {
    stop: async () => {
      await this.stopService()
      await this.holdPort()
    },
    start: async () => {
      await this.releasePort()
      this.cli(["service", "start"], firstAnswerSeconds)
      await this.api("/api/session/active")
    },
  }

  async stop(keep: boolean) {
    await stopEach(async () => { await this.window?.close() }, () => this.tmux.stop(), () => this.releasePort(), () => this.stopService())
    removeScratch(this.root, keep)
  }
}
