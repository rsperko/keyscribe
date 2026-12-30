import assert from "node:assert/strict"
import { cpSync, mkdtempSync, realpathSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { layOutPageConnector } from "../../AgentConformance/lib/layout.ts"
import { LiveHub } from "../../AgentConformance/lib/live-hub.ts"
import { RoamPage } from "../../AgentConformance/lib/roam-page.ts"
import { ScratchRoam } from "../../AgentConformance/lib/scratch-roam.ts"
import { sleep, until } from "../../AgentConformance/lib/util.ts"

const root = realpathSync(mkdtempSync(join(tmpdir(), "ks-roam-page-")))
const hub = new LiveHub(join(root, "agents"))
const pi = new ScratchRoam(root)
const page = new RoamPage(root)
const plugin = join(pi.plugins, "keyscribe")
type Read = { read: boolean; focused?: boolean; conversation?: string; pageConversation?: string; problem?: string; unfocused?: boolean; declined?: boolean }
const read = async (window = ""): Promise<Read> => (await (await fetch(`${pi.origin}/x/keyscribe.dictation/call`, {
  method: "POST", body: JSON.stringify({ op: "read", window }), signal: AbortSignal.timeout(20_000),
  headers: { authorization: `Bearer ${hub.token}`, "content-type": "application/json" } })).json() as { result: Read }).result
const reads = async (what: string, match: (answer: Read) => boolean, seconds = 20) => {
  let last: Read | undefined
  return until(what, async () => { last = await read(); return match(last) ? last : undefined }, seconds)
    .catch((error) => { throw new Error(`${(error as Error).message}; last read ${JSON.stringify(last)}`) })
}
const show = async (session: string): Promise<boolean> => (await (await fetch(`${pi.origin}/x/keyscribe.dictation/call`, {
  method: "POST", body: JSON.stringify({ op: "show", session }), signal: AbortSignal.timeout(5000),
  headers: { authorization: `Bearer ${hub.token}`, "content-type": "application/json" } })).json() as { result: { shown: boolean } }).result.shown
const step = async (name: string, run: () => Promise<void>) => { await run(); console.log(`ok   ${name}`) }
const composer = "[data-composer] [contenteditable=true], [data-composer] textarea"

try {
  await pi.setUp()
  if (process.env.ROAM_PLUGINS) cpSync(process.env.ROAM_PLUGINS, join(pi.plugins, "ultimate"), { recursive: true })
  layOutPageConnector("RoamPlugin", plugin)
  writeFileSync(join(plugin, "config.ts"), `export const config = ${JSON.stringify(hub.config)}\n`)
  await hub.start()
  await pi.start()
  const first = await pi.make("Garden plan")
  const second = await pi.make("Kitchen list")
  await page.open(pi.signInLink())
  await page.shows("the signed-in page", "document.readyState === 'complete' && !location.href.includes('sign-in')")
  const opened = async (session: string) => {
    await page.go(`${pi.origin}/at/w/${session}`)
    await page.shows("the message box", `location.pathname.includes('${session}') && !!document.querySelector('${composer}')`)
    await page.evaluate(`document.querySelector('${composer}').focus()`)
  }

  await step("the message box with focus names its conversation, also in the address", async () => {
    await opened(first)
    const answer = await reads("the first conversation", (it) => it.conversation === first)
    assert.equal(answer.pageConversation, first)
    const shown = await until("the app hearing it", () => hub.of("shown", (event) => event.on === true).at(-1), 10)
    assert.equal(shown.session, `${first}@${pi.folder}`)
  })
  await step("another conversation takes over", async () => {
    await opened(second)
    await reads("the second conversation", (it) => it.conversation === second)
  })
  await step("the app opens another conversation in the page used last, whether or not it has focus", async () => {
    const began = performance.now()
    assert.equal(await show(first), true)
    console.log(`     ${(performance.now() - began).toFixed(0)} ms, ${await page.evaluate("location.pathname + location.search")}`)
    await page.shows("its message box", `location.pathname.includes('${first}') && !!document.querySelector('${composer}')`)
    assert.equal((await reads("the first conversation", (it) => it.conversation === first)).pageConversation, first)
    await page.focus(false)
    await until("the page away", () => hub.of("shown", (event) => event.on === false).at(-1), 10)
    assert.equal(await show(second), true)
    await page.shows("the second conversation", `location.pathname.includes('${second}')`)
    await page.focus(true)
    assert.equal(await show(second), true)
    await page.evaluate("history.back()")
    await page.shows("the first conversation again, a step back", `location.pathname.includes('${first}')`)
    assert.equal(await show(second), true)
    await reads("the second conversation", (it) => it.conversation === second)
  })
  await step("a page behind another tab turns too, also after Pi Roam restarted", async () => {
    await page.cover()
    const began = performance.now()
    assert.equal(await show(first), true)
    console.log(`     hidden: ${(performance.now() - began).toFixed(0)} ms`)
    await pi.stopServer()
    await pi.start()
    await until("the hidden page turning after the restart", async () => ((await show(second).catch(() => false)) ? true : undefined), 20, 1000)
    assert.equal(await page.evaluate("document.visibilityState + ' ' + location.pathname.includes('" + second + "')"), "hidden true")
    await page.uncover()
    await reads("the second conversation", (it) => it.conversation === second)
  })
  await step("a read answers fast", async () => {
    const began = performance.now()
    await read()
    const took = performance.now() - began
    console.log(`     ${took.toFixed(0)} ms`)
    assert.ok(took < 500)
  })
  await step("another text box holds the dictation, and its going releases it", async () => {
    await page.evaluate("(() => { const box = document.createElement('textarea'); box.id = 'ks-other'; document.body.append(box); box.focus() })()")
    const held = await reads("the other box", (it) => it.conversation === undefined || it.conversation === null)
    assert.match(held.problem ?? "", /not a conversation’s message box/)
    await page.evaluate("document.getElementById('ks-other').remove()")
    await reads("the conversation again", (it) => it.conversation === second)
  })
  await step("a dialog holds the dictation", async () => {
    await page.evaluate("(() => { const box = document.createElement('div'); box.id = 'ks-dialog'; box.setAttribute('role', 'dialog'); box.textContent = 'dialog'; document.body.append(box) })()")
    assert.match((await reads("the dialog", (it) => !!it.problem)).problem ?? "", /dialog/)
    await page.evaluate("document.getElementById('ks-dialog').remove()")
    await reads("the conversation after the dialog", (it) => it.conversation === second)
  })
  await step("typing keeps the conversation and its draft", async () => {
    await page.evaluate(`document.querySelector('${composer}').focus()`)
    await page.evaluate("document.execCommand('insertText', false, 'half a thought')")
    await reads("the conversation with a draft", (it) => it.conversation === second)
    const id = hub.command(`${second}@${pi.folder}`, { op: "submit", text: "Reply with only the word fig" })
    await until("the reply", () => hub.of("turnComplete", (event) => event.answer === "fig").at(-1), 30)
    assert.ok(hub.of("submitted", (event) => event.request === id).length)
    assert.match(await page.evaluate(`document.querySelector('${composer}').textContent`), /half a thought/)
  })
  await step("an open question's own box is not the message box", async () => {
    await pi.do({ op: "say", session: first, text: "Please ask me an open question" })
    await until("the question", () => hub.of("waiting", (event) => event.waiting && event.session === `${first}@${pi.folder}`).at(-1), 30)
    await opened(first)
    await sleep(1500)
    const fields = await page.evaluate(`[...document.querySelectorAll('input, textarea, [contenteditable=true]')].filter(it => it.getClientRects().length && !it.closest('[data-composer]')).map(it => it.tagName + ':' + (it.type ?? '') + ':' + (it.placeholder ?? it.getAttribute('aria-label') ?? '')).join('|')`)
    console.log(`     boxes outside the message box: ${fields || "none"}`)
    const field = `[...document.querySelectorAll('textarea, input:not([type=radio]):not([type=checkbox]), [contenteditable=true]')].find(it => it.getClientRects().length && !it.closest('[data-composer]'))`
    if (await page.evaluate(`!!(${field})`)) {
      await page.evaluate(`(${field}).focus()`)
      assert.match((await reads("the question's box", (it) => !!it.problem)).problem ?? "", /not a conversation’s message box/)
    }
    writeFileSync(process.env.SHOT ?? "/dev/null", await page.picture())
  })
  await step("the start screen's box is not a conversation", async () => {
    await page.go(`${pi.origin}/?app=pi.coding.app`)
    await page.shows("the start screen's box", `!!document.querySelector('${composer}')`)
    await page.evaluate(`document.querySelector('${composer}').focus()`)
    const held = await reads("the start screen", (it) => !!it.problem && !it.conversation)
    console.log(`     ${held.problem}`)
  })
  await step("closing the page is noticed", async () => {
    await opened(first)
    await reads("the conversation", (it) => it.conversation === first)
    await page.go("about:blank")
    const began = Date.now()
    await until("the page forgotten", () => hub.of("shown", (event) => event.on === false && event.at >= began - 500).at(-1), 40)
    console.log(`     after ${Date.now() - began} ms`)
    assert.equal(await show(first), false)
  })
  await step("a page that automation drives is never the one to open a conversation in", async () => {
    await page.close()
    await page.open(`${pi.origin}/at/w/${second}`, { automated: "headless" })
    await page.shows("the message box", `location.pathname.includes('${second}') && !!document.querySelector('${composer}')`)
    await sleep(1000)
    assert.equal(await show(first), false)
  })
} finally {
  await page.close()
  await hub.stop().catch(() => {})
  await pi.stop()
  rmSync(root, { recursive: true, force: true })
}
