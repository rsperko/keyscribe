import assert from "node:assert/strict"
import { test } from "node:test"
import { setImmediate as settle } from "node:timers/promises"
import { connectionContract } from "../AgentConformance/lib/connection-contract.ts"
import { focusConnectionContract } from "../AgentConformance/lib/focus-contract.ts"
import {
  automatedBrowser, joined, keyscribe, namedByUser, promptDigest, readAloudReply, readAloudToolName, readDeadline, readLongest, readWithin,
  waitingFor,
  type Host, type Image, type Agent, type Id, type Summary,
} from "../../Sources/KeyScribe/Resources/PageConnector/keyscribe.ts"

type Request = { at: number; auth: string; cancelled: boolean; path: string; body: any; answer: (status: number, text?: string) => void; fail: (message: string) => void; settled: boolean }
const home = "/u/.ultimate/projects/app-1234"
const session = (id: number) => `${id}@${home}`

async function waitFor(outcome: string, observed: () => unknown) {
  const deadline = performance.now() + 10_000
  do {
    await settle()
    if (observed()) return
  } while (performance.now() < deadline)
  assert.fail(`Timed out waiting for ${outcome}`)
}

function senderOf(kind: string) {
  return kind === "pi.user" ? undefined : kind.startsWith("board.") ? "agent" : kind === "automations.fired" ? "schedule" : null
}

function harness(options: {
  conversations?: Summary[]; ready?: boolean; holdShown?: boolean; watches?: boolean; acks?: boolean; holdReadyRead?: boolean
  eventStatus?: (op: string) => number
  manualEvents?: boolean
  submit?: (id: Id, text: string, images: Image[], requestId: string, stillWanted: () => boolean) => Promise<Id | null>
} = {}) {
  const requests: Request[] = []
  const watching: Array<{ folder: string; fn: () => void; broken: () => void }> = []
  const order: string[] = []
  let releaseRead: (() => void) | null = null
  let watchable = true
  const timers: Array<{ at: number; fn: () => void; id: number }> = []
  const logs: string[] = []
  const submitted: Array<{ id: Id; text: string; images: Image[]; requestId: string }> = []
  let timerId = 0
  let lists = 0
  let now = 1_000_000
  let submissions = 100
  const config = {
    protocol: 3, socketPath: "/s/bridge.sock", tokenPath: "/s/token", readyPath: "/s/ready.json", installation: "I1",
    setup: "/u/.ultimate", version: "1", appName: "KeyScribe", plugin: "keyscribe",
  }
  const files: Record<string, string | undefined> = {
    "/s/token": "secret\n",
    "/s/ready.json": options.ready === false ? undefined : JSON.stringify({ launch: "L1", protocol: 3 }),
    "/tmp/shot.png": "PNGDATA",
  }
  const state = {
    conversations: options.conversations ?? [
      { id: 53, title: "@ultimate", named: true, cwd: "/w/app", busy: false },
      { id: 61, title: "Fix the login", named: false, cwd: "/h/wt/61", busy: false },
    ] as Summary[],
  }
  const ultimate: Agent = {
    kind: "ultimate",
    name: "Ultimate",
    version: "",
    home,
    features: ["readiness", "notify", "images", "check", "checkOnReturn", "steer", "merge", "promptDigest", "shown", "label", "start"],
    senderOf,
    list: () => {
      lists++
      return state.conversations
    },
    submit: options.submit ?? (async (id, text, images, requestId) => {
      submitted.push({ id, text, images, requestId })
      return ++submissions
    }),
  }
  const host: Host = {
    pid: 4242,
    now: () => now,
    read: async (path) => {
      if (path === "/s/ready.json") order.push("read")
      if (path === "/s/ready.json" && options.holdReadyRead) await new Promise<void>((resolve) => { releaseRead = resolve })
      const text = files[path]
      if (text === undefined) throw new Error("ENOENT")
      return text
    },
    readBase64: async (path) => {
      const text = files[path]
      if (text === undefined) throw new Error("ENOENT")
      return Buffer.from(text).toString("base64")
    },
    after: (ms, fn) => {
      const id = ++timerId
      timers.push({ at: now + ms, fn, id })
      return () => {
        const index = timers.findIndex((t) => t.id === id)
        if (index >= 0) timers.splice(index, 1)
      }
    },
    post: (_socket, path, body, auth) => {
      let resolve: (r: { status: number; ok: boolean; text: string }) => void = () => {}
      let reject: (error: Error) => void = () => {}
      const response = new Promise<{ status: number; ok: boolean; text: string }>((r, j) => { resolve = r; reject = j })
      const request: Request = {
        at: now, auth, path, body: JSON.parse(body), settled: false, cancelled: false,
        fail: (message) => {
          if (request.settled) return
          request.settled = true
          reject(new Error(message))
        },
        answer: (status, text = "") => {
          if (request.settled) return
          request.settled = true
          resolve({ status, ok: status >= 200 && status < 300, text })
        },
      }
      requests.push(request)
      if (!options.manualEvents && path === "/event" && request.body.op !== "hello" && request.body.op !== "notify" && !(options.holdShown && request.body.op === "shown")) {
        request.answer(options.eventStatus?.(request.body.op) ?? 200, "{}")
      }
      return { response, cancel: () => { if (!request.settled) request.cancelled = true; request.fail("cancelled") } }
    },
    random: () => "rnd",
    log: (message) => { logs.push(message) },
    ...(options.watches ? {
      watch: (folder: string, fn: () => void, broken: () => void) => {
        if (!watchable) return null
        order.push("watch")
        watching.push({ folder, fn, broken })
        return () => {}
      },
    } : {}),
  }
  const connector = keyscribe(ultimate, host, async () => config)
  async function connect() {
    await settle()
    for (const r of requests.filter((r) => r.body.op === "hello" && !r.settled)) r.answer(200, options.acks ? '{"ok":true,"acks":true}' : "{}")
    await settle()
  }
  const events = (op: string) => requests.filter((r) => r.path === "/event" && r.body.op === op).map((r) => r.body)
  const waitForEvent = (op: string, count = 1) => waitFor(`${count} ${op} event(s)`, () => events(op).length >= count)
  const poll = () => requests.filter((r) => r.path === "/poll" && !r.settled).at(-1)
  async function command(body: object) {
    const p = poll()
    assert.ok(p, "the connector is polling")
    p.answer(200, JSON.stringify([body]))
    await settle()
  }
  return {
    connector, state, requests, submitted, logs, events, poll, command, waitForEvent, connect, files, watching, timers,
    refuseWatch: () => { watchable = false },
    order, releaseRead: () => { releaseRead?.(); releaseRead = null },
    advance: async (ms: number) => {
      now += ms
      for (const timer of [...timers].sort((a, b) => a.at - b.at)) {
        if (timer.at > now) continue
        timers.splice(timers.indexOf(timer), 1)
        timer.fn()
      }
      await settle()
    },
    get now() { return now },
    get lists() { return lists },
    get armed() { return timerId },
  }
}

focusConnectionContract("Ultimate", async () => {
  const h = harness({ holdShown: true })
  await settle()
  return {
    focus: async focused => { h.connector.page({ page: "p1", focused, conversation: 61, draft: false }); await settle() },
    connect: h.connect,
    drain: async () => {
      for (let i = 0; i < 4; i++) {
        for (const request of h.requests.filter(r => r.body.op === "shown" && !r.settled)) request.answer(200, "{}")
        await settle()
      }
    },
    reports: () => h.events("shown"),
    stop: h.connector.stop,
  }
})

connectionContract("Ultimate", () => {
  const id = 61
  const sent: { text: string; request: string; submission: number }[] = []
  let serial = 0
  let release: (() => void) | undefined
  let holding = false
  const h = harness({ watches: true, manualEvents: true, submit: async (_id, text, _images, request, stillWanted) => {
    if (holding) await new Promise<void>(resolve => { release = resolve })
    if (!stillWanted()) return null
    const submission = ++serial
    sent.push({ text, request, submission })
    return submission
  } })
  const changeBusy = async (busy: boolean) => {
    h.state.conversations.find(c => c.id === id)!.busy = busy
    h.connector.changed()
    await settle()
  }
  return {
    session: session(id), token: "secret", installation: "I1", requests: h.requests,
    start: async () => { await settle() }, stop: h.connector.stop, now: () => h.now, advance: h.advance,
    relaunch: async launch => {
      h.files["/s/ready.json"] = JSON.stringify({ launch, protocol: 3 })
      h.watching[0]?.fn()
      await settle()
    },
    deliver: async commands => { h.poll()!.answer(200, JSON.stringify(commands)); await settle() },
    deliveries: () => sent.length,
    holdSubmission: async () => {
      holding = true
      return async () => { assert.ok(release, "the host did not receive a submission"); release(); await settle() }
    },
    acceptDictation: async () => {
      const { text, request, submission } = sent.at(-1)!
      const entry = 100 + submission
      h.connector.placed(submission, entry, request)
      h.connector.input(id, entry, "pi.user", text)
      await changeBusy(true)
    },
    beginTurn: () => changeBusy(true),
    openPrompt: async title => { h.connector.waiting(new Map([[id, waitingFor("", [{ text: title }])]])); await settle() },
    finishTurn: async reply => {
      h.connector.waiting(new Map())
      h.connector.replied(id, reply, "stop")
      await changeBusy(false)
    },
  }
}, ["deadline", "lostEvent", "duplicate", "wrongSession", "receipt"])

test("each conversation Ultimate lists says hello under its project home, with only a name the user gave", async () => {
  const h = harness()
  await h.connect()
  const hellos = h.events("hello")
  assert.deepEqual(hellos.map((hello) => hello.session).sort(), [session(53), session(61)])
  const ultimate = hellos.find((hello) => hello.session === session(53))
  const branch = hellos.find((hello) => hello.session === session(61))
  assert.equal(ultimate.title, "@ultimate")
  assert.equal(branch.title, undefined)
  assert.equal(ultimate.agent, "ultimate")
  assert.equal(ultimate.installation, "I1")
  assert.ok(ultimate.features.includes("steer"))
  assert.ok(ultimate.features.includes("merge"))
  assert.ok(ultimate.features.includes("checkOnReturn"))
  assert.equal(ultimate.idle, true)
  assert.ok(h.poll())
  assert.deepEqual(h.poll()!.body.members.map((m: any) => m.session).sort(), [session(53), session(61)])
})

test("a conversation that is working when the app connects says so with its turn", async () => {
  const h = harness({ conversations: [{ id: 53, title: "@ultimate", named: true, cwd: "/w", busy: true }] })
  await h.connect()
  const [hello] = h.events("hello")
  assert.equal(hello.idle, false)
  assert.equal(typeof hello.turn, "string")
})

test("while the app is not running the connector sends nothing and checks again later", async () => {
  const h = harness({ ready: false })
  await waitFor("the missing app log", () => h.logs.some((log) => log.includes("not running")))
  assert.equal(h.requests.length, 0)
  assert.ok(h.logs.some((log) => log.includes("not running")))
})

test("while the app is not running a connector that can watch its folder arms no timer and connects as soon as it starts", async () => {
  const h = harness({ ready: false, watches: true })
  await waitFor("the missing app log", () => h.logs.some((log) => log.includes("not running")))
  assert.equal(h.requests.length, 0)
  assert.equal(h.timers.length, 0)
  assert.deepEqual(h.watching.map((w) => w.folder), ["/s"])
  h.files["/s/ready.json"] = JSON.stringify({ launch: "L2", protocol: 3 })
  h.watching[0].fn()
  await h.waitForEvent("hello")
  assert.ok(h.events("hello").length > 0)
})

test("the folder is watched before the ready file is read, so a start between the two is never missed", async () => {
  const h = harness({ ready: false, watches: true })
  await waitFor("the ready-file read", () => h.order.includes("read"))
  assert.deepEqual(h.order.slice(0, 2), ["watch", "read"])
})

test("the app starting while the ready file is being read is checked again once the read ends", async () => {
  const h = harness({ ready: false, watches: true, holdReadyRead: true })
  await waitFor("the first ready-file read", () => h.order.filter((step) => step === "read").length >= 1)
  h.files["/s/ready.json"] = JSON.stringify({ launch: "L2", protocol: 3 })
  h.watching[0].fn()
  h.releaseRead()
  await settle()
  h.releaseRead()
  await h.waitForEvent("hello")
  assert.ok(h.events("hello").length > 0)
})

test("a watch that breaks falls back to checking on a timer, without spinning", async () => {
  const h = harness({ ready: false, watches: true })
  await waitFor("the ready-file read", () => h.order.includes("read"))
  assert.equal(h.timers.length, 0)
  h.watching[0].broken()
  await waitFor("the fallback timer", () => h.timers.length > 0)
  assert.equal(h.timers.length, 1)
  assert.equal(h.requests.length, 0)
})

test("a connector that cannot watch the app's folder checks again on a timer", async () => {
  const h = harness({ ready: false, watches: true })
  h.refuseWatch()
  await waitFor("the fallback timer", () => h.timers.length > 0)
  assert.equal(h.requests.length, 0)
  assert.equal(h.timers.length, 1)
})

test("once the app says acknowledgments may ride on the next poll, they go there instead of as events of their own", async () => {
  const h = harness({ acks: true })
  await h.connect()
  await h.command({ op: "status", id: "s1", expectedSession: session(61), text: "login fix" })
  assert.deepEqual(h.events("ack"), [])
  assert.deepEqual(h.poll()?.body.acks, [{ request: "s1", instance: h.poll()?.body.members.find((m: any) => m.session === session(61)).instance }])
  await h.command({ op: "status", id: "s2", expectedSession: session(53), text: "app" })
  assert.equal(h.poll()?.body.acks.length, 1)
})

