import { fork, type ChildProcess } from "node:child_process"
import { once } from "node:events"
import { existsSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from "node:fs"
import { join } from "node:path"
import { isDeepStrictEqual } from "node:util"
import { command, type AppWindow, type Message } from "./driver.ts"
import { fakeCopilotModel } from "./copilot-model.ts"
import { TerminalAgent, terminalWindow } from "./terminal.ts"
import { ensureExited, sleep, stopEach, until } from "./util.ts"

type Event = {
  type: string; id: string; agentId?: string
  data?: { content?: string; delivery?: string; messageId?: string; turnId?: string; toolRequests?: unknown[] }
}

export function copilotHistory(jsonl: string) {
  const messages: Message[] = []
  let run: string | undefined
  let final: string | undefined
  for (const line of jsonl.split("\n")) {
    let event: Event
    try { event = JSON.parse(line) } catch { continue }
    if (event.agentId !== undefined) continue
    const { id, type, data } = event
    if (type === "user.message" && typeof data?.content === "string") {
      if (data.delivery !== "steering") run = undefined
      run ??= data.messageId ?? id
      final = undefined
      messages.push({ role: "user", text: data.content, turn: run })
    } else if (type === "assistant.turn_start") {
      run ??= id
      final = undefined
    } else if (type === "assistant.message") {
      run ??= id
      if (data?.content) messages.push({ role: "agent", text: data.content, turn: run })
      final = data?.toolRequests?.length ? undefined : data?.turnId
    } else if (run && (type === "abort" || (type === "assistant.turn_end" && final !== undefined && final === data?.turnId))) {
      messages.push({ role: "ended", text: "", turn: run, ...(type === "abort" ? { mark: "aborted" } : {}) })
      run = undefined
      final = undefined
    }
  }
  return { messages, running: run !== undefined }
}

export function copilotEnd(history: ReturnType<typeof copilotHistory>, since: number) {
  const last = history.messages.at(-1)
  return !history.running && history.messages.length > since && last?.role === "ended" ? last : undefined
}

const userSettings = { theme: "dark" }

const quote = (text: string) => `'${text.replaceAll("'", "'\\''")}'`

export class CopilotDriver extends TerminalAgent {
  readonly kind = "copilot"
  readonly tool = command("copilot", "COPILOT_BIN")
  readonly folder = join(this.root, "home")
  readonly environment = { COPILOT_HOME: this.folder, COPILOT_CACHE_HOME: join(this.root, "cache"), COPILOT_AUTO_UPDATE: "false" }
  readonly busyFollowUp = true
  protected ready = /(?:\/help\s+show help|\?\s+help|\/\s+commands)/i
  private modelProcess: ChildProcess | undefined
  private providerURL: string | undefined
  private secondCount = 0
  private copilotWindow: AppWindow | undefined

  private readonly shell: boolean

  constructor(name: string, shell = false) {
    super(name)
    this.shell = shell
  }

  get window(): AppWindow | undefined {
    if (this.offscreen) return undefined
    if (!this.copilotWindow) {
      const terminal = terminalWindow(this.tmux, `ks-conf copilot ${this.name} ${process.pid}`, "sent", "alone")
      this.copilotWindow = {
        ...terminal,
        look: async () => {
          const view = await terminal.look()
          const thread = view.thread && this.shows(this.session)
          return { ...view, thread, focused: thread && view.focused }
        },
        second: () => this.second(),
      }
    }
    return this.copilotWindow
  }

  async setUp() {
    mkdirSync(this.folder)
    mkdirSync(this.environment.COPILOT_CACHE_HOME)
    writeFileSync(join(this.folder, "config.json"), JSON.stringify({ trustedFolders: [this.project] }))
    writeFileSync(join(this.folder, "settings.json"), JSON.stringify(userSettings))
    if (process.env.COPILOT_FAKE_MODEL !== "1") return
    const child = fork(new URL("./copilot-model.ts", import.meta.url), [this.project], { stdio: ["ignore", "ignore", "ignore", "ipc"] })
    this.modelProcess = child
    const [port] = await once(child, "message", { signal: AbortSignal.timeout(10_000) })
    if (!Number.isInteger(port) || port < 1 || port > 65535) throw new Error("Copilot's scripted model did not announce a loopback port")
    this.providerURL = `http://127.0.0.1:${port}/v1`
  }

  protected launch() {
    const model = this.providerURL ? fakeCopilotModel : process.env.COPILOT_MODEL ?? "claude-haiku-5.5"
    const env = { ...this.environment, COPILOT_TELEMETRY_DISABLED: "true", COPILOT_MODEL: model, ...(this.providerURL ? {
      COPILOT_OFFLINE: "true", COPILOT_PROVIDER_BASE_URL: this.providerURL, COPILOT_PROVIDER_API_KEY: "x",
    } : {}) }
    const assignments = Object.entries(env).map(([key, value]) => `${key}=${quote(value)}`).join(" ")
    const modelFlag = this.providerURL ? "" : ` --model ${quote(model)}`
    return `exec env ${assignments} ${quote(this.tool)}${modelFlag} --disable-builtin-mcps --no-custom-instructions${this.shell ? " --allow-tool shell" : ""}`
  }

  private get sessions() { return join(this.folder, "session-state") }

  private workspace(session: string) {
    const file = join(this.sessions, session, "workspace.yaml")
    return existsSync(file) ? readFileSync(file, "utf8") : ""
  }

  private sessionIds() {
    if (!existsSync(this.sessions)) return []
    return readdirSync(this.sessions).filter((id) => this.workspace(id).split("\n").includes(`cwd: ${this.project}`))
  }

  protected async find() {
    return this.sessionIds().find((id) => this.history(id).messages.some((message) => message.role === "user"))
  }

  title() { return this.sessionTitle(this.session) }

  private sessionTitle(session: string | undefined) {
    if (!session) return undefined
    const workspace = this.workspace(session)
    if (!/^user_named: true$/m.test(workspace)) return undefined
    return /^name: (.+)$/m.exec(workspace)?.[1]
  }

  private shows(session: string | undefined) {
    const name = this.sessionTitle(session)
    const pane = this.tmux.paneTitle()
    return name !== undefined && pane.startsWith(`${name} - `) && pane.endsWith("GitHub Copilot")
  }

  untouched() {
    try {
      const { experimental, ...settings } = JSON.parse(readFileSync(join(this.folder, "settings.json"), "utf8"))
      return [
        ...(experimental === true ? [] : ["Copilot's settings.json must keep experimental set to true"]),
        ...(isDeepStrictEqual(settings, userSettings) ? [] : ["Copilot's settings.json changed outside experimental"]),
      ]
    } catch {
      return ["Copilot's settings.json is missing or unreadable"]
    }
  }

  private extensionName() {
    const folder = join(this.folder, "extensions")
    const names = existsSync(folder) ? readdirSync(folder).filter((name) => existsSync(join(folder, name, "extension.mjs"))) : []
    if (names.length !== 1) throw new Error("Expected exactly one installed Copilot connector in the scratch home")
    return `user:${names[0]}`
  }

  private requireNoApproval(name: string) {
    const path = join(this.folder, "permissions-config.json")
    if (!existsSync(path)) return
    const approvals = JSON.stringify(JSON.parse(readFileSync(path, "utf8")))
    if (approvals.includes(`"extensionName":${JSON.stringify(name)}`)) {
      throw new Error(`Copilot already has a saved approval for ${name} before the driver approved it`)
    }
  }

  protected async answerScreens() {
    const name = this.extensionName()
    await until(`Copilot's first launch approval prompt for ${name}`, () => {
      const screen = this.tmux.screen()
      return screen.includes(`Launch extension "${name}"?`)
        && /\b5[.)]?\s+Yes, and always allow[^\n]*in any repository or folder/.test(screen) ? true : undefined
    }, 90)
    this.requireNoApproval(name)
    this.tmux.keys("5")
    await super.answerScreens()
  }

  async start() {
    const changed = this.untouched()
    if (changed.length) throw new Error(changed.join("; "))
    this.requireNoApproval(this.extensionName())
    await super.start()
    await this.nameSession(this.session!, this.name)
  }

  private async nameSession(session: string, name: string) {
    await this.tmux.type(`/rename ${name}`)
    await until(`Copilot showing ${name}`, () => this.sessionTitle(session) === name && this.shows(session) ? true : undefined, 15)
  }

  private async second() {
    const previous = new Set(this.sessionIds())
    this.tmux.keys("C-u")
    await this.tmux.type("/new")
    const id = await until("a new conversation in the same Copilot pane", () => {
      if (this.shows(this.session) || !this.ready.test(this.tmux.screen())) return undefined
      return this.sessionIds().find((session) => !previous.has(session))
    }, 30)
    const name = `osprey ${++this.secondCount}`
    await this.nameSession(id, name)
    return {
      name, conversation: `copilot:${id}`, owns: (conversation: string | undefined) => conversation === `copilot:${id}`,
      shown: () => this.shows(id), idle: (seconds: number, since?: number) => this.waitForEnd(id, seconds, since),
      messages: async () => this.history(id).messages,
    }
  }

  private history(session: string | undefined) {
    const file = session && join(this.sessions, session, "events.jsonl")
    return copilotHistory(file && existsSync(file) ? readFileSync(file, "utf8") : "")
  }

  async messages(): Promise<Message[]> { return this.history(this.session).messages }

  private async waitForEnd(session: string | undefined, seconds: number, since = 0) {
    await until("the end of Copilot's recorded turn", () => copilotEnd(this.history(session), since), seconds)
  }

  async idle(seconds: number, since?: number) { await this.waitForEnd(this.session, seconds, since) }

  async interrupt() {
    const since = this.history(this.session).messages.length
    this.tmux.keys("Escape")
    await sleep(120)
    this.tmux.keys("Escape")
    const end = await until("Copilot recording the interrupted turn's end", () => copilotEnd(this.history(this.session), since), 15)
    if (end.mark !== "aborted") throw new Error("Copilot ended the running turn without recording an abort")
  }

  diagnostics() {
    return { ...super.diagnostics(), "tmux-pane-title": () => this.tmux.paneTitle() }
  }

  async stop(keep: boolean) {
    await stopEach(async () => {
      const child = this.modelProcess
      if (!child?.pid) return
      child.kill()
      await ensureExited([child.pid], 5_000, "Copilot's scripted model")
    }, () => super.stop(keep))
  }
}
