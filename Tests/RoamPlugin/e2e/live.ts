import assert from "node:assert/strict"
import { mkdtempSync, realpathSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { layOutPageConnector } from "../../AgentConformance/lib/layout.ts"
import { LiveHub } from "../../AgentConformance/lib/live-hub.ts"
import { ScratchRoam } from "../../AgentConformance/lib/scratch-roam.ts"
import { sleep, until } from "../../AgentConformance/lib/util.ts"

const root = realpathSync(mkdtempSync(join(tmpdir(), "ks-roam-live-")))
const hub = new LiveHub(join(root, "agents"))
const pi = new ScratchRoam(root)
const plugin = join(pi.plugins, "keyscribe")
const session = (id: string) => `${id}@${pi.folder}`
const installPlugin = () => {
  layOutPageConnector("RoamPlugin", plugin)
  writeFileSync(join(plugin, "config.ts"), `export const config = ${JSON.stringify(hub.config)}\n`)
}
const call = (op: string, body: object = {}) => fetch(`${pi.origin}/x/keyscribe.dictation/call`, { method: "POST", body: JSON.stringify({ op, ...body }),
  headers: { authorization: `Bearer ${hub.token}`, "content-type": "application/json" }, signal: AbortSignal.timeout(20_000) })
const step = async (name: string, run: () => Promise<void>) => {
  const began = Date.now()
  await run()
  console.log(`ok   ${name} (${Date.now() - began} ms)`)
}

try {
  await pi.setUp()
  if (process.env.ROAM_PLUGINS) {
    const { cpSync } = await import("node:fs")
    cpSync(process.env.ROAM_PLUGINS, join(pi.plugins, "ultimate"), { recursive: true })
  }
  await pi.start()
  const first = await pi.make("Garden plan")
  await step("a plugin put into the plugin folder runs after apply", async () => {
    installPlugin()
    const applied = pi.cli("apply")
    console.log(applied.why.split("\n").slice(-6).join("\n"))
    assert.equal(applied.status, 0, applied.why)
    const listed = JSON.parse(pi.cli("plugin", "list", "--json").stdout)
    console.log(JSON.stringify(listed).match(/\{[^{}]*keyscribe\.dictation[^}]*\}/)?.[0])
  })
  await step("nothing waits on the app while it does not run", async () => {
    await pi.do({ op: "say", session: first, text: "Reply with only the word plum" })
    await until("the reply", async () => ((await pi.messages(first)).some((m) => m.role === "assistant" && m.text === "plum") ? true : undefined), 30)
  })
  await step("the app starting is noticed and every conversation says hello", async () => {
    await hub.start()
    const hello = await until("the hello", () => hub.of("hello", (e) => e.session === session(first)).at(-1), 20)
    console.log(JSON.stringify(hello))
    assert.equal(hello.title, "Garden plan")
    assert.equal(hello.port, pi.port)
  })
  await step("a new conversation is listed", async () => {
    const second = await pi.make("Kitchen list")
    await until("its hello", () => hub.of("hello", (e) => e.session === session(second)).at(-1), 10)
    console.log(await (await call("list")).text())
  })
  await step("the route refuses a wrong token", async () => {
    assert.equal((await fetch(`${pi.origin}/x/keyscribe.dictation/call`, { method: "POST", body: "{}", headers: { authorization: "Bearer no" } })).status, 401)
  })
  await step("words arrive as the owner's own message and the reply is matched", async () => {
    const id = hub.command(session(first), { op: "submit", text: "Reply with only the word cherry" })
    const receipt = await until("the receipt", () => hub.of("submitted", (e) => e.request === id).at(-1), 30)
    const done = await until("the reply", () => hub.of("turnComplete", (e) => e.answer === "cherry").at(-1), 30)
    console.log(JSON.stringify(receipt), JSON.stringify(done))
    const said = (await pi.messages(first)).findLast((m) => m.role === "user")!
    console.log(JSON.stringify(said))
    assert.equal(said.text, "Reply with only the word cherry")
    assert.equal(said.author?.kind, "person")
  })
  await step("words join a running turn", async () => {
    await pi.do({ op: "say", session: first, text: "Run `sleep 5` and then reply with only the word apple" })
    await until("the turn", () => hub.of("turnStarted", (e) => e.session === session(first)).at(-1), 10)
    await sleep(1500)
    const id = hub.command(session(first), { op: "submit", text: "Reply with only the word grape" })
    const joined = await until("it joining", () => hub.of("absorbed", (e) => e.request === id).at(-1), 30)
    const done = await until("the reply", () => hub.of("turnComplete", (e) => e.answer === "grape").at(-1), 30)
    assert.equal(done.at >= joined.at, true)
    console.log(JSON.stringify(joined), JSON.stringify(done))
  })
  await step("a long message arrives whole", async () => {
    const long = Array.from({ length: 4000 }, (_, i) => `word${i}`).join(" ") + " Reply with only the word long"
    const id = hub.command(session(first), { op: "submit", text: long })
    await until("the reply", () => hub.of("turnComplete", (e) => e.answer === "long").at(-1), 30)
    assert.equal((await pi.messages(first)).findLast((m) => m.role === "user")!.text, long)
    assert.ok(hub.of("submitted", (e) => e.request === id).length)
  })
  await step("a question is noticed, and the end of the turn that asked it ends the wait", async () => {
    await pi.do({ op: "say", session: first, text: "Please ask me a question" })
    const waiting = await until("the question", () => hub.of("waiting", (e) => e.waiting).at(-1), 30)
    assert.equal(waiting.waiting.title, "Which color do you want?")
    await until("the end of the wait", () => hub.of("waiting", (e) => !e.waiting && e.at >= waiting.at).at(-1), 30)
    const ended = await until("the end of the turn", () => hub.of("turnComplete", (e) => e.at >= waiting.at).at(-1), 10)
    assert.match(ended.answer, process.env.ROAM_PLUGINS ? /Which color do you want\?/ : /Noted/)
    await pi.do({ op: "decline", session: first })
  })
  await step("a rename arrives", async () => {
    await pi.do({ op: "rename", session: first, name: "Orchard plan" })
    await until("the title", () => hub.of("title", (e) => e.text === "Orchard plan").at(-1), 10)
  })
  await step("the app renames a conversation in Pi Roam", async () => {
    const answer = await (await call("rename", { session: first, name: " Orchard map " })).json()
    assert.deepEqual(answer, { result: { renamed: true } })
    assert.equal(await pi.title(first), "Orchard map")
    await until("the title", () => hub.of("title", (e) => e.text === "Orchard map").at(-1), 10)
    assert.equal((await call("rename", { session: "nobody", name: "x" })).status, 404)
    await call("rename", { session: first, name: "Orchard plan" })
  })
  await step("a picture reaches the model as a picture", async () => {
    const path = join(root, "clipboard-1.png")
    writeFileSync(path, Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==", "base64"))
    hub.command(session(first), { op: "submit", text: `How many pictures are in ${path}`, images: [path] })
    const done = await until("the reply", () => hub.of("turnComplete", (e) => /^pictures: /.test(e.answer)).at(-1), 30)
      .catch(async (error) => { throw new Error(`${error}; ${JSON.stringify((await pi.messages(first)).slice(-2))}`) })
    assert.equal(done.answer, "pictures: 1")
    const said = (await pi.messages(first)).findLast((m) => m.role === "user")!
    console.log(`     ${said.text}`)
  })
  await step("an approval holds until it is answered, and the turn goes on", async () => {
    await pi.askBeforeCommands("otherwise allow\nask touch *\n")
    const made = join(root, "approved")
    await pi.do({ op: "say", session: first, text: `Run \`touch ${made}\` and then reply with only the word pear` })
    const waiting = await until("the approval", () => hub.of("waiting", (e) => e.waiting?.kind === "confirm").at(-1), 60)
    console.log(JSON.stringify(waiting.waiting))
    assert.match(waiting.waiting.title, /^Run: touch /)
    await sleep(1500)
    assert.equal(hub.of("waiting").at(-1), waiting)
    assert.equal(hub.of("turnComplete", (e) => e.at >= waiting.at).length, 0)
    const before = hub.events.length
    await pi.stopServer()
    await pi.start()
    const again = await until("the approval after a restart in the middle of its turn",
      () => hub.events.slice(before).findLast((e) => (e.op === "waiting" || e.op === "hello") && e.session === session(first) && e.waiting), 60)
    assert.equal(again.waiting.title, waiting.waiting.title)
    const answered = Date.now()
    await pi.do({ op: "answer", session: first, answer: { allow: true } })
    await until("the end of the wait", () => hub.of("waiting", (e) => !e.waiting && e.at >= answered).at(-1), 20)
    await until("the reply", () => hub.of("turnComplete", (e) => e.answer === "pear").at(-1), 30)
  })
  await step("a request for more rights is an approval, and its turn's end ends the wait", async () => {
    const began = Date.now()
    await pi.do({ op: "say", session: first, text: `Please ask for Admin of ${first}` })
    const waiting = await until("the approval", () => hub.of("waiting", (e) => e.waiting && e.at >= began).at(-1), 30)
    assert.deepEqual(waiting.waiting, { kind: "confirm", title: "Admin for an agent", detail: "To set up the project." })
    await until("the end of the wait", () => hub.of("waiting", (e) => !e.waiting && e.at >= waiting.at).at(-1), 30)
    await pi.do({ op: "decline", session: first })
  })
  await step("both sides restart and find each other", async () => {
    await hub.stop()
    await sleep(500)
    hub.events.length = 0
    await hub.start()
    await until("the hello after the app restarted", () => hub.of("hello", (e) => e.title === "Orchard plan").at(-1), 20)
    await pi.do({ op: "say", session: first, text: "Please ask me a question" })
    await until("the question before the restart", () => hub.of("waiting", (e) => e.waiting).at(-1), 30)
    await pi.stopServer()
    hub.events.length = 0
    await pi.start()
    const again = await until("the hello after Pi Roam restarted", () => hub.of("hello", (e) => e.title === "Orchard plan").at(-1), 30)
    assert.equal(again.port, pi.port)
    await sleep(1000)
    assert.equal(again.waiting ?? hub.of("waiting", (e) => e.waiting).at(-1), undefined)
  })
  await step("turned off and removed, nothing of it is left", async () => {
    const off = pi.cli("plugin", "off", "keyscribe.dictation")
    console.log(off.why)
    assert.equal((await call("list")).status, 404)
    console.log(pi.cli("plugin", "on", "keyscribe.dictation").why)
    rmSync(plugin, { recursive: true })
    const applied = pi.cli("apply")
    console.log(applied.why)
    assert.equal((await call("list")).status, 404)
  })
} finally {
  await hub.stop().catch(() => {})
  await pi.stop()
  const { readFileSync } = await import("node:fs")
  console.log("--- pi log"); console.log(readFileSync(join(root, "pi-roam.log"), "utf8").replace(/sign-in\/owner\/\S*/g, "sign-in…").slice(-3500))
  if (!process.env.KEEP) rmSync(root, { recursive: true, force: true })
}
