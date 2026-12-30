import { cpSync, existsSync } from "node:fs"
import { join } from "node:path"
import { type AgentDriver, type AppWindow, type Message, removeScratch, scratch, settled } from "./driver.ts"
import { RoamPage } from "./roam-page.ts"
import { ScratchRoam, type Spoken } from "./scratch-roam.ts"
import { tail } from "./artifacts.ts"
import { sleep, stopEach } from "./util.ts"

const composer = `[...document.querySelectorAll('[data-composer] [contenteditable=true], [data-composer] textarea')].find((box) => box.getClientRects().length)`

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
  private other: string | undefined
  private readonly page: RoamPage
  private readonly automated: RoamPage
  private endAsking: (() => Promise<unknown>) | undefined

  constructor(name: string) {
    this.name = name
    const { root, project } = scratch(name)
    this.root = root
    this.project = project
    this.pi = new ScratchRoam(root, project)
    this.page = new RoamPage(root)
    this.automated = new RoamPage(root, "automated-chrome")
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
  async messages(id = this.id!) { return roamMessages(await this.pi.messages(id)) }
  title() { return this.id === undefined ? undefined : this.pi.title(this.id) }
  async interrupt() { await this.pi.do({ op: "stop", session: this.id }) }

  readonly server = { stop: () => this.pi.stopServer(), start: () => this.pi.start() }

  untouched() {
    return existsSync(join(this.pi.plugins, "conformance-driver", "plugin.json")) ? [] : ["uninstalling removed another plugin"]
  }

  diagnostics() {
    return { "pi-roam-log": () => tail(join(this.root, "pi-roam.log"), 64 * 1024).toString("utf8").replace(/sign-in\/owner\/\S*/g, "sign-in") }
  }

  readonly approval = {
    prepare: async () => { this.endAsking ??= await this.pi.askBeforeCommands("otherwise allow\nask touch *\n") },
    done: async () => {
      await this.endAsking?.()
      this.endAsking = undefined
    },
    answer: async () => { await this.pi.do({ op: "answer", session: this.id, answer: { allow: true } }) },
  }

  private async signedIn(page: RoamPage, options: Parameters<RoamPage["open"]>[1]) {
    try {
      await page.open(this.pi.signInLink(), options)
      await page.shows("the signed-in page", "document.readyState === 'complete' && !location.href.includes('sign-in')", 60)
    } catch (error) {
      await page.close()
      throw error
    }
  }

  private async show(id: string) {
    const url = `${this.pi.origin}/at/w/${id}`
    if (this.page.pid === undefined) {
      await this.signedIn(this.page, { visible: process.env.OFFSCREEN !== "1" })
    }
    await this.page.go(url)
    await this.page.shows("the conversation's message box", `location.pathname.includes('${id}') && !!${composer}`, 60)
  }

  readonly window: AppWindow = {
    owns: (listed) => this.page.pid !== undefined && Number(listed.spec.split(":")[0]) === this.page.pid,
    reopens: false,
    takeBehindDraft: "sent",
    takeInFrontOfDraft: "alone",
    show: () => this.show(this.id!),
    look: async () => {
      const seen = await this.page.evaluate(`(() => { const box = ${composer}; const thread = location.pathname.includes('${this.id}') && !!box
        return { thread, focused: thread && document.hasFocus() && document.visibilityState === "visible", draft: thread ? (box.value ?? box.textContent) || null : null } })()`)
        .catch(() => undefined)
      return seen ?? { thread: false, focused: false, draft: null }
    },
    fill: async (text) => {
      await this.page.evaluate(`(() => { ${composer}.focus(); document.execCommand("insertText", false, ${JSON.stringify(text)}) })()`)
      const shown = await this.window.look()
      if (!shown.draft?.includes(text)) throw new Error(`the conversation's message box did not take the draft: ${JSON.stringify(shown)}`)
    },
    close: () => this.page.close(),
    second: async () => {
      const id = this.other ??= await this.pi.make("osprey")
      await this.show(id)
      return {
        name: "osprey", conversation: `pi-roam:${id}@${this.folder}`, owns: (conversation) => conversation === `pi-roam:${id}@${this.folder}`,
        idle: (seconds) => settled(() => this.messages(id), seconds), messages: () => this.messages(id),
        shown: async () => (await this.page.evaluate(`location.pathname.includes('${id}')`)) === true,
      }
    },
    openAutomated: async (kind) => {
      const id = this.other ??= await this.pi.make("osprey")
      await this.signedIn(this.automated, { automated: kind })
      try {
        await this.automated.go(`${this.pi.origin}/at/w/${id}`)
        const signals = await this.automated.shows("the automated page with focus", `location.pathname.includes('${id}') && !!${composer} && document.hasFocus()
          && { webdriver: navigator.webdriver === true, headless: /HeadlessChrome\\//.test(navigator.userAgent) }`, 60)
        if (signals.webdriver !== (kind === "webdriver") || signals.headless !== (kind === "headless"))
          throw new Error(`the automated page does not show only the ${kind} signal: ${JSON.stringify(signals)}`)
      } catch (error) {
        await this.automated.close()
        throw error
      }
      await sleep(1000)
      return () => this.automated.close()
    },
  }

  async stop(keep: boolean) {
    await stopEach(() => this.page.close(), () => this.automated.close(), () => this.pi.stop())
    removeScratch(this.root, keep)
  }
}
