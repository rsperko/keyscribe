import assert from "node:assert/strict"
import { test } from "node:test"
import { execFileSync } from "node:child_process"
import { copyFileSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { copilotConnector } from "../../Sources/KeyScribe/Resources/ExtensionConnector/copilot.ts"
import type { Command } from "../../Sources/KeyScribe/Resources/ExtensionConnector/core.ts"
import { connectionContract } from "../AgentConformance/lib/connection-contract.ts"
import { eventOrders } from "../AgentConformance/lib/event-orders.ts"
import { fakeApp } from "../AgentConformance/lib/fake-app.ts"

type Session = Parameters<typeof copilotConnector>[0]
type Snapshot = Awaited<ReturnType<Session["rpc"]["metadata"]["snapshot"]>>
type Event = Parameters<Parameters<Session["on"]>[0]>[0]
type Send = Parameters<Session["send"]>[0]

function deferred<T>() {
  let resolve!: (value: T) => void
  let reject!: (error: Error) => void
  const promise = new Promise<T>((yes, no) => { resolve = yes; reject = no })
  return { promise, resolve, reject }
}

function harness({ clientName = "github/cli", canvases = true } = {}) {
  const app = fakeApp()
  const sends: Array<Send & ReturnType<typeof deferred<string>>> = []
  const notices: string[] = []
  const names: string[] = []
  const calls: unknown[][] = []
  const snapshot: Snapshot = { clientName, workspace: { cwd: "/work", name: "Generated" } }
  const reads: Array<ReturnType<typeof deferred<Snapshot>>> = []
  let holdSnapshot = false
  let foreground: string | undefined = "sibling"
  let setForegroundSucceeds = true
  let listen: ((event: Event) => void) | undefined
  let disconnect: (() => void) | undefined
  let exits = 0
  const session: Session = {
    sessionId: "s1",
    capabilities: { ui: { canvases } },
    on(handler) { listen = handler; return () => { listen = undefined } },
    _setOnDisconnected(handler) { disconnect = handler },
    rpc: {
      metadata: { snapshot() {
        if (!holdSnapshot) return Promise.resolve(snapshot)
        const read = deferred<Snapshot>()
        reads.push(read)
        return read.promise
      } },
      name: { async set({ name }) { names.push(name) } },
    },
    async send(input) {
      const done = deferred<string>()
      sends.push({ ...input, ...done })
      return done.promise
    },
    async log(line, options) {
      assert.deepEqual(options, { ephemeral: true })
      notices.push(line)
    },
    connection: { async sendRequest(method, params) {
      calls.push([method, params])
      if (method === "session.getForeground") return { sessionId: foreground }
      if (setForegroundSucceeds) foreground = session.sessionId
      return { success: setForegroundSucceeds }
    } },
  }

  function start() {
    return copilotConnector(session, app.host, { configPath: app.settingsPath, loadedFrom: null }, () => { exits++ })
  }
  async function connect() {
    const stop = await start()
    await app.settle()
    return { hello: await app.acceptHello(), stop }
  }
  const emit = (type: string, data: Record<string, unknown> = {}, agentId?: string) => listen?.({ type, data, agentId } as Event)
  const user = (data: Record<string, unknown>) => emit("user.message", { content: "typed words", clientTurnId: "native-id", ...data })
  const mine = (data: Record<string, unknown> = {}) => {
    const sent = sends.at(-1)!
    user({ clientTurnId: sent.clientTurnId, content: sent.prompt, ...data })
  }
  const reply = (content: string, toolRequests?: unknown[]) => emit("assistant.message", { content, toolRequests })
  const finish = (content: string) => { reply(content); emit("assistant.idle") }
  const command = (op: string, id: string, extra: Partial<Command> = {}) =>
    ({ op, id, expectedSession: session.sessionId, expiresAt: app.now + 8_000, ...extra })
  const submit = (id: string, text = id, extra: Partial<Command> = {}) => command("submit", id, { text, ...extra })
  const events = (op: string) => app.events().filter(b => b.op === op)
  return {
    app, session, sends, notices, names, calls, snapshot, reads, start, connect, emit, user, mine, reply, finish, command, submit, events,
    set holdSnapshot(value: boolean) { holdSnapshot = value },
    set foreground(value: string | undefined) { foreground = value },
    set setForegroundSucceeds(value: boolean) { setForegroundSucceeds = value },
    disconnect: () => disconnect?.(), get exits() { return exits },
  }
}

connectionContract("Copilot", () => {
  const h = harness()
  const { app } = h
  let stop: (() => void) | undefined
  return {
    session: h.session.sessionId, token: app.token, installation: app.config.installation, requests: app.requests,
    start: async () => { stop = await h.start(); await app.settle() }, stop: () => stop?.(),
    advance: app.advance, now: () => app.now, deliver: commands => app.deliver(commands), deliveries: () => h.sends.length,
    relaunch: async launch => { app.ready(launch); await app.advance(10_000) },
    holdSubmission: async () => {
      const base = app.host.readBase64
      const image = deferred<string>()
      const deliver = app.deliver
      app.host.readBase64 = () => image.promise
      app.deliver = commands => deliver(commands.map(cmd => ({ ...cmd, images: ["/test.png"] })))
      return async () => { image.resolve("aW1hZ2U="); app.host.readBase64 = base; app.deliver = deliver; await app.settle() }
    },
    acceptDictation: async () => { h.mine(); h.sends.at(-1)!.resolve("message-id"); await app.settle() },
    beginTurn: async () => { h.emit("assistant.turn_start"); await app.settle() },
    openPrompt: async title => { h.emit("elicitation.requested", { requestId: "question", message: title }); await app.settle() },
    finishTurn: async text => { h.finish(text); await app.settle() },
  }
})

const inputOrders = eventOrders([["message"], ["resolved"]] as const)

test("input origin, delivery, run state and send resolution select exactly one turn and answer", async t => {
  for (const origin of ["ours", "typed", "other"] as const)
    for (const delivery of ["idle", "queued", "steering"] as const)
      for (const open of [false, true])
        for (const final of [false, true])
          for (const order of inputOrders) await t.test(`${origin} ${delivery} open=${open} final=${final} ${order.join(" then ")}`, async () => {
            const h = harness()
            const { stop } = await h.connect()
            try {
              if (open || final) {
                h.emit("assistant.turn_start")
                if (final) h.reply("previous answer")
                if (!open) h.emit("assistant.idle")
                await h.app.settle()
              }
              const prior = final && !open ? ["previous answer"] : []
              const split = open && delivery !== "steering"
              const priorAnswers = [...prior, ...(split ? [final ? "previous answer" : ""] : [])]
              await h.app.deliver([h.submit("take")])
              const [sent] = h.sends
              assert.equal(sent.mode, open ? "immediate" : undefined)
              const early = open && (order[0] === "resolved" || origin !== "ours")
              for (const step of order) {
                if (step === "resolved") sent.resolve("message-id")
                else if (origin === "ours") h.mine({ delivery })
                else h.user({ delivery, ...(origin === "other" ? { source: "agent-sibling" } : {}) })
                await h.app.settle()
              }
              const started = () => h.events("turnStarted").filter(b => !b.opening).map(b => b.turn)
              const incomingTurn = started().at(-1)
              assert.equal(started().length, (open || final ? 1 : 0) + (!open || split ? 1 : 0))
              assert.equal(h.events("typed").length, origin === "typed" ? 1 : 0)
              assert.deepEqual(h.events("turnComplete").map(b => b.answer), priorAnswers)
              if (origin !== "ours") {
                assert.deepEqual(h.events("submitted").map(b => [b.request, b.turn]), early ? [["take", ""]] : [])
                assert.deepEqual(h.events("absorbed"), [])
              }
              h.finish(origin === "ours" ? "take answer" : "someone else's answer")
              if (origin !== "ours") {
                h.mine({ delivery: "queued" })
                h.finish("take answer")
              }
              await h.app.settle()
              const ownTurn = origin === "ours" ? incomingTurn : started().at(-1)
              assert.deepEqual(h.events("submitted").map(b => [b.request, b.turn, b.altered]), [["take", early ? "" : ownTurn, false]])
              assert.deepEqual(h.events("absorbed").map(b => [b.request, b.turn]), early ? [["take", ownTurn]] : [])
              const answers = h.events("turnComplete")
              assert.deepEqual(answers.map(b => b.answer), [...priorAnswers, ...(origin === "ours" ? [] : ["someone else's answer"]), "take answer"])
              assert.notEqual(answers.at(-1)?.prompt, undefined)
              const attributedTurn = early ? h.events("absorbed")[0].turn : h.events("submitted")[0].turn
              assert.equal(answers[started().indexOf(attributedTurn)].answer, "take answer")
            } finally { stop?.() }
          })
})

test("queued dictations without an intervening idle each receive their own answer", async () => {
  const h = harness()
  const { stop } = await h.connect()
  await h.app.deliver([h.submit("first")])
  h.mine({ delivery: "queued" })
  h.sends[0].resolve("message-one")
  h.reply("answer one")
  await h.app.settle()
  await h.app.deliver([h.submit("second")])
  h.sends[1].resolve("message-two")
  await h.app.settle()
  h.mine({ delivery: "queued" })
  h.finish("answer two")
  await h.app.settle()
  const starts = h.events("turnStarted").filter(b => !b.opening)
  assert.equal(starts.length, 2)
  const receipts = h.events("submitted")
  assert.deepEqual(receipts.map(b => [b.request, b.turn]), [["first", starts[0].turn], ["second", ""]])
  assert.deepEqual(h.events("absorbed").map(b => [b.request, b.turn]), [["second", starts[1].turn]])
  assert.deepEqual(h.events("turnComplete").map(b => [b.reason, b.answer]), [["complete", "answer one"], ["complete", "answer two"]])
  stop?.()
})

test("a steer into a tool gets the foreground answer, not the later background answer", async () => {
  const h = harness()
  const { stop } = await h.connect()
  h.user({ delivery: "idle", source: "user" })
  h.emit("assistant.turn_start")
  h.reply("running a tool", [{ toolCallId: "tool" }])
  h.emit("tool.execution_start", { toolCallId: "tool", toolName: "shell" })
  await h.app.deliver([h.submit("steer")])
  const [sent] = h.sends
  assert.equal(sent.mode, "immediate")
  sent.resolve("message-id")
  await h.app.settle()
  assert.deepEqual(h.events("submitted").map(b => [b.request, b.turn]), [["steer", ""]])
  h.mine({ delivery: "steering" })
  h.emit("assistant.turn_start")
  h.finish("foreground answer")
  h.emit("tool.execution_complete", { toolCallId: "tool" })
  h.emit("system.notification")
  h.emit("assistant.turn_start")
  h.finish("background answer")
  h.emit("session.idle")
  await h.app.settle()
  const starts = h.events("turnStarted").filter(b => !b.opening)
  assert.equal(starts.length, 2)
  assert.deepEqual(h.events("absorbed").map(b => [b.request, b.turn]), [["steer", starts[0].turn]])
  const [first, second] = h.events("turnComplete")
  assert.deepEqual([first.answer, first.prompt], ["foreground answer", h.events("absorbed")[0].prompt])
  assert.deepEqual([second.answer, second.prompt], ["background answer", undefined])
  stop?.()
})

test("only an assistant idle ends an aborted run, and only once", async () => {
  const h = harness()
  const { stop } = await h.connect()
  h.user({})
  h.reply("not read")
  h.emit("abort")
  h.emit("session.idle")
  await h.app.settle()
  assert.deepEqual(h.events("turnComplete"), [])
  h.emit("assistant.idle", { aborted: true })
  h.emit("assistant.idle", { aborted: true })
  await h.app.settle()
  assert.deepEqual(h.events("turnComplete").map(b => [b.reason, b.answer]), [["aborted", undefined]])
  stop?.()
})

test("terminal failures report error at the run boundary; a recovered model error does not", async () => {
  const h = harness()
  const { stop } = await h.connect()
  for (const event of ["session.error", "model.call_finished"]) {
    h.user({})
    h.emit(event, { outcome: "error" })
    h.emit("assistant.idle")
  }
  h.user({})
  h.emit("model.call_finished", { outcome: "error" })
  h.emit("model.call_finished", { outcome: "success" })
  h.finish("recovered")
  await h.app.settle()
  assert.deepEqual(h.events("turnComplete").map(b => [b.reason, b.answer]), [["error", undefined], ["error", undefined], ["complete", "recovered"]])
  stop?.()
})

test("subagent events are ignored even when they would change a live turn, its prompt or its title", async () => {
  const h = harness()
  const { stop } = await h.connect()
  h.user({})
  h.emit("tool.execution_start", { toolCallId: "root-tool", toolName: "root" })
  h.emit("elicitation.requested", { requestId: "prompt", message: "Root question", toolCallId: "root-tool" })
  await h.app.settle()
  const count = h.app.events().length
  h.holdSnapshot = true
  for (const [type, data] of [
    ["assistant.idle", { aborted: true }], ["session.error", {}], ["assistant.turn_start", {}], ["user.message", { content: "not typed", delivery: "queued" }],
    ["tool.execution_complete", { toolCallId: "root-tool" }], ["assistant.message", { content: "subagent content" }],
    ["elicitation.completed", { requestId: "prompt" }], ["permission.requested", { requestId: "not-root", permissionRequest: {} }], ["session.title_changed", {}],
  ] as const) h.emit(type, data, "subagent")
  await h.app.settle()
  assert.equal(h.app.events().length, count)
  assert.equal(h.reads.length, 0)
  h.emit("elicitation.completed", { requestId: "prompt" })
  h.finish("root content")
  await h.app.settle()
  assert.deepEqual(h.events("typed").map(b => b.prompts), [1])
  assert.deepEqual(h.events("waiting").map(b => b.waiting), [{ kind: "select", title: "Root question", tool: "root" }, undefined])
  assert.deepEqual(h.events("turnComplete").map(b => [b.reason, b.answer]), [["complete", "root content"]])
  stop?.()
})

test("question and permission notices identify their request and tool without holding a send", async () => {
  const h = harness()
  const { stop } = await h.connect()
  h.emit("assistant.turn_start")
  h.emit("tool.execution_start", { toolCallId: "a", toolName: "asked", arguments: "question args" })
  h.emit("tool.execution_start", { toolCallId: "b", toolName: "approved", arguments: "approval args" })
  h.emit("tool.execution_start", { toolCallId: "unrelated", toolName: "not this one" })
  h.emit("permission.requested", { requestId: "autopilot", permissionRequest: {}, agentMode: "autopilot" })
  h.emit("permission.completed", { requestId: "autopilot" })
  h.emit("permission.requested", { requestId: "hook", permissionRequest: {}, resolvedByHook: true })
  h.emit("permission.completed", { requestId: "hook" })
  h.emit("elicitation.requested", { requestId: "question", message: "A question", toolCallId: "a" })
  h.emit("elicitation.requested", { requestId: "question", message: "Duplicate", toolCallId: "a" })
  h.emit("elicitation.completed", { requestId: "wrong" })
  await h.app.settle()
  assert.deepEqual(h.events("waiting").map(b => b.waiting), [{ kind: "select", title: "A question", tool: "asked", detail: "question args" }])
  await h.app.deliver([h.submit("steer")])
  assert.equal(h.sends[0].mode, "immediate")
  h.sends[0].resolve("steer-id")
  h.emit("elicitation.completed", { requestId: "question" })
  h.emit("elicitation.completed", { requestId: "question" })
  h.mine({ delivery: "steering" })
  h.emit("permission.requested", { requestId: "approval", permissionRequest: { intention: "An approval", toolCallId: "b" } })
  h.emit("user_input.requested", { requestId: "another", question: "Another question" })
  h.emit("permission.completed", { requestId: "approval" })
  h.emit("user_input.completed", { requestId: "another" })
  h.emit("user_input.requested", { requestId: "old-question", question: "An older question" })
  h.emit("user_input.completed", { requestId: "old-question" })
  h.finish("done")
  await h.app.settle()
  assert.deepEqual(h.events("waiting").map(b => b.waiting), [
    { kind: "select", title: "A question", tool: "asked", detail: "question args" }, undefined,
    { kind: "confirm", title: "An approval", tool: "approved", detail: "approval args" }, undefined,
    { kind: "select", title: "An older question" }, undefined,
  ])
  assert.equal(h.events("submitted")[0].request, "steer")
  stop?.()
})

test("plan review holds delivery until it completes or the run ends", async () => {
  for (const order of eventOrders([["completed"], ["idle"]] as const)) {
    const h = harness()
    const { stop } = await h.connect()
    h.emit("assistant.turn_start")
    h.emit("exit_plan_mode.requested", { requestId: "plan", summary: "The plan" })
    h.emit("elicitation.requested", { requestId: "question", message: "Another question" })
    h.emit("exit_plan_mode.completed", { requestId: "unknown" })
    await h.app.settle()
    assert.deepEqual(h.events("waiting").map(b => b.waiting), [{ kind: "confirm", title: "The plan" }])
    await h.app.deliver([h.submit("held")])
    assert.deepEqual(h.events("refused").map(b => [b.request, b.reason]), [["held", "dialog"]])
    assert.equal(h.sends.length, 0)
    for (const [index, step] of order.entries()) {
      if (step === "completed") {
        h.emit("exit_plan_mode.completed", { requestId: "plan" })
        h.emit("exit_plan_mode.completed", { requestId: "plan" })
      } else h.finish("done")
      await h.app.settle()
      const questionStillOpen = index === 0 && step === "completed"
      assert.equal(h.events("waiting").length, questionStillOpen ? 1 : 2)
      if (index === 0) await h.app.deliver([h.submit("released")])
    }
    assert.deepEqual(h.sends.map(b => [b.prompt, b.mode]), [["released", order[0] === "completed" ? "immediate" : undefined]])
    assert.deepEqual(h.events("waiting").map(b => b.waiting), [{ kind: "confirm", title: "The plan" }, undefined])
    stop?.()
  }
})

test("the gate rejects print mode, unknown clients and metadata failures without bridge activity", async () => {
  const failed = harness()
  failed.session.rpc.metadata.snapshot = async () => { throw new Error("snapshot unavailable") }
  for (const h of [harness({ canvases: false }), harness({ clientName: "another/client" }), failed]) {
    assert.equal(await h.start(), undefined)
    h.user({})
    await h.app.advance(120_000)
    assert.deepEqual([h.app.requests, h.app.fileReads, h.notices, h.app.timers], [[], [], [], []])
  }
})

test("startup keeps command-line events in order during the gate and only observed creation is fresh", async () => {
  for (const lifetime of [undefined, "session.start", "session.resume"]) {
    const h = harness()
    h.app.env.COPILOT_CLI_BINARY_VERSION = "1.0.129"
    h.holdSnapshot = true
    const start = h.start()
    if (lifetime) h.emit(lifetime)
    h.user({ delivery: "idle" })
    h.emit("assistant.turn_start")
    h.user({ delivery: "queued", isAutopilotContinuation: true })
    h.emit("assistant.turn_start")
    h.emit("elicitation.requested", { requestId: "q", message: "Ready?" })
    assert.deepEqual(h.app.fileReads, [])
    h.reads[0].resolve(h.snapshot)
    const stop = await start
    await h.app.settle()
    const hello = await h.app.acceptHello()
    assert.deepEqual([hello.agent, hello.agentVersion, hello.cwd, hello.pid, hello.connectorPid, hello.gap, hello.idle, hello.prompts, hello.waiting],
      ["copilot", "1.0.129", "/work", h.app.host.pid, process.pid, lifetime !== "session.start", false, 1, { kind: "select", title: "Ready?" }])
    assert.deepEqual(hello.features, ["focus", "focusDefinitions", "readiness", "notify", "images", "check", "checkOnReturn", "steer", "front", "rename"])
    stop?.()
  }
})

test("titles only use user names and an older snapshot cannot replace a later one", async () => {
  const h = harness()
  const { hello, stop } = await h.connect()
  assert.equal(hello.title, undefined)
  h.holdSnapshot = true
  h.emit("session.title_changed", { title: "Do not use this" })
  h.emit("session.title_changed", { title: "Or this" })
  h.reads[1].resolve({ workspace: { name: "Newer", user_named: true } })
  await h.app.settle()
  h.reads[0].resolve({ workspace: { name: "Stale", user_named: true } })
  h.emit("session.title_changed")
  h.reads[2].resolve({ workspace: { name: "Newer", user_named: true } })
  await h.app.settle()
  h.emit("session.title_changed")
  h.reads[3].resolve({ workspace: { name: "Generated" } })
  await h.app.settle()
  assert.deepEqual(h.events("title").map(b => b.text), ["Newer", ""])
  stop?.()

  const named = harness()
  named.snapshot.workspace!.name = "Named at join"
  named.snapshot.workspace!.user_named = true
  const joined = await named.connect()
  assert.equal(joined.hello.title, "Named at join")
  joined.stop?.()
})

test("foreground commands read the current foreground, and show sets it before reading it back", async () => {
  const h = harness()
  const { stop } = await h.connect()
  await h.app.deliver([h.command("front", "read")])
  h.foreground = undefined
  await h.app.deliver([h.command("front", "read-none")])
  await h.app.deliver([h.command("front", "show", { show: true })])
  h.setForegroundSucceeds = false
  await h.app.deliver([h.command("front", "failed-show", { show: true })])
  h.session.connection = undefined
  await h.app.deliver([h.command("front", "missing")])
  assert.deepEqual(h.calls, [
    ["session.getForeground", {}], ["session.getForeground", {}], ["session.setForeground", { sessionId: "s1" }],
    ["session.getForeground", {}], ["session.setForeground", { sessionId: "s1" }],
  ])
  assert.deepEqual(h.events("fronted").map(b => [b.request, b.session]), [["read", "sibling"], ["read-none", undefined], ["show", "s1"]])
  assert.deepEqual(h.events("refused").map(b => [b.request, b.reason]), [["failed-show", "failed"], ["missing", "failed"]])
  stop?.()
})

test("rename sanitizes and bounds the name before the SDK RPC", async () => {
  const h = harness()
  const { stop } = await h.connect()
  const name = ' "A\x00\n ' + "👋".repeat(120) + '" '
  await h.app.deliver([h.command("rename", "valid", { text: name }), h.command("rename", "empty", { text: '\n"\x01' })])
  assert.deepEqual(h.names, ["A " + "👋".repeat(98)])
  assert.deepEqual(h.events("renamed").map(b => b.request), ["valid"])
  assert.deepEqual(h.events("refused").map(b => [b.request, b.reason]), [["empty", "failed"]])
  stop?.()
})

test("notices are ephemeral and repeated failures do not repeat a line", async () => {
  const mismatch = harness()
  mismatch.app.ready("L1", 1)
  const end = await mismatch.start()
  await mismatch.app.settle()
  mismatch.app.ready("L2", 1)
  await mismatch.app.advance(20_000)
  assert.equal(mismatch.app.fileReads.filter(path => path === mismatch.app.settingsPath).length, 2)
  assert.equal(mismatch.notices.length, 1)
  assert.match(mismatch.notices[0], /reopen it with copilot --resume/)
  end?.()
})

test("image blobs are sent and altered text is compared only at the first receipt", async () => {
  for (const order of inputOrders) {
    const h = harness()
    const { stop } = await h.connect()
    h.emit("assistant.turn_start")
    h.app.images["/test.png"] = "aW1hZ2U="
    await h.app.deliver([h.submit("take", "original", { images: ["/test.png"] })])
    const [sent] = h.sends
    assert.deepEqual(sent.attachments, [{ type: "blob", mimeType: "image/png", data: "aW1hZ2U=" }])
    for (const step of order) {
      if (step === "resolved") sent.resolve("message-id")
      else h.mine({ content: "altered", delivery: "steering" })
      await h.app.settle()
    }
    await h.app.deliver([h.command("check", "checked", { request: "take" })])
    assert.equal(h.events("checked")[0].altered, order[0] === "message")
    assert.equal(h.events("submitted")[0].altered, order[0] === "message")
    h.finish("reply")
    await h.app.settle()
    stop?.()
  }
})

test("a failed send is refused, and a disconnect cancels the poll and exits only once", async () => {
  const h = harness()
  const { stop } = await h.connect()
  await h.app.deliver([h.submit("failed")])
  h.sends[0].reject(new Error("send failed"))
  await h.app.settle()
  assert.deepEqual(h.events("refused").map(b => [b.request, b.reason]), [["failed", "send failed"]])
  const [poll] = h.app.open("/poll")
  h.disconnect()
  h.disconnect()
  stop?.()
  await h.app.settle()
  assert.equal(poll.cancelled, true)
  assert.equal(h.exits, 1)
})

test("the installed entry and modules load under Node type stripping with the real join shape", () => {
  const folder = mkdtempSync(join(tmpdir(), "keyscribe-copilot-test-"))
  try {
    for (const file of ["extension.mjs", "copilot.ts", "node-host.ts", "core.ts"]) {
      copyFileSync(new URL(`../../Sources/KeyScribe/Resources/ExtensionConnector/${file}`, import.meta.url), join(folder, file === "copilot.ts" ? "index.ts" : file))
    }
    const sdk = join(folder, "node_modules", "@github", "copilot-sdk")
    mkdirSync(sdk, { recursive: true })
    writeFileSync(join(sdk, "package.json"), JSON.stringify({ exports: { "./extension": "./extension.mjs" } }))
    writeFileSync(join(sdk, "extension.mjs"), `
      import assert from "node:assert/strict"
      import { writeFileSync } from "node:fs"
      export async function joinSession(options) {
        assert.deepEqual(options.permissions.onRequest(), { kind: "no-result" })
        let subscribed = false
        return {
          sessionId: "fixture", capabilities: { ui: { canvases: true } },
          on() { subscribed = true; return () => writeFileSync("ended", "yes") },
          rpc: { metadata: { async snapshot() {
            assert.equal(subscribed, true)
            setTimeout(() => { throw new Error("SIGTERM did not end the extension") }, 15000)
            setImmediate(() => process.kill(process.pid, "SIGTERM"))
            return { clientName: "github/cli" }
          } } },
          async log() { throw new Error("log rejected") },
        }
      }
    `)
    assert.equal(execFileSync(process.execPath, ["--unhandled-rejections=strict", "extension.mjs"], { cwd: folder, encoding: "utf8", timeout: 30000 }), "")
    assert.equal(readFileSync(join(folder, "ended"), "utf8"), "yes")
  } finally {
    rmSync(folder, { recursive: true, force: true })
  }
})
