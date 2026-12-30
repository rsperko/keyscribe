import assert from "node:assert/strict"
import { registerHooks } from "node:module"
import { test } from "node:test"
import { setImmediate as settle } from "node:timers/promises"
import { connectionContract } from "../AgentConformance/lib/connection-contract.ts"
import { eventOrders } from "../AgentConformance/lib/event-orders.ts"
import { fakeApp } from "../AgentConformance/lib/fake-app.ts"
import { focusConnectionContract } from "../AgentConformance/lib/focus-contract.ts"
import { promptDigest, Unanswered } from "../../Sources/KeyScribe/Resources/PageConnector/keyscribe.ts"

const stub = `
const any = new Proxy(function () {}, { get: (_t, key) => (key === "name" ? "keyscribe.dictation" : key === "definition" ? { kind: "pi.live" } : any), apply: () => any })
export const defineFacet = (facet) => facet
export const plugin = () => any
export const inputAuthor = (entry) => entry.data?.author
export const saidParts = (content) => content.slice(1)
export const LiveDoc = { definition: { kind: "pi.live" } }
export const { ${["allow", "arr", "BACKGROUND_CONTEXT", "bool", "constant", "num", "isChordError", "invalid", "admitOwner", "contribute", "conversationId", "deny", "lit", "method", "nul", "obj", "opt",
  "PI_WORKSPACE", "reportError", "RequestInbox", "SelectionList", "Server", "SessionId", "str", "union", "unknown", "untilAborted", "withTicks", "Workspace",
  "Http", "OneThing", "People", "ThisDevice", "serveSelections", "ServerRuntime", "AgentConversation", "SessionWorkspace", "WorkerRuntime", "SessionHarness", "SessionSettings"].join(", ")} } = any
`
const hooks = registerHooks({
  resolve: (specifier, context, next) => (specifier.startsWith("@earendil-works/") ? { url: "roam-stub:" + specifier, shortCircuit: true } : next(specifier, context)),
  load: (url, context, next) => (url.startsWith("roam-stub:") ? { format: "module", shortCircuit: true, source: stub } : next(url, context)),
})
const { begin, openPages, partsOf, readInTime, reportFrom, senderOf, waitingOf } = await import("../../Sources/KeyScribe/Resources/RoamPlugin/server.ts")
const { commitEvents } = await import("../../Sources/KeyScribe/Resources/RoamPlugin/worker.ts")
hooks.deregister()

const garden = "01a2c70f-2859-7417-a1aa-1811ddc22973"
const kitchen = "01a2c70f-3820-7417-a1aa-18e6cf277ee9"
const home = "/data/pi"

function harness(options: { listening?: boolean; listed?: boolean } = {}) {
  const app = fakeApp({ watches: true, config: { protocol: 3 } })
  const sent: { session: string; main: string; text: string; images: string[]; request: string }[] = []
  let hold: Promise<void> | undefined
  let port = options.listening === false ? undefined : 8123
  const serving = begin({ home, port: () => port, send: async (session: string, main: string, text: string, images: readonly { path: string }[], request: string, stillWanted: () => boolean) => {
    await hold
    if (!stillWanted()) return false
    sent.push({ session, main, text, images: images.map(({ path }) => path), request })
    return true
  } }, { ...app.config, setup: "/config" }, { ...app.host, random: () => "rnd", log: () => {} })
  const list = () => {
    serving.chats.set(garden, { name: "Garden plan", place: "Home", touchedAt: 1, main: "1" })
    serving.chats.set(kitchen, { name: "Kitchen list", place: "", touchedAt: 1, main: "1" })
    serving.changed()
  }
  if (options.listed !== false) list()
  const events = (op: string) => app.requests.filter((r) => r.path === "/event" && r.body.op === op).map((r) => r.body)
  const drain = async (hello = '{"acks":true}') => {
    for (let round = 0; round < 6; round++) {
      await settle()
      for (const r of app.requests.filter((r) => r.path === "/event" && !r.settled)) r.answer(200, r.body.op === "hello" ? hello : "{}")
    }
  }
  const connect = async () => {
    app.files["/tmp/ks-ready.json"] = JSON.stringify({ launch: "L1", protocol: 3 })
    app.watching[0]?.fn()
    await drain()
  }
  const deliver = async (commands: object[]) => {
    const poll = app.requests.filter((r) => r.path === "/poll" && !r.settled).at(-1)
    assert.ok(poll, "the plugin is polling")
    poll.answer(200, JSON.stringify(commands))
    await settle()
  }
  return { app, serving, sent, events, drain, connect, deliver, list, listen: () => { port = 8123 }, loseAnswer: () => {
    let lose = () => {}
    hold = new Promise<void>((_resolve, reject) => { lose = () => reject(new Unanswered("link closed")) })
    return () => { lose(); hold = undefined }
  }, holdSend: () => {
    let release = () => {}
    hold = new Promise<void>((resolve) => { release = resolve })
    return () => { hold = undefined; release() }
  } }
}

