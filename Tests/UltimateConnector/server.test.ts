import assert from "node:assert/strict"
import { registerHooks } from "node:module"
import { test } from "node:test"
import { mkdtempSync, mkdirSync, realpathSync, rmSync, symlinkSync, writeFileSync } from "node:fs"
import { dirname, join } from "node:path"
import { tmpdir } from "node:os"

const hooks = registerHooks({
  resolve(specifier, context, next) {
    if (specifier.startsWith("@earendil-works/")) return { url: "ultimate-stub:" + specifier, shortCircuit: true }
    if (specifier === "watch-spy:node:fs" || (specifier === "node:fs" && context.parentURL?.endsWith("/server.ts")))
      return { url: "watch-spy:node:fs", shortCircuit: true }
    return next(specifier, context)
  },
  load(url, context, next) {
    if (url.startsWith("ultimate-stub:")) return {
      format: "module", shortCircuit: true,
      source: "export const BACKGROUND_CONTEXT = {}; export const defineExtension = x => x; export const defineTool = x => x; export const obj = x => x;",
    }
    if (url === "watch-spy:node:fs") return {
      format: "module", shortCircuit: true,
      source: "import * as fs from 'node:fs'; export * from 'node:fs'; export const reported = [];"
        + " export function watch(path, options, listener) { return fs.watch(path, options, (type, name) => { reported.push(String(name)); listener(type, name) }) }",
    }
    return next(url, context)
  },
})
const server = await import("../../Sources/KeyScribe/Resources/UltimateConnector/server.ts")
const watchSpy: { reported: string[] } = await import("watch-spy:node:fs" as string)
hooks.deregister()

test("a connector that is not ready reports uncertainty instead of an empty roster", async () => {
  await assert.rejects(server.actions.list(), /not ready/)
})

test("a connector that is not ready declines a front read rather than reporting a missed one", async () => {
  assert.deepEqual(await server.actions.read(), { read: false, declined: true })
})

test("a page's ask whose report lookup finishes after a newer ask's never registers or displaces the newer one", async () => {
  const gates = new Map<number, () => void>()
  let bothWaiting: () => void = () => {}
  const waiting = new Promise<void>((resolve) => { bothWaiting = resolve })
  let newest = 0
  const registered: number[] = []
  const serving = {
    page: async (report: { seq?: number }) => {
      await new Promise<void>((resolve) => {
        gates.set(report.seq!, resolve)
        if (gates.size === 2) bothWaiting()
      })
      if (report.seq! < newest) return false
      newest = report.seq!
      return true
    },
    connector: {
      stopped: false,
      labels: () => ({}),
      nextCompose: async (_page: string, watch: { asking?: boolean }) => { registered.push(watch.asking ? 2 : 1); return null },
    },
  }
  const older = server.askNext(serving as any, { page: "p", seq: 1, focused: true, conversation: 61, draft: false, asking: false })
  const newer = server.askNext(serving as any, { page: "p", seq: 2, focused: true, conversation: 61, draft: true, asking: true })
  await waiting
  gates.get(2)!()
  await newer
  gates.get(1)!()
  assert.deepEqual(await older, { ask: null, labels: {} })
  assert.deepEqual(registered, [2])
})

test("a page's held request fails while no connector serves the project, so the page backs off instead of asking again at once", async () => {
  await assert.rejects(server.actions.next({ page: "p", focused: true, conversation: 61, draft: false, asking: false, labelsOf: [61] }), /not serving/)
  assert.deepEqual(await server.actions.page({ page: "p", focused: false, conversation: null, draft: false, labelsOf: [61] }), { labels: {} })
  assert.ok(!server.userActions.includes("label"))
})

test("one rule lists every writable sidebar conversation with what the app needs, and says why the rest are not listed", () => {
  const kinds: Array<[string, any, any]> = [
    ["root", { id: 1, cwd: "/w" }, "Ultimate shows its root context, which has no message box. Open a conversation, or say its name."],
    ["lander", { id: 2, label: "lander", title: "@lander", cwd: "/w" }, "Ultimate shows its lander, which has no message box. Open a conversation, or say its name."],
    ["standing agent", { id: 3, label: "agent", title: "@ultimate", cwd: "/w", inputAt: 5000, answerAt: 9000 },
      { id: 3, handle: "@ultimate", title: "@ultimate", cwd: "/w", activeAt: 9, standing: true }],
    ["branch", { id: 4, label: "coordinator", title: "Discussing plum orchards", cwd: "/w/wt/4", inputAt: 7000 },
      { id: 4, title: "Discussing plum orchards", cwd: "/w/wt/4", activeAt: 7 }],
    ["ordinary conversation", { id: 5, title: "My conversation", cwd: "/w" }, { id: 5, title: "My conversation", cwd: "/w" }],
    ["side chat", { id: 6, label: "side-chat", title: "Side chat", cwd: "/w" }, { id: 6, title: "Side chat", cwd: "/w" }],
    ["untitled conversation", { id: 8, cwd: "/w" }, { id: 8, cwd: "/w" }],
  ]
  for (const [kind, conversation, expected] of kinds) {
    if (typeof expected === "string") {
      assert.equal(server.unlistedReason(conversation), expected, kind)
      assert.equal(server.listing({ conversations: () => [conversation] } as any).length, 0, kind)
    } else {
      assert.equal(server.unlistedReason(conversation), undefined, kind)
      assert.deepEqual(server.listing({ conversations: () => [conversation] } as any), [expected], kind)
    }
  }
})

