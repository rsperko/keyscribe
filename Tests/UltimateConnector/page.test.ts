import assert from "node:assert/strict"
import { test } from "node:test"

const listeners = new Map<string, Set<() => void>>()
const pauses: number[] = []
let timerIds = 0
const cancelled = new Set<number>()
let observed: ((records: unknown[]) => void) | null = null
const body = { tagName: "BODY" }
const fake = { activeElement: body as unknown, body, visibilityState: "hidden", hasFocus: () => false }
Object.assign(globalThis, {
  Element: class {},
  document: fake,
  window: {
    addEventListener: (name: string, listener: () => void) => {
      if (!listeners.has(name)) listeners.set(name, new Set())
      listeners.get(name)!.add(listener)
    },
    removeEventListener: (name: string, listener: () => void) => listeners.get(name)?.delete(listener),
    setInterval: () => 1,
    clearInterval: () => undefined,
    setTimeout: (fn: () => void, ms: number) => {
      const id = ++timerIds
      pauses.push(ms)
      queueMicrotask(() => { if (!cancelled.has(id)) fn() })
      return id
    },
    clearTimeout: (id: number) => { cancelled.add(id) },
  },
  MutationObserver: class {
    constructor(callback: (records: unknown[]) => void) { observed = callback }
    observe() {}
    disconnect() {}
  },
})
const { keepReporting, labelOf, labelsFor, labelsWanted, leaseOf, readsTheFront, showLabels, shownRenew, subscribe, subscribeLabels, viewOf } = await import("../../Sources/KeyScribe/Resources/UltimateConnector/page.ts")

const fire = (name: string) => { for (const listener of listeners.get(name) ?? []) listener() }
const removed = (node: unknown) => [{ type: "childList", addedNodes: [], removedNodes: [node] }]

test("a focused box removed without a blur still re-reads the page", () => {
  let reads = 0
  const stop = subscribe(() => { reads++ })
  const note = { tagName: "TEXTAREA" }
  fake.activeElement = note
  fire("focusin")
  const afterFocus = reads
  fake.activeElement = body
  observed!(removed(note))
  assert.equal(reads, afterFocus + 1, "the removal moved focus, so the page must be read again")
  observed!(removed({ tagName: "DIV" }))
  assert.equal(reads, afterFocus + 1, "a change that moves no focus and touches no composer reads nothing")
  stop()
})

test("the names a page report brings back are shown until a later report drops them, and only a change redraws", () => {
  let redraws = 0
  const stop = subscribeLabels(() => { redraws++ })
  showLabels({ "61": "login fix" })
  showLabels({ "61": "login fix" })
  assert.equal(labelOf(61), "login fix")
  assert.equal(labelOf(53), null)
  assert.equal(redraws, 1)
  showLabels(undefined)
  assert.equal(labelOf(61), null)
  assert.equal(redraws, 2)
  stop()
})

test("the conversation shown is asked about first, so a cap on the names asked never drops it", () => {
  const box = (conversation: string) => ({ dataset: { conversation } }) as unknown as HTMLTextAreaElement
  assert.deepEqual(labelsWanted(61, [box("53"), box("61"), box("x")]), [61, 53])
  assert.deepEqual(labelsWanted(null, [box("53")]), [53])
})

test("a held request carries the names the page already shows for what it asks about", () => {
  showLabels({ "61": "login fix", "53": "release" })
  assert.deepEqual(labelsFor([61, 70]), { "61": "login fix" })
  showLabels({})
})

const focusedReport = { conversation: 61, draft: false, pageConversation: 61, focused: true }

test("a focused page's held request backs off on failures up to a short cap, and starts over after an answer", async () => {
  pauses.length = 0
  const controller = new AbortController()
  const outcomes = ["fail", "fail", "fail", "fail", "fail", "fail", "fail", "fail", "ok", "fail", "stop"]
  const handled: unknown[] = []
  await keepReporting({
    report: focusedReport, labelsOf: [61], signal: controller.signal,
    tell: async () => { throw new Error("a focused page never only reports") },
    ask: async () => {
      const outcome = outcomes.shift()
      if (outcome === "stop") controller.abort()
      if (outcome !== "ok") throw new Error("unreachable")
      return { ask: { id: "a" }, labels: { "61": "login fix" } }
    },
    handle: async (ask) => { handled.push(ask) },
  })
  assert.deepEqual(pauses, [250, 500, 1000, 2000, 4000, 8000, 10000, 10000, 250])
  assert.equal(labelOf(61), "login fix")
  assert.deepEqual(handled, [], "a page not asking for a dictation never handles one")
  showLabels({})
})