test("acknowledgments on a poll replaced before it is answered go on the next poll, and leave once one is answered", async () => {
  const h = harness({ acks: true })
  await h.connect()
  assert.equal(h.poll()?.body.wait, 310)
  await h.command({ op: "status", id: "s1", expectedSession: session(61), text: "x" })
  const carrying = h.poll()
  assert.deepEqual(carrying?.body.acks.map((a: any) => a.request), ["s1"])
  h.state.conversations.push({ id: 70, named: false, cwd: "/h/wt/70", busy: false })
  h.connector.changed()
  await h.connect()
  const next = h.poll()
  assert.notEqual(next, carrying)
  assert.deepEqual(next?.body.acks.map((a: any) => a.request), ["s1"])
  next?.answer(200, "[]")
  await waitFor("the next poll", () => h.poll())
  assert.equal(h.poll()?.body.acks, undefined)
})

test("an app that has not said so still gets each acknowledgment as an event", async () => {
  const h = harness()
  await h.connect()
  await h.command({ op: "status", id: "s1", expectedSession: session(61), text: "login fix" })
  assert.deepEqual(h.events("ack").map((e) => e.request), ["s1"])
  assert.equal(h.poll()?.body.acks, undefined)
})

test("a turn reports its start, what it came after, and its final reply", async () => {
  const h = harness()
  await h.connect()
  h.state.conversations[1].busy = true
  h.connector.changed()
  await h.waitForEvent("turnStarted")
  const [started] = h.events("turnStarted")
  assert.equal(started.session, session(61))
  h.connector.input(61, 900, "pi.user", "run the tests")
  h.connector.replied(61, "Running them now.", "toolUse")
  h.connector.replied(61, "All 12 tests pass.", "stop")
  h.state.conversations[1].busy = false
  h.connector.changed()
  await h.waitForEvent("turnComplete")
  const [complete] = h.events("turnComplete")
  assert.equal(complete.reason, "complete")
  assert.equal(complete.answer, "All 12 tests pass.")
  assert.equal(complete.prompt, promptDigest("run the tests"))
  assert.equal(complete.from, undefined)
  assert.equal(complete.turn, undefined)
})

test("a message that arrives once the agent has answered starts a turn of its own, so the answer is reported at once", async () => {
  const h = harness()
  await h.connect()
  h.connector.input(61, 910, "pi.user", "Yes to all four.")
  h.connector.replied(61, "Starting on them.", "toolUse")
  h.connector.replied(61, "All four are in.", "stop")
  await settle()
  assert.deepEqual(h.events("turnComplete").map((c) => [c.answer, c.prompt, c.from]), [])
  h.connector.input(61, 911, "board.delivered", "Message from @ultimate")
  await h.waitForEvent("turnComplete")
  assert.deepEqual(h.events("turnComplete").map((c) => [c.answer, c.prompt, c.from]), [["All four are in.", promptDigest("Yes to all four."), undefined]])
  h.connector.replied(61, "As I said, the disk writer is an update.", "stop")
  h.state.conversations[1].busy = true
  h.connector.changed()
  h.state.conversations[1].busy = false
  h.connector.changed()
  await h.waitForEvent("turnComplete", 2)
  assert.deepEqual(h.events("turnComplete").map((c) => [c.answer, c.from]), [["All four are in.", undefined], ["As I said, the disk writer is an update.", "agent"]])
  assert.equal(h.events("turnStarted").length, 2)
})

test("a message that arrives while the agent is still working, or after a failed reply, stays in the turn", async () => {
  for (const [said, stop] of [["Looking.", "toolUse"], ["partial", "error"]]) {
    const h = harness()
    await h.connect()
    h.connector.input(61, 920, "pi.user", "check the build")
    h.connector.replied(61, said, stop)
    h.connector.input(61, 921, "board.delivered", "Message from @ultimate")
    h.connector.replied(61, "Both done.", "stop")
    h.state.conversations[1].busy = true
    h.connector.changed()
    h.state.conversations[1].busy = false
    h.connector.changed()
    await h.waitForEvent("turnComplete")
    assert.equal(h.events("turnStarted").length, 1, stop)
    assert.deepEqual(h.events("turnComplete").map((c) => [c.answer, c.from]), [["Both done.", "agent"]], stop)
  }
})

test("a note Ultimate itself adds to a dictated turn never replaces the dictation the reply answers", async () => {
  for (const kind of ["subagents.report", "watchdog.failure", "side-chat.summary"]) {
    const h = harness()
    await h.connect()
    h.connector.input(61, 930, "pi.user", "check the build")
    h.connector.replied(61, "Waiting on the worker.", "toolUse")
    h.connector.input(61, 931, kind, "The worker finished.")
    h.connector.replied(61, "The build passes.", "stop")
    h.state.conversations[1].busy = true
    h.connector.changed()
    h.state.conversations[1].busy = false
    h.connector.changed()
    await h.waitForEvent("turnComplete")
    assert.deepEqual(h.events("turnComplete").map((c) => [c.answer, c.from, c.prompt]), [["The build passes.", undefined, promptDigest("check the build")]], kind)
  }
})

test("a long reply crosses the bridge bounded to its opening and its ending, as text the app can read", async () => {
  for (const text of ["a".repeat(5000) + "b".repeat(5000) + "c".repeat(5000), "a" + "\u{1F600}".repeat(8000) + "c", "\u{1F600}".repeat(8000)]) {
    const h = harness()
    await h.connect()
    h.state.conversations[1].busy = true
    h.connector.changed()
    await h.waitForEvent("turnStarted")
    h.connector.replied(61, text, "stop")
    h.state.conversations[1].busy = false
    h.connector.changed()
    await h.waitForEvent("turnComplete")
    const { answer } = h.events("turnComplete")[0]
    assert.ok(answer.length <= 8 * 1024)
    assert.equal(answer[0], text[0])
    assert.equal(answer.at(-1), text.at(-1))
    assert.ok(answer.includes("[…]"))
    assert.doesNotMatch(JSON.stringify(answer), /\\ud[89a-f]/)
  }
})

test("a turn Ultimate started with its own note reads as someone else's, and one an automation started as scheduled", async () => {
  for (const [kind, from] of [["subagents.report", "other"], ["automations.fired", "schedule"], ["board.delivered", "agent"]]) {
    const h = harness()
    await h.connect()
    h.connector.input(61, 940, kind, "Something arrived.")
    h.connector.replied(61, "Handled.", "stop")
    h.state.conversations[1].busy = true
    h.connector.changed()
    h.state.conversations[1].busy = false
    h.connector.changed()
    await h.waitForEvent("turnComplete")
    assert.deepEqual(h.events("turnComplete").map((c) => c.from), [from], kind)
  }
})

test("a turn another agent started says so, and a failed turn reports no reply", async () => {
  const h = harness()
  await h.connect()
  h.connector.input(61, 901, "board.delivered", "Message from @ultimate")
  h.connector.replied(61, "partial", "error")
  h.state.conversations[1].busy = true
  h.connector.changed()
  h.state.conversations[1].busy = false
  h.connector.changed()
  await h.waitForEvent("turnComplete")
  const [complete] = h.events("turnComplete")
  assert.equal(complete.reason, "error")
  assert.equal(complete.answer, "")
  assert.equal(complete.from, "agent")
})

test("an idle dictation is submitted as the user's message and confirmed once Ultimate places it, in either order", async () => {
  for (const placedFirst of [true, false]) {
    const h = harness()
    await h.connect()
    await h.command({ op: "submit", id: "req-1", expectedSession: session(61), text: "fix the login redirect", expiresAt: h.now + 10_000 })
    assert.deepEqual(h.submitted.map((s) => [s.id, s.text, s.requestId]), [[61, "fix the login redirect", "req-1"]])
    assert.equal(h.events("submitted").length, 0)
    if (placedFirst) h.connector.placed(101, 7000)
    h.connector.input(61, 7000, "pi.user", "fix the login redirect")
    if (!placedFirst) h.connector.placed(101, 7000)
    await h.waitForEvent("submitted")
    const [receipt] = h.events("submitted")
    assert.equal(receipt.request, "req-1")
    assert.ok(receipt.turn, "the receipt names the turn the dictation started")
    assert.equal(h.events("turnStarted")[0].turn, receipt.turn)
  }
})

test("a dictation Ultimate places before its submit call returns is still confirmed", async () => {
  let release: (n: number) => void = () => {}
  const h = harness({ submit: () => new Promise<number>((resolve) => { release = resolve }) })
  await h.connect()
  await h.command({ op: "submit", id: "req-2", expectedSession: session(61), text: "hello", expiresAt: h.now + 10_000 })
  h.connector.placed(555, 8000)
  h.connector.input(61, 8000, "pi.user", "hello")
  release(555)
  await h.waitForEvent("submitted")
  assert.equal(h.events("submitted")[0]?.request, "req-2")
})

test("a dictation for a working conversation is confirmed when queued and reported absorbed when the turn takes it", async () => {
  const h = harness()
  await h.connect()
  h.state.conversations[0].busy = true
  h.connector.changed()
  await h.waitForEvent("turnStarted")
  const turn = h.events("turnStarted")[0].turn
  await h.command({ op: "submit", id: "req-3", expectedSession: session(53), text: "also check the docs", expiresAt: h.now + 10_000 })
  const [receipt] = h.events("submitted")
  assert.equal(receipt.request, "req-3")
  assert.equal(receipt.turn, "")
  h.connector.placed(101, 9000)
  h.connector.input(53, 9000, "pi.user", "also check the docs")
  await h.waitForEvent("absorbed")
  const [absorbed] = h.events("absorbed")
  assert.equal(absorbed.turn, turn)
  assert.equal(absorbed.prompt, promptDigest("also check the docs"))
  assert.equal(absorbed.request, "req-3")
  assert.equal(h.events("submitted").length, 1)
})

test("a dictation that stalls inside Ultimate past its expiry is refused as expired, never submitted", async () => {
  let resume: () => void = () => {}
  const stalled = new Promise<void>((resolve) => { resume = resolve })
  let entered: () => void = () => {}
  const inside = new Promise<void>((resolve) => { entered = resolve })
  let wanted: boolean | null = null
  const h = harness({
    submit: async (_id, _text, _images, _request, stillWanted) => {
      entered()
      await stalled
      wanted = stillWanted()
      return wanted ? 1 : null
    },
  })
  await h.connect()
  const sending = h.command({ op: "submit", id: "req-9", expectedSession: session(61), text: "hello", expiresAt: h.now + 1_000 })
  await inside
  await h.advance(2_000)
  resume()
  await sending
  await h.waitForEvent("refused")
  assert.equal(wanted, false)
  assert.equal(h.events("refused")[0]?.reason, "expired")
  assert.equal(h.events("submitted").length, 0)
})

test("an expired, disconnected or refused dictation is refused and never submitted twice", async () => {
  const h = harness({ submit: async () => { throw new Error("Conversation is concluded") } })
  await h.connect()
  await h.command({ op: "submit", id: "late", expectedSession: session(61), text: "x", expiresAt: h.now - 1 })
  await h.command({ op: "submit", id: "bad", expectedSession: session(61), text: "x", expiresAt: h.now + 10_000 })
  await h.command({ op: "quiet", id: "q", expectedSession: session(61) })
  await h.command({ op: "submit", id: "quiet", expectedSession: session(61), text: "x", expiresAt: h.now + 10_000 })
  const refused = Object.fromEntries(h.events("refused").map((r) => [r.request, r.reason]))
  assert.equal(refused.late, "expired")
  assert.equal(refused.bad, "Conversation is concluded")
  assert.equal(refused.quiet, "disconnected")
})

test("a disconnected conversation reports nothing about its turns", async () => {
  const h = harness()
  await h.connect()
  await h.command({ op: "quiet", id: "q", expectedSession: session(61) })
  h.state.conversations[1].busy = true
  h.connector.changed()
  h.state.conversations[1].busy = false
  h.connector.changed()
  await settle()
  assert.equal(h.events("turnStarted").length, 0)
  assert.equal(h.events("turnComplete").length, 0)
})

test("a check answers what became of a dictation", async () => {
  const h = harness()
  await h.connect()
  await h.command({ op: "submit", id: "req-4", expectedSession: session(61), text: "x", expiresAt: h.now + 10_000 })
  await h.command({ op: "check", id: "c1", expectedSession: session(61), request: "req-4", expiresAt: h.now + 1000 })
  await h.command({ op: "check", id: "c2", expectedSession: session(61), request: "never", expiresAt: h.now + 1000 })
  const checked = Object.fromEntries(h.events("checked").map((c) => [c.check, c.state]))
  assert.equal(checked.c1, "handed")
  assert.equal(checked.c2, "unknown")
})

test("a PNG attached to a dictation travels with it", async () => {
  const h = harness()
  await h.connect()
  await h.command({ op: "submit", id: "img", expectedSession: session(61), text: "look", images: ["/tmp/shot.png", "/tmp/missing.png", "/tmp/x.jpg"], expiresAt: h.now + 10_000 })
  assert.deepEqual(h.submitted[0].images, [{ data: Buffer.from("PNGDATA").toString("base64"), mimeType: "image/png", path: "/tmp/shot.png" }])
})

test("the focused page tells the app which conversation is in front and whether its box has text", async () => {
  const h = harness()
  await h.connect()
  h.connector.page({ page: "p1", focused: true, conversation: 61, draft: true })
  await waitFor("the focused draft report", () => h.events("shown").at(-1)?.draft === true)
  const shown = h.events("shown").at(-1)
  assert.deepEqual([shown.session, shown.on, shown.draft], [session(61), true, true])
  h.connector.page({ page: "p1", focused: false, conversation: 61, draft: true })
  await waitFor("the blur report", () => h.events("shown").at(-1)?.on === false)
  assert.equal(h.events("shown").at(-1).on, false)
})