connectionContract("Pi Roam", () => {
  const h = harness()
  let entry = 10
  const turn = async (...events: object[]) => { h.serving.turn(garden, events); await settle() }
  return {
    session: `${garden}@${home}`, token: "secret", installation: "I1", requests: h.app.requests, start: async () => { await settle() },
    stop: h.serving.close, now: h.app.host.now, advance: h.app.advance,
    relaunch: async (launch) => {
      h.app.files["/tmp/ks-ready.json"] = JSON.stringify({ launch, protocol: 3 })
      h.app.watching[0]?.fn()
      await settle()
    },
    deliver: h.deliver,
    deliveries: () => h.sent.length,
    holdSubmission: async () => {
      const release = h.holdSend()
      return async () => { release(); await settle() }
    },
    acceptDictation: () => {
      const { text, request } = h.sent.at(-1)!
      const at = String(++entry)
      return turn({ kind: "placed", request: `sessions:person:${request}`, entry: at }, { kind: "input", entry: at, author: "person", text }, { kind: "busy", busy: true })
    },
    beginTurn: () => turn({ kind: "busy", busy: true }),
    openPrompt: async (title) => { h.serving.questions(new Map([[garden, { at: h.app.host.now() + 1, waiting: { kind: "input", title } }]])); await settle() },
    finishTurn: (reply) => turn({ kind: "reply", text: reply, stop: "stop" }, { kind: "busy", busy: false }),
  }
}, ["deadline", "lostEvent", "duplicate", "wrongSession", "receipt"])

focusConnectionContract("Pi Roam", async () => {
  const h = harness()
  await settle()
  return {
    focus: async (focused) => { h.serving.connector.page(reportFrom("p1", { focused, conversation: garden, key: "1" }, h.serving.mainOf)); await settle() },
    connect: h.connect, drain: h.drain, reports: () => h.events("shown"), stop: h.serving.close,
  }
})

test("a hello names the conversation by its sidebar name, this Pi and its port", async () => {
  const h = harness()
  await h.connect()
  const hello = h.events("hello").find((body) => body.session === `${garden}@${home}`)
  assert.equal(hello.agent, "pi-roam")
  assert.equal(hello.title, "Garden plan")
  assert.equal(hello.port, 8123)
  h.serving.close()
})

test("a Pi that does not listen yet says hello once it does, with its port", async () => {
  const h = harness({ listening: false })
  await h.connect()
  assert.equal(h.events("hello").length, 0)
  h.listen()
  await h.app.advance(200)
  await h.drain()
  assert.deepEqual(h.events("hello").map((body) => body.port), [8123, 8123])
  h.serving.close()
})

const question = (h: ReturnType<typeof harness>, title: string, at = h.app.host.now() + 1) => new Map([[garden, { at, waiting: { kind: "input" as const, title } }]])

for (const order of eventOrders([["question"], ["listed"], ["connected"]])) {
  test(`an open question holds dictation when things are read as ${order.join(" → ")}`, async () => {
    const h = harness({ listed: false })
    h.serving.turn(garden, [{ kind: "busy", busy: true }])
    for (const step of order) {
      if (step === "question") h.serving.questions(question(h, "Which color?"))
      else if (step === "listed") h.list()
      else await h.connect()
      await h.drain()
    }
    const told = [...h.events("hello"), ...h.events("waiting")].filter((body) => body.session === `${garden}@${home}`)
    assert.equal(told.at(-1).waiting?.title, "Which color?")
    h.serving.close()
  })
}

