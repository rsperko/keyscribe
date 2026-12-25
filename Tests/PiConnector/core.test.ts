import assert from "node:assert/strict"
import { test } from "node:test"
import { core } from "../../Sources/KeyScribe/Resources/ExtensionConnector/core.ts"
import type { Delivery } from "../../Sources/KeyScribe/Resources/ExtensionConnector/core.ts"
import { fakeApp } from "../AgentConformance/lib/fake-app.ts"

async function harness() {
  const app = fakeApp({
    now: 1, pid: 7, token: "test-auth", settingsPath: "settings", config: { plugin: "voice", socketPath: "socket", tokenPath: "bridge-auth", readyPath: "ready" },
  })
  const host = {
    ...app.host,
    readBase64: async () => assert.fail("no image was offered"),
    exec: async () => assert.fail("this agent does not run commands"),
    post(...args: Parameters<typeof app.host.post>) {
      if (args[1] !== "/event") assert.equal(args[1], "/poll")
      return app.host.post(...args)
    },
  }
  const deliveries: Delivery[] = []
  const c = core(host, { configPath: app.settingsPath, loadedFrom: "I1" }, {
    agent: "fake", version: () => "1.0", features: [], title: () => "Fake conversation", sessionId: () => "S1",
    helloFields: () => ({ example: 12 }),
    idle: () => true, quiet: () => true,
    send: (input) => { deliveries.push(input) }, show: () => {},
    commands: new Map([["probe", ({ text }) => ({ op: "probed", text })]]),
    reopen: { now: "Restart.", connect: "Restart to connect.", retry: "Restart to retry.", afterSettings: ", then restart.", onError: "Retrying; restart if this stays." },
  })
  c.start(true)
  await app.settle()
  const hello = await app.acceptHello()
  return { app, c, deliveries, hello }
}

test("an agent without a prompt box, keystrokes or read-aloud submits by ticket, reports its reply and routes operations", async () => {
  const { app, c, deliveries, hello } = await harness()
  assert.deepEqual([hello.op, hello.agent, hello.agentVersion, hello.session, hello.title, hello.example], ["hello", "fake", "1.0", "S1", "Fake conversation", 12])
  await app.deliver([{ op: "submit", id: "dictation", text: "hi there", expectedSession: "S1", expiresAt: 2, merge: true }])
  const [sent] = deliveries
  assert.equal(sent.text, "hi there")
  assert.equal(sent.delivery, "idle")
  assert.ok(sent.ticket)
  assert.equal(app.events()[1].op, "ack")
  c.turnStarted()
  c.userStarted({ ticket: sent.ticket, text: "hi there", changed: false })
  c.assistantEnded({ text: "hello back", outcome: "final" })
  c.turnFinished(false)
  await app.settle()
  const [, , started, receipt, opening, reply] = app.events()
  assert.equal(started.op, "turnStarted")
  assert.deepEqual([receipt.op, receipt.request, receipt.turn, receipt.altered, receipt.withDraft], ["submitted", "dictation", started.turn, false, undefined])
  assert.equal(opening.opening, true)
  assert.ok(opening.prompt)
  assert.deepEqual([reply.op, reply.reason, reply.prompt, reply.answer], ["turnComplete", "complete", opening.prompt, "hello back"])

  await app.deliver([
    { op: "probe", id: "extra", text: "test", expectedSession: "S1", expiresAt: 2 },
    { op: "missing", id: "unknown", expectedSession: "S1", expiresAt: 2 },
  ])
  const responses = app.events().slice(6)
  const extra = responses.find(({ op }) => op === "probed")
  assert.deepEqual([extra?.request, extra?.text], ["extra", "test"])
  const unknown = responses.find(({ op }) => op === "refused")
  assert.deepEqual([unknown?.request, unknown?.reason], ["unknown", "unsupported"])
  c.end()
})

test("a final reply cut inside an emoji crosses as well-formed text", async () => {
  const { app, c } = await harness()
  c.turnStarted()
  c.assistantEnded({ text: "h".repeat(2047) + "🙂" + "m".repeat(10_000) + "end", outcome: "final" })
  c.turnFinished(false)
  await app.settle()
  const answer = app.events().find(b => b.op === "turnComplete").answer as string
  assert.equal(answer.isWellFormed(), true)
  assert.ok(answer.startsWith("h".repeat(2047) + "�"))
  assert.ok(answer.endsWith("end"))
  c.end()
})

for (const op of ["waiting", "hello"]) {
  test(`a ${op} carries well-formed prompt text even when the cuts split an emoji`, async () => {
    const { app, c } = await harness()
    c.turnStarted()
    c.assistantEnded({ text: "🙂" + "s".repeat(499), outcome: "tool" })
    c.toolStarted("call", "question", "d".repeat(999) + "🙂")
    c.waitBegan("select", "t".repeat(299) + "🙂", true)
    await app.settle()
    if (op === "hello") {
      app.open("/poll")[0].answer(409)
      await app.settle()
    }
    const prompt = app.events().filter(b => b.op === op).at(-1).waiting
    assert.deepEqual(prompt, {
      kind: "select", tool: "question", title: "t".repeat(299) + "�", detail: "d".repeat(999) + "�", said: "�" + "s".repeat(499),
    })
    c.end()
  })
}
