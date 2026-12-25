import assert from "node:assert/strict"
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs"
import { createServer } from "node:net"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { test } from "node:test"
import { OpencodeDriver, openCodeMessages } from "./lib/opencode.ts"

test("OpenCode's newest-first log puts steering in the running turn and ends only on idle records", () => {
  const messages = openCodeMessages([
    { id: "msg_cancelled", type: "idle", outcome: "interrupted" },
    { id: "msg_partial", type: "assistant", content: [] },
    { id: "msg_keyscribe_interrupt", type: "user", text: "List fictional plant names." },
    { id: "msg_done", type: "idle", outcome: "succeeded" },
    { id: "msg_final", type: "assistant", content: [{ type: "reasoning", text: "Follow the updated request." }, { type: "text", text: "cherry" }] },
    { id: "msg_keyscribe_steer", type: "user", text: "Reply with cherry instead." },
    { id: "msg_call", type: "assistant", content: [{ type: "reasoning", text: "Use the tool first." }, { type: "tool" }] },
    { id: "msg_keyscribe_x", type: "user", text: "Read the file." },
    { id: "msg_failed", type: "idle", outcome: "failed" },
    { id: "msg_tui", type: "user", text: "Reply with ready." },
  ])
  assert.deepEqual(messages, [
    { role: "user", text: "Reply with ready.", turn: "msg_tui", mark: undefined },
    { role: "ended", text: "", turn: "msg_tui" },
    { role: "user", text: "Read the file.", turn: "msg_keyscribe_x", mark: "msg_keyscribe_x" },
    { role: "user", text: "Reply with cherry instead.", turn: "msg_keyscribe_x", mark: "msg_keyscribe_steer" },
    { role: "agent", text: "cherry", turn: "msg_keyscribe_x" },
    { role: "ended", text: "", turn: "msg_keyscribe_x" },
    { role: "user", text: "List fictional plant names.", turn: "msg_keyscribe_interrupt", mark: "msg_keyscribe_interrupt" },
    { role: "ended", text: "", turn: "msg_keyscribe_interrupt" },
  ])
  assert.deepEqual(openCodeMessages([
    { id: "msg_reply", type: "assistant", content: [{ type: "text", text: "fig" }] },
    { id: "msg_prompt", type: "user", text: "Reply with fig." },
  ]).map((message) => message.role), ["user", "agent"])
})

const slowOpenCode = `#!${process.execPath}
const { spawn } = require("node:child_process")
const { existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } = require("node:fs")
const { createServer } = require("node:http")
const { join } = require("node:path")
const state = join(process.env.XDG_STATE_HOME, "opencode")
const chosen = join(state, "port")
mkdirSync(state, { recursive: true })
if (process.argv[2] === "service") {
  const service = join(state, "service.json")
  if (process.argv[3] === "set") writeFileSync(chosen, process.argv[5])
  if (process.argv[3] === "stop") {
    try { process.kill(JSON.parse(readFileSync(service, "utf8")).pid) } catch {}
    rmSync(service)
  }
  if (process.argv[3] !== "start") process.exit(0)
  spawn(process.execPath, [__filename], { detached: true, stdio: "ignore" }).unref()
  setInterval(() => { if (existsSync(service)) process.exit(0) }, 20)
  return
}
writeFileSync(join(state, "temporary-folder"), process.env.TMPDIR)
const port = Number(readFileSync(chosen, "utf8"))
const loaded = Date.now() + 1000
const answers = {
  "/api/session": { data: [{ id: "ses_scratch", location: { directory: process.cwd() } }] },
  "/api/session/active": { data: {} },
  "/api/session/ses_scratch/message": { data: [{ id: "msg_idle", type: "idle", outcome: "succeeded" }] },
}
createServer((request, response) => {
  if (request.method === "PATCH") process.stdout.write("\\x1b]2;OC | kestrel\\x07")
  const body = JSON.stringify(answers[request.url.split("?")[0]] ?? {})
  setTimeout(() => response.end(body), Math.max(0, loaded - Date.now()))
}).listen(port, "127.0.0.1", () => {
  writeFileSync(join(state, "service.json"), JSON.stringify({ pid: process.pid, url: "http://127.0.0.1:" + port, password: "scratch" }))
})
`

async function withSlowOpenCode(check: (driver: OpencodeDriver) => Promise<void>) {
  const folder = mkdtempSync(join(tmpdir(), "ks-opencode-"))
  const chosen = process.env.OPENCODE_BIN
  let driver: OpencodeDriver | undefined
  try {
    process.env.OPENCODE_BIN = join(folder, "opencode")
    writeFileSync(process.env.OPENCODE_BIN, slowOpenCode, { mode: 0o755 })
    driver = new OpencodeDriver("kestrel")
    await driver.setUp()
    await driver.start()
    await check(driver)
  } finally {
    await driver?.stop(false)
    if (chosen === undefined) delete process.env.OPENCODE_BIN
    else process.env.OPENCODE_BIN = chosen
    rmSync(folder, { recursive: true, force: true })
  }
}

test("a scratch OpenCode whose service takes longer than an ordinary call to give its first answer still starts, on a temporary folder of its own", async (context) => {
  const timeout = AbortSignal.timeout.bind(AbortSignal)
  context.mock.method(AbortSignal, "timeout", (ms: number) => timeout(ms / 20), { times: 1 })
  await withSlowOpenCode(async (driver) => {
    assert.equal(driver.conversation, "opencode:ses_scratch")
    assert.equal(readFileSync(join(driver.environment.XDG_STATE_HOME, "opencode", "temporary-folder"), "utf8"), join(driver.root, "tmp"))
  })
})

test("a stopped scratch service stays stopped: the open TUI cannot start another on its port, and the driver can", async () => {
  await withSlowOpenCode(async (driver) => {
    const port = Number(readFileSync(join(driver.environment.XDG_STATE_HOME, "opencode", "port"), "utf8"))
    const listen = () => new Promise<string>((resolve) => {
      const service = createServer()
      service.once("error", (error: NodeJS.ErrnoException) => resolve(error.code ?? "failed"))
      service.listen(port, "127.0.0.1", () => service.close(() => resolve("listening")))
    })
    await driver.server.stop()
    assert.equal(await listen(), "EADDRINUSE")
    await driver.server.start()
    await driver.server.stop()
    await driver.stop(false)
    assert.equal(await listen(), "listening")
  })
})
