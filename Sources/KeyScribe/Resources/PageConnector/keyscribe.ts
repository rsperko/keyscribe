export type Response = { status: number; ok: boolean; text: string }
export type Exchange = { response: Promise<Response>; cancel: () => void }
export type Host = {
  pid: number
  now: () => number
  read: (path: string) => Promise<string>
  readBase64: (path: string) => Promise<string>
  after: (ms: number, fn: () => void) => () => void
  post: (socketPath: string, path: string, body: string, token: string) => Exchange
  random: () => string
  log: (message: string) => void
  watch?: (folder: string, changed: () => void, broken: () => void) => (() => void) | null
}
export type Id = number | string
export type Summary = { id: Id; title?: string; named: boolean; cwd: string; busy: boolean }
export type Image = { data: string; mimeType: string; path: string }
export class Unanswered extends Error {}

export type Agent = {
  kind: string
  name: string
  version: string
  home: string
  port?(): number | undefined
  features: string[]
  list(): Summary[]
  senderOf(kind: string): string | null | undefined
  unavailable?(id: Id): string | undefined
  submit(id: Id, text: string, images: Image[], requestId: string, stillWanted: () => boolean): Promise<Id | null>
}
export type Waiting = { kind?: string; title?: string; detail?: string }
export type ReadAloud = boolean | "quiet" | null
export type PageReport = {
  page: string
  seq?: number
  focused: boolean
  conversation: Id | null
  draft: boolean
  newConversation?: boolean
  parent?: Id
  pageConversation?: Id | null
  problem?: string
  shown?: Id[]
  choices?: Id[]
  read?: string
  reads?: boolean
  view?: PageView
}
export type PageView = { hasFocus: boolean; visibility: string; active?: string; role?: string }
export type Unfocused = { unfocused: true; view: PageView }
export type ReadAnswer = {
  focused: boolean; conversation: Id | null; newConversation?: boolean; pageConversation?: string; problem?: string; disconnected?: Id
  seq?: number; choices?: Id[]
}
export type ComposeAsk = { id: string; kind?: "start" | "read"; conversation: Id; text: string }
export type Watch = { asking?: boolean; labelsOf?: unknown; labels?: unknown }
type Waiter = { answer: (ask: ComposeAsk | null) => void; asking: boolean; ids: Id[]; known: string }
export type StartResult = { sent: boolean; withDraft?: boolean; reason?: string; detail?: string }
export type Config = {
  protocol: number
  socketPath: string
  tokenPath: string
  readyPath: string
  installation: string
  setup: string
  version?: string
  appName?: string
  plugin?: string
}

type Turn = { id: string; input?: { entry: Id; from?: string; prompt?: string } }
type Member = {
  helloed: boolean
  greeting: boolean
  helloFailures?: number
  retryAt?: number
  resay: boolean
  quiet: boolean
  busy: boolean
  title?: string
  label?: string
  turn: Turn | null
  answer: string
  answered: boolean
  failed: string | null
  waiting: Waiting | null
  prompts: number
  chain: Promise<void>
}
type Delivery = {
  id: string
  conversation: Id
  prompt: string
  steer: boolean
  submission: Id | null
  entry: Id | null
  matched: boolean
  state: "holding" | "handed" | "seen" | "refused"
  reason?: string
  turn?: string
  handedAt?: number
  seenAt?: number
  withDraft?: boolean
}
type Placed = { conversation: Id; turn: string; started: boolean }
type Join = { ask: ComposeAsk; page: string; started: boolean; stop: () => void; draft: (text: string | null) => void; sent?: (ok: boolean) => void }
type PendingStart = { ask: ComposeAsk; page: string; picked: boolean; stop: () => void; finish: (result: StartResult) => void }
type Command = {
  op?: unknown; id?: unknown; expectedSession?: unknown; text?: unknown; expiresAt?: unknown; images?: unknown; merge?: unknown; request?: unknown
  expectedPrompts?: unknown
}

const labelLimit = 200
const answerLimit = 8 * 1024
const eventDeadline = 2000
const pollDeadline = 310000
const backoff = [10000, 30000, 60000]
const quickRetry = 1000
const freshFor = 5000
const greetingLimit = 8
const deliveryLimit = 64
const recentLimit = 64
const pageSilence = 15000

type Seen = { focused: boolean; reads: boolean; view?: PageView }
const awayButVisible = (p: Seen) => p.reads && !p.focused && p.view?.visibility === "visible" && p.view.hasFocus === false
const silenceOf = (p: Seen) => awayButVisible(p) ? shownFor : pageSilence
const awayLimit = 64
const labelsAsked = 16
const shownRetry = 5000
const readAloudDeadline = 4000
const composeStart = 1000
const composeDeadline = 6000
const composeWait = 25000
const waitingTitleLimit = 300
const waitingDetailLimit = 1000
const maxImages = 8
const idLimit = 200

function boundedAnswer(text: string): string {
  const gap = "\n[…]\n"
  let budget = answerLimit
  let cut = text
  while (JSON.stringify(cut).length > answerLimit) {
    budget = Math.floor(budget * 0.75)
    const head = Math.floor(budget / 3)
    cut = text.slice(0, head) + gap + text.slice(text.length - Math.max(0, budget - head - gap.length))
  }
  return cut
}

export function promptDigest(text: string): string {
  const plain = (text.startsWith("​") ? text.slice(1) : text).trim()
  let hash = 0xcbf29ce484222325n
  for (const byte of new TextEncoder().encode(plain)) hash = ((hash ^ BigInt(byte)) * 0x100000001b3n) & 0xffffffffffffffffn
  return hash.toString(16).padStart(16, "0")
}

export function runsAsCommand(text: string): boolean {
  return /^[/!]/.test(text.trimStart())
}

export function joined(draft: string, text: string): string {
  return draft + (/\s$/.test(draft) ? "" : " ") + text
}

export function appNameOf(config: { appName?: string } | null | undefined): string {
  return config?.appName?.trim() || "the voice app"
}

export function readAloudToolName(plugin: string): string {
  return `${plugin.replace(/[^A-Za-z0-9]+/g, "_")}_tell_me_when_done`
}

export function readAloudReply(app: string, answer: ReadAloud): string {
  if (answer === true) return `${app} will report your final reply when this turn ends. Say so in one short sentence and continue.`
  if (answer === false) return `Read Agent Replies Aloud is off in ${app}. Tell the user to turn on Read Agent Replies Aloud in ${app}’s Agent settings and ask again. Nothing will be reported.`
  if (answer === "quiet") return `This conversation is disconnected from ${app}. Tell the user to reconnect it in ${app}’s Agent settings. Nothing will be reported.`
  return `${app} didn’t confirm the request, so the reply may not be reported. Tell the user.`
}

export function commandAnswer(app: string, cancelling: boolean, answer: ReadAloud, running: boolean): string {
  if (answer === "quiet") return `This conversation is disconnected from ${app}. Reconnect it in ${app}’s Agent settings.`
  if (answer === null) return cancelling ? `${app} didn’t confirm the cancel.` : `${app} didn’t confirm the request, so you may not get this reply.`
  if (cancelling) return `${app} won’t report this reply.`
  if (answer === false) return `Read Agent Replies Aloud is off. Turn on Read Agent Replies Aloud in ${app}’s Agent settings.`
  return running ? `${app} will report the result of this work.` : `${app} will report your next reply.`
}

