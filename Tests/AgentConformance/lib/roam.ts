import { cpSync, existsSync } from "node:fs"
import { join } from "node:path"
import { type AgentDriver, type Message, removeScratch, scratch, settled } from "./driver.ts"
import { ScratchRoam, type Spoken } from "./scratch-roam.ts"
import { tail } from "./artifacts.ts"

export function roamMessages(spoken: Spoken[]): Message[] {
  return spoken.flatMap((message): Message[] => {
    if (message.role === "user") return [{ role: "user", text: message.text }]
    return [
      ...(message.text ? [{ role: "agent" as const, text: message.text }] : []),
      ...(message.stop === "toolUse" ? [] : [{ role: "ended" as const, text: "" }]),
    ]
  })
}

export class RoamDriver implements AgentDriver {
  readonly kind = "pi-roam"
  readonly name: string
  readonly project: string
  private readonly root: string
  private readonly pi: ScratchRoam
  private id: string | undefined

  constructor(name: string) {
    this.name = name
    const { root, project } = scratch(name)
    this.root = root
    this.project = project
    this.pi = new ScratchRoam(root, project)
  }

  get tool() { return this.pi.tool }
  get folder() { return this.pi.folder }
  get conversation() { return this.id === undefined ? undefined : `pi-roam:${this.id}@${this.folder}` }
  owns(conversation: string | undefined) { return this.id !== undefined && conversation === this.conversation }

  async setUp() {
    await this.pi.setUp()
    if (process.env.ROAM_PLUGINS) cpSync(process.env.ROAM_PLUGINS, join(this.pi.plugins, "ultimate"), { recursive: true })
  }

  async start() {
    await this.pi.start()
    this.id = await this.pi.make(this.name)
  }

  idle(seconds: number) { return settled(() => this.messages(), seconds) }
  async messages() { return roamMessages(await this.pi.messages(this.id!)) }
  async interrupt() { await this.pi.do({ op: "stop", session: this.id }) }

  readonly server = { stop: () => this.pi.stopServer(), start: () => this.pi.start() }

  untouched() {
    return existsSync(join(this.pi.plugins, "conformance-driver", "plugin.json")) ? [] : ["uninstalling removed another plugin"]
  }

  diagnostics() {
    return { "pi-roam-log": () => tail(join(this.root, "pi-roam.log"), 64 * 1024).toString("utf8").replace(/sign-in\/owner\/\S*/g, "sign-in") }
  }

  async stop(keep: boolean) {
    await this.pi.stop()
    removeScratch(this.root, keep)
  }
}