for (const [when, order] of [["before", ["input", "lost"]], ["after", ["lost", "input"]]] as const) {
  test(`an answer lost ${when} the message was placed is not reported as not sent, and its reply is still matched`, async () => {
    const h = harness()
    await h.connect()
    const lose = h.loseAnswer()
    await h.deliver([{ op: "submit", id: "d1", expectedSession: `${garden}@${home}`, expiresAt: h.app.host.now() + 8000, text: "run the tests" }])
    for (const step of order) {
      if (step === "lost") lose()
      else h.serving.turn(garden, [{ kind: "placed", request: "sessions:person:d1", entry: "7" }, { kind: "input", entry: "7", author: "person", text: "run the tests" }, { kind: "busy", busy: true }])
      await h.drain()
    }
    h.serving.turn(garden, [{ kind: "reply", text: "All green.", stop: "stop" }, { kind: "busy", busy: false }])
    await h.drain()
    assert.deepEqual(h.events("refused"), [])
    assert.deepEqual(h.events("submitted").map((body) => body.request), ["d1"])
    assert.deepEqual(h.events("turnComplete").map((body) => [body.answer, body.prompt]), [["All green.", digest]])
    h.serving.close()
  })
}

for (const [when, order] of [["before", ["input", "lost"]], ["after", ["lost", "input"]]] as const) {
  test(`an answer lost ${when} words joined a running turn still says they arrived, once`, async () => {
    const h = harness()
    await h.connect()
    h.serving.turn(garden, [{ kind: "input", entry: "3", author: "person", text: "typed" }, { kind: "busy", busy: true }])
    await h.drain()
    const lose = h.loseAnswer()
    await h.deliver([{ op: "submit", id: "d1", expectedSession: `${garden}@${home}`, expiresAt: h.app.host.now() + 8000, text: "run the tests" }])
    for (const step of order) {
      if (step === "lost") lose()
      else h.serving.turn(garden, [{ kind: "placed", request: "sessions:person:d1", entry: "7" }, { kind: "input", entry: "7", author: "person", text: "run the tests" }])
      await h.drain()
    }
    assert.deepEqual(h.events("refused"), [])
    assert.deepEqual(h.events("submitted").map((body) => [body.request, body.turn]), [["d1", ""]])
    assert.deepEqual(h.events("absorbed").map((body) => body.request), ["d1"])
    h.serving.close()
  })
}

test("a question waits only while the turn that asked it runs, and is the reply when that turn says nothing else", async () => {
  const h = harness()
  await h.connect()
  const said = () => h.app.requests.map((r) => r.body).filter((body) => body.op === "waiting" || body.op === "turnComplete").map((body) => body.answer ?? body.waiting?.title ?? "none")
  h.serving.questions(question(h, "An old card?"))
  await h.app.advance(1000)
  h.serving.turn(garden, [{ kind: "input", entry: "3", author: "person", text: "ask me" }, { kind: "busy", busy: true }])
  await h.drain()
  assert.deepEqual(said(), [])
  h.serving.questions(question(h, "Which color?"))
  h.serving.turn(garden, [{ kind: "busy", busy: true }, { kind: "reply", text: "I have a question.", stop: "toolUse" }, { kind: "busy", busy: false }])
  await h.drain()
  assert.deepEqual(said(), ["Which color?", "Which color?", "none"])
  await h.app.advance(1000)
  h.serving.turn(garden, [{ kind: "input", entry: "5", author: "person", text: "go on" }, { kind: "busy", busy: true }, { kind: "reply", text: "Done.", stop: "stop" }, { kind: "busy", busy: false }])
  await h.drain()
  assert.deepEqual(said().slice(3), ["Done."])
  h.serving.close()
})

for (const restarted of [false, true]) {
  test(`turned on again after ${restarted ? "a restart" : "a question that changed"} while it was off, a conversation tells the question open now`, async () => {
    const h = harness()
    h.serving.turn(garden, [{ kind: "busy", busy: true }])
    h.serving.questions(question(h, "Which color?"))
    if (!restarted) await h.connect()
    else {
      h.app.files["/tmp/ks-ready.json"] = JSON.stringify({ launch: "L1", protocol: 3 })
      h.app.watching[0]?.fn()
      await h.drain('{"acks":true,"quiet":true}')
    }
    if (!restarted) {
      await h.deliver([{ op: "quiet", id: "c1", expectedSession: `${garden}@${home}` }])
      h.serving.questions(question(h, "Which size?"))
      await h.drain()
    }
    const before = h.events("hello").length
    await h.deliver([{ op: "admit", id: "c2", expectedSession: `${garden}@${home}` }])
    await h.drain()
    assert.deepEqual(h.events("hello").slice(before).map((body) => body.waiting?.title), [restarted ? "Which color?" : "Which size?"])
    h.serving.close()
  })
}

