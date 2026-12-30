import { spawn, type ChildProcess } from "node:child_process"
import { join } from "node:path"
import { DevtoolsSession } from "./ultimate.ts"
import { freePort, sleep, until } from "./util.ts"

export class RoamPage {
  private process: ChildProcess | undefined
  private session: DevtoolsSession | undefined
  private readonly root: string

  constructor(root: string) { this.root = root }

  async open(url: string, options: { automated?: boolean } = {}) {
    const port = await freePort()
    this.process = spawn(process.env.CHROME_BIN ?? "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", [
      `--user-data-dir=${join(this.root, "chrome")}`, `--remote-debugging-port=${port}`, "--headless=new", "--window-size=1400,900",
      "--disable-blink-features=AutomationControlled", "--no-first-run", "--no-default-browser-check", "about:blank",
    ], { stdio: "ignore", detached: true })
    this.session = await until("the browser's page", () => DevtoolsSession.ofPage(port, () => true).catch(() => undefined), 60)
    if (!options.automated) {
      const agent = String(await this.session.evaluate("navigator.userAgent")).replace("HeadlessChrome/", "Chrome/")
      await this.session.send("Emulation.setUserAgentOverride", { userAgent: agent })
    }
    await this.session.send("Emulation.setFocusEmulationEnabled", { enabled: true })
    await this.go(url)
  }

  async go(url: string) { await this.session!.send("Page.navigate", { url }) }
  evaluate(expression: string) { return this.session!.evaluate(expression) }
  async shows(what: string, expression: string, seconds = 30) {
    return until(what, async () => (await this.evaluate(expression).catch(() => undefined)) || undefined, seconds)
  }
  async picture(): Promise<Buffer> {
    return Buffer.from((await this.session!.send("Page.captureScreenshot", { format: "png" })).result.data, "base64")
  }

  async close() {
    this.session?.close()
    if (!this.process?.pid) return
    try { process.kill(-this.process.pid, "SIGTERM") } catch {}
    await sleep(1000)
    try { process.kill(-this.process.pid, "SIGKILL") } catch {}
  }
}