test("a page without focus reports once, retrying a report that fails, and shows the names its answer carries", async () => {
  pauses.length = 0
  let tells = 0
  await keepReporting({
    report: { ...focusedReport, focused: false }, labelsOf: [61], signal: new AbortController().signal,
    tell: async () => {
      tells++
      if (tells < 3) throw new Error("unreachable")
      return { labels: { "61": "login fix" } }
    },
    ask: async () => { throw new Error("only the focused page holds a request") },
    handle: async () => {},
  })
  assert.equal(tells, 3)
  assert.deepEqual(pauses, [2000, 4000], "a page without focus retries its report at the slower pace")
  assert.equal(labelOf(61), "login fix")
  showLabels({})
})

test("a page without focus changes its report once a renewal period, so the server keeps what it shows while the page is visible", () => {
  assert.deepEqual(leaseOf(true, 0), {})
  assert.deepEqual(leaseOf(true, shownRenew * 5), {})
  assert.deepEqual(leaseOf(false, 10), leaseOf(false, shownRenew - 1))
  assert.notDeepEqual(leaseOf(false, shownRenew - 1), leaseOf(false, shownRenew))
})

test("a page without focus reports again when it is hidden or shown, so a tab switched away from is never waited for", () => {
  assert.notDeepEqual(leaseOf(false, 10, false), leaseOf(false, 10, true))
  assert.deepEqual(leaseOf(true, 10, false), {}, "a focused page's report is unchanged")
})

test("losing focus is read a moment later, so focus moving from one box to another is read once, after it lands", async () => {
  let reads = 0
  const stop = subscribe(() => { reads += 1 })
  fire("focusout")
  fire("blur")
  assert.equal(reads, 0)
  fire("focusin")
  assert.equal(reads, 1)
  await Promise.resolve()
  assert.equal(reads, 1, "the deferred read is dropped once focus landed")
  fire("focusout")
  await Promise.resolve()
  assert.equal(reads, 2, "a focus that leaves the page is still read")
  stop()
})

test("a focused page that is not asking for a dictation still answers a request to read what it shows", async () => {
  const controller = new AbortController()
  const handled: unknown[] = []
  const reported: Array<number | null> = []
  const askingSeen: boolean[] = []
  let asks = 0
  await keepReporting({
    report: { conversation: 61, draft: false, pageConversation: null, focused: true },
    labelsOf: [], signal: controller.signal,
    tell: async () => ({}),
    ask: async (asking, _labelsOf, _labels, report) => {
      askingSeen.push(asking)
      asks += 1
      reported.push(report.conversation)
      if (asks > 1) controller.abort()
      return { ask: asks === 1 ? { id: "r1", kind: "read" } : { id: "j1" } }
    },
    handle: async (ask) => {
      handled.push(ask)
      return { conversation: 62, draft: true, pageConversation: null, focused: true }
    },
  })
  assert.deepEqual(handled, [{ id: "r1", kind: "read" }])
  assert.deepEqual(reported, [61, 62], "the request after a read carries what the read found")
  assert.deepEqual(askingSeen, [false, true], "and asks for a dictation to join when the read found a draft")
  assert.equal(readsTheFront({ kind: "start" }), false)
})

test("a page's view names the focused element by its tag and a known role only, never other attribute text", () => {
  const element = (tagName: string, role: string | null) => ({ tagName, getAttribute: (name: string) => name === "role" ? role : null }) as unknown as Element
  assert.deepEqual(viewOf(element("TEXTAREA", "textbox"), false, "visible"), { hasFocus: false, visibility: "visible", active: "textarea", role: "textbox" })
  assert.deepEqual(viewOf(element("DIV", "my secret plan"), false, "visible"), { hasFocus: false, visibility: "visible", active: "div", role: "other" })
  assert.deepEqual(viewOf(element("X-" + "A".repeat(40), null), true, "prerender"), { hasFocus: true, visibility: "unknown" })
  assert.deepEqual(viewOf(null, false, "hidden"), { hasFocus: false, visibility: "hidden" })
})