test("the app hears every conversation any page shows, for as long as each page keeps reporting", async () => {
  const h = harness()
  await h.connect()
  h.connector.page({ page: "p1", seq: 2, focused: true, conversation: 61, draft: false, shown: [61, 70] })
  h.connector.page({ page: "p2", seq: 1, focused: false, conversation: null, draft: false, shown: [62] })
  await waitFor("visibility from both pages", () => h.events("shown").at(-1)?.visible.length >= 3)
  assert.deepEqual(h.events("shown").at(-1).visible, [session(61), session(62), session(70)])
  h.connector.page({ page: "p1", seq: 1, focused: true, conversation: 61, draft: false, shown: [61, 80] })
  await settle()
  assert.deepEqual(h.events("shown").at(-1).visible, [session(61), session(62), session(70)], "an older report changes nothing")
  h.connector.page({ page: "p1", seq: 3, focused: true, conversation: 61, draft: false, shown: [61] })
  await waitFor("the updated visibility report", () => h.events("shown").at(-1)?.visible.length === 2)
  assert.deepEqual(h.events("shown").at(-1).visible, [session(61), session(62)], "a page's newer report replaces what it showed")
  const told = h.events("shown").length
  h.connector.page({ page: "p1", seq: 4, focused: true, conversation: 61, draft: false, shown: [61] })
  await settle()
  assert.equal(h.events("shown").length, told, "the same report again tells nothing")
  await h.advance(16_000)
  assert.deepEqual(h.events("shown").at(-1).visible, [session(61), session(62)], "a page that stopped claiming focus still shows what it showed")
  for (let renewed = 0; renewed < 4; renewed++) {
    await h.advance(60_000)
    h.connector.page({ page: "p2", seq: 2 + renewed, focused: false, conversation: null, draft: false, shown: [62] })
  }
  await waitFor("visibility after the silent page lapses", () => h.events("shown").at(-1)?.visible.length === 1)
  assert.deepEqual(h.events("shown").at(-1).visible, [session(62)], "a page that keeps renewing stays; one that stopped reporting, as a crashed page does, lapses")
  h.connector.page({ page: "p2", seq: 9, focused: false, conversation: null, draft: false })
  await waitFor("the empty visibility report", () => h.events("shown").at(-1)?.visible.length === 0)
  assert.deepEqual(h.events("shown").at(-1).visible, [], "a page that leaves shows nothing")
  for (let page = 0; page < 20; page++) h.connector.page({ page: `q${page}`, focused: false, conversation: null, draft: false, shown: [100 + page] })
  await waitFor("visibility at the retained page limit", () => h.events("shown").at(-1)?.visible.length >= 16)
  assert.equal(h.events("shown").at(-1).visible.length, 16, "only the latest pages count")
})

test("a page's shown ids lapse once with no app connected, leaving no timer behind", async () => {
  const h = harness()
  await settle()
  h.connector.page({ page: "p1", seq: 1, focused: false, conversation: null, draft: false, shown: [70] })
  await settle()
  await h.advance(200_000)
  const armed = h.armed
  for (let tick = 0; tick < 10; tick++) await h.advance(1)
  assert.ok(h.armed - armed <= 1, `no timer is armed again and again for a lapse already past (${h.armed - armed})`)
  await h.connect()
  assert.deepEqual(h.events("shown").at(-1)?.visible ?? [], [])
})

test("a page's older report is refused even after its focus record was forgotten", async () => {
  const h = harness()
  await h.connect()
  h.connector.page({ page: "p1", seq: 5, focused: false, conversation: null, draft: false, shown: [70] })
  await waitFor("visibility before focus expires", () => h.events("shown").at(-1)?.visible.includes(session(70)))
  await h.advance(16_000)
  h.connector.page({ page: "p1", seq: 4, focused: false, conversation: null, draft: false, shown: [80] })
  await settle()
  assert.deepEqual(h.events("shown").at(-1).visible, [session(70)])
})

test("reading the front asks the focused page, through its held request, for what it shows now", async () => {
  const h = harness()
  await h.connect()
  h.connector.page({ page: "p1", seq: 1, focused: true, conversation: 62, draft: false, reads: true })
  const held = h.connector.nextCompose("p1", { asking: false })
  await settle()
  const reading = h.connector.readFront()
  const ask = await held
  assert.equal(ask?.kind, "read")
  h.connector.page({ page: "p1", seq: 2, focused: true, conversation: 61, draft: false, read: ask!.id, reads: true })
  const fresh = await reading
  assert.equal(fresh?.conversation, 61)
  assert.equal(h.events("shown").at(-1).session, session(61))
})

test("reading the front waits for a focused page between requests and asks it on its next one", async () => {
  const h = harness()
  await h.connect()
  h.connector.page({ page: "p1", seq: 1, focused: true, conversation: 62, draft: false, reads: true })
  await settle()
  const reading = h.connector.readFront()
  const ask = await h.connector.nextCompose("p1", { asking: false })
  assert.equal(ask?.kind, "read")
  const again = await h.connector.nextCompose("p1", { asking: false })
  assert.equal(again?.id, ask?.id, "a page that polls again without answering is asked again")
  h.connector.page({ page: "p1", seq: 2, focused: true, conversation: 61, draft: false, read: ask!.id, reads: true })
  assert.equal((await reading)?.conversation, 61)
})

test("reading the front declines with no focused page, and answers nothing when the page does not answer in time", async () => {
  const h = harness()
  await h.connect()
  assert.equal(await h.connector.readFront(), "declined")
  h.connector.page({ page: "p1", seq: 1, focused: true, conversation: 62, draft: false, reads: true })
  const held = h.connector.nextCompose("p1", { asking: false })
  await settle()
  const reading = h.connector.readFront()
  await held
  await h.advance(600)
  assert.equal(await reading, null)
})

test("a read asked to wait longer takes a page's late answer, and stops at the longest wait", async () => {
  const h = harness()
  await h.connect()
  h.connector.page({ page: "p1", seq: 1, focused: true, conversation: 62, draft: false, reads: true })
  const held = h.connector.nextCompose("p1", { asking: false })
  await settle()
  const reading = h.connector.readFront(readWithin(3000))
  const ask = await held
  await h.advance(1500)
  h.connector.page({ page: "p1", seq: 2, focused: true, conversation: 61, draft: false, read: ask!.id, reads: true })
  assert.equal((await reading as { conversation?: number } | null)?.conversation, 61)
  assert.equal(readWithin(undefined), readDeadline)
  assert.equal(readWithin(10), readDeadline)
  assert.equal(readWithin(Number.POSITIVE_INFINITY), readDeadline)
  assert.equal(readWithin(10 * readLongest), readLongest)
})

test("a newer read for the page ends the older one, so the page is asked the live read next", async () => {
  const h = harness()
  await h.connect()
  h.connector.page({ page: "p1", seq: 1, focused: true, conversation: 62, draft: false, reads: true })
  const held = h.connector.nextCompose("p1", { asking: false })
  await settle()
  const first = h.connector.readFront(readWithin(3000))
  await held
  const second = h.connector.readFront(readWithin(3000))
  assert.equal(await first, null)
  const ask = await h.connector.nextCompose("p1", { asking: false })
  h.connector.page({ page: "p1", seq: 2, focused: true, conversation: 61, draft: false, read: ask!.id, reads: true })
  assert.equal((await second as { conversation?: number } | null)?.conversation, 61)
})

test("a read while the reading page reports unfocused waits for it to report focused, then asks it", async () => {
  const h = harness()
  await h.connect()
  const view = { hasFocus: false, visibility: "visible", active: "textarea" }
  h.connector.page({ page: "p1", seq: 1, focused: false, conversation: null, draft: false, reads: true, view })
  await settle()
  const reading = h.connector.readFront(readWithin(15_000), undefined, "")
  let settled = false
  void reading.then(() => { settled = true })
  await h.advance(1600)
  assert.equal(settled, false, "the read is held, not declined")
  h.connector.page({ page: "p1", seq: 2, focused: true, conversation: 61, draft: false, reads: true })
  const ask = await h.connector.nextCompose("p1", { asking: false })
  assert.equal(ask?.kind, "read")
  h.connector.page({ page: "p1", seq: 3, focused: true, conversation: 61, draft: false, read: ask!.id, reads: true,
    view: { hasFocus: true, visibility: "visible", active: "textarea" } })
  const answer = await reading as { focused?: boolean; conversation?: number | null }
  assert.equal(answer?.focused, true)
  assert.equal(answer?.conversation, 61)
})

test("a read held for an unfocused page ends unfocused at its wait, with the page's own view, long after its only report", async () => {
  const h = harness()
  await h.connect()
  const view = { hasFocus: false, visibility: "visible", active: "body" }
  h.connector.page({ page: "p1", seq: 1, focused: false, conversation: null, draft: false, reads: true, view })
  await h.advance(20_000)
  const reading = h.connector.readFront(readWithin(15_000), undefined, "")
  await h.advance(15_001)
  assert.deepEqual(await reading, { unfocused: true, view })
  await waitFor("the unfocused report", () => h.events("shown").at(-1)?.away?.length)
  assert.deepEqual(h.events("shown").at(-1).away, [{ view }], "the app is still told the page is unfocused")
})

test("a visible unfocused page is forgotten once its renewals stop, and a read then ends silent, not unfocused", async () => {
  const h = harness()
  await h.connect()
  const view = { hasFocus: false, visibility: "visible", active: "body" }
  h.connector.page({ page: "p1", seq: 1, focused: false, conversation: null, draft: false, reads: true, view })
  await h.advance(140_000)
  const reading = h.connector.readFront(readWithin(15_000), undefined, "")
  await h.advance(15_001)
  assert.equal(await reading, null)
  assert.equal(h.events("shown").at(-1).away, undefined)
  assert.equal(await h.connector.readFront(readWithin(15_000), undefined, ""), "declined")
})

test("a hidden or closed page is not waited for", async () => {
  const h = harness()
  await h.connect()
  h.connector.page({ page: "p1", seq: 1, focused: false, conversation: null, draft: false, reads: true,
    view: { hasFocus: false, visibility: "hidden" } })
  await settle()
  assert.equal(await h.connector.readFront(readWithin(15_000), undefined, ""), "declined")
  h.connector.page({ page: "p2", seq: 1, focused: false, conversation: null, draft: false, reads: true,
    view: { hasFocus: false, visibility: "visible" } })
  await settle()
  const reading = h.connector.readFront(readWithin(15_000), undefined, "")
  h.connector.page({ page: "p2", seq: 2, focused: false, conversation: null, draft: false, pageConversation: null })
  await h.advance(15_001)
  assert.equal(await reading, null, "a page that left is missing, not unfocused")
})

test("a page that loses focus before answering a read is waited for again and asked when it is back", async () => {
  const h = harness()
  await h.connect()
  h.connector.page({ page: "p1", seq: 1, focused: true, conversation: 61, draft: false, reads: true })
  await settle()
  const reading = h.connector.readFront(readWithin(15_000))
  const first = await h.connector.nextCompose("p1", { asking: false })
  const away = { hasFocus: false, visibility: "visible", active: "textarea" }
  h.connector.page({ page: "p1", seq: 2, focused: false, conversation: null, draft: false, read: first!.id, reads: true, view: away })
  let settled = false
  void reading.then(() => { settled = true })
  await h.advance(2000)
  assert.equal(settled, false)
  h.connector.page({ page: "p1", seq: 3, focused: true, conversation: 61, draft: false, reads: true })
  const again = await h.connector.nextCompose("p1", { asking: false })
  assert.equal(again?.id, first!.id)
  h.connector.page({ page: "p1", seq: 4, focused: true, conversation: 61, draft: false, read: again!.id, reads: true })
  assert.equal((await reading as { conversation?: number } | null)?.conversation, 61)
})

test("a newer read ends every older one, so a page coming back is asked the live read", async () => {
  const h = harness()
  await h.connect()
  h.connector.page({ page: "p1", seq: 1, focused: true, conversation: 62, draft: false, reads: true })
  await settle()
  const first = h.connector.readFront(readWithin(15_000))
  h.connector.page({ page: "p1", seq: 2, focused: false, conversation: null, draft: false, reads: true,
    view: { hasFocus: false, visibility: "visible" } })
  await settle()
  const second = h.connector.readFront(readWithin(15_000), undefined, "")
  assert.equal(await first, null)
  h.connector.page({ page: "p1", seq: 3, focused: true, conversation: 61, draft: false, reads: true })
  const ask = await h.connector.nextCompose("p1", { asking: false })
  h.connector.page({ page: "p1", seq: 4, focused: true, conversation: 61, draft: false, read: ask!.id, reads: true })
  assert.equal((await second as { conversation?: number } | null)?.conversation, 61)
})

test("a read with no page that reads, focused or not, still declines at once", async () => {
  const h = harness()
  await h.connect()
  h.connector.page({ page: "p1", seq: 1, focused: false, conversation: null, draft: false })
  await settle()
  assert.equal(await h.connector.readFront(readWithin(15_000)), "declined")
  await h.advance(16_000)
  h.connector.page({ page: "p2", seq: 1, focused: false, conversation: null, draft: false, reads: true })
  await settle()
  assert.equal(await h.connector.readFront(readWithin(15_000), undefined, ""), "declined", "a page that gives no view of itself is not waited for")
})