const digest = promptDigest("run the tests")
for (const order of eventOrders([["accepted"], ["input", "reply", "idle"]])) {
  test(`a dictation is matched to its own message and reply when they arrive as ${order.join(" → ")}`, async () => {
    const h = harness()
    await h.connect()
    const release = h.holdSend()
    await h.deliver([{ op: "submit", id: "d1", expectedSession: `${garden}@${home}`, expiresAt: h.app.host.now() + 8000, text: "run the tests" }])
    const happens: Record<string, () => void> = {
      accepted: release,
      input: () => h.serving.turn(garden, [{ kind: "placed", request: "sessions:person:d1", entry: "7" },
        { kind: "input", entry: "7", author: "person", text: "run the tests" }, { kind: "busy", busy: true }]),
      reply: () => h.serving.turn(garden, [{ kind: "reply", text: "All green.", stop: "stop" }]),
      idle: () => h.serving.turn(garden, [{ kind: "busy", busy: false }]),
    }
    for (const step of order) { happens[step](); await h.drain() }
    assert.deepEqual(h.events("submitted").map((body) => body.request), ["d1"])
    const done = h.events("turnComplete")
    assert.deepEqual(done.map((body) => [body.answer, body.prompt]), [["All green.", digest]])
    assert.deepEqual(h.events("typed"), [], "a dictation is not counted as typed")
    h.serving.close()
  })
}

test("a dictation during a turn joins it, and the last answer closes it", async () => {
  const h = harness()
  await h.connect()
  h.serving.turn(garden, [{ kind: "input", entry: "3", author: "person", text: "build it" }, { kind: "busy", busy: true }])
  await h.drain()
  await h.deliver([{ op: "submit", id: "d2", expectedSession: `${garden}@${home}`, expiresAt: h.app.host.now() + 8000, text: "run the tests" }])
  await h.drain()
  assert.deepEqual(h.sent.map(({ session, main, text }) => [session, main, text]), [[garden, "1", "run the tests"]])
  h.serving.turn(garden, [{ kind: "reply", text: "", stop: "toolUse" }, { kind: "placed", request: "sessions:person:d2", entry: "5" },
    { kind: "input", entry: "5", author: "person", text: "run the tests" }, { kind: "reply", text: "Both done.", stop: "stop" }, { kind: "busy", busy: false }])
  await h.drain()
  assert.equal(h.events("absorbed")[0].request, "d2")
  assert.deepEqual(h.events("turnComplete").map((body) => [body.answer, body.prompt]), [["Both done.", digest]])
  h.serving.close()
})

test("a worker that goes away in the middle ends its turn as aborted, and an idle one changes nothing", async () => {
  const h = harness()
  await h.connect()
  h.serving.gone(kitchen)
  h.serving.turn(garden, [{ kind: "input", entry: "3", author: "person", text: "build it" }, { kind: "busy", busy: true }])
  h.serving.gone(garden)
  await h.drain()
  assert.deepEqual(h.events("turnComplete").map((body) => [body.session, body.reason]), [[`${garden}@${home}`, "aborted"]])
  h.serving.close()
})

test("only a person's input counts as typed", () => {
  assert.equal(senderOf("person"), undefined)
  for (const kind of ["agent", "subagent", "conversation"]) assert.equal(senderOf(kind), "agent")
  for (const kind of ["plugin", "none"]) assert.equal(senderOf(kind), null)
})

test("a page report keeps only whole ids and names a subagent's box as such", () => {
  const main = () => "1"
  const report = reportFrom("p", { focused: true, conversation: garden, key: "1", pageConversation: garden, shown: [garden, 3, ""], problem: "x".repeat(400),
    view: { hasFocus: true, visibility: "visible", active: "DIV<script>" } }, main)
  assert.equal(report.conversation, garden)
  assert.deepEqual(report.shown, [garden, 3])
  assert.equal(report.problem?.length, 300)
  assert.deepEqual(report.view, { hasFocus: true, visibility: "visible", active: "divscript" })
  const inner = reportFrom("p", { focused: true, conversation: garden, key: "4" }, main)
  assert.equal(inner.conversation, null)
  assert.match(inner.problem ?? "", /subagent’s/)
  assert.deepEqual(reportFrom("p", "nonsense").conversation, null)
})

test("a question is described by its words and options, whichever card asked it", () => {
  assert.deepEqual(waitingOf({ description: "Which color?", input: { question: "Which color?", choices: ["red", "blue"] } }),
    { kind: "select", title: "Which color?", detail: "red, blue" })
  assert.deepEqual(waitingOf({ description: "Which color?", input: { text: "Paint.", questions: [{ options: [{ label: "red" }] }] } }),
    { kind: "select", title: "Which color?", detail: "red" })
  assert.deepEqual(waitingOf({ description: "Which color?", input: { question: "Which color?" } }), { kind: "input", title: "Which color?" })
})