test("every conversation stays listed, and those the sidebar does not list are marked hidden whatever a page shows", () => {
  const kinds: Array<[string, any, boolean]> = [
    ["open top-level", { id: 10, title: "Open", cwd: "/w" }, false],
    ["concluded top-level", { id: 11, title: "Done", cwd: "/w" }, true],
    ["branch of a conversation", { id: 12, label: "coordinator", parentConversationId: 10, cwd: "/w" }, true],
    ["owned subagent", { id: 13, label: "reviewer", parentConversationId: 10, ownerTaskId: 3, cwd: "/w" }, true],
    ["concluded subagent", { id: 14, label: "reviewer", parentConversationId: 11, ownerTaskId: 4, cwd: "/w" }, true],
    ["standing agent", { id: 15, label: "agent", title: "@ultimate", cwd: "/w" }, false],
  ]
  for (const [kind, conversation, hidden] of kinds) {
    const rows = server.listing({ conversations: () => [conversation] } as any, [], new Set([11, 14]))
    assert.equal(rows.length, 1, `${kind} stays listed`)
    assert.equal(rows[0].hidden === true, hidden, kind)
  }
})

test("the concluded conversations come from Ultimate's UI state", () => {
  assert.deepEqual([...server.concludedIn({ "ext.conversations.concluded": [3, "x", 5] })], [3, 5])
  assert.deepEqual([...server.concludedIn(undefined)], [])
})

test("a page report carries the conversations its page shows, bounded and as whole ids", () => {
  const shown = (labelsOf: unknown) => {
    let seen: unknown
    void server.askNext({ page: async (report: any) => { seen = report.shown; return false }, connector: { stopped: false, labels: () => ({}), nextCompose: async () => null } } as any,
      { page: "p", focused: true, conversation: 1, draft: false, labelsOf })
    return seen
  }
  assert.deepEqual(shown([12, 12, 0, -3, 1.5, "x", 13]), [12, 13])
  assert.deepEqual(shown(undefined), [])
  assert.equal((shown(Array.from({ length: 200 }, (_, i) => i + 1)) as number[]).length, 64)
})

test("a newly shown conversation is verified directly before the cached list catches up", async () => {
  const host = {
    home: "/u/project", metadata: {},
    harness: () => ({
      conversation: async (id: number) => id === 70 ? { agent: async () => ({ cwd: "/w/new" }) } : undefined,
      snapshot: async () => ({ label: "coordinator", title: "Discussing plum orchards" }),
    }),
  }
  assert.deepEqual(await server.pageConversation(host as any, 70), { id: 70, label: "coordinator", title: "Discussing plum orchards", cwd: "/w/new" })
  assert.equal(await server.pageConversation(host as any, 999), undefined)
  const lander = { ...host, harness: () => ({ ...host.harness(), snapshot: async () => ({ label: "lander" }) }) }
  assert.equal(await server.pageConversation(lander as any, 70), undefined)
  assert.equal(await server.pageConversation(host as any, 1), undefined)
})

test("only a focused page showing a conversation Ultimate has not listed yet is looked up", () => {
  const host = { conversations: () => [{ id: 2, label: "lander", cwd: "/w" }, { id: 4, label: "coordinator", cwd: "/w/wt/4" }] }
  const report = (conversation: number | null, more: object = {}) => ({ page: "p", focused: true, conversation, draft: false, ...more })
  const fresh = [{ id: 71, cwd: "/w/new" }]
  assert.equal(server.verifiesShown(host as any, report(70), fresh as any), true)
  assert.equal(server.verifiesShown(host as any, report(2), fresh as any), false, "lander")
  assert.equal(server.verifiesShown(host as any, report(4), fresh as any), false, "listed")
  assert.equal(server.verifiesShown(host as any, report(71), fresh as any), false, "already verified")
  assert.equal(server.verifiesShown(host as any, report(70, { focused: false }), fresh as any), false, "unfocused")
  assert.equal(server.verifiesShown(host as any, report(70, { problem: "A dialog covers Ultimate\u2019s composer." }), fresh as any), false, "problem")
  assert.equal(server.verifiesShown(host as any, report(null), fresh as any), false, "nothing shown")
})