test("the app is told when the page that reads is reporting but unfocused, with its view, and no longer once it is focused", async () => {
  const h = harness()
  await h.connect()
  const view = { hasFocus: false, visibility: "visible", active: "textarea", role: "textbox" }
  h.connector.page({ page: "p1", seq: 1, focused: false, conversation: null, draft: false, reads: true, view })
  await waitFor("the unfocused report", () => h.events("shown").at(-1)?.away?.length)
  const away = h.events("shown").at(-1)
  assert.equal(away.on, false)
  assert.deepEqual(away.away, [{ view }])
  h.connector.page({ page: "p1", seq: 2, focused: true, conversation: 61, draft: false, reads: true })
  await waitFor("the refocused report", () => h.events("shown").at(-1)?.on === true)
  const back = h.events("shown").at(-1)
  assert.equal(back.on, true)
  assert.equal(back.away, undefined)
  h.connector.page({ page: "p1", seq: 3, focused: false, conversation: null, draft: false })
  await waitFor("the blur report from a page that cannot read", () => h.events("shown").at(-1)?.on === false)
  assert.equal(h.events("shown").at(-1).away, undefined, "a page that cannot read says nothing about focus")
})

test("the app is told every visible unfocused page, each with the conversation it shows, so it can match the window in front", async () => {
  const h = harness()
  await h.connect()
  const first = { hasFocus: false, visibility: "visible", active: "textarea", role: "textbox" }
  const second = { hasFocus: false, visibility: "visible", active: "button" }
  h.connector.page({ page: "p1", seq: 1, focused: false, conversation: null, draft: false, pageConversation: 61, reads: true, view: first })
  await h.advance(1000)
  h.connector.page({ page: "p2", seq: 1, focused: false, conversation: null, draft: false, pageConversation: 62, reads: true, view: second })
  h.connector.page({ page: "p3", seq: 1, focused: false, conversation: null, draft: false, reads: true, view: second })
  h.connector.page({ page: "p4", seq: 1, focused: false, conversation: null, draft: false, pageConversation: 64, reads: true,
    view: { hasFocus: false, visibility: "hidden" } })
  await waitFor("unfocused views from all three visible pages", () => h.events("shown").at(-1)?.away?.length >= 3)
  assert.deepEqual(h.events("shown").at(-1).away, [
    { view: second }, { pageConversation: "61", view: first }, { pageConversation: "62", view: second },
  ])
})

test("a read whose caller left ends at once", async () => {
  const h = harness()
  await h.connect()
  h.connector.page({ page: "p1", seq: 1, focused: true, conversation: 62, draft: false, reads: true })
  await settle()
  const caller = new AbortController()
  const reading = h.connector.readFront(readWithin(3000), caller.signal)
  caller.abort()
  assert.equal(await reading, null)
  const gone = new AbortController()
  gone.abort()
  assert.equal(await h.connector.readFront(readWithin(3000), gone.signal), null)
})

test("a disconnected conversation in front is named with how to reconnect it, never by its number", async () => {
  for (const [id, name] of [[53, "@ultimate"], [61, "The conversation Ultimate shows"]] as const) {
    const h = harness()
    await h.connect()
    await h.command({ op: "quiet", id: "q", expectedSession: session(id) })
    h.connector.page({ page: "p1", focused: true, conversation: id, draft: false })
    await waitFor("the disconnected conversation report", () => h.events("shown").at(-1)?.disconnected !== undefined)
    assert.equal(h.events("shown").at(-1).problem, `${name} is disconnected from KeyScribe. Reconnect it in KeyScribe\u2019s Agent settings.`)
    assert.equal(h.events("shown").at(-1).disconnected, session(id))
    assert.equal(h.events("shown").at(-1).on, false)
    assert.deepEqual(h.submitted, [])
  }
})

test("a read names the disconnected conversation in front by itself, never its parent page", async () => {
  const h = harness()
  await h.connect()
  await h.command({ op: "quiet", id: "q", expectedSession: session(53) })
  h.connector.page({ page: "p1", seq: 1, focused: true, conversation: 53, pageConversation: 61, draft: false, reads: true })
  const held = h.connector.nextCompose("p1", { asking: false })
  await settle()
  const reading = h.connector.readFront()
  const ask = await held
  h.connector.page({ page: "p1", seq: 2, focused: true, conversation: 53, pageConversation: 61, draft: false, read: ask!.id, reads: true })
  const answer = await reading
  assert.equal(answer?.conversation, null)
  assert.equal(answer?.disconnected, 53)
  assert.match(answer?.problem ?? "", /is disconnected/)
})

test("a connected conversation in front names no disconnected one", async () => {
  const h = harness()
  await h.connect()
  h.connector.page({ page: "p1", focused: true, conversation: 61, draft: false })
  await waitFor("the focused connected conversation report", () => h.events("shown").at(-1)?.on === true)
  assert.equal(h.events("shown").at(-1).disconnected, undefined)
})

test("a read answers what the app would be told: a conversation that is not listed is a problem, not a recipient", async () => {
  const h = harness()
  await h.connect()
  h.connector.page({ page: "p1", seq: 1, focused: true, conversation: 62, draft: false, reads: true })
  const held = h.connector.nextCompose("p1", { asking: false })
  await settle()
  const reading = h.connector.readFront()
  const ask = await held
  h.connector.page({ page: "p1", seq: 2, focused: true, conversation: 999, draft: false, read: ask!.id, reads: true })
  const answer = await reading
  assert.equal(answer?.conversation, null)
  assert.match(answer?.problem ?? "", /isn’t connected/)
  assert.doesNotMatch(answer?.problem ?? "", /999|listed/)
})

test("stopping answers a read still waiting", async () => {
  const h = harness()
  await h.connect()
  h.connector.page({ page: "p1", seq: 1, focused: true, conversation: 62, draft: false, reads: true })
  await settle()
  const reading = h.connector.readFront()
  h.connector.stop()
  assert.equal(await reading, null)
})

test("a page that has not said it answers reads is not asked, so an older page costs the take nothing", async () => {
  const h = harness()
  await h.connect()
  h.connector.page({ page: "p1", seq: 1, focused: true, conversation: 62, draft: false })
  const held = h.connector.nextCompose("p1", { asking: false })
  await settle()
  assert.equal(await h.connector.readFront(), "declined")
  h.connector.stop()
  assert.equal(await held, null)
})

test("a read is never answered from another page's claim: the page it asked losing focus leaves it unanswered while visible, and answers unfocused once hidden", async () => {
  for (const visibility of ["visible", "hidden"]) {
    const h = harness()
    await h.connect()
    h.connector.page({ page: "p2", seq: 1, focused: true, conversation: 62, draft: false, reads: true })
    h.connector.page({ page: "p1", seq: 1, focused: true, conversation: 61, draft: false, reads: true })
    await settle()
    const reading = h.connector.readFront()
    const ask = await h.connector.nextCompose("p1", { asking: false })
    h.connector.page({ page: "p1", seq: 2, focused: false, conversation: null, draft: false, read: ask!.id, reads: true,
      view: { hasFocus: false, visibility } })
    await h.advance(600)
    const answer = await reading as { focused?: boolean; conversation?: number | null } | null
    if (visibility === "visible") assert.equal(answer, null)
    else assert.deepEqual([answer?.focused, answer?.conversation], [false, null])
  }
})

test("a page with several message boxes and none chosen names them in its problem", async () => {
  const h = harness()
  await h.connect()
  h.connector.page({ page: "p1", seq: 1, focused: true, conversation: null, draft: false,
    problem: "Ultimate shows several message boxes. Click in the one to use.", choices: [61, 62] })
  await waitFor("the report for several message boxes", () => h.events("shown").at(-1)?.problem)
  const shown = h.events("shown").at(-1)
  const problem = shown.problem as string
  assert.match(problem, /ultimate 61, ultimate 62/)
  assert.match(problem, /Click in the one to use, or say its name\./)
  assert.deepEqual([shown.seq, shown.choices], [1, [61, 62]])
})

test("a browser counts as automated when it says automation drives it or when it runs headless", () => {
  const visible = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/142.0.0.0 Safari/537.36"
  const headless = visible.replace("Chrome/", "HeadlessChrome/")
  assert.equal(automatedBrowser({ webdriver: false, userAgent: visible }), false)
  assert.equal(automatedBrowser({ webdriver: true, userAgent: visible }), true)
  assert.equal(automatedBrowser({ webdriver: false, userAgent: headless }), true)
  assert.equal(automatedBrowser({ userAgent: visible }), false)
})

test("a page that stops reporting no longer counts as in front", async () => {
  const h = harness()
  await h.connect()
  h.connector.page({ page: "p1", focused: true, conversation: 61, draft: false })
  await waitFor("the focused page report", () => h.events("shown").at(-1)?.on === true)
  await h.advance(14_000)
  assert.equal(h.events("shown").at(-1).on, true)
  await h.advance(2_000)
  assert.equal(h.events("shown").at(-1).on, false)
})

test("a page that keeps a request held stays in front with no other report, and is forgotten once it stops asking", async () => {
  const h = harness()
  await h.connect()
  h.connector.page({ page: "p1", focused: true, conversation: 61, draft: false })
  for (let i = 0; i < 4; i++) {
    void h.connector.nextCompose("p1", { asking: false })
    await h.advance(25_000)
  }
  assert.equal(h.events("shown").at(-1).on, true)
  await h.advance(16_000)
  assert.equal(h.events("shown").at(-1).on, false, "silence counts from when its last wait ended")
})

const front = { page: "p1", focused: true, conversation: 61, draft: false }
const gaps: Record<string, (h: ReturnType<typeof harness>, ask: () => void) => Promise<void>> = {
  "nothing": async () => {},
  "its wait ends and it asks again": async (h, ask) => { await h.advance(25_000); ask() },
  "the clock jumps while it is held": async (h) => { await h.advance(120_000) },
  "the clock jumps and another page reports at wake, before it asks again": async (h, ask) => {
    await h.advance(120_000)
    h.connector.page({ page: "p2", focused: false, conversation: 53, draft: false })
    await settle()
    assert.equal(h.events("shown").at(-1).on, true)
    ask()
  },
  "another page reports while it is held, long after it was last seen": async (h) => {
    await h.advance(20_000)
    h.connector.page({ page: "p2", focused: false, conversation: 53, draft: false })
  },
  "its asks fail for a minute, then it asks again": async (h, ask) => { await h.advance(60_000); ask() },
}
for (const known of ["reported before its first ask", "known only from its asks, as after a restart"]) {
  for (const [gap, run] of Object.entries(gaps)) {
    test(`a focused page asking with its report is in front: ${known}; ${gap}`, async () => {
      const h = harness()
      await h.connect()
      if (known.startsWith("reported")) h.connector.page(front)
      const ask = () => {
        h.connector.page(front)
        void h.connector.nextCompose("p1", { asking: false })
      }
      ask()
      await run(h, ask)
      await waitFor("the still-focused page report", () => h.events("shown").at(-1)?.on === true)
      const shown = h.events("shown").at(-1)
      assert.deepEqual([shown.session, shown.on], [session(61), true])
    })
  }
}

test("a reconnect to the same launch answers a held request with the names it lost", async () => {
  const h = harness()
  await h.connect()
  await h.command({ op: "status", id: "s1", expectedSession: session(61), text: "login fix" })
  h.poll()!.answer(500)
  await waitFor("the lost connection log", () => h.logs.some((log) => log.startsWith("lost")))
  let answered = false
  void h.connector.nextCompose("p1", { asking: false, labelsOf: [61], labels: {} }).then(() => { answered = true })
  await settle()
  assert.equal(answered, false)
  await h.advance(10_000)
  assert.equal(answered, true)
  assert.deepEqual(h.connector.labels([61]), { 61: "login fix" })
})

test("a held request is answered as soon as a name it shows changes, appears, or goes away", async () => {
  const h = harness()
  await h.connect()
  let answered = false
  const first = h.connector.nextCompose("p1", { asking: false, labelsOf: [61], labels: {} }).then((ask) => { answered = true; return ask })
  await settle()
  assert.equal(answered, false, "the page already shows the current names")
  await h.command({ op: "status", id: "s1", expectedSession: session(61), text: "login fix" })
  assert.equal(answered, true, "a new name answers the held request")
  assert.equal(await first, null)
  assert.deepEqual(h.connector.labels([61]), { 61: "login fix" })

  const stale = await h.connector.nextCompose("p1", { asking: false, labelsOf: [61], labels: {} })
  assert.equal(stale, null, "a page asking with names older than the connector's is answered at once")

  answered = false
  const held = h.connector.nextCompose("p1", { asking: false, labelsOf: [61], labels: { 61: "login fix" } }).then(() => { answered = true })
  await settle()
  assert.equal(answered, false)
  h.poll()!.answer(500)
  await waitFor("the held request to settle", () => answered)
  assert.equal(answered, true, "a lost connection answers the held request")
  await held
  assert.deepEqual(h.connector.labels([61]), {}, "a lost connection shows no name")
})

test("names are given only for numbers, and only for the first ones a page asks about", async () => {
  const h = harness()
  await h.connect()
  await h.command({ op: "status", id: "s1", expectedSession: session(61), text: "login fix" })
  assert.deepEqual(h.connector.labels([61, "61", null]), { 61: "login fix" })
  assert.deepEqual(h.connector.labels([...Array.from({ length: 16 }, (_, i) => 1000 + i), 61]), {})
  assert.deepEqual(h.connector.labels("61"), {})
})

test("a held request that is not asking for a dictation never receives one, so the dictation goes alone", async () => {
  const h = harness()
  await h.connect()
  h.connector.page({ page: "p1", focused: true, conversation: 61, draft: true })
  let handed: unknown = "pending"
  void h.connector.nextCompose("p1", { asking: false }).then((ask) => { handed = ask })
  await h.command({ op: "submit", id: "m1", expectedSession: session(61), text: "and the logout too", merge: true, expiresAt: h.now + 10_000 })
  await h.advance(1500)
  assert.equal(handed, "pending")
  assert.equal(h.submitted[0]?.text, "and the logout too")
})

