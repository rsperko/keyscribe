import { spawn, type ChildProcess } from "node:child_process"
import { closeSync, existsSync, mkdtempSync, openSync, readFileSync, readdirSync, realpathSync, rmSync, writeFileSync } from "node:fs"
import { join, resolve } from "node:path"
import { markKept, scratchPrefixes } from "./scratch.ts"
import { run, sleep, socketAnswers, until } from "./util.ts"

export type TakeResult = {
  id: string
  ok: boolean
  outcome?: string
  receipt?: string
  receiptKind?: string
  conversation?: string
  agent?: string
  request?: string
  reply?: { kind: string; length: number; sha256: string; ending?: string }
  replyProblem?: string
  hud?: string
  problem?: string
  observesInput?: boolean
  history?: string
}

export type LedgerLine = { request?: string; read?: boolean; reason?: string; quiet?: boolean }

const requiredFlags = ["--no-input", "--connector", "--discovery-report", "--wait-reply", "--json", "--config-dir"]

export class Instance {
  readonly folder: string
  private process: ChildProcess | undefined

  readonly binary: string
  private readonly environment: Record<string, string> | undefined

  constructor(binary: string, environment?: Record<string, string>) {
    this.binary = binary
    this.environment = environment
    this.folder = realpathSync(mkdtempSync(`/tmp/${scratchPrefixes.instance}`))
  }

  static locate(): string {
    const binary = resolve(process.env.KEYSCRIBE_APP ?? "KeyScribeDev.app/Contents/MacOS/KeyScribe")
    if (!existsSync(binary)) throw new Error(`no KeyScribe binary at ${binary}: build with make build, or set KEYSCRIBE_APP`)
    const help = run(binary, ["--help"]).stdout
    const missing = requiredFlags.filter((flag) => !help.includes(flag))
    if (missing.length) throw new Error(`${binary} predates ${missing.join(", ")}: rebuild it. Running it could start a second app on the real bridge.`)
    return binary
  }

  get bridge() { return join(this.folder, "agents", "bridge.sock") }

  cli(args: string[], timeout = 180) {
    return run(this.binary, ["--config-dir", this.folder, ...args], { timeout, env: this.env() })
  }

  private env() {
    return this.environment && { ...process.env, ...this.environment }
  }

  setHostEnabled(kind: string, enabled: boolean) {
    const path = join(this.folder, "settings.toml")
    const text = readFileSync(path, "utf8")
    const hosts = `hosts = ${JSON.stringify(enabled ? [kind] : [])}`
    const section = /^\[agents\]\s*?$(?:\n(?!\[)[^\n]*)*/m
    const changed = section.test(text)
      ? text.replace(section, (table) => /^hosts\s*=/m.test(table)
        ? table.replace(/^hosts\s*=.*$/m, hosts)
        : `[agents]\n${hosts}${table.slice("[agents]".length)}`)
      : `${text.trimEnd()}\n\n[agents]\n${hosts}\n`
    writeFileSync(path, changed)
  }

  async prepare() {
    this.spawn()
    await until("settings.toml", () => (existsSync(join(this.folder, "settings.toml")) ? true : undefined), 60)
    await this.quit()
    const settings = join(this.folder, "settings.toml")
    const text = readFileSync(settings, "utf8")
    const enabled = /^\[features\]$/m.test(text)
      ? text.replace(/^\[features\]$/m, "[features]\nagents = true")
      : `${text.trimEnd()}\n\n[features]\nagents = true\n`
    const spoken = "[agents.spoken_result]\nenabled = true\ntext_only = true\n"
    const speaking = /\[agents\.spoken_result\]/.test(enabled)
      ? enabled.replace(/\[agents\.spoken_result\][\s\S]*?(?=\n\[|$)/, spoken)
      : `${enabled.trimEnd()}\n\n${spoken}`
    writeFileSync(settings, speaking)
  }

  windows(): { app: string; spec: string; title: string }[] {
    let app = "", pid = ""
    return this.cli(["--windows-probe"], 30).stdout.split("\n").flatMap((line) => {
      const owner = /^(\S+) pid=(\d+)/.exec(line)
      if (owner) { app = owner[1]; pid = owner[2] }
      const window = /AXStandardWindow id=(cg:\d+).*title=(.*)/.exec(line)
      return window ? [{ app, spec: `${pid}:${window[1]}`, title: window[2] }] : []
    })
  }

  focus(spec: string) {
    const result = this.cli(["--windows-probe", "--focus", spec], 15)
    if (result.status !== 0) throw new Error(`could not bring ${spec} forward: ${result.why}`)
  }

  records(): any[] {
    const folder = join(this.folder, "history")
    if (!existsSync(folder)) return []
    return readdirSync(folder).filter((file) => file.endsWith(".jsonl"))
      .flatMap((file) => readFileSync(join(folder, file), "utf8").trim().split("\n").filter(Boolean).map((line) => JSON.parse(line)))
  }

  entry(id: string): any {
    return this.records().filter((entry) => entry.id === id).at(-1)
  }

  ledger(): LedgerLine[] {
    const path = join(this.folder, "scripted-reads.jsonl")
    return existsSync(path) ? readFileSync(path, "utf8").split("\n").filter(Boolean).map((line) => JSON.parse(line)) : []
  }

  private spawn() {
    const log = openSync(join(this.folder, "app.log"), "a")
    try {
      this.process = spawn(this.binary, ["--config-dir", this.folder, "--no-input"], { stdio: ["ignore", log, log], detached: true, env: this.env() })
    } finally { closeSync(log) }
  }

  async launch() {
    this.spawn()
    await until("the test instance's bridge", async () => ((await socketAnswers(this.bridge)) ? true : undefined), 90)
    await until("the Agent mode", () => (existsSync(join(this.folder, "modes", "_agent.toml")) ? true : undefined), 30)
  }

  async quit() {
    const running = this.process
    this.process = undefined
    if (!running || running.exitCode !== null) return
    running.kill("SIGTERM")
    for (let waited = 0; waited < 50 && running.exitCode === null; waited++) await sleep(100)
    if (running.exitCode === null) running.kill("SIGKILL")
    await sleep(300)
  }

  connector(action: "install" | "uninstall" | "status", agent: string, folder: string, tool?: string) {
    return this.cli(["--connector", action, agent, "--folder", folder, ...(tool ? ["--tool", tool] : [])])
  }

  take(text: string, options: { waitReply?: number; mode?: string; timeout?: number } = {}): TakeResult {
    const args = ["--agent-take", text, "--json", "--timeout", String(options.timeout ?? 60)]
    if (options.waitReply) args.push("--wait-reply", String(options.waitReply))
    if (options.mode) args.push("--mode", options.mode)
    const speaking = 2 * (20 + text.length / 100)
    const ran = this.cli(args, (options.timeout ?? 60) + (options.waitReply ?? 0) + speaking + 30)
    const line = ran.stdout.trim().split("\n").reverse().find((candidate) => candidate.startsWith("{"))
    if (!line) throw new Error(`agent-take printed no result: ${ran.why}`)
    return JSON.parse(line) as TakeResult
  }

  async dispose(keep: boolean) {
    await this.quit()
    if (keep) markKept(this.folder)
    else rmSync(this.folder, { recursive: true, force: true })
  }
}