test("the installed server accepts homes reached through symlinked setups and rejects neighboring setups", () => {
  const root = mkdtempSync(join(tmpdir(), "ks-ultimate-path-"))
  try {
    const setup = join(root, "actual", ".ultimate")
    const home = join(setup, "projects", "kestrel")
    mkdirSync(home, { recursive: true })
    const linked = join(root, "linked")
    symlinkSync(join(root, "actual"), linked)
    assert.equal(typeof server.served, "function", "exercise the server's installation boundary")
    for (const folder of [setup, join(linked, ".ultimate")])
      for (const state of [home, join(linked, ".ultimate", "projects", "kestrel"), realpathSync(home)])
        assert.equal(server.served({ home: state }, { setup: folder }), true)
    mkdirSync(join(root, "actual", ".ultimate-other", "projects", "kestrel"), { recursive: true })
    assert.equal(server.served({ home: join(root, "actual", ".ultimate-other", "projects", "kestrel") }, { setup }), false)
    assert.equal(server.served({ home }, { setup: join(root, "missing") }), false)
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
})

test("bridge trace summaries keep protocol fields and omit user, reply, and problem text", () => {
  const summary = server.summarizeBridgeBody("/event", JSON.stringify({
    op: "turnComplete",
    session: "61@/u/app",
    turn: "t1",
    reason: "answer",
    answer: "SECRET REPLY CONTENT",
    text: "SECRET USER PROMPT",
    prompt: "sha256-digest",
    prompts: 2,
    on: true,
    pageConversation: "53",
    problem: "SECRET PAGE DIALOG TEXT",
  }))
  assert.equal(summary.op, "turnComplete")
  assert.equal(summary.session, "61@/u/app")
  assert.equal(summary.turn, "t1")
  assert.equal(summary.prompts, 2)
  assert.equal(summary.pageConversation, "53")
  assert.equal(summary.hasProblem, true)
  assert.equal("problem" in summary, false)
  assert.equal("answer" in summary, false)
  assert.equal("text" in summary, false)
  assert.equal("prompt" in summary, false)
  assert.equal(JSON.stringify(summary).includes("SECRET"), false)

  const pageSummary = server.summarizeTraceRecord({
    page: "p1",
    seq: 7,
    focused: true,
    conversation: 61,
    draft: false,
    problem: "SECRET PAGE CONTENT",
    extraField: "SECRET EXTRA",
  })
  assert.deepEqual(pageSummary, { page: "p1", seq: 7, focused: true, conversation: 61, draft: false, hasProblem: true })
  assert.equal(JSON.stringify(pageSummary).includes("SECRET"), false)
})

test("the extension loads on a host whose only lifecycle hook is onOpen with its disposable stack", async () => {
  const openers: Array<(opened: { defer(cleanup: () => Promise<void>): void }) => Promise<void>> = []
  assert.doesNotThrow(() => server.default({ home: "/nowhere", onOpen: (opener: any) => openers.push(opener) } as any))
  assert.equal(openers.length, 1)
  await openers[0]({ defer: () => undefined })
})

function stack() {
  const cleanups: Array<() => Promise<void>> = []
  return { defer: (cleanup: () => Promise<void>) => { cleanups.push(cleanup) }, dispose: async () => { for (const cleanup of cleanups.reverse()) await cleanup() } }
}

test("each open starts one connection, its stack ends it once, and the next open starts a new one", async () => {
  const made: Array<{ closed: number; close(): void }> = []
  const live: unknown[] = []
  const { open } = server.opener(
    () => true,
    () => { const one = { closed: 0, close() { this.closed += 1 } }; made.push(one); return one },
    { started: (value) => live.push(value), ended: (value) => live.splice(live.indexOf(value), 1) },
  )
  const first = stack()
  await open(first)
  await open(first)
  assert.equal(made.length, 1)
  assert.deepEqual(live, [made[0]])
  await first.dispose()
  assert.equal(made[0].closed, 1)
  assert.deepEqual(live, [])
  const second = stack()
  await open(second)
  assert.equal(made.length, 2)
  await first.dispose()
  assert.equal(made[0].closed, 1)
  assert.deepEqual(live, [made[1]])
  assert.equal(made[1].closed, 0)
  await second.dispose()
  assert.equal(made[1].closed, 1)
})

test("on an Ultimate older than 0.1, onOpen passes no stack and onRelease or onClose ends the connection once", async () => {
  const made: Array<{ closed: number; close(): void }> = []
  const live: unknown[] = []
  const { open, close } = server.opener(
    () => true,
    () => { const one = { closed: 0, close() { this.closed += 1 } }; made.push(one); return one },
    { started: (value) => live.push(value), ended: (value) => live.splice(live.indexOf(value), 1) },
  )
  await open()
  await open()
  assert.equal(made.length, 1)
  await close()
  await close()
  assert.equal(made[0].closed, 1)
  assert.deepEqual(live, [])
  await open()
  assert.equal(made.length, 2)
  assert.deepEqual(live, [made[1]])
})

test("a host that does not serve this setup starts nothing on either kind of Ultimate", async () => {
  let began = 0
  const { open } = server.opener(() => false, () => { began += 1; return { close() {} } }, { started() {}, ended() {} })
  await open()
  await open(stack())
  assert.equal(began, 0)
})

test("the extension registers onRelease and onClose where the host has them", async () => {
  const hooks: string[] = []
  const hook = (named: string) => () => hooks.push(named)
  server.default({ home: "/nowhere", onOpen: hook("open"), onRelease: hook("release"), onClose: hook("close") } as any)
  assert.deepEqual(hooks, ["open", "release", "close"])
})

test("a task graph update that leaves every conversation's busy state as it was changes nothing", async () => {
  const { busyChanged } = server
  const busy = new Set<number>()
  assert.equal(busyChanged(busy, { a: { conversationId: 1, background: false }, b: { conversationId: 2, background: true } }), true)
  assert.deepEqual([...busy], [1])
  assert.equal(busyChanged(busy, { c: { conversationId: 1, background: false } }), false)
  assert.equal(busyChanged(busy, {}), true)
  assert.deepEqual([...busy], [])
})

test("the host still reports the app's ready file after the watched folder is removed and made again", { timeout: 60_000 }, async (t) => {
  const folder = join(mkdtempSync(join(tmpdir(), "ks-watch-")), "app")
  mkdirSync(folder)
  let changes = 0
  let broken = false
  let heard = () => {}
  const seen = (name: string) => watchSpy.reported.filter((reported) => reported === name).length
  const reportedAfter = (step: string, act: () => void, reported: () => boolean) => new Promise<void>((resolve, reject) => {
    t.diagnostic(`waiting for the watch to report the ${step}`)
    heard = () => { if (reported() || broken) resolve() }
    t.signal.addEventListener("abort", () => reject(t.signal.reason), { once: true })
    act()
    heard()
  })
  const unwatch = server.watchFolder(folder, () => { changes += 1; heard() }, () => { broken = true; heard() })
  try {
    assert.ok(unwatch)
    t.diagnostic("waiting for the watch to report a file written into the folder")
    for (let nudge = 0; seen("armed") === 0 && !broken; nudge++) {
      if (t.signal.aborted) throw t.signal.reason
      writeFileSync(join(folder, "armed"), String(nudge))
      await new Promise((r) => setTimeout(r, 50))
    }
    let before = changes
    await reportedAfter("removal", () => rmSync(folder, { recursive: true }), () => changes > before)
    before = changes
    await reportedAfter("remake", () => mkdirSync(folder), () => changes > before)
    const written = seen("ready.json")
    await reportedAfter("write", () => writeFileSync(join(folder, "ready.json"), "{}"), () => seen("ready.json") > written)
  } finally {
    unwatch?.()
    rmSync(dirname(folder), { recursive: true, force: true })
  }
})

test("a page's own view keeps only its focus, visibility and the focused element's tag and role, as short words", () => {
  assert.deepEqual(server.pageViewOf({ hasFocus: false, visibility: "visible", active: "TEXTAREA", role: "textbox" }),
    { view: { hasFocus: false, visibility: "visible", active: "textarea", role: "textbox" } })
  assert.deepEqual(server.pageViewOf({ hasFocus: true, visibility: 7, active: "<b onclick=x>" + "a".repeat(80), role: "" }),
    { view: { hasFocus: true, visibility: "unknown", active: "bonclickx" + "a".repeat(23) } })
  assert.equal(server.pageViewOf({ visibility: "visible" }), undefined)
  assert.equal(server.pageViewOf("hidden"), undefined)
  assert.equal(server.pageViewOf([true]), undefined)
})