test("a page report arms one sweep for when it would go silent, never a repeating one", async () => {
  const h = harness()
  await h.connect()
  h.connector.page({ page: "p1", focused: true, conversation: 61, draft: false })
  await settle()
  const armed = h.armed
  for (let i = 0; i < 2; i++) await h.advance(5_000)
  assert.equal(h.armed, armed, "nothing fires or re-arms before the page could have gone silent")
  assert.equal(h.events("shown").at(-1).on, true)
  await h.advance(6_000)
  assert.equal(h.events("shown").at(-1).on, false)
  const after = h.armed
  await h.advance(100_000)
  assert.equal(h.armed, after, "with no page left, nothing is armed")
})

test("a dictation for the conversation in front joins the draft in its box and sends them together", async () => {
  const h = harness()
  await h.connect()
  h.connector.page({ page: "p1", focused: true, conversation: 61, draft: true })
  const next = h.connector.nextCompose("p1")
  await h.command({ op: "submit", id: "m1", expectedSession: session(61), text: "and the logout too", merge: true, expiresAt: h.now + 10_000 })
  const ask = await next
  assert.deepEqual(ask, { id: "m1", conversation: 61, text: "and the logout too" })
  const sent = h.connector.composed("m1", "p1", "fix the login")
  assert.equal(await sent, true)
  assert.equal(h.submitted[0].text, "fix the login and the logout too")
  h.connector.placed(101, 7100)
  h.connector.input(61, 7100, "pi.user", "fix the login and the logout too")
  await h.waitForEvent("submitted")
  const [receipt] = h.events("submitted")
  assert.equal(receipt.withDraft, true)
  h.state.conversations[1].busy = true
  h.connector.changed()
  h.state.conversations[1].busy = false
  h.connector.changed()
  await h.waitForEvent("turnComplete")
  assert.equal(h.events("turnComplete")[0].prompt, promptDigest("and the logout too"))
})

test("with no page to join, or an empty draft, the dictation goes alone", async () => {
  const h = harness()
  await h.connect()
  await h.command({ op: "submit", id: "m2", expectedSession: session(61), text: "alone", merge: true, expiresAt: h.now + 10_000 })
  assert.equal(h.submitted[0]?.text, "alone")
  h.connector.page({ page: "p1", focused: true, conversation: 61, draft: true })
  const next = h.connector.nextCompose("p1")
  await h.command({ op: "submit", id: "m3", expectedSession: session(61), text: "again", merge: true, expiresAt: h.now + 10_000 })
  await next
  assert.equal(await h.connector.composed("m3", "p1", "   "), false)
  await waitFor("the second submission", () => h.submitted.length >= 2)
  assert.equal(h.submitted[1]?.text, "again")
})

test("a page that never picks up the join leaves the dictation to go alone", async () => {
  const h = harness()
  await h.connect()
  h.connector.page({ page: "p1", focused: true, conversation: 61, draft: true })
  await h.command({ op: "submit", id: "m4", expectedSession: session(61), text: "solo", merge: true, expiresAt: h.now + 10_000 })
  assert.equal(h.submitted.length, 0)
  await h.advance(1500)
  assert.equal(h.submitted[0]?.text, "solo")
})

test("a draft that would run as a command is never joined", async () => {
  const h = harness()
  await h.connect()
  h.connector.page({ page: "p1", focused: true, conversation: 61, draft: true })
  const next = h.connector.nextCompose("p1")
  await h.command({ op: "submit", id: "m5", expectedSession: session(61), text: "x", merge: true, expiresAt: h.now + 10_000 })
  await next
  assert.equal(await h.connector.composed("m5", "p1", "/skill:release"), false)
  await h.waitForEvent("refused")
  assert.equal(h.submitted.length, 0)
  assert.equal(h.events("refused")[0].reason, "draft")
})

test("a question a conversation asks the user is what it waits on, until it is answered", async () => {
  const h = harness()
  await h.connect()
  h.connector.waiting(new Map([[61, waitingFor("Which way?", [{ text: "Ship it now?", options: [{ label: "Yes" }, { label: "Later" }] }])]]))
  await h.waitForEvent("waiting")
  const [asked] = h.events("waiting")
  assert.equal(asked.session, session(61))
  assert.deepEqual(asked.waiting, { kind: "select", title: "Ship it now?", detail: "Yes, Later" })
  h.connector.waiting(new Map())
  await h.waitForEvent("waiting", 2)
  assert.equal(h.events("waiting").at(-1).waiting, undefined)
})

test("a user rename reports the new name and a generated title never does", async () => {
  const h = harness()
  await h.connect()
  h.state.conversations[1] = { ...h.state.conversations[1], title: "Login fix", named: true }
  h.connector.changed()
  await h.waitForEvent("title")
  assert.deepEqual(h.events("title").map((t) => [t.session, t.text]), [[session(61), "Login fix"]])
  h.state.conversations[1] = { ...h.state.conversations[1], title: "Summary title", named: false }
  h.connector.changed()
  await h.waitForEvent("title", 2)
  assert.deepEqual(h.events("title").at(-1).text, "")
})

test("a new conversation says hello and a removed one leaves the poll", async () => {
  const h = harness()
  await h.connect()
  h.state.conversations.push({ id: 70, named: false, cwd: "/h/wt/70", busy: false })
  h.connector.changed()
  await h.connect()
  assert.ok(h.events("hello").some((hello) => hello.session === session(70)))
  h.state.conversations = h.state.conversations.filter((c) => c.id !== 61)
  h.connector.changed()
  await waitFor("the updated poll", () => h.poll() && !polled(h).includes(session(61)))
  assert.ok(!h.poll()!.body.members.some((m: any) => m.session === session(61)))
})

test("asking to read a reply aloud asks the app for this conversation's turn", async () => {
  const h = harness()
  await h.connect()
  const answer = h.connector.readAloud(61)
  await h.waitForEvent("notify")
  const notify = h.requests.find((r) => r.body.op === "notify")!
  assert.equal(notify.body.session, session(61))
  notify.answer(200, JSON.stringify({ spoken: true }))
  assert.equal(await answer, true)
  assert.ok(readAloudReply("KeyScribe", true).includes("report your final reply"))
  assert.equal(readAloudToolName("keyscribe-dev"), "keyscribe_dev_tell_me_when_done")
})

test("each conversation shows the name the app gives it, and a conversation it has not named shows none", async () => {
  const h = harness()
  await h.connect()
  assert.ok(h.events("hello").every((hello) => hello.features.includes("label")))
  assert.equal(h.connector.label(61), null)
  await h.command({ op: "status", id: "s1", expectedSession: session(61), text: "\u201Clogin fix\u201D" })
  assert.equal(h.connector.label(61), "\u201Clogin fix\u201D")
  assert.equal(h.connector.label(53), null)
  await h.command({ op: "status", id: "s2", expectedSession: session(61), text: "x".repeat(500) })
  assert.equal(h.connector.label(61), "x".repeat(200))
  assert.equal(h.connector.label(99), null)
})

test("the page shows no name while the conversation is quiet, after the connection is lost, or once retired", async () => {
  const quiet = harness()
  await quiet.connect()
  await quiet.command({ op: "status", id: "s1", expectedSession: session(61), text: "\u201Clogin fix\u201D" })
  await quiet.command({ op: "quiet", id: "q", expectedSession: session(61) })
  assert.equal(quiet.connector.label(61), null)

  const lost = harness()
  await lost.connect()
  await lost.command({ op: "status", id: "s1", expectedSession: session(61), text: "\u201Clogin fix\u201D" })
  lost.poll()!.answer(500)
  await waitFor("the disconnected label to clear", () => lost.connector.label(61) === null)
  assert.equal(lost.connector.label(61), null)

  const retired = harness()
  await retired.connect()
  await retired.command({ op: "status", id: "s1", expectedSession: session(61), text: "\u201Clogin fix\u201D" })
  await retired.command({ op: "retire", id: "r", expectedSession: session(61) })
  assert.equal(retired.connector.label(61), null)
})

test("only a title the user or the conversation's creator gave names it, never its first message or a summary", () => {
  assert.equal(namedByUser(undefined, undefined), false, "a conversation Ultimate titles from its first message")
  assert.equal(namedByUser(undefined, "One-word kiwi reply"), false, "a summary that has not written a title")
  assert.equal(namedByUser("One-word kiwi reply", "One-word kiwi reply"), false, "a title the summary wrote")
  assert.equal(namedByUser("release notes", undefined), true, "a rename, which clears the generated title, or a title given at creation")
  assert.equal(namedByUser("release notes", "One-word kiwi reply"), true, "a title the user set after a summary")
})

test("the app retiring the extension stops it", async () => {
  const h = harness()
  await h.connect()
  await h.command({ op: "retire", id: "r", expectedSession: session(61) })
  assert.ok(h.logs.some((log) => log.includes("retired")))
  assert.equal(h.connector.stopped, true, "a retired connector says so, so the page's held request fails and backs off")
  const before = h.requests.length
  h.state.conversations[1].busy = true
  h.connector.changed()
  await settle()
  assert.equal(h.requests.length, before)
})

test("refused by the app it says why, sends nothing more to that launch, and says hello to the next one", async () => {
  for (const watches of [true, false]) {
    for (const refusal of [403, 426, "protocol"]) {
      const h = harness({ watches, ready: refusal !== "protocol" })
      const appStarted = async () => {
        if (watches) h.watching[0].fn()
        else await h.advance(60_000)
        await settle()
      }
      if (refusal === "protocol") {
        await waitFor("the missing app log", () => h.logs.some((log) => log.includes("not running")))
        h.files["/s/ready.json"] = JSON.stringify({ launch: "L1", protocol: 4 })
        await appStarted()
      } else {
        await h.waitForEvent("hello", 2)
        for (const r of h.requests.filter((r) => r.body.op === "hello")) r.answer(refusal as number)
      }
      await waitFor("the refusal log", () => h.logs.some((log) => log.includes(String(refusal))))
      const refused = h.requests.length
      const logged = h.logs.length
      await appStarted()
      await h.advance(3_600_000)
      h.state.conversations = roster([53, 61, 80])
      h.connector.changed()
      await settle()
      assert.equal(h.requests.length, refused, "the launch that refused is left alone")
      assert.equal(h.logs.length, logged)
      assert.equal(h.connector.stopped, false)

      h.files["/s/ready.json"] = JSON.stringify({ launch: "L2", protocol: 3 })
      await appStarted()
      await waitFor("hellos on the next launch", () => h.requests.length >= refused + 3)
      await h.connect()
      await waitFor("the poll on the next launch", () => h.poll())
      assert.deepEqual(polled(h), [session(53), session(61), session(80)])
    }
  }
})

test("a question's title cut inside an emoji still crosses as text the app can read", async () => {
  const h = harness()
  await h.connect()
  h.connector.waiting(new Map([[61, waitingFor("", [{ text: "a".repeat(299) + "\u{1F600}" }])]]))
  await h.waitForEvent("waiting")
  assert.equal(h.events("waiting")[0].waiting.title, "a".repeat(299) + "\uFFFD")
})

test("a draft is joined with a single space", () => {
  assert.equal(joined("first", "second"), "first second")
  assert.equal(joined("first\n", "second"), "first\nsecond")
})

test("a prompt the user types is reported as typed, and a dictation placed before its submit returns is not", async () => {
  let release: (n: number) => void = () => {}
  const h = harness({ submit: () => new Promise<number>((resolve) => { release = resolve }) })
  await h.connect()
  await h.command({ op: "submit", id: "mine", expectedSession: session(61), text: "dictated", expiresAt: h.now + 10_000 })
  h.connector.placed(300, 9100, "mine")
  h.connector.input(61, 9100, "pi.user", "dictated")
  release(300)
  await h.waitForEvent("submitted")
  assert.equal(h.events("typed").length, 0)
  assert.equal(h.events("submitted")[0]?.request, "mine")
  h.connector.input(61, 9200, "pi.user", "typed by hand")
  h.connector.input(61, 9300, "board.delivered", "a message from another agent")
  await h.waitForEvent("typed")
  assert.deepEqual(h.events("typed").map((t) => [t.session, t.prompts]), [[session(61), 1]])
})

test("a dictation queued before the user typed there is refused rather than sent stale", async () => {
  const h = harness()
  await h.connect()
  h.connector.input(61, 9400, "pi.user", "typed by hand")
  await h.waitForEvent("typed")
  await h.command({ op: "submit", id: "stale", expectedSession: session(61), text: "x", expectedPrompts: 0, expiresAt: h.now + 10_000 })
  await h.command({ op: "submit", id: "fresh", expectedSession: session(61), text: "y", expectedPrompts: 1, expiresAt: h.now + 10_000 })
  assert.equal(h.events("refused").find((r) => r.request === "stale")?.reason, "typedSince")
  assert.deepEqual(h.submitted.map((s) => s.requestId), ["fresh"])
})

test("a focused page that keeps reporting the same thing is told once", async () => {
  const h = harness()
  await h.connect()
  const page = { page: "p1", focused: true, conversation: 61, draft: false }
  h.connector.page(page)
  await waitFor("the first focused page report", () => h.events("shown").at(-1)?.on === true)
  const before = h.events("shown").length
  const walks = h.lists
  await h.advance(5000)
  h.connector.page(page)
  await settle()
  assert.equal(h.events("shown").length, before)
  assert.equal(h.lists, walks)
})