export function waitingFor(text: string, questions: unknown): Waiting {
  const first: any = Array.isArray(questions) ? questions[0] : undefined
  const asked = typeof first?.text === "string" && first.text.trim() ? first.text : text
  const title = asked.trim().slice(0, waitingTitleLimit)
  const options: string[] = Array.isArray(first?.options)
    ? first.options.map((option: any) => option?.label).filter((label: unknown): label is string => typeof label === "string" && label.trim() !== "")
    : []
  const found: Waiting = { kind: options.length ? "select" : "input" }
  if (title) found.title = title
  if (options.length) found.detail = options.join(", ").slice(0, waitingDetailLimit)
  return found
}

function key(conversation: Id, instance: string): string {
  return String(conversation).replace(/%/g, "%25").replace(/@/g, "%40") + "@" + instance
}

function said(error: unknown): string {
  return (error instanceof Error ? error.message : String(error)).trim().slice(0, 500)
}

export function isId(value: unknown): value is Id {
  return typeof value === "string" ? value !== "" && value.length <= idLimit : Number.isSafeInteger(value) && (value as number) > 0
}

function remember<K, V>(map: Map<K, V>, key: K, value: V) {
  map.delete(key)
  map.set(key, value)
  for (const old of map.keys()) {
    if (map.size <= recentLimit) break
    map.delete(old)
  }
}

export type TypingTarget = { kind: "conversation"; id: Id } | { kind: "newSideChat"; parent: Id } | { kind: "none" }

export function typingTarget(
  editors: Array<{ id: Id; active: boolean; sideMode?: boolean }>, blocked: boolean, elsewhere = false
): TypingTarget {
  if (blocked || elsewhere) return { kind: "none" }
  const active = editors.filter(editor => editor.active)
  const chosen = active.length === 1 ? active[0] : editors.length === 1 ? editors[0] : undefined
  if (!chosen) return { kind: "none" }
  return chosen.sideMode ? { kind: "newSideChat", parent: chosen.id } : { kind: "conversation", id: chosen.id }
}

const textInputs = new Set(["text", "search", "email", "url", "tel", "password", "number"])

export function typesText(element: {
  tagName: string; type?: string; role?: string | null; isContentEditable?: boolean; disabled?: boolean; readOnly?: boolean
} | null): boolean {
  if (!element || element.disabled || element.readOnly) return false
  if (element.tagName === "TEXTAREA") return true
  if (element.tagName === "INPUT") return textInputs.has((element.type || "text").toLowerCase())
  return element.isContentEditable === true || element.role === "textbox"
}

export function composerProblem(agent: string, state: { blocked: boolean; elsewhere: boolean; editors: number; home: boolean }): string {
  if (state.blocked) return `A dialog covers ${agent}’s composer.`
  if (state.elsewhere) return `The box with focus in ${agent} is not a conversation’s message box. `
    + (state.editors > 0 ? "Click in a message box, or say the conversation’s name." : "Open a conversation, or say its name.")
  if (state.editors > 1) return severalComposers(agent, [])
  if (!state.home) return `What ${agent} shows has no message box. Open a conversation, or say its name.`
  return `${agent}’s composer is not ready.`
}

export function severalComposers(agent: string, names: string[]): string {
  return names.length > 1
    ? `${agent} shows several message boxes (${names.join(", ")}). Click in the one to use, or say its name.`
    : `${agent} shows several message boxes. Click in the one to use.`
}

export function typingConversation(editors: Array<{ id: Id; active: boolean; sideMode?: boolean }>, blocked: boolean): Id | null {
  const target = typingTarget(editors, blocked)
  return target.kind === "conversation" ? target.id : null
}

export const traceLimit = 4000
export const shownLimit = 64
export const shownPages = 16
export const shownFor = 150_000
export const readDeadline = 500
export const readLongest = 15_000

export function readWithin(within: unknown): number {
  return typeof within === "number" && Number.isFinite(within) ? Math.min(Math.max(within, readDeadline), readLongest) : readDeadline
}

export function shownIds(ids: unknown): Id[] {
  return Array.isArray(ids) ? [...new Set(ids.filter(isId))].slice(0, shownLimit) : []
}

const numbered = (ids: Id[]) => ids.filter((id) => typeof id === "number")

export function automatedBrowser(browser: { webdriver?: boolean; userAgent: string }): boolean {
  return browser.webdriver === true || /HeadlessChrome\//.test(browser.userAgent)
}

export function namedByUser(title: string | undefined, generatedTitle: string | undefined): boolean {
  return title !== undefined && title !== generatedTitle
}

