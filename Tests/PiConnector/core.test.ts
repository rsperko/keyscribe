import assert from "node:assert/strict"
import { test } from "node:test"
import { core } from "../../Sources/KeyScribe/Resources/ExtensionConnector/core.ts"
import type { Command, Delivery, Host, Response } from "../../Sources/KeyScribe/Resources/ExtensionConnector/core.ts"

function mailbox<T>() {
  const backlog: T[] = []
  let receive: ((value: T) => void) | undefined
  return {
    put(value: T) {
      if (!receive) backlog.push(value)
      else {
        const ready = receive
        receive = undefined
        ready(value)
      }
    },
    take(): Promise<T> {
      return new Promise((resolve) => {
        if (backlog.length) resolve(backlog.shift()!)
        else receive = resolve
      })
    },
  }
}

test("an agent without a prompt box, keystrokes or read-aloud submits by ticket, reports its reply and routes operations", async () => {
  const events = mailbox<Record<string, unknown>>()
  const polls = mailbox<(commands: Command[]) => void>()
  const deliveries = mailbox<Delivery>()
  const files: Record<string, string> = {
    settings: JSON.stringify({ protocol: 2, socketPath: "socket", tokenPath: "bridge-auth", readyPath: "ready", installation: "I1", plugin: "voice" }),
    ready: JSON.stringify({ protocol: 2, launch: "L1" }),
    "bridge-auth": "test-auth",
  }
  const host: Host = {
    pid: 7,
    now: () => 1,
    env: () => undefined,
    read: async (path) => files[path],
    readBase64: async () => assert.fail("no image was offered"),
    after: () => () => {},
    exec: async () => assert.fail("this agent does not run commands"),
    post(_socket, path, body) {
      if (path === "/event") {
        events.put(JSON.parse(body))
        return { response: Promise.resolve({ status: 200, ok: true, text: "{}" }), cancel: () => {} }
      }
      assert.equal(path, "/poll")
      const response = new Promise<Response>((resolve) => polls.put((commands) => resolve({ status: 200, ok: true, text: JSON.stringify(commands) })))
      return { response, cancel: () => {} }
    },
  }
  const c = core(host, { configPath: "settings", loadedFrom: "I1" }, {
    agent: "fake", version: () => "1.0", features: [], title: () => "Fake conversation", sessionId: () => "S1",
    helloFields: () => ({ example: 12 }),
    idle: () => true, quiet: () => true,
    send: (input) => deliveries.put(input), show: () => {},
    commands: new Map([["probe", ({ text }) => ({ op: "probed", text })]]),
    reopen: { now: "Restart.", connect: "Restart to connect.", retry: "Restart to retry.", afterSettings: ", then restart.", onError: "Retrying; restart if this stays." },
  })
  c.start(true)
  const hello = await events.take()
  assert.deepEqual([hello.op, hello.agent, hello.agentVersion, hello.session, hello.title, hello.example], ["hello", "fake", "1.0", "S1", "Fake conversation", 12])
  const poll = await polls.take()
  poll([{ op: "submit", id: "dictation", text: "hi there", expectedSession: "S1", expiresAt: 2, merge: true }])
  const sent = await deliveries.take()
  assert.equal(sent.text, "hi there")
  assert.equal(sent.delivery, "idle")
  assert.ok(sent.ticket)
  assert.equal((await events.take()).op, "ack")
  c.turnStarted()
  c.userStarted({ ticket: sent.ticket, text: "hi there", changed: false })
  c.assistantEnded({ text: "hello back", outcome: "final" })
  c.turnFinished(false)
  const started = await events.take()
  assert.equal(started.op, "turnStarted")
  const receipt = await events.take()
  assert.deepEqual([receipt.op, receipt.request, receipt.turn, receipt.altered, receipt.withDraft], ["submitted", "dictation", started.turn, false, undefined])
  const opening = await events.take()
  assert.equal(opening.opening, true)
  assert.ok(opening.prompt)
  const reply = await events.take()
  assert.deepEqual([reply.op, reply.reason, reply.prompt, reply.answer], ["turnComplete", "complete", opening.prompt, "hello back"])

  const nextPoll = await polls.take()
  nextPoll([
    { op: "probe", id: "extra", text: "test", expectedSession: "S1", expiresAt: 2 },
    { op: "missing", id: "unknown", expectedSession: "S1", expiresAt: 2 },
  ])
  const responses = [await events.take(), await events.take(), await events.take(), await events.take()]
  const extra = responses.find(({ op }) => op === "probed")
  assert.deepEqual([extra?.request, extra?.text], ["extra", "test"])
  const unknown = responses.find(({ op }) => op === "refused")
  assert.deepEqual([unknown?.request, unknown?.reason], ["unknown", "unsupported"])
  c.end()
})