test("a new reason the page cannot take a take is told, also while the previous report is in flight", async () => {
  const h = harness({ holdShown: true })
  await h.connect()
  for (const request of h.requests.filter(r => r.body.op === "shown" && !r.settled)) request.answer(200, "{}")
  await settle()
  h.connector.page({ page: "p1", focused: true, conversation: null, draft: false, problem: "A dialog covers Ultimate’s composer." })
  const inFlight = h.requests.filter(r => r.body.op === "shown" && !r.settled).at(-1)!
  h.connector.page({ page: "p1", focused: true, conversation: null, draft: false, problem: "Ultimate’s composer is not ready." })
  inFlight.answer(200, "{}")
  await waitFor("the queued composer report", () => h.events("shown").at(-1)?.problem === "Ultimate’s composer is not ready.")
  for (const request of h.requests.filter(r => r.body.op === "shown" && !r.settled)) request.answer(200, "{}")
  await settle()
  assert.deepEqual(h.events("shown").slice(-2).map(e => e.problem), ["A dialog covers Ultimate’s composer.", "Ultimate’s composer is not ready."])
})

test("typing follows the visible writable composer, including a side chat over its parent", async () => {
  const { typingConversation } = await import("../../Sources/KeyScribe/Resources/PageConnector/keyscribe.ts")
  assert.equal(typeof typingConversation, "function")
  assert.equal(typingConversation([{ id: 53, active: true }], false), 53)
  assert.equal(typingConversation([{ id: 70, active: true }], false), 70)
  assert.equal(typingConversation([{ id: 70, active: false }], false), 70)
  assert.equal(typingConversation([{ id: 53, active: false }, { id: 70, active: true }], false), 70)
  assert.equal(typingConversation([{ id: 53, active: false }, { id: 70, active: false }], false), null)
  assert.equal(typingConversation([{ id: 53, active: true }], true), null)
  assert.equal(typingConversation([], false), null)
})

test("an unlisted page reports what it shows rather than assigning its take to another conversation", async () => {
  const h = harness()
  await h.connect()
  h.connector.page({ page: "p1", focused: true, conversation: 999, draft: false })
  await waitFor("the unlisted conversation report", () => h.events("shown").at(-1)?.problem)
  assert.equal(h.events("shown").at(-1).on, false)
  assert.equal(h.events("shown").at(-1).problem, "The conversation Ultimate shows isn’t connected to KeyScribe yet. Try again in a moment, or say its name.")
  h.connector.page({ page: "p1", focused: true, conversation: null, draft: false, problem: "A dialog covers Ultimate’s composer." })
  await waitFor("the dialog report", () => h.events("shown").at(-1)?.problem === "A dialog covers Ultimate’s composer.")
  assert.equal(h.events("shown").at(-1).problem, "A dialog covers Ultimate’s composer.")
  assert.deepEqual(h.submitted, [])
})

test("a listed conversation with an unavailable composer never claims focus", async () => {
  const h = harness()
  await h.connect()
  h.connector.page({ page: "p1", focused: true, conversation: 53, draft: false, problem: "Ultimate’s composer is not ready." })
  await waitFor("the unavailable composer report", () => h.events("shown").at(-1)?.problem)
  assert.equal(h.events("shown").at(-1).on, false)
  assert.equal(h.events("shown").at(-1).problem, "Ultimate’s composer is not ready.")
})

test("a page showing a new conversation greets it before the deferred listing refresh", async () => {
  const h = harness()
  await h.connect()
  h.state.conversations.push({ id: 70, named: false, cwd: "/w", busy: false })
  h.connector.page({ page: "p1", focused: true, conversation: 70, draft: false })
  await h.connect()
  assert.ok(h.events("hello").some(e => e.session === session(70)))
  assert.equal(h.events("shown").at(-1).session, session(70))
  assert.equal(h.events("shown").at(-1).on, true)
})

for (const order of [["page", "listed", "hello"], ["listed", "page", "hello"], ["listed", "hello", "page"]]) {
  test(`a new page becomes reachable as soon as its hello settles: ${order.join(", ")}`, async () => {
    const h = harness()
    await h.connect()
    for (const event of order) {
      if (event === "page") h.connector.page({ page: "new", focused: true, conversation: 71, draft: false })
      else if (event === "listed") {
        h.state.conversations.push({ id: 71, named: false, cwd: "/w/app", busy: false })
        h.connector.changed()
      } else await h.connect()
      await settle()
    }
    await waitFor("the new page’s focus report", () => h.events("shown").at(-1)?.session === session(71))
    assert.equal(h.events("shown").at(-1).on, true)
    assert.equal(h.events("shown").at(-1).session, session(71))
  })
}

test("focus in a text box that is not a message box holds the take even beside one composer", async () => {
  const { typingTarget } = await import("../../Sources/KeyScribe/Resources/PageConnector/keyscribe.ts") as any
  assert.deepEqual(typingTarget([{ id: 53, active: false }], false, true), { kind: "none" })
  assert.deepEqual(typingTarget([{ id: 53, active: false }], false, false), { kind: "conversation", id: 53 })
})

test("a focused text box is one that takes typing", async () => {
  const { typesText } = await import("../../Sources/KeyScribe/Resources/PageConnector/keyscribe.ts") as any
  assert.equal(typesText({ tagName: "TEXTAREA" }), true)
  assert.equal(typesText({ tagName: "INPUT", type: "search" }), true)
  assert.equal(typesText({ tagName: "INPUT", type: "" }), true)
  assert.equal(typesText({ tagName: "IFRAME" }), false)
  assert.equal(typesText({ tagName: "DIV", role: "textbox" }), true)
  assert.equal(typesText({ tagName: "DIV", isContentEditable: true }), true)
  assert.equal(typesText({ tagName: "INPUT", type: "checkbox" }), false)
  assert.equal(typesText({ tagName: "TEXTAREA", readOnly: true }), false)
  assert.equal(typesText({ tagName: "BUTTON" }), false)
  assert.equal(typesText(null), false)
})

test("the page says what is in front when no message box can take a take", async () => {
  const { composerProblem } = await import("../../Sources/KeyScribe/Resources/PageConnector/keyscribe.ts") as any
  const base = { blocked: false, elsewhere: false, editors: 0, home: true }
  assert.match(composerProblem("Ultimate", { ...base, blocked: true }), /dialog/)
  assert.match(composerProblem("Ultimate", { ...base, elsewhere: true, editors: 1 }), /not a conversation’s message box\. Click in a message box, or say the conversation’s name/)
  assert.match(composerProblem("Ultimate", { ...base, elsewhere: true }), /not a conversation’s message box\. Open a conversation, or say its name/)
  assert.match(composerProblem("Ultimate", { ...base, editors: 2 }), /several message boxes/)
  assert.match(composerProblem("Ultimate", { ...base, home: false }), /has no message box\. Open a conversation, or say its name/)
  assert.match(composerProblem("Ultimate", base), /composer is not ready/)
})

test("Tab new side-chat mode targets a new side chat and never routes to @ultimate", async () => {
  const { typingTarget } = await import("../../Sources/KeyScribe/Resources/PageConnector/keyscribe.ts") as any
  assert.equal(typeof typingTarget, "function")
  assert.deepEqual(typingTarget([{ id: 53, active: true, sideMode: true }], false), { kind: "newSideChat", parent: 53 })
  assert.deepEqual(typingTarget([{ id: 53, active: false, sideMode: true }], false), { kind: "newSideChat", parent: 53 })
  assert.deepEqual(typingTarget([{ id: 53, active: true, sideMode: false }], false), { kind: "conversation", id: 53 })
  assert.deepEqual(typingTarget([{ id: 53, active: true, sideMode: true }], true), { kind: "none" })
})

test("a page in Tab new side-chat mode reports newConversation with its pageConversation and handles start", async () => {
  const h = harness()
  await h.connect()
  assert.ok(h.events("hello")[0].features.includes("start"))
  h.connector.page({ page: "p1", focused: true, conversation: null, newConversation: true, parent: 53, pageConversation: 53, draft: false } as any)
  await waitFor("the new side-chat report", () => h.events("shown").at(-1)?.newConversation)
  const shown = h.events("shown").at(-1)
  assert.equal(shown.on, false)
  assert.equal(shown.newConversation, true)
  assert.equal(shown.pageConversation, "53")
  const next = h.connector.nextCompose("p1")
  await h.command({ op: "start", id: "s1", expectedSession: session(53), text: "Reply only ready.", expiresAt: h.now + 10_000 })
  const ask = await next
  assert.deepEqual(ask, { id: "s1", kind: "start", conversation: 53, text: "Reply only ready." })
  await (h.connector as any).started("s1", "p1", { sent: true, withDraft: false })
  await h.waitForEvent("submitted")
  assert.deepEqual(h.submitted, [])
  assert.equal(h.events("submitted").at(-1).request, "s1")
})

test("a start command refuses cleanly when the page leaves side-chat mode or the open action declines", async () => {
  const h = harness()
  await h.connect()
  h.connector.page({ page: "p1", focused: true, conversation: 53, pageConversation: 53, draft: false } as any)
  await settle()
  await h.command({ op: "start", id: "s-gone", expectedSession: session(53), text: "nope", expiresAt: h.now + 10_000 })
  await h.waitForEvent("refused")
  assert.equal(h.events("refused").at(-1).request, "s-gone")
  assert.equal(h.events("refused").at(-1).reason, "gone")
  h.connector.page({ page: "p1", focused: true, conversation: null, newConversation: true, parent: 53, pageConversation: 53, draft: false } as any)
  await settle()
  const next = h.connector.nextCompose("p1")
  await h.command({ op: "start", id: "s-fail", expectedSession: session(53), text: "hi", expiresAt: h.now + 10_000 })
  await next
  await (h.connector as any).started("s-fail", "p1", { sent: false, reason: "failed", detail: "@ultimate has no finished turn to fork yet" })
  await h.waitForEvent("refused", 2)
  assert.equal(h.events("refused").at(-1).request, "s-fail")
  assert.equal(h.events("refused").at(-1).detail, "@ultimate has no finished turn to fork yet")
})

test("a side chat carries its parent pageConversation on shown and a new side chat turn carries its prompt digest on turnStarted", async () => {
  const { promptDigest } = await import("../../Sources/KeyScribe/Resources/PageConnector/keyscribe.ts")
  const h = harness()
  h.state.conversations.push({ id: 147, named: false, cwd: "/w/app", busy: false })
  h.connector.changed()
  await h.connect()
  h.connector.page({ page: "p1", focused: true, conversation: 147, pageConversation: 53, draft: false })
  await waitFor("the side chat focus report", () => h.events("shown").at(-1)?.session === session(147))
  const shown = h.events("shown").at(-1)
  assert.equal(shown.session, session(147))
  assert.equal(shown.on, true)
  assert.equal(shown.pageConversation, "53")
  h.connector.input(147, 9001, "pi.user", "Reply only tabside.")
  await h.waitForEvent("turnStarted")
  const started = h.events("turnStarted").at(-1)
  assert.equal(started.session, session(147))
  assert.equal(started.prompt, promptDigest("Reply only tabside."))
})

test("a brand-new conversation whose first input arrives before its hello settles still reports turnStarted with its prompt digest", async () => {
  const { promptDigest } = await import("../../Sources/KeyScribe/Resources/PageConnector/keyscribe.ts")
  const h = harness()
  await h.connect()
  h.state.conversations.push({ id: 238, named: false, cwd: "/w/app", busy: false })
  h.connector.input(238, 9100, "pi.user", "Reply with only tabside.")
  await h.connect()
  await waitFor("the new conversation’s turn start", () => h.events("turnStarted").some(e => e.session === session(238)))
  const started = h.events("turnStarted").find(e => e.session === session(238))
  assert.ok(started, "turnStarted must be emitted once hello settles")
  assert.equal(started.prompt, promptDigest("Reply with only tabside."))
})

test("an out-of-order page report never overwrites a newer dialog or side-chat state", async () => {
  const h = harness()
  await h.connect()
  h.connector.page({ page: "p1", seq: 2, focused: true, conversation: null, pageConversation: 53, draft: false, problem: "A dialog covers Ultimate’s composer." } as any)
  h.connector.page({ page: "p1", seq: 1, focused: true, conversation: 53, pageConversation: 53, draft: false } as any)
  await waitFor("the newer dialog report", () => h.events("shown").at(-1)?.problem)
  assert.equal(h.events("shown").at(-1).on, false)
  assert.equal(h.events("shown").at(-1).problem, "A dialog covers Ultimate’s composer.")
  h.connector.page({ page: "p1", seq: 4, focused: true, conversation: null, newConversation: true, parent: 53, pageConversation: 53, draft: false } as any)
  h.connector.page({ page: "p1", seq: 3, focused: true, conversation: 53, pageConversation: 53, draft: false } as any)
  await waitFor("the newer side-chat report", () => h.events("shown").at(-1)?.newConversation)
  assert.equal(h.events("shown").at(-1).on, false)
  assert.equal(h.events("shown").at(-1).newConversation, true)
  h.connector.page({ page: "p1", seq: 5, focused: true, conversation: 53, pageConversation: 53, draft: false } as any)
  await waitFor("the newer focused report", () => h.events("shown").at(-1)?.on === true)
  assert.equal(h.events("shown").at(-1).on, true)
  assert.equal(h.events("shown").at(-1).session, session(53))
})

