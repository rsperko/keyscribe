import assert from "node:assert/strict"
import { setImmediate as immediate } from "node:timers/promises"
import type { Host, Response } from "../../../Sources/KeyScribe/Resources/ExtensionConnector/core.ts"

export type FakeRequest = {
  at: number
  path: string
  body: any
  auth: string
  socketPath: string
  settled: boolean
  cancelled: boolean
  answer: (status: number, text?: string) => void
  refuse: () => void
  fail: (why: string) => void
}

type Options = {
  now?: number
  pid?: number
  watches?: boolean
  settingsPath?: string
  token?: string
  config?: Partial<typeof defaults>
}

const defaults = {
  protocol: 2, socketPath: "/tmp/ks.sock", tokenPath: "/tmp/ks-token", readyPath: "/tmp/ks-ready.json",
  installation: "I1", plugin: "keyscribe-dev", environmentKeys: [] as string[],
  focusDefinitions: [] as { id: string; requiresEnv: string[]; argv: string[] }[],
}

export function fakeApp(options: Options = {}) {
  const config = { ...defaults, ...options.config }
  const settingsPath = options.settingsPath ?? "/plugin/keyscribe.json"
  const token = options.token ?? "secret"
  const requests: FakeRequest[] = []
  const watching: Array<{ folder: string; fn: () => void; broken: () => void; closed: boolean }> = []
  let onWatch: (() => void) | null = null
  const execs: string[][] = []
  const env: Record<string, string | undefined> = {}
  let execCode = 0
  let autoEvents = false
  const unreadable: Record<string, string | undefined> = {}
  const files: Record<string, string | undefined> = {
    [settingsPath]: JSON.stringify(config),
    [config.tokenPath]: `${token}\n`,
  }
  const fileReads: string[] = []
  const images: Record<string, string> = {}
  const timers: Array<{ at: number; fn: () => void; id: number }> = []
  let timerId = 0
  let now = options.now ?? 1_000_000
  const host: Host = {
    pid: options.pid ?? 4242,
    now: () => now,
    env: (name) => env[name],
    read: async (path) => {
      fileReads.push(path)
      if (unreadable[path]) throw new Error(unreadable[path])
      const text = files[path]
      if (text === undefined) throw new Error("ENOENT")
      return text
    },
    readBase64: async (path) => {
      fileReads.push(path)
      const data = images[path]
      if (data === undefined) throw new Error("ENOENT")
      return data
    },
    after: (ms, fn) => {
      const id = ++timerId
      timers.push({ at: now + ms, fn, id })
      return () => {
        const index = timers.findIndex((t) => t.id === id)
        if (index >= 0) timers.splice(index, 1)
      }
    },
    exec: async (command, args) => {
      execs.push([command, ...args])
      return { code: execCode }
    },
    ...(options.watches ? {
      watch: (folder: string, fn: () => void, broken: () => void) => {
        const watch = { folder, fn, broken, closed: false }
        watching.push(watch)
        onWatch?.()
        return () => { watch.closed = true }
      },
    } : {}),
    post: (socketPath, path, body, token) => {
      let resolve: (r: Response) => void = () => {}
      let reject: (e: Error) => void = () => {}
      const response = new Promise<Response>((res, rej) => { resolve = res; reject = rej })
      const request: FakeRequest = {
        at: now, path, body: JSON.parse(body), auth: token, socketPath, settled: false, cancelled: false,
        answer: (status, text = "{}") => {
          if (request.settled) return
          request.settled = true
          resolve({ status, ok: status >= 200 && status < 300, text })
        },
        refuse: () => {
          request.fail("connect ECONNREFUSED")
        },
        fail: (why) => {
          if (request.settled) return
          request.settled = true
          reject(new Error(why))
        },
      }
      requests.push(request)
      if (autoEvents && path === "/event") queueMicrotask(() => { if (!request.settled) request.answer(200) })
      return {
        response,
        cancel: () => {
          if (request.settled) return
          request.settled = true
          request.cancelled = true
          reject(new Error("cancelled"))
        },
      }
    },
  }

  const settle = async () => { await immediate() }
  const advance = async (ms: number) => {
    const end = now + ms
    for (;;) {
      await settle()
      const due = timers.filter((t) => t.at <= end).sort((a, b) => a.at - b.at || a.id - b.id)[0]
      if (!due) break
      timers.splice(timers.indexOf(due), 1)
      now = Math.max(now, due.at)
      due.fn()
    }
    now = end
    await settle()
  }
  const open = (path?: string) => requests.filter((r) => !r.settled && (!path || r.path === path))
  const events = () => requests.filter((r) => r.path === "/event").map((r) => r.body)
  const ops = () => events().map((b) => b.op)
  const replies = () => events().filter((b) => ["ack", "submitted", "refused", "focused"].includes(b.op))

  async function acceptHello() {
    const hello = open("/event")[0]
    assert.ok(hello, "no hello was sent")
    assert.equal(hello.body.op, "hello")
    hello.answer(200)
    autoEvents = true
    await settle()
    assert.equal(open("/poll").length, 1)
    return hello.body
  }

  async function deliver(commands: any[]) {
    open("/poll")[0].answer(200, JSON.stringify(commands))
    await settle()
  }

  async function answerEvents() {
    for (let i = 0; i < 100 && open("/event").length; i++) {
      open("/event")[0].answer(200)
      await settle()
    }
  }

  const ready = (launch?: string, protocol = config.protocol) => {
    files[config.readyPath] = launch === undefined ? undefined : JSON.stringify({ launch, protocol })
  }
  const readyChecks = () => fileReads.filter((p) => p === config.readyPath).length
  ready("L1")
  return {
    host, config, settingsPath, token, requests, watching, execs, env, files, fileReads, unreadable, images, timers,
    set onWatch(fn: (() => void) | null) { onWatch = fn },
    set autoEvents(value: boolean) { autoEvents = value },
    get timersMade() { return timerId },
    get now() { return now },
    set now(value: number) { now = value },
    set execCode(code: number) { execCode = code },
    settle, advance, open, events, ops, replies, acceptHello, deliver, answerEvents, ready, readyChecks,
  }
}
