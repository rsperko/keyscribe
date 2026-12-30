import { fork, spawn, type ChildProcess } from "node:child_process"
import { randomBytes } from "node:crypto"
import { closeSync, cpSync, existsSync, mkdirSync, openSync, realpathSync, writeFileSync } from "node:fs"
import { dirname, join } from "node:path"
import { fileURLToPath } from "node:url"
import { command } from "./driver.ts"
import { roamModel } from "./roam-model.ts"
import { freePort, run, sleep, until } from "./util.ts"

const here = dirname(fileURLToPath(import.meta.url))
const driverPlugin = join(here, "../roam-driver")

export type Spoken = { role: "user" | "assistant"; text: string; entry: number; stop?: string; author?: { kind: string; person?: string; name?: string } | null }

export class ScratchRoam {
  readonly tool = command("pi-roam", "PI_ROAM_BIN")
  readonly folder: string
  readonly home: string
  readonly root: string
  port = 0
  private readonly secret = randomBytes(16).toString("hex")
  private process: ChildProcess | undefined
  private model: ChildProcess | undefined

  private readonly project: string

  constructor(root: string, project = root) {
    this.root = root
    this.project = project
    this.folder = join(root, "pi")
    this.home = join(root, "home")
  }

  get origin() { return `http://127.0.0.1:${this.port}` }
  get plugins() { return join(this.folder, "plugins") }
  get environment() {
    const kept = Object.fromEntries(Object.entries(process.env).filter(([key]) => !/^(PI_|ULTIMATE_)/.test(key)))
    return { ...kept, HOME: this.home, CONFORMANCE_DRIVER_SECRET: this.secret, NO_COLOR: "1" }
  }

  async setUp() {
    for (const folder of [this.home, this.plugins]) mkdirSync(folder, { recursive: true })
    cpSync(driverPlugin, join(this.plugins, "conformance-driver"), { recursive: true })
    this.model = fork(join(here, "roam-model.ts"), [this.project], { stdio: ["ignore", "ignore", "ignore", "ipc"] })
    const port = await new Promise<number>((resolve, reject) => {
      this.model!.once("message", (value) => resolve(value as number))
      this.model!.once("exit", () => reject(new Error("the scripted model did not start")))
    })
    writeFileSync(join(this.folder, "models.json"), JSON.stringify({ providers: { mock: {
      baseUrl: `http://127.0.0.1:${port}/v1`, api: "openai-completions", apiKey: "mock", models: [{ id: roamModel, contextWindow: 100_000, input: ["text", "image"] }] } } }))
    writeFileSync(join(this.folder, "pi.json"), JSON.stringify({ kinds: { "pi.sessions.defaults": { value: {
      model: { provider: { thing: "pi.providers.compatible:mock" }, model: roamModel, thinking: "off" } } } } }))
    this.port = await freePort()
  }

  async start() {
    const log = openSync(join(this.root, "pi-roam.log"), "a")
    try {
      this.process = spawn(this.tool, ["server", "--dir", this.folder, "--port", String(this.port)],
        { env: this.environment, cwd: this.home, stdio: ["ignore", log, log], detached: true })
    } finally {
      closeSync(log)
    }
    await until("Pi Roam to serve", async () => ((await fetch(this.origin, { signal: AbortSignal.timeout(2000) }).catch(() => null)) ? true : undefined), 60)
  }

  cli(...args: string[]) {
    return run(this.tool, [...args, "--dir", this.folder], { env: this.environment, cwd: this.home, timeout: 90 })
  }

  async stopServer() {
    const process_ = this.process
    if (!process_?.pid) return
    const gone = new Promise<void>((resolve) => process_.once("exit", () => resolve()))
    try { process.kill(-process_.pid, "SIGTERM") } catch {}
    await Promise.race([gone, sleep(10_000)])
    try { process.kill(-process_.pid, "SIGKILL") } catch {}
    this.process = undefined
  }

  async stop() {
    await this.stopServer()
    this.model?.kill()
  }

  async do<T = any>(asked: { op: string } & Record<string, unknown>): Promise<T> {
    const answer = await fetch(`${this.origin}/x/conformance.driver/do`, { method: "POST", body: JSON.stringify(asked),
      headers: { authorization: `Bearer ${this.secret}`, "content-type": "application/json", connection: "close" }, signal: AbortSignal.timeout(60_000) })
    if (!answer.ok) throw new Error(`the driver plugin answered ${answer.status} to ${asked.op}: ${(await answer.text()).slice(0, 500)}`)
    return await answer.json() as T
  }

  async make(name: string, parent?: string) { return (await this.do<{ workspace: string }>({ op: "make", name, ...(parent ? { parent } : {}) })).workspace }
  title(session: string) { return this.do<string>({ op: "name", session }) }
  messages(session: string) { return this.do<Spoken[]>({ op: "messages", session }) }

  async askBeforeCommands(rules: string) {
    const here = join(dirname(realpathSync(this.tool)), "..")
    const recipe = [here, join(here, "node_modules/@earendil-works/pi-roam")].map((folder) => join(folder, "docs/recipes/rc-approvals")).find(existsSync)
    if (!recipe) throw new Error(`Pi Roam's approvals recipe was not found beside ${this.tool}`)
    if (!existsSync(join(this.plugins, "approvals"))) cpSync(recipe, join(this.plugins, "approvals"), { recursive: true, filter: (path) => !path.startsWith(join(recipe, "test")) })
    const applied = this.cli("apply")
    if (applied.status !== 0) throw new Error(`the approvals plugin did not load: ${applied.why}`)
    const { thing } = await this.do<{ thing: string }>({ op: "thing", kind: "acme.approvals.rules", name: "Rules", input: { rules } })
    return () => this.do({ op: "unmake", thing })
  }

  signInLink() {
    const printed = run(this.tool, ["login", "--link", "--dir", this.folder], { env: this.environment, cwd: this.home, timeout: 60 })
    const link = /https?:\/\/\S+/.exec(printed.stdout)?.[0]
    if (!link) throw new Error("Pi Roam printed no sign-in link")
    return link
  }
}