test("any other card a conversation waits on is an approval, with why it is asked", () => {
  assert.deepEqual(waitingOf({ description: "Run: rm -r build", input: { command: "rm -r build" }, why: "The rules ask about this command." }),
    { kind: "confirm", title: "Run: rm -r build", detail: "The rules ask about this command." })
  assert.deepEqual(waitingOf({ description: "", input: null, why: "" }), { kind: "confirm" })
})

test("an approval left open by a turn that says nothing else is its reply, without calling its reason a choice", async () => {
  const h = harness()
  await h.connect()
  h.serving.turn(garden, [{ kind: "input", entry: "3", author: "person", text: "go" }, { kind: "busy", busy: true }])
  h.serving.questions(new Map([[garden, { at: h.app.host.now() + 1, waiting: { kind: "confirm", title: "Admin for an agent", detail: "To set up the project." } }]]))
  h.serving.turn(garden, [{ kind: "busy", busy: false }])
  await h.drain()
  assert.deepEqual(h.events("turnComplete").map((body) => body.answer), ["Admin for an agent. To set up the project."])
  h.serving.close()
})

test("a picture goes along as a file of this Mac the message mentions", async () => {
  const h = harness()
  await h.connect()
  h.app.images["/clips/a.png"] = "cG5n"
  await h.deliver([{ op: "submit", id: "d1", expectedSession: `${garden}@${home}`, expiresAt: h.app.host.now() + 8000, text: "look at /clips/a.png", images: ["/clips/a.png", "/clips/gone.png", "/clips/a.txt"] }])
  await h.drain()
  assert.deepEqual(h.sent.map(({ text, images }) => [text, images]), [["look at /clips/a.png", ["/clips/a.png"]]])
  assert.ok(h.events("hello")[0].features.includes("images"))
  assert.deepEqual(partsOf("look", [{ path: "/clips/a.png", data: "", mimeType: "image/png" }], "mac"),
    ["look", " ", { kind: "mention", type: "pi.files.file", subject: { machine: "mac", path: "/clips/a.png" }, label: "a.png" }])
  assert.deepEqual(partsOf("look", [], ""), ["look"])
  h.serving.close()
})

const opened = () => {
  const { host, advance } = fakeApp({ watches: true, config: { protocol: 3 } })
  let id = 0
  const pages = openPages({ after: host.after, random: () => String(++id) })
  const went: string[] = []
  const add = (page: string, focusedAt?: number, answers = true) => {
    pages.add(page, (to) => { went.push(`${page} ${to.session}`); if (answers) pages.went(to.id) })
    if (focusedAt !== undefined) pages.seen(page, { focusedAt })
  }
  return { pages, went, add, advance }
}

test("a conversation opens in the page used last, never in one nobody has used", async () => {
  const { pages, went, add } = opened()
  add("automated", 0)
  assert.equal(await pages.show(garden), false)
  add("older", 100)
  add("newer", 200)
  assert.equal(await pages.show(garden), true)
  pages.remove("newer")
  assert.equal(await pages.show(kitchen), true)
  pages.seen("older", { focusedAt: "x" })
  assert.deepEqual(went, [`newer ${garden}`, `older ${kitchen}`])
})

test("a page that does not answer does not count as showing the conversation", async () => {
  const { pages, add, advance } = opened()
  add("asleep", 100, false)
  const shown = pages.show(garden)
  await advance(1500)
  assert.equal(await shown, false)
})