test("input, title, and waiting arriving while hello is in flight are reported once hello settles", async () => {
  const h = harness()
  await h.connect()
  h.state.conversations.push({ id: 140, named: false, cwd: "/w/app", busy: false })
  h.connector.changed()
  await waitFor("the new conversation’s hello", () => pending(h, 140).length > 0)
  assert.equal(h.events("hello").filter(e => e.session === session(140)).length, 1)
  assert.equal(h.events("hello").find(e => e.session === session(140))?.prompts, 0)
  h.connector.input(140, 1001, "pi.user", "Reply only ready.")
  h.state.conversations.find(c => c.id === 140)!.title = "Side"
  h.state.conversations.find(c => c.id === 140)!.named = true
  h.connector.changed()
  h.connector.waiting(new Map([[140, { kind: "question", title: "Confirm" }]]))
  await h.connect()
  await waitFor("all three reports after hello", () => ["typed", "title", "waiting"].every(op => h.events(op).some(e => e.session === session(140))))
  const typed = h.events("typed").find(e => e.session === session(140))
  assert.equal(typed?.prompts, 1)
  const title = h.events("title").find(e => e.session === session(140))
  assert.equal(title?.text, "Side")
  const waiting = h.events("waiting").find(e => e.session === session(140))
  assert.equal(waiting?.waiting?.title, "Confirm")
  await h.command({ op: "submit", id: "r-sync", expectedSession: session(140), text: "hello", expectedPrompts: 1, expiresAt: h.now + 10_000 })
  await waitFor("the synchronized submission", () => h.submitted.length > 0)
  assert.equal(h.submitted.at(-1)?.id, 140)
})

test("a live page state change overrides a ghost page from before a reload", async () => {
  const h = harness()
  await h.connect()
  h.connector.page({ page: "new", seq: 1, focused: true, conversation: 53, pageConversation: 53, draft: false })
  h.connector.page({ page: "old", seq: 9, focused: true, conversation: 53, pageConversation: 53, draft: false })
  await waitFor("the first live focus report", () => h.events("shown").at(-1)?.on === true)
  h.connector.page({ page: "new", seq: 2, focused: true, conversation: null, pageConversation: 53, draft: false, problem: "A dialog covers Ultimate’s composer." })
  await waitFor("the live dialog report", () => h.events("shown").at(-1)?.problem)
  assert.equal(h.events("shown").at(-1).on, false)
  assert.equal(h.events("shown").at(-1).problem, "A dialog covers Ultimate’s composer.")
})

test("a page dialog reported before any member finishes hello is still sent once a member is reachable", async () => {
  const h = harness({ conversations: [] })
  await h.connect()
  h.connector.page({ page: "p1", seq: 1, focused: true, conversation: null, pageConversation: 53, draft: false, problem: "A dialog covers Ultimate’s composer." })
  await settle()
  h.state.conversations.push({ id: 53, title: "@ultimate", named: true, cwd: "/w/app", busy: false })
  h.connector.changed()
  await h.connect()
  await waitFor("the dialog report after hello", () => h.events("shown").at(-1)?.problem)
  assert.equal(h.events("shown").at(-1)?.on, false)
  assert.equal(h.events("shown").at(-1)?.problem, "A dialog covers Ultimate’s composer.")
})

test("an older report from a page is refused, so its request can never displace a newer one", async () => {
  const h = harness()
  await h.connect()
  assert.equal(h.connector.page({ page: "p1", seq: 2, focused: true, conversation: 61, draft: false }), true)
  assert.equal(h.connector.page({ page: "p1", seq: 1, focused: true, conversation: 53, draft: false }), false)
})

test("a page whose held request closes is forgotten once silent, without waiting out the hold", async () => {
  const h = harness()
  await h.connect()
  h.connector.page(front)
  const controller = new AbortController()
  let answered = false
  void h.connector.nextCompose("p1", { asking: false }, controller.signal).then(() => { answered = true })
  await h.advance(5_000)
  controller.abort()
  await waitFor("the aborted request to settle", () => answered)
  assert.equal(answered, true)
  await h.advance(14_000)
  assert.equal(h.events("shown").at(-1).on, true)
  await h.advance(2_000)
  assert.equal(h.events("shown").at(-1).on, false, "gone 15 s after its request closed, not after the 25 s hold")
})

test("a lost connection says which call failed and how", async () => {
  const cases: Array<[string, (h: ReturnType<typeof harness>) => Promise<void>, string]> = [
    ["hello refused another way", async (h) => {
      await h.waitForEvent("hello", 2)
      for (const r of h.requests.filter((r) => r.body.op === "hello" && !r.settled)) r.answer(400)
    }, "hello answered 400"],
    ["hello unanswered", async (h) => {
      await h.waitForEvent("hello", 2)
      for (const r of h.requests.filter((r) => r.body.op === "hello" && !r.settled)) r.answer(0)
    }, "hello got no answer"],
    ["hello refused by the host", async (h) => {
      await h.waitForEvent("hello", 2)
      for (const r of h.requests.filter((r) => r.body.op === "hello" && !r.settled)) r.fail("connect ECONNREFUSED")
    }, "hello failed: connect ECONNREFUSED"],
    ["hello past its deadline", async (h) => { await h.waitForEvent("hello", 2); await h.advance(2000) }, "hello failed: no answer in 2000 ms"],
    ["poll past its deadline", async (h) => { await h.connect(); await h.advance(310_000) }, "poll failed: no answer in 310000 ms"],
    ["poll answered an error", async (h) => { await h.connect(); h.poll()!.answer(500) }, "poll answered 500"],
    ["poll unanswered", async (h) => { await h.connect(); h.poll()!.answer(0) }, "poll got no answer"],
    ["poll refused by the host", async (h) => { await h.connect(); h.poll()!.fail("too large") }, "poll failed: too large"],
    ["poll unreadable", async (h) => { await h.connect(); h.poll()!.answer(200, "not json") }, "poll answer unreadable"],
  ]
  for (const [name, act, why] of cases) {
    const h = harness()
    await act(h)
    await waitFor("the lost connection log", () => h.logs.some((log) => log.startsWith("lost")))
    assert.deepEqual(h.logs.filter((log) => log.startsWith("lost")), [`lost the connection to the app (${why}); trying again later`], name)
  }
})

const hellos = (h: ReturnType<typeof harness>) => h.requests.filter((r) => r.body.op === "hello")
const pending = (h: ReturnType<typeof harness>, id: number) => hellos(h).filter((r) => !r.settled && r.body.session === session(id))
const polled = (h: ReturnType<typeof harness>) => (h.poll()?.body.members ?? []).map((m: { session: string }) => m.session).sort()
const connects = (h: ReturnType<typeof harness>) => h.logs.filter((log) => log === "connected to the app").length
const roster = (ids: number[]): Summary[] => ids.map((id) => ({ id, title: `c${id}`, named: false, cwd: `/h/wt/${id}`, busy: false }))
const threeConversations = roster([53, 61, 70])

test("one conversation's failed hello keeps the others connected, polling on the same request, and is retried on its own", async () => {
  const h = harness({ conversations: threeConversations })
  await h.waitForEvent("hello", 3)
  for (const r of hellos(h).filter((r) => !r.settled)) r.answer(r.body.session === session(61) ? 500 : 200, "{}")
  await waitFor("the healthy conversations to poll", () => h.poll())
  assert.deepEqual(h.logs.filter((log) => log.startsWith("lost")), [], "the connection is kept")
  assert.deepEqual(polled(h), [session(53), session(70)])
  const live = h.poll()
  for (const wait of [1_000, 10_000, 30_000, 60_000, 60_000]) {
    await h.advance(wait - 1)
    assert.equal(pending(h, 61).length, 0, `no hello before ${wait} ms`)
    await h.advance(1)
    await waitFor(`the hello at ${wait} ms`, () => pending(h, 61).length > 0)
    assert.equal(pending(h, 61).length, 1, `one hello at ${wait} ms`)
    pending(h, 61)[0].answer(500)
    await settle()
    assert.equal(h.poll(), live, "a failed retry leaves the healthy poll alone")
  }
  await h.advance(60_000)
  await waitFor("the final hello retry", () => pending(h, 61).length > 0)
  pending(h, 61)[0].answer(200, "{}")
  await waitFor("the recovered conversation to poll", () => polled(h).includes(session(61)))
  assert.deepEqual(polled(h), [session(53), session(61), session(70)])
  assert.equal(hellos(h).filter((r) => r.body.session !== session(61)).length, 2, "only the failed conversation said hello again")
})

test("a failing conversation keeps its retry whichever way an overlapping greeting for a new conversation ends", async () => {
  for (const order of ["fails first", "succeeds first"]) {
    const h = harness({ conversations: roster([53, 61]) })
    await h.waitForEvent("hello", 2)
    pending(h, 53)[0].answer(200, "{}")
    await settle()
    h.state.conversations = roster([53, 61, 80])
    h.connector.changed()
    await waitFor("the overlapping hello", () => pending(h, 80).length > 0)
    const answers = [() => pending(h, 61)[0].answer(500), () => pending(h, 80)[0].answer(200, "{}")]
    for (const answer of order === "fails first" ? answers : answers.reverse()) {
      answer()
      await settle()
    }
    assert.deepEqual(h.logs.filter((log) => log.startsWith("lost")), [], order)
    assert.deepEqual(polled(h), [session(53), session(80)], order)
    assert.equal(h.requests.filter((r) => r.path === "/poll").length, order === "fails first" ? 2 : 1,
      `the poll changes only when who is registered changes, never for 61's failure (${order})`)
    await h.advance(1_000)
    await waitFor("the overlapping retry hello", () => pending(h, 61).length > 0)
    assert.equal(pending(h, 61).length, 1, `61 is retried a second later (${order})`)
  }
})

test("a roster change during a conversation's backoff greets the newcomer without retrying the failing one early", async () => {
  const h = harness({ conversations: roster([53, 61]) })
  await h.waitForEvent("hello", 2)
  pending(h, 53)[0].answer(200, "{}")
  pending(h, 61)[0].answer(500)
  await settle()
  await h.advance(1_000)
  await waitFor("the first retry hello", () => pending(h, 61).length > 0)
  pending(h, 61)[0].answer(500)
  await settle()
  h.state.conversations = roster([53, 61, 80])
  h.connector.changed()
  await waitFor("the newcomer’s hello", () => pending(h, 80).length > 0)
  assert.equal(pending(h, 80).length, 1)
  assert.equal(pending(h, 61).length, 0, "61 waits out its 10 s")
})

test("a newcomer failing while the first conversations' hellos are still out does not drop the connection", async () => {
  const h = harness({ conversations: roster([53, 61]) })
  await h.waitForEvent("hello", 2)
  h.state.conversations = roster([53, 61, 80])
  h.connector.changed()
  await waitFor("the newcomer’s hello", () => pending(h, 80).length > 0)
  pending(h, 80)[0].answer(500)
  await settle()
  assert.deepEqual(h.logs.filter((log) => log.startsWith("lost")), [])
  pending(h, 53)[0].answer(200, "{}")
  pending(h, 61)[0].answer(200, "{}")
  await waitFor("the first conversations to poll", () => h.poll())
  assert.deepEqual(polled(h), [session(53), session(61)])
  await h.advance(1_000)
  await waitFor("the newcomer’s retry hello", () => pending(h, 80).length > 0)
  assert.equal(pending(h, 80).length, 1)
})

test("when no conversation's hello succeeds, the connection is dropped as before", async () => {
  const h = harness({ conversations: threeConversations })
  await h.waitForEvent("hello", 3)
  for (const r of hellos(h).filter((r) => !r.settled)) r.answer(500)
  await waitFor("the lost connection log", () => h.logs.some((log) => log.startsWith("lost")))
  assert.equal(h.logs.filter((log) => log.startsWith("lost")).length, 1)
})

test("a hello still out when the connection drops is ignored when it answers, and the new launch is greeted", async () => {
  const h = harness({ conversations: roster([53, 61]) })
  await h.connect()
  h.state.conversations = roster([53, 61, 80])
  h.connector.changed()
  await waitFor("the outstanding newcomer hello", () => pending(h, 80).length > 0)
  const stale = pending(h, 80)[0]
  h.poll()!.fail("connect ECONNREFUSED")
  await settle()
  h.files["/s/ready.json"] = JSON.stringify({ launch: "L2", protocol: 3 })
  await h.advance(1_000)
  await waitFor("hellos on the new launch", () => hellos(h).filter(r => !r.settled).length >= 3)
  stale.answer(200, "{}")
  await settle()
  assert.deepEqual(hellos(h).filter((r) => !r.settled).map((r) => r.body.session).sort(), [session(53), session(61), session(80)])
  assert.equal(h.poll(), undefined, "the stale answer registers nothing on the new launch")
  for (const r of hellos(h).filter((r) => !r.settled)) r.answer(200, "{}")
  await waitFor("all conversations to poll", () => polled(h).length >= 3)
  assert.deepEqual(polled(h), [session(53), session(61), session(80)])
})

test("a failure right after connecting retries within a second, once, then climbs the backoff while it keeps failing", async () => {
  const h = harness()
  await h.connect()
  for (const wait of [1_000, 10_000, 30_000, 60_000, 60_000]) {
    const before = connects(h)
    h.poll()!.fail("connect ECONNREFUSED")
    await settle()
    await h.advance(wait - 1)
    assert.equal(connects(h), before, `not before ${wait} ms`)
    await h.advance(1)
    await waitFor(`a connection retry at ${wait} ms`, () => connects(h) > before)
    assert.equal(connects(h), before + 1, `again at ${wait} ms`)
  }
})

test("a connection that stayed up earns its quick retry back and starts its backoff over", async () => {
  const h = harness()
  await h.connect()
  h.poll()!.fail("connect ECONNREFUSED")
  await settle()
  await h.advance(1_000)
  await h.advance(20_000)
  h.poll()!.fail("connect ECONNREFUSED")
  await settle()
  await h.advance(10_000)
  await waitFor("the third connection", () => connects(h) >= 3)
  assert.equal(connects(h), 3)
  h.poll()!.fail("connect ECONNREFUSED")
  await settle()
  await h.advance(1_000)
  await waitFor("the fourth connection", () => connects(h) >= 4)
  assert.equal(connects(h), 4, "quick again after a connection that lasted")
})

