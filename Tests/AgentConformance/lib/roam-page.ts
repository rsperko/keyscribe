import { spawn, type ChildProcess } from "node:child_process"
import { join } from "node:path"
import type { AutomatedKind } from "./driver.ts"
import { DevtoolsSession } from "./ultimate.ts"
import { freePort, sleep, until } from "./util.ts"

export class RoamPage {
  private process: ChildProcess | undefined
  private session: DevtoolsSession | undefined
  private readonly root: string

  private readonly profile: string

  constructor(root: string, profile = "chrome") {
    this.root = root
    this.profile = profile
  }

  get pid() { return this.process?.exitCode === null ? this.process.pid : undefined }

  async open(url: string, options: { automated?: AutomatedKind; visible?: boolean } = {}) {
    const port = await freePort()
    this.process = spawn(process.env.CHROME_BIN ?? "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", [
      `--user-data-dir=${join(this.root, this.profile)}`, `--remote-debugging-port=${port}`, "--no-first-run", "--no-default-browser-check",
      ...(options.visible ? ["--app=data:text/html,"] : ["--headless=new", "--window-size=1400,900",
        options.automated === "webdriver" ? "--enable-automation" : "--disable-blink-features=AutomationControlled", "about:blank"]),
    ], { stdio: "ignore", detached: true })
    this.session = await until("the browser's page", () => DevtoolsSession.ofPage(port, () => true).catch(() => undefined), 60)
    if (options.visible) return this.go(url)
    if (options.automated !== "headless") {
      const agent = String(await this.session.evaluate("navigator.userAgent")).replace("HeadlessChrome/", "Chrome/")
      await this.session.send("Emulation.setUserAgentOverride", { userAgent: agent })
    }
    await this.session.send("Emulation.setFocusEmulationEnabled", { enabled: true })
    await this.go(url)
  }

  async focus(on: boolean) {
    await this.session!.send("Emulation.setFocusEmulationEnabled", { enabled: on })
    if (!on) await this.evaluate("Object.defineProperty(document, 'hasFocus', { value: () => false, configurable: true }); window.dispatchEvent(new Event('blur'))")
    else await this.evaluate("delete document.hasFocus; window.dispatchEvent(new Event('focus'))")
  }
  async cover() {
    await this.session!.send("Emulation.setFocusEmulationEnabled", { enabled: false })
    await this.session!.send("Target.createTarget", { url: "about:blank" })
    await this.shows("the page behind another tab", "document.visibilityState === 'hidden'", 10)
  }
  async uncover() {
    await this.session!.send("Page.bringToFront")
    await this.session!.send("Emulation.setFocusEmulationEnabled", { enabled: true })
  }
  async go(url: string) { await this.session!.send("Page.navigate", { url }) }
  evaluate(expression: string) { return this.session?.evaluate(expression) ?? Promise.resolve(undefined) }
  async shows(what: string, expression: string, seconds = 30) {
    return until(what, async () => (await this.evaluate(expression).catch(() => undefined)) || undefined, seconds)
  }
  async picture(): Promise<Buffer> {
    return Buffer.from((await this.session!.send("Page.captureScreenshot", { format: "png" })).result.data, "base64")
  }

  async close() {
    this.session?.close()
    this.session = undefined
    if (!this.process?.pid) return
    try { process.kill(-this.process.pid, "SIGTERM") } catch {}
    await sleep(1000)
    try { process.kill(-this.process.pid, "SIGKILL") } catch {}
    this.process = undefined
  }
}
