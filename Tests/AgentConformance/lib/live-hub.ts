import { randomBytes } from "node:crypto"
import { mkdirSync, rmSync, writeFileSync } from "node:fs"
import { createServer, type Server, type ServerResponse } from "node:http"
import { join } from "node:path"

export type HubEvent = { at: number; op: string; instance?: string; session?: string } & Record<string, any>

export class LiveHub {
  readonly events: HubEvent[] = []
  readonly instances = new Map<string, string>()
  readonly folder: string
  readonly token = randomBytes(16).toString("hex")
  quiet = false
  private server: Server | undefined
  private poll: { response: ServerResponse; members: string[] } | undefined
  private queue: object[] = []

  constructor(folder: string) {
    this.folder = folder
    mkdirSync(folder, { recursive: true, mode: 0o700 })
    writeFileSync(join(folder, "token"), this.token, { mode: 0o600 })
  }

  get config() {
    return {
      protocol: 3, socketPath: join(this.folder, "bridge.sock"), tokenPath: join(this.folder, "token"), readyPath: join(this.folder, "ready.json"),
      installation: "live", setup: this.folder, version: "live", appName: "Live check", plugin: "keyscribe",
    }
  }

  async start() {
    this.server = createServer(async (request, response) => {
      let body = ""
      for await (const chunk of request) body += chunk
      if (request.headers.authorization !== `Bearer ${this.token}`) { response.writeHead(401).end(); return }
      const message = JSON.parse(body)
      if (request.url === "/event") {
        this.events.push({ at: Date.now(), ...message })
        if (message.op === "hello") this.instances.set(message.session, message.instance)
        response.end(JSON.stringify(message.op === "hello" ? { acks: true, quiet: this.quiet } : {}))
        return
      }
      this.poll?.response.end("[]")
      this.poll = { response, members: message.members.map((member: any) => member.session) }
      response.on("close", () => { if (this.poll?.response === response) this.poll = undefined })
      this.flush()
    })
    rmSync(this.config.socketPath, { force: true })
    await new Promise<void>((resolve) => this.server!.listen(this.config.socketPath, resolve))
    writeFileSync(this.config.readyPath, JSON.stringify({ launch: randomBytes(6).toString("hex"), protocol: 3 }))
  }

  async stop() {
    rmSync(this.config.readyPath, { force: true })
    this.poll?.response.destroy()
    this.poll = undefined
    this.server?.closeAllConnections()
    await new Promise<void>((resolve) => (this.server ? this.server.close(() => resolve()) : resolve()))
    this.server = undefined
  }

  private flush() {
    if (!this.poll || !this.queue.length) return
    const { response } = this.poll
    this.poll = undefined
    response.end(JSON.stringify(this.queue.splice(0)))
  }

  command(session: string, command: object) {
    const id = randomBytes(6).toString("hex")
    this.queue.push({ id, expectedSession: session, expiresAt: Date.now() + 30_000, ...command })
    this.flush()
    return id
  }

  of(op: string, match: (event: HubEvent) => boolean = () => true) { return this.events.filter((event) => event.op === op && match(event)) }
}