test("a connection that never got a hello through does not earn its quick retry back, however long the hellos took", async () => {
  const h = harness({ conversations: roster([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17]) })
  await h.waitForEvent("hello", 8)
  for (let wave = 0; wave < 3; wave++) {
    await h.advance(2_000)
  }
  assert.equal(h.logs.filter((log) => log.startsWith("lost")).length, 1)
  await h.advance(1_000)
  await waitFor("the first timed-out connection to retry", () => connects(h) >= 2)
  assert.equal(connects(h), 2, "the first failure retries within a second")
  for (let wave = 0; wave < 3; wave++) {
    await h.advance(2_000)
  }
  await h.advance(9_999)
  assert.equal(connects(h), 2, "the second waits for the backoff")
})

test("a host restart says hello again for every live conversation and polls for all of them", async () => {
  const h = harness({ conversations: threeConversations })
  await h.connect()
  h.poll()!.fail("connect ECONNREFUSED")
  await settle()
  h.files["/s/ready.json"] = JSON.stringify({ launch: "L2", protocol: 3 })
  const before = hellos(h).length
  await h.advance(1_000)
  await waitFor("all hellos for the new launch", () => hellos(h).length >= before + 3)
  assert.deepEqual(hellos(h).slice(before).map((r) => r.body.session).sort(), threeConversations.map((c) => session(c.id)).sort())
  for (const r of hellos(h).filter((r) => !r.settled)) r.answer(200, "{}")
  await waitFor("the renewed poll", () => h.poll())
  assert.deepEqual(polled(h), threeConversations.map((c) => session(c.id)).sort())
  const connected = connects(h)
  h.poll()!.fail("connect ECONNREFUSED")
  await settle()
  await h.advance(1_000)
  await waitFor("the new launch to retry", () => connects(h) > connected)
  assert.equal(connects(h), connected + 1, "the new launch gets its own quick retry")
})

test("a connector stopped for an extension rewrite leaves no retry behind, and its replacement greets and polls every live conversation", async () => {
  const old = harness({ conversations: threeConversations })
  await old.waitForEvent("hello", 3)
  for (const r of hellos(old).filter((r) => !r.settled)) r.answer(r.body.session === session(61) ? 500 : 200, "{}")
  await settle()
  old.connector.stop()
  const sent = old.requests.length
  await old.advance(120_000)
  assert.equal(old.requests.length, sent, "the stopped connector sends nothing more")
  assert.equal(old.timers.length, 0, "and keeps no timer")
  const fresh = harness({ conversations: threeConversations })
  await fresh.connect()
  assert.deepEqual(polled(fresh), threeConversations.map((c) => session(c.id)).sort())
})

test("a hello that a failed report asked for, still out when the connection drops, is said again on the same launch", async () => {
  let failWaiting = true
  const h = harness({ conversations: roster([53]), eventStatus: (op) => op === "waiting" && failWaiting ? 500 : 200 })
  await h.connect()
  h.connector.waiting(new Map([[53, { kind: "question", title: "Confirm" }]]))
  await waitFor("the hello after a failed report", () => pending(h, 53).length > 0)
  const rehello = pending(h, 53)
  assert.equal(rehello.length, 1, "the failed report asks for a hello")
  failWaiting = false
  h.poll()!.fail("connect ECONNREFUSED")
  await settle()
  rehello[0].answer(500)
  await settle()
  await h.advance(1_000)
  await waitFor("the owed hello after reconnecting", () => pending(h, 53).length > 0)
  assert.equal(pending(h, 53).length, 1, "the owed hello is said again after reconnecting")
  assert.equal(pending(h, 53)[0].body.waiting?.title, "Confirm")
})

test("a conversation queued behind a full greeting round is never greeted twice nor ahead of its retry", async () => {
  for (const outcome of [200, 500]) {
    const h = harness({ conversations: roster([1, 2, 3, 4, 5, 6, 7, 8, 9]) })
    await h.waitForEvent("hello", 8)
    assert.equal(pending(h, 9).length, 0, "the ninth waits behind the first eight")
    h.state.conversations = roster([1, 2, 3, 4, 5, 6, 7, 8, 9, 10])
    h.connector.changed()
    await waitFor("the ninth conversation’s hello", () => pending(h, 9).length > 0)
    assert.equal(pending(h, 9).length, 1, "another round greets the ninth")
    pending(h, 9)[0].answer(outcome, "{}")
    pending(h, 10)[0].answer(200, "{}")
    await settle()
    pending(h, 1)[0].answer(200, "{}")
    await settle()
    assert.equal(hellos(h).filter((r) => r.body.session === session(9)).length, 1, `one hello for the ninth after ${outcome}`)
  }
})

test("a roster change that adds and removes at once drops the removed conversation from the poll even if the newcomer's hello fails", async () => {
  const h = harness({ conversations: roster([53, 61]) })
  await h.connect()
  assert.deepEqual(polled(h), [session(53), session(61)])
  h.state.conversations = roster([53, 80])
  h.connector.changed()
  await waitFor("the newcomer’s hello", () => pending(h, 80).length > 0)
  pending(h, 80)[0].answer(500)
  await waitFor("the poll without the removed conversation", () => h.poll() && !polled(h).includes(session(61)))
  assert.deepEqual(polled(h), [session(53)])
})

test("a round where some conversations cannot say hello logs it once, and a dropped connection logs only that", async () => {
  const kept = harness({ conversations: threeConversations })
  await kept.waitForEvent("hello", 3)
  for (const r of hellos(kept).filter((r) => !r.settled)) r.answer(r.body.session === session(53) ? 200 : 500, "{}")
  await waitFor("the partial hello failure log", () => kept.logs.some((log) => log.startsWith("a conversation could not say hello")))
  assert.equal(kept.logs.filter((log) => log.startsWith("a conversation could not say hello")).length, 1)
  const dropped = harness({ conversations: threeConversations })
  await dropped.waitForEvent("hello", 3)
  for (const r of hellos(dropped).filter((r) => !r.settled)) r.answer(500)
  await waitFor("the lost connection log", () => dropped.logs.some((log) => log.startsWith("lost")))
  assert.equal(dropped.logs.filter((log) => log.startsWith("a conversation could not say hello")).length, 0)
})

test("a read that ends unfocused gives the view of the page showing the front window's conversation, not the newest report", async () => {
  const h = harness()
  await h.connect()
  const front = { hasFocus: false, visibility: "visible", active: "textarea", role: "textbox" }
  const behind = { hasFocus: false, visibility: "visible", active: "button" }
  h.connector.page({ page: "p1", seq: 1, focused: false, conversation: null, draft: false, pageConversation: 61, reads: true, view: front })
  await h.advance(1000)
  h.connector.page({ page: "p2", seq: 1, focused: false, conversation: null, draft: false, pageConversation: 62, reads: true, view: behind })
  await settle()
  const named = h.connector.readFront(readWithin(15_000), undefined, "61")
  await h.advance(15_001)
  assert.deepEqual(await named, { unfocused: true, view: front })
})

test("a read is held only for an unfocused page showing the front window's conversation, never another window's", async () => {
  const h = harness()
  await h.connect()
  const behind = { hasFocus: false, visibility: "visible", active: "button" }
  h.connector.page({ page: "p2", seq: 1, focused: false, conversation: null, draft: false, pageConversation: 62, reads: true, view: behind })
  await settle()
  assert.equal(await h.connector.readFront(readWithin(15_000), undefined, "63"), "declined", "the front window's page is not reporting")
  assert.equal(await h.connector.readFront(readWithin(15_000), undefined, ""), "declined", "the front window shows no conversation")
  assert.equal(await h.connector.readFront(readWithin(15_000)), "declined", "an older app names no window")
  const front = { hasFocus: false, visibility: "visible", active: "textarea" }
  h.connector.page({ page: "p1", seq: 1, focused: false, conversation: null, draft: false, reads: true, view: front })
  await settle()
  const home = h.connector.readFront(readWithin(15_000), undefined, "")
  await h.advance(15_001)
  assert.deepEqual(await home, { unfocused: true, view: front })
})

test("two unfocused pages showing one conversation are told as one, with the newest view", async () => {
  const h = harness()
  await h.connect()
  const older = { hasFocus: false, visibility: "visible", active: "button" }
  const newer = { hasFocus: false, visibility: "visible", active: "textarea" }
  h.connector.page({ page: "p1", seq: 1, focused: false, conversation: null, draft: false, pageConversation: 61, reads: true, view: older })
  await h.advance(1000)
  h.connector.page({ page: "p2", seq: 1, focused: false, conversation: null, draft: false, pageConversation: 61, reads: true, view: newer })
  await waitFor("the latest unfocused view", () => h.events("shown").at(-1)?.away?.[0]?.view.active === newer.active)
  assert.deepEqual(h.events("shown").at(-1).away, [{ pageConversation: "61", view: newer }])
})

test("a page whose document has focus is not called unfocused, even when it reports itself unfocused", async () => {
  const h = harness()
  await h.connect()
  h.connector.page({ page: "p1", seq: 1, focused: false, conversation: null, draft: false, reads: true,
    view: { hasFocus: true, visibility: "visible", active: "textarea" } })
  await settle()
  assert.equal(h.events("shown").at(-1)?.away, undefined)
  assert.equal(await h.connector.readFront(readWithin(15_000), undefined, ""), "declined")
})

test("a read answers the box with typing focus beside the page's own conversation, with the page's seq and choices", async () => {
  const conversations = [93, 77, 64, 26].map(id => ({ id, title: `Box ${id}`, named: true, cwd: `/w/${id}`, busy: false })) as Summary[]
  const h = harness({ conversations })
  await h.connect()
  const view = { hasFocus: true, visibility: "visible", active: "textarea" }
  h.connector.page({ page: "uq9atpnacw", seq: 95, focused: true, conversation: 77, pageConversation: 93, draft: false, reads: true, view, shown: [93, 77, 64, 26] })
  const held = h.connector.nextCompose("uq9atpnacw", { asking: false })
  await settle()
  const reading = h.connector.readFront(readWithin(15000), undefined, "93")
  const ask = await held
  assert.equal(ask?.kind, "read")
  h.connector.page({ page: "uq9atpnacw", seq: 96, focused: true, conversation: 77, pageConversation: 93, draft: false, read: ask!.id, reads: true, view })
  const answer = await reading as { conversation?: number; pageConversation?: string; seq?: number } | null
  assert.equal(answer?.conversation, 77)
  assert.equal(answer?.pageConversation, "93")
  assert.equal(answer?.seq, 96)
})

test("an older page report arriving after a newer one is ignored, and the read answers the newer box", async () => {
  const conversations = [93, 77, 64, 26].map(id => ({ id, title: `Box ${id}`, named: true, cwd: `/w/${id}`, busy: false })) as Summary[]
  const h = harness({ conversations })
  await h.connect()
  const view = { hasFocus: true, visibility: "visible", active: "textarea" }
  h.connector.page({ page: "uq9atpnacw", seq: 138, focused: true, conversation: 77, pageConversation: 77, draft: false, reads: true, view, shown: [93, 77, 64, 26] })
  await waitFor("the newer focused box report", () => h.events("shown").at(-1)?.session === session(77))
  assert.equal(h.connector.page({
    page: "uq9atpnacw", seq: 137, focused: true, conversation: null, pageConversation: 77, draft: false, reads: true, view, shown: [93, 77, 64, 26],
    problem: "Ultimate shows several message boxes. Click in the one to use.", choices: [93, 64, 26],
  }), false)
  await settle()
  assert.equal(h.events("shown").at(-1).session, session(77))
  assert.equal(h.events("shown").at(-1).problem, undefined)
  const held = h.connector.nextCompose("uq9atpnacw", { asking: false })
  await settle()
  const reading = h.connector.readFront(readWithin(15000), undefined, "77")
  const ask = await held
  h.connector.page({ page: "uq9atpnacw", seq: 139, focused: true, conversation: 77, pageConversation: 77, draft: false, read: ask!.id, reads: true, view })
  const answer = await reading as { conversation?: number; pageConversation?: string; problem?: string } | null
  assert.equal(answer?.conversation, 77)
  assert.equal(answer?.pageConversation, "77")
  assert.equal(answer?.problem, undefined)
})

test("a read answered by a page with several boxes and none chosen carries the page's seq and its choices", async () => {
  const conversations = [93, 77, 64, 26].map(id => ({ id, title: `Box ${id}`, named: true, cwd: `/w/${id}`, busy: false })) as Summary[]
  const h = harness({ conversations })
  await h.connect()
  const view = { hasFocus: true, visibility: "visible", active: "body" }
  const several = { focused: true, conversation: null, pageConversation: 93, draft: false, reads: true, view,
    problem: "Ultimate shows several message boxes. Click in the one to use.", choices: [93, 64, 0, 26] }
  h.connector.page({ page: "uq9atpnacw", seq: 5, ...several })
  const held = h.connector.nextCompose("uq9atpnacw", { asking: false })
  await settle()
  const reading = h.connector.readFront(readWithin(15000), undefined, "93")
  const ask = await held
  h.connector.page({ page: "uq9atpnacw", seq: 6, read: ask!.id, ...several })
  const answer = await reading as { conversation?: number | null; seq?: number; choices?: number[]; problem?: string } | null
  assert.equal(answer?.conversation, null)
  assert.equal(answer?.seq, 6)
  assert.deepEqual(answer?.choices, [93, 64, 26])
  assert.match(answer?.problem ?? "", /several message boxes/)
})