export function keyscribe(agent: Agent, host: Host, loadConfig: () => Promise<Config | null>) {
  const connection = `${agent.kind}-` + host.random()
  const members = new Map<Id, Member>()
  const deliveries = new Map<string, Delivery>()
  const placements = new Map<Id, Id>()
  const inputs = new Map<Id, Placed>()
  const pages = new Map<string, {
    conversation: Id | null; draft: boolean; newConversation: boolean; parent?: Id; pageConversation?: string
    focused: boolean; focusedAt: number; seenAt: number; problem?: string; seq?: number; choices: Id[]; reads: boolean; view?: PageView
  }>()
  const shownBy = new Map<string, { ids: Id[]; until: number; seq?: number }>()
  const joins = new Map<string, Join>()
  const starts = new Map<string, PendingStart>()
  const waiters = new Map<string, Waiter>()
  let config: Config | null = null
  let token = ""
  let launch: string | null = null
  let refusedLaunch: string | null = null
  let connected = false
  let connecting = false
  let stopped = false
  let failures = 0
  let retry: (() => void) | null = null
  let epoch = 0
  let upSince: number | undefined
  let quickSpent = false
  let regreet: (() => void) | null = null
  let polledKey = ""
  let unwatch: (() => void) | null = null
  let watchBroken = false
  let recheck = false
  let pollAcks = false
  let acked: Array<{ request: string; instance: string }> = []
  let polling: { cancel: () => void } | null = null
  let focusings = 0
  let turns = 0
  let wanted: Id | null = null
  let wantedDraft = false
  let wantedNew = false
  let wantedPage: string | undefined
  let wantedProblem: string | undefined
  let told: Id | null | undefined
  let toldDraft = false
  let toldNew = false
  let toldPage: string | undefined
  let toldProblem: string | undefined
  let toldDisconnected: Id | null = null
  let toldVisible = ""
  let toldUnfocused = ""
  let wantedChoices: Id[] = []
  let wantedSeq: number | undefined
  const reads = new Map<string, { page: string | null; answer: (answer: ReadAnswer | null) => void }>()
  let telling = false
  let retelling: (() => void) | null = null
  let sweeping: (() => void) | null = null

  const instanceOf = (id: Id) => `${connection}/${id}`
  const sessionOf = (id: Id) => key(id, agent.home)
  const memberOf = (session: unknown) => [...members.keys()].find((id) => sessionOf(id) === session)
  const newTurn = () => `${connection}.${++turns}`

  function post(path: string, body: object, deadline: number): Promise<Response | null> {
    return send(path, body, deadline).then((answer) => (typeof answer === "string" ? null : answer))
  }

  function send(path: string, body: object, deadline: number): Promise<Response | string> {
    if (!config || stopped) return Promise.resolve("stopped")
    const exchange = host.post(config.socketPath, path, JSON.stringify(body, (_key, value) => (typeof value === "string" ? value.toWellFormed() : value)), token)
    let late = false
    const clear = host.after(deadline, () => { late = true; exchange.cancel() })
    return exchange.response.then(
      (response) => { clear(); return response },
      (error) => { clear(); return late ? `no answer in ${deadline} ms` : said(error) })
  }

  function schedule(quick = false) {
    if (stopped || retry) return
    const delay = quick ? quickRetry : backoff[Math.min(failures, backoff.length - 1)]
    if (!quick) failures += 1
    retry = host.after(delay, () => {
      retry = null
      void connect()
    })
  }

  function wake() {
    if (stopped || connected) return
    if (connecting) {
      recheck = true
      return
    }
    retry?.()
    retry = null
    void connect()
  }

  function watchReady(readyPath: string) {
    if (unwatch || watchBroken || !host.watch) return
    unwatch = host.watch(readyPath.slice(0, readyPath.lastIndexOf("/")), wake, () => {
      unwatch = null
      watchBroken = true
      if (!connected && !connecting) schedule()
    })
    if (!unwatch) watchBroken = true
  }

  function fail(why: string, next = "trying again later") {
    const lasted = connected && upSince !== undefined && host.now() - upSince >= freshFor
    if (lasted) {
      quickSpent = false
      failures = 0
    }
    const quick = connected && !lasted && !quickSpent
    if (quick) quickSpent = true
    if (connected) host.log(`lost the connection to the app (${why}); ${next}`)
    connected = false
    acked = []
    polling?.cancel()
    polling = null
    forgetGreetings()
    relabel()
    schedule(quick)
  }

  function turnedAway(status: number) {
    refusedLaunch = launch
    fail(`it refused this extension with ${status}`, "trying again when the app next starts. If it stays refused, install the extension again from the app's settings")
  }

  function forgetGreetings() {
    epoch += 1
    upSince = undefined
    regreet?.()
    regreet = null
    for (const m of members.values()) {
      if (m.greeting) m.resay = true
      m.greeting = false
      m.helloFailures = undefined
      m.retryAt = undefined
    }
  }

  function stop(reason?: string) {
    if (stopped) return
    if (reason) host.log(reason)
    stopped = true
    for (const read of [...reads.values()]) read.answer(null)
    acked = []
    connected = false
    polling?.cancel()
    polling = null
    retry?.()
    retry = null
    forgetGreetings()
    unwatch?.()
    unwatch = null
    sweeping?.()
    sweeping = null
    retelling?.()
    retelling = null
    for (const join of [...joins.values()]) finishJoin(join.ask.id, false)
    for (const pending of [...starts.values()]) finishStart(pending.ask.id, { sent: false, reason: "gone" })
    for (const waiter of waiters.values()) waiter.answer(null)
    waiters.clear()
  }

  async function connect() {
    if (stopped || connecting || connected) return
    connecting = true
    let proceeding = false
    try {
      if (!config) {
        config = await loadConfig()
        if (stopped) return
        if (!config) return stop("its settings file is missing; install it again from the app's settings")
      }
      watchReady(config.readyPath)
      recheck = false
      let ready: any
      try {
        ready = JSON.parse(await host.read(config.readyPath))
      } catch {
        ready = null
      }
      if (stopped) return
      const running = ready && typeof ready.launch === "string"
      if (running && ready.launch !== refusedLaunch && ready.protocol !== config.protocol) {
        refusedLaunch = ready.launch
        host.log("the app speaks another protocol; trying again when it next starts. If this stays, update the extension from the app's settings")
      }
      if (!running || ready.launch === refusedLaunch) {
        if (!running && failures === 0) host.log("the app is not running; waiting for it")
        if (unwatch) {
          failures += 1
          return
        }
        return schedule()
      }
      token = (await host.read(config.tokenPath)).trim()
      if (ready.launch !== launch) {
        for (const m of members.values()) m.helloed = false
        failures = 0
        quickSpent = false
      }
      launch = ready.launch
      proceeding = true
    } catch {
      return schedule()
    } finally {
      connecting = false
      if (recheck && !proceeding && !stopped) {
        recheck = false
        retry?.()
        retry = null
        void connect()
      }
    }
    if (stopped) return
    connected = true
    host.log("connected to the app")
    relabel()
    await greetAll()
  }

  const owes = (m: Member) => (!m.helloed || m.resay) && !m.greeting

  async function greetAll() {
    const run = epoch
    const now = host.now()
    const due = [...members.keys()].filter((id) => {
      const m = members.get(id)!
      return owes(m) && (m.retryAt === undefined || m.retryAt <= now)
    })
    const results: Array<"ok" | "gone" | number | { failed: string; first: boolean }> = []
    const cwds = new Map(agent.list().map((s) => [s.id, s.cwd]))
    let next = 0
    const worker = async () => {
      while (next < due.length && !stopped && epoch === run) {
        const id = due[next++]
        const m = members.get(id)
        if (!m || !owes(m) || (m.retryAt !== undefined && m.retryAt > host.now())) continue
        results.push(await greet(id, cwds, run))
      }
    }
    await Promise.all(Array.from({ length: Math.min(greetingLimit, due.length) }, worker))
    if (!connected || stopped || epoch !== run) return
    const refused = results.find((r) => typeof r === "number")
    if (refused !== undefined) return turnedAway(refused)
    const failed = results.find((r): r is { failed: string; first: boolean } => typeof r === "object")
    const all = [...members.values()]
    if (failed && !all.some((m) => m.helloed || m.greeting)) return fail(failed.failed)
    const first = results.find((r): r is { failed: string; first: boolean } => typeof r === "object" && r.first)
    if (first) host.log(`a conversation could not say hello (${first.failed}); trying it again`)
    if (upSince === undefined && all.some((m) => m.helloed)) upSince = host.now()
    if (results.includes("ok")) {
      told = undefined
      tell()
    }
    repoll()
    greetLater()
  }

  function greetLater() {
    regreet?.()
    regreet = null
    if (!connected || stopped) return
    const waiting = [...members.values()].filter((m) => owes(m) && m.retryAt !== undefined).map((m) => m.retryAt!)
    if (!waiting.length) return
    regreet = host.after(Math.max(0, Math.min(...waiting) - host.now()), () => {
      regreet = null
      if (connected && !stopped) void greetAll()
    })
  }

  function retryLater(m: Member): boolean {
    const tries = (m.helloFailures ?? 0) + 1
    m.helloFailures = tries
    m.retryAt = host.now() + (tries === 1 ? quickRetry : backoff[Math.min(tries - 2, backoff.length - 1)])
    return tries === 1
  }

  async function greet(id: Id, cwds: Map<Id, string>, run: number): Promise<"ok" | "gone" | number | { failed: string; first: boolean }> {
    const m = members.get(id)
    if (!m || !config) return "gone"
    m.greeting = true
    m.resay = false
    const greetedPrompts = m.prompts
    const greetedTitle = m.title
    const greetedWaiting = JSON.stringify(m.waiting ?? null)
    const answer = await send("/event", {
      op: "hello", protocol: config.protocol, agent: agent.kind, agentVersion: agent.version, codeVersion: config.version,
      instance: instanceOf(id), session: sessionOf(id), pid: host.pid, features: agent.features, idle: !m.busy, gap: true, connection,
      installation: config.installation, cwd: cwds.get(id), prompts: greetedPrompts,
      ...(agent.port?.() ? { port: agent.port() } : {}),
      ...(greetedTitle ? { title: greetedTitle } : {}),
      ...(m.waiting ? { waiting: m.waiting } : {}),
      ...(m.turn ? { turn: m.turn.id } : {}),
    }, eventDeadline)
    if (epoch !== run) return "gone"
    m.greeting = false
    if (members.get(id) !== m) return "gone"
    const failed = (why: string) => {
      m.resay = true
      return { failed: why, first: retryLater(m) }
    }
    if (typeof answer === "string") return failed(answer ? `hello failed: ${answer}` : "hello got no answer")
    const response = answer
    if (response.status === 0) return failed("hello got no answer")
    if (response.status === 403 || response.status === 426) return response.status
    if (!response.ok) return failed(`hello answered ${response.status}`)
    m.helloFailures = undefined
    m.retryAt = undefined
    try {
      const answer = JSON.parse(response.text)
      m.quiet = answer?.quiet === true
      pollAcks = answer?.acks === true
    } catch {
      m.quiet = false
    }
    m.helloed = true
    relabel()
    if (!m.quiet && m.prompts > greetedPrompts) {
      const prompts = m.prompts
      report(id, () => ({ op: "typed", session: sessionOf(id), prompts }))
    }
    if (!m.quiet && m.title !== greetedTitle) {
      const text = m.title ?? ""
      report(id, () => ({ op: "title", session: sessionOf(id), text }))
    }
    if (!m.quiet && JSON.stringify(m.waiting ?? null) !== greetedWaiting) {
      const now = m.waiting
      report(id, () => (now ? { op: "waiting", session: sessionOf(id), waiting: now } : { op: "waiting", session: sessionOf(id) }), true)
    }
    if (!m.quiet && m.turn?.input) {
      const turn = m.turn
      report(id, () => (m.turn === turn && turn.input ? { op: "turnStarted", session: sessionOf(id), turn: turn.id, prompt: turn.input.prompt } : null))
    }
    return "ok"
  }

  function pollList() {
    return [...members.entries()].filter(([, m]) => m.helloed).map(([id]) => ({ session: sessionOf(id), instance: instanceOf(id) }))
  }

  function pollKey(list: Array<{ session: string }>) {
    return list.map((m) => m.session).join("\n")
  }

  function repoll() {
    const list = pollList()
    if (polling && connected && !stopped && pollKey(list) === polledKey) return
    polling?.cancel()
    polling = null
    if (!connected || stopped || !config) return
    polledKey = pollKey(list)
    if (!list.length) return
    let cancelled = false
    const acks = acked.slice()
    const exchange = host.post(
      config.socketPath, "/poll", JSON.stringify({ members: list, connection, wait: pollDeadline / 1000, ...(acks.length ? { acks } : {}) }), token)
    let late = false
    const clear = host.after(pollDeadline, () => { late = true; exchange.cancel() })
    const current = { cancel: () => { cancelled = true; clear(); exchange.cancel() } }
    polling = current
    exchange.response.then((response) => ({ response, error: "" }), (error) => ({ response: null, error: late ? `no answer in ${pollDeadline} ms` : said(error) })).then(({ response, error }) => {
      clear()
      if (cancelled || polling !== current) return
      polling = null
      if (response) acked.splice(0, acks.length)
      void commanded(response, error)
    })
  }

  async function commanded(response: Response | null, error = "") {
    if (stopped) return
    if (!response || response.status === 0) return fail(error ? `poll failed: ${error}` : "poll got no answer")
    if (response.status !== 200 && response.status !== 409) return fail(`poll answered ${response.status}`)
    if (response.status === 409) {
      for (const m of members.values()) m.helloed = false
      return greetAll()
    }
    let parsed: any
    try {
      parsed = JSON.parse(response.text)
    } catch {
      return fail("poll answer unreadable")
    }
    const commands: Command[] = Array.isArray(parsed) ? parsed : Array.isArray(parsed?.commands) ? parsed.commands : []
    if (commands.some((c) => c && c.op === "retire")) return stop("the app retired this extension")
    const readmitted: Id[] = []
    const ids = new Map<unknown, Id>([...members.keys()].map((id) => [sessionOf(id), id]))
    for (const command of commands) {
      const id = ids.get(command?.expectedSession)
      if (id === undefined || typeof command.id !== "string") continue
      const m = members.get(id)!
      if (command.op === "quiet" || command.op === "admit") {
        m.quiet = command.op === "quiet"
        told = undefined
        if (command.op === "admit") readmitted.push(id)
      }
      if (command.op === "status" && typeof command.text === "string") m.label = command.text.slice(0, labelLimit)
      if (pollAcks) acked.push({ request: command.id, instance: instanceOf(id) })
      else reply(id, { op: "ack", request: command.id })
      if (command.op === "submit") void submit(id, command)
      else if (command.op === "start") void startFromPage(id, command)
      else if (command.op === "check") check(id, command)
      else if (command.op === "focus") reply(id, { op: "refused", request: command.id, reason: "unsupported" })
    }
    const unknown: string[] = Array.isArray(parsed?.unknown) ? parsed.unknown : []
    for (const [id, m] of members) if (unknown.includes(instanceOf(id)) || readmitted.includes(id)) m.helloed = false
    relabel()
    if (unknown.length || readmitted.length) return greetAll()
    tell()
    repoll()
  }

  function reply(id: Id, body: object) {
    void post("/event", { ...body, instance: instanceOf(id), connection }, eventDeadline)
  }

  function report(id: Id, body: () => object | null, state = false) {
    const m = members.get(id)
    if (!m) return
    const rehello = () => {
      if (stopped || members.get(id) !== m) return
      m.resay = true
      m.chain = m.chain.then(() => {
        if (connected && !stopped && m.resay) void greetAll()
      })
    }
    m.chain = m.chain.then(async () => {
      if (stopped || m.quiet || !m.helloed) return
      if (!connected) return state ? rehello() : undefined
      const event = body()
      if (!event || stopped || !m.helloed || m.quiet) return
      const response = await post("/event", { ...event, instance: instanceOf(id), connection }, eventDeadline)
      if (response?.status === 409 && members.get(id) === m) {
        m.helloed = false
        if (connected) void greetAll()
      } else if (state && !response?.ok) rehello()
    })
  }

  function refuse(id: Id, delivery: Delivery, reason: string, detail?: string) {
    delivery.state = "refused"
    delivery.reason = reason
    reply(id, { op: "refused", request: delivery.id, reason, ...(detail ? { detail } : {}) })
  }

  function receipt(id: Id, delivery: Delivery) {
    reply(id, {
      op: "submitted", request: delivery.id, turn: delivery.turn ?? "", handedAt: delivery.handedAt, seenAt: delivery.seenAt,
      ...(delivery.withDraft ? { withDraft: true } : {}),
    })
  }

  async function attached(paths: unknown): Promise<Image[]> {
    if (!Array.isArray(paths)) return []
    const read = await Promise.all(paths.slice(0, maxImages).map(async (path) => {
      if (typeof path !== "string" || !path.toLowerCase().endsWith(".png")) return null
      try {
        return { data: await host.readBase64(path), mimeType: "image/png", path }
      } catch {
        return null
      }
    }))
    return read.filter((image): image is Image => image !== null)
  }

  function held(id: Id, command: Command): string | null {
    const m = members.get(id)
    if (!m || !m.helloed || memberOf(command.expectedSession) !== id) return "sessionChanged"
    if (m.quiet) return "disconnected"
    if (!(host.now() < (typeof command.expiresAt === "number" ? command.expiresAt : 0))) return "expired"
    if (typeof command.expectedPrompts === "number" && command.expectedPrompts !== m.prompts) return "typedSince"
    return null
  }

  async function submit(id: Id, command: Command) {
    const text = typeof command.text === "string" ? command.text : ""
    const delivery: Delivery = { id: command.id as string, conversation: id, prompt: promptDigest(text), steer: false, submission: null, entry: null, matched: false, state: "holding" }
    remember(deliveries, delivery.id, delivery)
    const images = await attached(command.images)
    const first = held(id, command)
    if (first) return refuse(id, delivery, first)
    let send = text
    let joining = false
    if (command.merge === true && !images.length && !runsAsCommand(text)) {
      const page = shownPage(id)
      const draft = page ? await compose(page, { id: delivery.id, conversation: id, text }) : null
      if (draft !== null && draft.trim()) {
        if (runsAsCommand(draft)) {
          finishJoin(delivery.id, false)
          return refuse(id, delivery, "draft")
        }
        send = joined(draft, text)
        delivery.withDraft = true
        joining = true
      } else finishJoin(delivery.id, false)
    }
    const again = held(id, command)
    if (again) {
      finishJoin(delivery.id, false)
      return refuse(id, delivery, again)
    }
    delivery.steer = members.get(id)!.busy
    delivery.state = "handed"
    delivery.handedAt = host.now()
    let submission: Id | null
    try {
      submission = await agent.submit(id, send, images, delivery.id, () => held(id, command) === null)
    } catch (error) {
      finishJoin(delivery.id, false)
      if (error instanceof Unanswered || delivery.matched) return
      return refuse(id, delivery, said(error) || `${agent.name} refused the message.`)
    }
    if (submission === null) {
      finishJoin(delivery.id, false)
      return refuse(id, delivery, held(id, command) ?? "expired")
    }
    if (joining) finishJoin(delivery.id, true)
    delivery.submission = submission
    if (delivery.steer && delivery.state === "handed") arrived(delivery)
    const entry = placements.get(submission)
    if (entry !== undefined) match(delivery, entry)
  }

  async function startFromPage(id: Id, command: Command) {
    const requestId = command.id as string
    const text = typeof command.text === "string" ? command.text : ""
    if (!(host.now() < (typeof command.expiresAt === "number" ? command.expiresAt : 0))) {
      return reply(id, { op: "refused", request: requestId, reason: "expired" })
    }
    const shown = frontPage()
    if (!shown || !shown.newConversation || shown.parent === undefined) {
      return reply(id, { op: "refused", request: requestId, reason: "gone" })
    }
    if (members.get(shown.parent)?.quiet) {
      return reply(id, { op: "refused", request: requestId, reason: "disconnected" })
    }
    const result = await askStart(shown.page, { id: requestId, kind: "start", conversation: shown.parent, text })
    if (result.sent) {
      changed()
      return reply(id, { op: "submitted", request: requestId, turn: "", ...(result.withDraft ? { withDraft: true } : {}) })
    }
    reply(id, { op: "refused", request: requestId, reason: result.reason ?? "failed", ...(result.detail ? { detail: result.detail } : {}) })
  }

  function check(id: Id, command: Command) {
    const request = typeof command.request === "string" ? command.request : ""
    const delivery = deliveries.get(request)
    const state = delivery
      ? { state: delivery.state, reason: delivery.reason, turn: delivery.turn, handedAt: delivery.handedAt, seenAt: delivery.seenAt, withDraft: delivery.withDraft }
      : { state: "unknown" }
    reply(id, { op: "checked", request, check: command.id, ...state })
  }

  function match(delivery: Delivery, entry: Id) {
    if (delivery.matched || delivery.state === "refused") return
    delivery.entry = entry
    const seen = inputs.get(entry)
    if (!seen) return
    delivery.matched = true
    const id = delivery.conversation
    const turn = members.get(id)?.turn
    if (turn?.id === seen.turn && turn.input?.entry === entry) turn.input.prompt = delivery.prompt
    if (delivery.steer) {
      if (delivery.state === "handed") arrived(delivery)
      delivery.turn = seen.turn
      const prompt = delivery.prompt
      const request = delivery.id
      report(id, () => ({ op: "absorbed", session: sessionOf(id), turn: seen.turn, prompt, request }))
      return
    }
    delivery.turn = seen.turn
    arrived(delivery)
  }

  function arrived(delivery: Delivery) {
    if (delivery.state === "handed") {
      delivery.state = "seen"
      delivery.seenAt = host.now()
    }
    receipt(delivery.conversation, delivery)
  }

  function placed(submission: Id, entry: Id, requestId?: string) {
    remember(placements, submission, entry)
    const delivery = (requestId === undefined ? undefined : deliveries.get(requestId)) ?? [...deliveries.values()].find((d) => d.submission === submission)
    if (!delivery) return
    delivery.submission = submission
    match(delivery, entry)
  }

  function startTurn(id: Id, m: Member, prompt?: string): Turn {
    m.busy = true
    if (m.turn) return m.turn
    const turn: Turn = { id: newTurn() }
    m.turn = turn
    m.answer = ""
    m.answered = false
    m.failed = null
    report(id, () => ({ op: "turnStarted", session: sessionOf(id), turn: turn.id, ...(prompt ? { prompt } : {}) }))
    return turn
  }

  function input(id: Id, entry: Id, kind: string, text: string) {
    if (!members.has(id)) changed()
    const m = members.get(id)
    if (!m) return
    if (m.turn && m.answered) endTurn(id, m)
    const started = m.turn === null
    const prompt = promptDigest(text)
    const turn = startTurn(id, m, prompt)
    const from = agent.senderOf(kind)
    if (from === null) {
      if (!turn.input) turn.input = { entry, from: "other" }
    } else {
      turn.input = { entry, prompt, ...(from ? { from } : {}) }
    }
    remember(inputs, entry, { conversation: id, turn: turn.id, started })
    const delivery = [...deliveries.values()].find((d) => d.conversation === id && (d.entry === entry || (d.submission !== null && placements.get(d.submission) === entry)))
    if (delivery) return match(delivery, entry)
    if (from !== undefined) return
    m.prompts += 1
    const prompts = m.prompts
    report(id, () => ({ op: "typed", session: sessionOf(id), prompts }))
  }

  function replied(id: Id, text: string, stopReason: string | undefined) {
    const m = members.get(id)
    if (!m) return
    m.answered = false
    if (stopReason === "error" || stopReason === "aborted") {
      m.failed = stopReason
      m.answer = ""
      return
    }
    if (stopReason === "toolUse") return
    m.failed = null
    if (text.trim()) m.answer = text
    m.answered = m.answer !== ""
  }

  function askedLast(id: Id) {
    const m = members.get(id)
    if (!m?.waiting?.title || m.answer || m.failed) return
    const { kind, title, detail } = m.waiting
    m.answer = title + (detail ? (kind === "select" ? ` Choices: ${detail}.` : `${/[.!?]$/.test(title) ? "" : "."} ${detail}`) : "")
    m.answered = true
  }

  function endTurn(id: Id, m: Member) {
    m.busy = false
    const turn = m.turn
    m.turn = null
    if (!turn) return
    const reason = m.failed === "aborted" ? "aborted" : m.failed === "error" ? "error" : "complete"
    const answer = reason === "complete" ? boundedAnswer(m.answer) : ""
    m.answer = ""
    m.answered = false
    m.failed = null
    const after = turn.input ? { ...(turn.input.prompt ? { prompt: turn.input.prompt } : {}), ...(turn.input.from ? { from: turn.input.from } : {}) } : {}
    report(id, () => ({ op: "turnComplete", session: sessionOf(id), reason, answer, ...after }))
  }

  function changed() {
    if (stopped) return
    const seen = new Set<Id>()
    let added = false
    for (const summary of agent.list()) {
      seen.add(summary.id)
      const title = summary.named ? summary.title : undefined
      const m = members.get(summary.id)
      if (!m) {
        members.set(summary.id, {
          helloed: false, greeting: false, resay: false, quiet: false, busy: summary.busy, title,
          turn: summary.busy ? { id: newTurn() } : null, answer: "", answered: false, failed: null, waiting: null, prompts: 0, chain: Promise.resolve(),
        })
        added = true
        continue
      }
      if (title !== m.title) {
        m.title = title
        const id = summary.id
        report(id, () => ({ op: "title", session: sessionOf(id), text: title ?? "" }))
      }
      if (summary.busy && !m.busy) startTurn(summary.id, m)
      else if (!summary.busy && m.busy) endTurn(summary.id, m)
    }
    let removed = false
    for (const id of [...members.keys()]) {
      if (seen.has(id)) continue
      members.delete(id)
      removed = true
    }
    if (removed) relabel()
    if (!connected) return
    if (added) return void greetAll()
    if (removed) {
      tell()
      repoll()
    }
  }

  function waiting(open: Map<Id, Waiting>) {
    for (const [id, m] of members) {
      const now = open.get(id) ?? null
      if (JSON.stringify(now) === JSON.stringify(m.waiting)) continue
      m.waiting = now
      report(id, () => (now ? { op: "waiting", session: sessionOf(id), waiting: now } : { op: "waiting", session: sessionOf(id) }), true)
    }
  }

  function readAloud(id: Id, on = true): Promise<ReadAloud> {
    const m = members.get(id)
    if (!m) return Promise.resolve(null)
    const turn = m.turn?.id ?? ""
    return new Promise((answer) => {
      let done = false
      const resolve = (value: ReadAloud) => {
        if (done) return
        done = true
        clear()
        answer(value)
      }
      const clear = host.after(readAloudDeadline, () => resolve(null))
      m.chain = m.chain.then(async () => {
        if (done) return
        if (m.helloed && m.quiet) return resolve("quiet")
        if (!connected || stopped || !m.helloed || members.get(id) !== m) return resolve(null)
        const response = await post("/event", { op: "notify", session: sessionOf(id), turn, on, instance: instanceOf(id), connection }, readAloudDeadline)
        if (!response?.ok) return resolve(null)
        try {
          const parsed = JSON.parse(response.text)
          resolve(parsed?.quiet === true ? "quiet" : typeof parsed?.spoken === "boolean" ? parsed.spoken : null)
        } catch {
          resolve(null)
        }
      })
    })
  }

  async function command(id: Id, on: boolean): Promise<string> {
    const running = (members.get(id)?.turn ?? null) !== null
    return commandAnswer(appNameOf(config), !on, await readAloud(id, on), running)
  }

  function frontPage(): {
    page: string; conversation: Id | null; draft: boolean; newConversation: boolean; parent?: Id; pageConversation?: string; problem?: string
    seq?: number; choices: Id[]
  } | null {
    const now = host.now()
    for (const [page, p] of pages) if (!waiters.has(page) && now - p.seenAt > silenceOf(p)) pages.delete(page)
    let best: {
      page: string; conversation: Id | null; draft: boolean; newConversation: boolean; parent?: Id; pageConversation?: string
      focusedAt: number; problem?: string; seq?: number; choices: Id[]
    } | null = null
    for (const [page, p] of pages) if (p.focused && p.focusedAt > 0 && (!best || p.focusedAt > best.focusedAt)) best = { page, ...p }
    return best
  }

  function shownPage(id: Id): string | null {
    const front = frontPage()
    return front && front.conversation === id ? front.page : null
  }

  function reachable(id: Id | null | undefined): id is Id {
    const m = id === null || id === undefined ? undefined : members.get(id)
    return !!m && m.helloed && !m.quiet
  }

  function unavailableLine(id: Id): string {
    const app = appNameOf(config)
    const m = members.get(id)
    if (m?.quiet) return `${m.title ?? `The conversation ${agent.name} shows`} is disconnected from ${app}. Reconnect it in ${app}’s Agent settings.`
    return agent.unavailable?.(id) ?? `The conversation ${agent.name} shows isn’t connected to ${app} yet. Try again in a moment, or say its name.`
  }

  function shownOf(front: {
    conversation: Id | null; draft: boolean; newConversation: boolean; pageConversation?: string; problem?: string; choices: Id[]
  } | null): { target: Id | null; draft: boolean; newConversation: boolean; pageConversation?: string; problem?: string; disconnected: Id | null } {
    const wanted = front?.conversation ?? null
    const wantedNew = front?.newConversation ?? false
    const wantedProblem = front?.problem
    const target = !wantedProblem && !wantedNew && reachable(wanted) ? wanted : null
    const newConversation = !wantedProblem && wantedNew
    const draft = (target !== null || newConversation) && (front?.draft ?? false)
    const problem = !wantedNew && wanted !== null && !reachable(wanted)
      ? unavailableLine(wanted)
      : wantedProblem ? problemOf({ problem: wantedProblem, choices: front?.choices ?? [] }) : wantedProblem
    const pageConversation = target !== null || newConversation || problem ? front?.pageConversation : undefined
    const disconnected = !wantedProblem && !wantedNew && wanted !== null && members.get(wanted)?.quiet === true ? wanted : null
    return { target, draft, newConversation, pageConversation, problem, disconnected }
  }

  function tell() {
    if (!connected || stopped || telling || !config) return
    const { target, draft, newConversation, pageConversation, problem, disconnected } = shownOf({
      conversation: wanted, draft: wantedDraft, newConversation: wantedNew, pageConversation: wantedPage, problem: wantedProblem,
      choices: wantedChoices,
    })
    const shownNow = visible()
    const seen = JSON.stringify(shownNow)
    const away = target === null && !problem && !newConversation && disconnected === null && !frontPage() ? awayPages() : []
    const unfocused = away.length ? JSON.stringify(away) : ""
    if (told !== undefined && told === target && toldDraft === draft && toldNew === newConversation
      && toldPage === pageConversation && toldProblem === problem && toldDisconnected === disconnected && toldVisible === seen
      && toldUnfocused === unfocused) return
    const via = target ?? (reachable(told) ? told : [...members.keys()].find(reachable))
    if (via === undefined || via === null) {
      told = target
      toldDraft = draft
      toldNew = newConversation
      toldPage = pageConversation
      toldProblem = problem
      toldDisconnected = disconnected
      toldVisible = seen
      toldUnfocused = unfocused
      return
    }
    telling = true
    retelling?.()
    retelling = null
    const body = {
      op: "shown",
      ...(problem ? { problem } : {}),
      ...(newConversation ? { newConversation: true } : {}),
      ...(pageConversation ? { pageConversation } : {}),
      ...(disconnected !== null ? { disconnected: sessionOf(disconnected) } : {}),
      ...(away.length ? { away } : {}),
      ...(typeof wantedSeq === "number" ? { seq: wantedSeq } : {}),
      ...(numbered(wantedChoices).length ? { choices: numbered(wantedChoices) } : {}),
      session: sessionOf(via), on: target !== null, draft, instance: instanceOf(via), connection,
      visible: shownNow.map(sessionOf),
    }
    void post("/event", body, eventDeadline).then((response) => {
      telling = false
      if (response?.ok) {
        told = target
        toldDraft = draft
        toldNew = newConversation
        toldPage = pageConversation
        toldProblem = problem
        toldDisconnected = disconnected
        toldVisible = seen
        toldUnfocused = unfocused
        return tell()
      }
      if (response?.status === 409 && members.get(via)) {
        members.get(via)!.helloed = false
        return void greetAll()
      }
      if (!stopped && !retelling) retelling = host.after(shownRetry, () => { retelling = null; tell() })
    })
  }

  function noteShown(page: string, seq: number | undefined, ids: Id[]) {
    shownBy.delete(page)
    shownBy.set(page, { ids, until: host.now() + shownFor, seq })
    while (shownBy.size > shownPages) shownBy.delete(shownBy.keys().next().value!)
  }

  function lapse() {
    for (const [page, p] of shownBy) if (p.until <= host.now() && !waiters.has(page)) shownBy.delete(page)
  }

  function visible(): Id[] {
    lapse()
    const ids = new Set<Id>()
    for (const p of shownBy.values()) for (const id of p.ids) ids.add(id)
    return [...ids].sort((a, b) => (typeof a === "number" && typeof b === "number" ? a - b : String(a) < String(b) ? -1 : 1))
  }

  function settleFront() {
    const shown = frontPage()
    wanted = shown?.conversation ?? null
    wantedDraft = shown?.draft ?? false
    wantedNew = shown?.newConversation ?? false
    wantedPage = shown?.pageConversation
    wantedProblem = shown?.problem
    wantedChoices = shown?.choices ?? []
    wantedSeq = shown?.seq
    tell()
    sweep()
  }

  function sweep() {
    sweeping?.()
    sweeping = null
    if (stopped) return
    const unheld = [...pages].filter(([page]) => !waiters.has(page)).map(([, p]) => p.seenAt + silenceOf(p) + 1)
    lapse()
    const expiring = [...shownBy].filter(([page, p]) => !waiters.has(page) && p.ids.length).map(([, p]) => p.until + 1)
    if (!unheld.length && !expiring.length) return
    const silentAt = Math.min(...unheld, ...expiring)
    sweeping = host.after(Math.max(silentAt - host.now(), 0), () => {
      sweeping = null
      settleFront()
    })
  }

  function rest(page: string) {
    const seen = pages.get(page)
    if (seen) seen.seenAt = host.now()
    sweep()
  }

  function page(report: PageReport): boolean {
    if (stopped || typeof report?.page !== "string") return false
    const known = pages.get(report.page)
    const lastSeq = known?.seq ?? shownBy.get(report.page)?.seq
    if (typeof report.seq === "number" && lastSeq !== undefined && report.seq < lastSeq) return false
    if (isId(report.conversation) && !members.has(report.conversation)) changed()
    const focused = report.focused === true
    const conversation = isId(report.conversation) ? report.conversation : null
    const draft = report.draft === true
    const newConversation = report.newConversation === true
    const parent = isId(report.parent) ? report.parent : undefined
    const pageConversation = isId(report.pageConversation) ? String(report.pageConversation) : undefined
    const choices = shownIds(report.choices)
    const stateChanged = !known || !known.focused || known.conversation !== conversation || known.draft !== draft
      || known.newConversation !== newConversation || known.parent !== parent || known.pageConversation !== pageConversation
      || known.problem !== report.problem
    pages.set(report.page, {
      conversation,
      draft,
      newConversation,
      parent,
      pageConversation,
      focused,
      focusedAt: !focused ? 0 : stateChanged ? ++focusings : known.focusedAt,
      seenAt: host.now(),
      problem: report.problem,
      seq: typeof report.seq === "number" ? report.seq : known?.seq,
      choices,
      reads: report.reads === true,
      ...(report.view ? { view: report.view } : {}),
    })
    const asked = typeof report.read === "string" ? reads.get(report.read) : undefined
    noteShown(report.page, typeof report.seq === "number" ? report.seq : known?.seq ?? shownBy.get(report.page)?.seq, shownIds(report.shown))
    settleFront()
    if (asked?.page === report.page && awayButVisible({ focused, reads: report.reads === true, view: report.view })) asked.page = null
    else if (asked?.page === report.page) {
      const shown = shownOf(focused ? { conversation, draft, newConversation, pageConversation, problem: report.problem, choices } : null)
      asked.answer({ focused, conversation: shown.target, ...(shown.newConversation ? { newConversation: true } : {}),
        ...(shown.pageConversation ? { pageConversation: shown.pageConversation } : {}), ...(shown.problem ? { problem: shown.problem } : {}),
        ...(shown.disconnected !== null ? { disconnected: shown.disconnected } : {}),
        ...(typeof report.seq === "number" ? { seq: report.seq } : {}), ...(numbered(choices).length ? { choices: numbered(choices) } : {}) })
    }
    return true
  }

  function askStart(page: string, ask: ComposeAsk): Promise<StartResult> {
    return new Promise((resolve) => {
      const pending: PendingStart = {
        ask, page, picked: false, stop: () => {},
        finish: (result) => { pending.finish = () => {}; resolve(result) },
      }
      pending.stop = host.after(composeDeadline, () => finishStart(ask.id, { sent: false, reason: "gone" }))
      starts.set(ask.id, pending)
      const waiter = waiters.get(page)
      if (waiter?.asking) {
        waiters.delete(page)
        pending.picked = true
        waiter.answer(ask)
      }
    })
  }

  function finishStart(id: string, result: StartResult) {
    const pending = starts.get(id)
    if (!pending) return
    starts.delete(id)
    pending.stop()
    pending.finish(result)
  }

  function started(id: string, page: string, result: StartResult): boolean {
    const pending = starts.get(id)
    if (!pending || pending.page !== page) return false
    finishStart(id, result)
    return true
  }

  function compose(page: string, ask: ComposeAsk): Promise<string | null> {
    return new Promise((resolve) => {
      const join: Join = { ask, page, started: false, stop: () => {}, draft: (text) => { join.draft = () => {}; resolve(text) } }
      join.stop = host.after(composeStart, () => finishJoin(ask.id, false))
      joins.set(ask.id, join)
      const waiter = waiters.get(page)
      if (waiter?.asking) {
        waiters.delete(page)
        waiter.answer(ask)
      }
    })
  }

  function finishJoin(id: string, sent: boolean) {
    const join = joins.get(id)
    if (!join) return
    joins.delete(id)
    join.stop()
    join.draft(null)
    join.sent?.(sent)
  }

  function labelOf(id: Id): string | null {
    return connected && reachable(id) ? members.get(id)?.label ?? null : null
  }

  function asked(ids: unknown): Id[] {
    return Array.isArray(ids) ? ids.filter(isId).slice(0, labelsAsked) : []
  }

  function nameOf(id: Id): string {
    return labelOf(id) ?? (typeof id === "number" ? `${agent.kind} ${id}` : members.get(id)?.title ?? "an unnamed one")
  }

  function labels(ids: unknown): Record<string, string> {
    const found: Record<string, string> = {}
    for (const id of asked(ids)) {
      const label = labelOf(id)
      if (label) found[id] = label
    }
    return found
  }

  function fingerprint(ids: Id[], shown: unknown): string {
    const given = shown && typeof shown === "object" ? shown as Record<string, unknown> : {}
    return JSON.stringify(ids.map((id) => (typeof given[id] === "string" ? given[id] : null)))
  }

  function relabel() {
    for (const [page, waiter] of [...waiters]) {
      if (fingerprint(waiter.ids, labels(waiter.ids)) === waiter.known) continue
      waiters.delete(page)
      waiter.answer(null)
    }
  }

  function nextCompose(page: string, watch: Watch = {}, signal?: AbortSignal): Promise<ComposeAsk | null> {
    if (stopped || signal?.aborted) return Promise.resolve(null)
    const before = waiters.get(page)
    waiters.delete(page)
    before?.answer(null)
    const read = readFor(page)
    if (read) return Promise.resolve(read)
    const asking = watch.asking !== false
    if (asking) {
      for (const join of joins.values()) if (join.page === page && !join.started) return Promise.resolve(join.ask)
      for (const pending of starts.values()) if (pending.page === page && !pending.picked) {
        pending.picked = true
        return Promise.resolve(pending.ask)
      }
    }
    const ids = asked(watch.labelsOf)
    const known = fingerprint(ids, watch.labels)
    if (fingerprint(ids, labels(ids)) !== known) return Promise.resolve(null)
    return new Promise((resolve) => {
      const waiter: Waiter = {
        asking, ids, known,
        answer: (ask) => {
          clear()
          if (waiters.get(page) === waiter) waiters.delete(page)
          if (waiters.get(page) === undefined) rest(page)
          resolve(ask)
        },
      }
      const wait = host.after(composeWait, () => waiter.answer(null))
      const left = () => waiter.answer(null)
      signal?.addEventListener("abort", left, { once: true })
      const clear = () => {
        wait()
        signal?.removeEventListener("abort", left)
      }
      waiters.set(page, waiter)
      sweep()
    })
  }

  function problemOf(report: Pick<PageReport, "problem" | "choices">): string | undefined {
    const choices = report.choices ?? []
    return choices.length > 1 && report.problem ? severalComposers(agent.name, choices.map(nameOf)) : report.problem
  }

  function readFront(within = readDeadline, signal?: AbortSignal, window?: string): Promise<ReadAnswer | Unfocused | null | "declined"> {
    if (stopped) return Promise.resolve("declined")
    const front = frontPage()
    if (front && !pages.get(front.page)?.reads) return Promise.resolve("declined")
    const target = front?.page ?? null
    if (target === null && unfocusedView(window) === undefined) return Promise.resolve("declined")
    if (signal?.aborted) return Promise.resolve(null)
    for (const older of [...reads.values()]) older.answer(null)
    const id = host.random()
    return new Promise((resolve) => {
      const stop = host.after(within, () => {
        const view = unfocusedView(window)
        finish(null, frontPage() === null && view !== undefined ? { unfocused: true, view } : undefined)
      })
      const left = () => finish(null)
      const finish = (answer: ReadAnswer | null, instead?: Unfocused) => {
        stop()
        signal?.removeEventListener("abort", left)
        reads.delete(id)
        resolve(instead ?? answer)
      }
      signal?.addEventListener("abort", left, { once: true })
      reads.set(id, { page: target, answer: finish })
      if (target !== null) waiters.get(target)?.answer({ id, kind: "read", conversation: 0, text: "" })
    })
  }

  function awayByWindow(): Map<string, { seenAt: number; view: PageView }> {
    const now = host.now()
    const found = new Map<string, { seenAt: number; view: PageView }>()
    for (const p of pages.values()) {
      if (!awayButVisible(p) || !p.view || now - p.seenAt > silenceOf(p)) continue
      const window = p.pageConversation ?? ""
      const known = found.get(window)
      if (!known || p.seenAt > known.seenAt) found.set(window, { seenAt: p.seenAt, view: p.view })
    }
    return found
  }

  function awayPages(): { pageConversation?: string; view: PageView }[] {
    return [...awayByWindow()].sort(([a], [b]) => a.localeCompare(b)).slice(0, awayLimit)
      .map(([window, p]) => ({ ...(window ? { pageConversation: window } : {}), view: p.view }))
  }

  function unfocusedView(window?: string): PageView | undefined {
    return window === undefined ? undefined : awayByWindow().get(window)?.view
  }

  function readFor(page: string): ComposeAsk | null {
    for (const [id, read] of reads) {
      if (read.page === null && pages.get(page)?.focused && pages.get(page)?.reads) read.page = page
      if (read.page === page) return { id, kind: "read", conversation: 0, text: "" }
    }
    return null
  }

  function composed(id: string, page: string, draft: string): Promise<boolean> {
    const join = joins.get(id)
    if (!join || join.started || join.page !== page) return Promise.resolve(false)
    join.started = true
    join.stop()
    join.stop = host.after(composeDeadline, () => finishJoin(id, false))
    return new Promise((resolve) => {
      join.sent = resolve
      join.draft(draft)
    })
  }

  void connect()
  changed()

  return {
    stop: () => stop(),
    wake,
    changed,
    placed,
    input,
    replied,
    waiting,
    askedLast,
    page,
    nextCompose,
    composed,
    started,
    readAloud,
    command,
    label: labelOf,
    labels,
    readFront,
    get config() { return config },
    get stopped() { return stopped },
  }
}
