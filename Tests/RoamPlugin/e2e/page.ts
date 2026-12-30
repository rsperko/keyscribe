import { mkdtempSync, realpathSync, rmSync, writeFileSync, cpSync, readFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { layOutPageConnector } from "../../AgentConformance/lib/layout.ts"
import { LiveHub } from "../../AgentConformance/lib/live-hub.ts"
import { RoamPage } from "../../AgentConformance/lib/roam-page.ts"
import { ScratchRoam } from "../../AgentConformance/lib/scratch-roam.ts"
import { sleep } from "../../AgentConformance/lib/util.ts"

const root = realpathSync(mkdtempSync(join(tmpdir(), "ks-roam-page-")))
const hub = new LiveHub(join(root, "agents"))
const pi = new ScratchRoam(root)
const page = new RoamPage(root)
const plugin = join(pi.plugins, "keyscribe")
const call = async (op: string, body: object = {}) => (await fetch(`${pi.origin}/x/keyscribe.dictation/call`, { method: "POST", body: JSON.stringify({ op, ...body }),
  headers: { authorization: `Bearer ${hub.token}`, "content-type": "application/json" }, signal: AbortSignal.timeout(20_000) })).json()
try {
  await pi.setUp()
  if (process.env.ROAM_PLUGINS) cpSync(process.env.ROAM_PLUGINS, join(pi.plugins, "ultimate"), { recursive: true })
  layOutPageConnector("RoamPlugin", plugin)
  writeFileSync(join(plugin, "config.ts"), `export const config = ${JSON.stringify(hub.config)}\n`)
  await hub.start()
  await pi.start()
  const first = await pi.make("Garden plan")
  const second = await pi.make("Kitchen list")
  await pi.do({ op: "say", session: first, text: "Reply with only the word plum" })
  await page.open(pi.signInLink())
  await sleep(3000)
  console.log(await page.evaluate("location.href.replace(/token=.*/,'')"))
  writeFileSync("/tmp/ks-roam-probe/a.png", await page.picture())
  await page.evaluate("document.querySelector('form button, button')?.click()")
  await sleep(4000)
  writeFileSync("/tmp/ks-roam-probe/b.png", await page.picture())
  await page.go(`${pi.origin}/at/w/${first}`)
  await sleep(5000)
  console.log(await page.evaluate("location.href"), await page.evaluate("[document.hasFocus(), document.activeElement.outerHTML.slice(0,200)].join(' ')"))
  console.log(await page.evaluate("[...document.querySelectorAll('[data-keyscribe-dictation-chat]')].map(e=>e.outerHTML+' in '+!!e.closest('[data-composer]')).join('|')"))
  writeFileSync("/tmp/ks-roam-probe/c.png", await page.picture())
  console.log("read", JSON.stringify(await call("read")))
  console.log("shown", JSON.stringify(hub.of("shown").at(-1)))
} finally {
  await page.close()
  await hub.stop().catch(() => {})
  await pi.stop()
  console.log(readFileSync(join(root, "pi-roam.log"), "utf8").replace(/sign-in\/owner\/\S*/g, "sign-in…").slice(-2500))
  rmSync(root, { recursive: true, force: true })
}