test("a commit tells only the main conversation's news, in the order they happened", () => {
  const entry = (id: number, conversationId: number, message: object, data?: object) => ({ type: "entry", value: { id, conversationId, model: [message], data } })
  const publication = { seq: 1, changes: [
    { type: "document", kind: "change", record: { kind: "pi.live" }, conversationId: 1, value: { run: {} } },
    { type: "document", kind: "change", record: { kind: "pi.live" }, conversationId: 2, value: {} },
    { type: "document", kind: "change", record: { kind: "other" }, conversationId: 1, value: {} },
    entry(9, 1, { role: "user", content: [{ type: "text", text: "from Ana" }, { type: "text", text: "hello" }] }, { author: { kind: "person" } }),
    entry(10, 2, { role: "assistant", content: [{ type: "text", text: "a subagent" }], stopReason: "stop" }),
    entry(11, 1, { role: "assistant", content: [{ type: "text", text: "a step" }], stopReason: "toolUse" }),
    entry(12, 1, { role: "toolResult", content: [] }),
    entry(13, 1, { role: "user", content: [{ type: "text", text: "a compaction's summary" }] }),
    { type: "submission", value: { status: "placed", requestId: "sessions:p:r", entry: 9 } },
    { type: "submission", value: { status: "queued", requestId: "sessions:p:q" } },
  ] }
  assert.deepEqual(commitEvents(publication as any, 1, undefined, 500), { run: { first: undefined, since: 500 }, events: [
    { kind: "placed", request: "sessions:p:r", entry: "9" },
    { kind: "input", entry: "9", author: "person", text: "hello" },
    { kind: "reply", stop: "toolUse", text: "" },
    { kind: "busy", busy: true, since: 500 },
  ] })
})

const live = (run?: object) => ({ type: "document", kind: "change", record: { kind: "pi.live" }, conversationId: 1, value: run ? { run } : {} })
const said = (id: number, role: string) => ({ type: "entry", value: { id, conversationId: 1, model: [{ role, content: role === "user" ? `e${id}` : [{ type: "text", text: `e${id}` }], stopReason: "stop" }], data: role === "user" ? { author: { kind: "person" } } : undefined } })
const told = (events: any[]) => events.map((event) => event.kind === "busy" ? (event.busy ? `begins ${event.since}` : "ends") : event.text)

for (const [name, known, changes, events, run] of [
  ["a run begins", undefined, [live({ first: 8 }), said(8, "user")], ["e8", "begins 500"], { first: 8, since: 500 }],
  ["a run goes on under another task", { first: 8, since: 100 }, [live({ first: 8 }), said(9, "assistant")], ["e9"], { first: 8, since: 100 }],
  ["a run learns its first entry", { first: undefined, since: 100 }, [live({ first: 8 })], [], { first: 8, since: 100 }],
  ["a run ends", { first: 8, since: 100 }, [live(), said(9, "assistant")], ["e9", "ends"], undefined],
  ["a run ends and the next begins in one commit", { first: 8, since: 100 }, [live({ first: 10 }), said(9, "assistant"), said(10, "user")], ["e9", "ends", "e10", "begins 500"], { first: 10, since: 500 }],
  ["nothing about the run", { first: 8, since: 100 }, [said(9, "user")], ["e9"], { first: 8, since: 100 }],
] as const) {
  test(`the worker tells runs apart: ${name}`, () => {
    const now = commitEvents({ seq: 1, changes } as any, 1, known, 500)
    assert.deepEqual([told(now.events), now.run], [events, run])
  })
}

test("a turn's end is told even when the questions cannot be read", async () => {
  await readInTime({ readQuestions: () => new Promise<void>(() => {}) })
})

test("a message queued behind a question's turn starts a turn that question no longer holds", async () => {
  const h = harness()
  await h.connect()
  const since = h.app.host.now()
  h.serving.turn(garden, [{ kind: "input", entry: "3", author: "person", text: "ask me" }, { kind: "busy", busy: true, since }])
  h.serving.questions(question(h, "Which color?", since + 10))
  h.serving.turn(garden, [{ kind: "busy", busy: false }, { kind: "input", entry: "5", author: "agent", text: "news" }, { kind: "busy", busy: true, since: since + 20 }])
  await h.drain()
  const all = h.app.requests.map((r) => r.body)
  assert.deepEqual(all.filter((body) => body.op === "turnComplete").map((body) => body.answer), ["Which color?"])
  assert.equal(all.filter((body) => body.op === "waiting").at(-1).waiting, undefined)
  h.serving.turn(garden, [{ kind: "busy", busy: true, since: since + 20 }, { kind: "busy", busy: false }])
  await h.drain()
  assert.deepEqual(h.events("turnComplete").map((body) => body.answer), ["Which color?", ""])
  h.serving.close()
})

for (const since of [100, 1000]) {
  test(`after a restart in the middle of a turn, its own question ${since === 100 ? "still waits" : "does not when it is older than the turn"}`, async () => {
    const h = harness()
    await h.connect()
    h.serving.questions(question(h, "Which color?", 500))
    h.serving.turn(garden, [{ kind: "busy", busy: true, since }])
    await h.drain()
    assert.equal(h.events("waiting").at(-1)?.waiting?.title, since === 100 ? "Which color?" : undefined)
    h.serving.close()
  })
}
