import {
  allow, BACKGROUND_CONTEXT, constant, contribute, defineFacet, deny, invalid, isChordError, PI_WORKSPACE, reportError, RequestInbox, SelectionList, untilAborted, withTicks, Workspace,
} from '@earendil-works/pi-roam/v1'
import type { Context, Ctx, PiRoamPrincipal, SessionId, WorkspaceId } from '@earendil-works/pi-roam/v1'
import { ThisDevice } from '@earendil-works/pi-roam/v1/environments'
import { admitOwner, Http, OneThing, People, serveSelections, ServerRuntime } from '@earendil-works/pi-roam/v1/server'
import { AgentConversation, SessionWorkspace } from '@earendil-works/pi-roam/v1/sessions'
import type { SessionSummary } from '@earendil-works/pi-roam/v1/sessions'
import { randomBytes, timingSafeEqual } from 'node:crypto'
import { watch } from 'node:fs'
import { readFile } from 'node:fs/promises'
import { request } from 'node:http'
import { basename } from 'node:path'
import { keyscribe, readWithin, shownIds, Unanswered } from '../PageConnector/keyscribe.ts'
import type { Config, Exchange, Host, Id, Image, PageReport, PageView, Response, Summary, Waiting } from '../PageConnector/keyscribe.ts'
import { config } from './config.ts'
import { Pages, Turns } from './own.ts'
import type { Go, TurnEvent } from './own.ts'
import { dictation } from './plugin.ts'

const responseLimit = 512 * 1024
const requestsPage = 100
const listeningCheck = 100
const questionsDeadline = 2000
const goDeadline = 1500
const people = 'person'
const features = ['readiness', 'notify', 'images', 'check', 'checkOnReturn', 'steer', 'promptDigest', 'shown']
const noWait = new Set(['ultimate.ask.do', 'ultimate.ask.run', 'ultimate.ask.note', 'ultimate.ask.plugin-run', 'ultimate.automations.report'])

const Chats = dictation.selection('chats', { kinds: [SessionWorkspace], depth: 'everything', sort: [] })

type Chat = { name: string; place: string; touchedAt: number; main: string }
type Question = { at: number; waiting: Waiting }
type Root = Ctx<PiRoamPrincipal>

export function senderOf(kind: string): string | null | undefined {
  if (kind === people) return undefined
  if (kind === 'agent' || kind === 'subagent' || kind === 'conversation') return 'agent'
  return null
}

function post(socketPath: string, path: string, body: string, token: string): Exchange {
  let cancel = () => {}
  const response = new Promise<Response>((resolve, reject) => {
    const req = request({
      socketPath, path, method: 'POST',
      headers: { authorization: 'Bearer ' + token, 'content-type': 'application/json', 'content-length': Buffer.byteLength(body), connection: 'close' },
    }, res => {
      const chunks: Buffer[] = []
      let size = 0
      res.on('data', (chunk: Buffer) => {
        size += chunk.length
        if (size > responseLimit) return req.destroy(new Error('too large'))
        chunks.push(chunk)
      })
      res.on('end', () => {
        const status = res.statusCode || 0
        resolve({ status, ok: status >= 200 && status < 300, text: Buffer.concat(chunks).toString('utf8') })
      })
      res.on('error', reject)
    })
    req.on('error', reject)
    cancel = () => req.destroy(new Error('cancelled'))
    req.end(body)
  })
  return { response, cancel: () => cancel() }
}

function watchFolder(folder: string, changed: () => void, broken: () => void): (() => void) | null {
  try {
    const watcher = watch(folder, { persistent: false }, () => changed())
    watcher.on('error', () => {
      watcher.close()
      broken()
    })
    return () => watcher.close()
  } catch {
    return null
  }
}

const thisMac: Host = {
  pid: process.pid,
  now: () => Date.now(),
  read: path => readFile(path, 'utf8'),
  readBase64: async path => (await readFile(path)).toString('base64'),
  after: (ms, fn) => {
    const timer = setTimeout(fn, ms)
    timer.unref()
    return () => clearTimeout(timer)
  },
  post,
  random: () => randomBytes(6).toString('hex'),
  log: message => console.log(`${dictation.name}: ${message}`),
  watch: watchFolder,
}

type Send = (session: string, main: string, text: string, images: readonly Image[], requestId: string, stillWanted: () => boolean) => Promise<boolean>

export function begin(pi: { home: string; port: () => number | undefined; send: Send }, config: Config, host: Host = thisMac) {
  const chats = new Map<string, Chat>()
  const busy = new Map<string, number>()
  let open = new Map<string, Question>()
  let closed = false

  const connector = keyscribe({
    kind: 'pi-roam', name: 'Pi Roam', version: '', home: pi.home, features, senderOf, port: pi.port,
    list: (): Summary[] => [...chats].map(([id, chat]) => ({ id, title: chat.name, named: true, cwd: '', busy: busy.has(id) })),
    submit: async (id: Id, text: string, images: Image[], requestId: string, stillWanted: () => boolean) => {
      const chat = chats.get(String(id))
      if (!chat) throw new Error('Pi Roam no longer has this conversation.')
      return await pi.send(String(id), chat.main, text, images, requestId, stillWanted) ? requestId : null
    },
  }, host, async () => {
    while (pi.port() === undefined && !closed) await new Promise<void>(resolve => { host.after(listeningCheck, resolve) })
    return config
  })

  function askedInTurn() {
    return new Map<Id, Waiting>([...open].flatMap(([id, { at, waiting }]) => at > (busy.get(id) ?? Infinity) ? [[id, waiting] as const] : []))
  }

  function changed() {
    connector.changed()
    connector.waiting(askedInTurn())
  }

  function turn(session: string, events: readonly TurnEvent[]) {
    for (const event of events) {
      if (event.kind === 'placed') connector.placed(event.request, `${session}/${event.entry}`, event.request.split(':').slice(2).join(':'))
      else if (event.kind === 'input') connector.input(session, `${session}/${event.entry}`, event.author, event.text)
      else if (event.kind === 'reply') connector.replied(session, event.text, event.stop)
      else {
        if (!event.busy) {
          connector.waiting(askedInTurn())
          connector.askedLast(session)
          busy.delete(session)
        } else busy.set(session, event.since ?? host.now())
        changed()
      }
    }
  }

  return {
    connector,
    chats,
    turn,
    mainOf: (chat: string) => chats.get(chat)?.main,
    gone: (session: string) => {
      if (!busy.delete(session)) return
      connector.replied(session, '', 'aborted')
      changed()
    },
    changed,
    readQuestions: async () => {},
    questions: (now: Map<string, Question>) => {
      open = now
      connector.waiting(askedInTurn())
    },
    close: () => {
      closed = true
      connector.stop()
    },
  }
}

async function asOwner<T>(host: ServerRuntime['host'], act: (owner: Root) => Promise<T>, context: Context = BACKGROUND_CONTEXT): Promise<T> {
  return host.root(async root => {
    const { person, name } = await (await root.get(People, {})).owner({}, root)
    return host.root(act, root, { principal: { kind: 'person', person, name } })
  }, context)
}

export async function readInTime(serving: Pick<Serving, 'readQuestions'> | undefined) {
  let clear = () => {}
  const late = new Promise<void>(resolve => { clear = thisMac.after(questionsDeadline, resolve) })
  await Promise.race([serving?.readQuestions(), late])
  clear()
}

export const partsOf = (text: string, images: readonly Image[], machine: string) => [
  ...(text.trim() || !images.length ? [text] : []),
  ...images.flatMap(({ path }) => [' ', { kind: 'mention', type: 'pi.files.file', subject: { machine, path }, label: basename(path) } as never]),
]

const sendAsOwner = (runtime: ServerRuntime): Send => (session, main, text, images, requestId, stillWanted) => asOwner(runtime.host, async owner => {
  const conversation = withTicks(await owner.get(AgentConversation, { session: session as SessionId, conversation: main as SessionSummary['main'] }), 'send')
  if (!conversation) throw new Error('Pi Roam does not let its owner write in this conversation.')
  const machine = images.length ? (await owner.get(OneThing, { kind: ThisDevice.name })).thing.value : ''
  if (!stillWanted()) return false
  await conversation.submit({ parts: partsOf(text, images, machine), whenBusy: 'steer', requestId }, owner).catch(error => {
    throw isChordError(error) && (error.code === 'unavailable' || error.code === 'released') ? new Unanswered(error.message) : error
  })
  return true
})

const renameAsOwner = (runtime: ServerRuntime, session: string, name: string) => asOwner(runtime.host, async owner => {
  const chat = withTicks(await owner.get(Workspace, { workspace: session as SessionId as unknown as WorkspaceId }), 'rename')
  if (!chat) return false
  await chat.setName({ name }, owner)
  return true
})

type Serving = ReturnType<typeof begin>

export function openPages(host: Pick<Host, 'after' | 'random'>) {
  const open = new Map<string, { focusedAt: number; go: (to: Go) => void }>()
  const going = new Map<string, () => void>()
  return {
    add: (page: string, go: (to: Go) => void) => { open.set(page, { focusedAt: 0, go }) },
    remove: (page: string) => { open.delete(page) },
    seen: (page: string, report: unknown) => {
      const known = open.get(page)
      const focusedAt = (report as { focusedAt?: unknown } | null)?.focusedAt
      if (known && typeof focusedAt === 'number') known.focusedAt = focusedAt
    },
    went: (id: string) => going.get(id)?.(),
    show: (session: string) => {
      const last = [...open.values()].filter(({ focusedAt }) => focusedAt > 0).sort((a, b) => b.focusedAt - a.focusedAt)[0]
      if (!last) return Promise.resolve(false)
      const id = host.random()
      return new Promise<boolean>(resolve => {
        const done = (shown: boolean) => {
          clear()
          going.delete(id)
          resolve(shown)
        }
        const clear = host.after(goDeadline, () => done(false))
        going.set(id, () => done(true))
        last.go({ id, session: session as SessionId })
      })
    },
  }
}

async function followChats(runtime: ServerRuntime, serving: Serving, ctx: Context) {
  await runtime.host.root(async root => {
    const list = await root.get(SelectionList, { screen: Chats.name, selection: Chats.name, workspace: PI_WORKSPACE })
    const followed = await list.list.watch(root)
    let reading = Promise.resolve()
    const read = async () => {
      const { rows, moreAfter } = followed.value
      if (moreAfter) {
        await list.more(root)
        return
      }
      const seen = new Set<string>()
      const places = new Map<string, string>()
      for (const row of rows) {
        const id = String(row.row)
        const summary = row.summary as SessionSummary | null
        seen.add(id)
        if (!places.has(row.parent)) places.set(row.parent, await projectName(row.parent, root))
        serving.chats.set(id, { name: row.name, place: places.get(row.parent) ?? '', touchedAt: row.touchedAt, main: summary?.main ?? '1' })
      }
      for (const id of [...serving.chats.keys()]) if (!seen.has(id)) serving.chats.delete(id)
      serving.changed()
    }
    const again = () => { reading = reading.then(read).catch(error => { if (!ctx.abortSignal?.aborted) reportError(`${dictation.name}: the chats could not be read`, error, ctx) }) }
    followed.start(async () => again())
    again()
    try {
      await untilAborted(root)
    } finally {
      await followed.stop()
    }
  }, ctx)
}

async function projectName(workspace: WorkspaceId, root: Root): Promise<string> {
  const place = await root.get(Workspace, { workspace })
  try {
    const { name, parent } = place.info.value
    return parent === null ? '' : name
  } finally {
    place.release()
  }
}

export function waitingOf(row: { description: string; input: unknown; why?: string }): Waiting {
  const input = row.input as { question?: unknown; choices?: unknown; questions?: unknown } | null
  const title = row.description.trim().slice(0, 300)
  if (typeof input?.question !== 'string' && !Array.isArray(input?.questions)) {
    const why = row.why?.trim().slice(0, 1000)
    return { kind: 'confirm', ...(title ? { title } : {}), ...(why ? { detail: why } : {}) }
  }
  const first = Array.isArray(input?.questions) ? (input.questions[0] as { options?: unknown } | undefined) : undefined
  const labels = Array.isArray(input?.choices) ? input.choices
    : Array.isArray(first?.options) ? first.options.map(option => (option as { label?: unknown } | null)?.label) : []
  const options = labels.filter((label): label is string => typeof label === 'string' && label.trim() !== '')
  return {
    kind: options.length ? 'select' : 'input',
    ...(title ? { title } : {}),
    ...(options.length ? { detail: options.join(', ').slice(0, 1000) } : {}),
  }
}

async function followQuestions(runtime: ServerRuntime, serving: Serving, ctx: Context) {
  await asOwner(runtime.host, async owner => {
    const inbox = await owner.get(RequestInbox, {})
    const revision = await inbox.revision.watch(owner)
    let reading = Promise.resolve()
    const read = async () => {
      const open = new Map<string, Question>()
      let after: string | undefined
      do {
        const page = await inbox.actionablePage({ limit: requestsPage, ...(after === undefined ? {} : { after: after as never }) }, owner)
        for (const row of page.rows) {
          const session = row.conversation?.session
          if (session === undefined || noWait.has(row.type) || open.has(session)) continue
          open.set(session, { at: row.raisedAt, waiting: waitingOf(row) })
        }
        after = page.next
      } while (after !== undefined)
      serving.questions(open)
    }
    const again = () => reading = reading.then(read).catch(error => { if (!ctx.abortSignal?.aborted) reportError(`${dictation.name}: the questions could not be read`, error, ctx) })
    serving.readQuestions = again
    revision.start(async () => { void again() })
    void again()
    try {
      await untilAborted(owner)
    } finally {
      await revision.stop()
    }
  }, ctx)
}

const subagentBox = 'The box with focus in Pi Roam is a subagent\u2019s. Click in the conversation\u2019s own message box, or say its name.'
const viewWord = (value: unknown) => (typeof value === 'string' ? value.toLowerCase().replace(/[^a-z0-9-]/g, '').slice(0, 32) : '')

export function reportFrom(page: string, value: unknown, mainOf: (chat: string) => string | undefined = () => undefined): PageReport {
  const given = value && typeof value === 'object' && !Array.isArray(value) ? value as Record<string, unknown> : {}
  const id = (it: unknown): string | null => (typeof it === 'string' ? shownIds([it])[0] as string | undefined ?? null : null)
  const view = given.view && typeof given.view === 'object' ? given.view as Record<string, unknown> : undefined
  const conversation = id(given.conversation)
  const main = conversation === null ? undefined : mainOf(conversation)
  const subagent = main !== undefined && typeof given.key === 'string' && given.key !== main
  return {
    page, focused: given.focused === true, conversation: subagent ? null : conversation, draft: given.draft === true, reads: true,
    pageConversation: id(given.pageConversation), shown: shownIds(given.shown), choices: shownIds(given.choices),
    ...(typeof given.seq === 'number' && Number.isFinite(given.seq) ? { seq: given.seq } : {}),
    ...(subagent ? { problem: subagentBox } : typeof given.problem === 'string' ? { problem: given.problem.slice(0, 300) } : {}),
    ...(typeof given.read === 'string' ? { read: given.read.slice(0, 64) } : {}),
    ...(typeof view?.hasFocus === 'boolean' ? {
      view: { hasFocus: view.hasFocus, visibility: viewWord(view.visibility) || 'unknown',
        ...(viewWord(view.active) ? { active: viewWord(view.active) } : {}), ...(viewWord(view.role) ? { role: viewWord(view.role) } : {}) } satisfies PageView,
    } : {}),
  }
}

async function allowed(header: string | null, config: Config): Promise<boolean> {
  const token = Buffer.from('Bearer ' + (await readFile(config.tokenPath, 'utf8').catch(() => '')).trim())
  const given = Buffer.from(header ?? '')
  return token.length > 'Bearer '.length && given.length === token.length && timingSafeEqual(given, token)
}

export default defineFacet((host, self) => {
  let current: Serving | undefined
  const pages = openPages(thisMac)
  serveSelections(host, [Chats])
  contribute(host, dictation.id('bridge'), bridge => {
    const runtime = bridge.registry(ServerRuntime)
    const settings: Config | null = config
    if (settings === null) return
    bridge.contribute(Http, {
      routes: {
        [`POST ${dictation.route('call')}`]: {
          public: true,
          handler: async (asked, ctx) => {
            if (asked.provenance.kind !== 'local' || !(await allowed(asked.headers.get('authorization'), settings))) return { kind: 'error', status: 401 }
            const serving = current
            if (!serving) return { kind: 'error', status: 503 }
            const { op, within, window, session, name } = await asked.json() as Partial<Record<'op' | 'within' | 'window' | 'session' | 'name', unknown>>
            if (op === 'list') return { kind: 'json', value: { result: [...serving.chats].map(([id, chat]) => ({
              id, title: chat.name, place: chat.place, activeAt: Math.floor(chat.touchedAt / 1000) })) } }
            if (op === 'show' || op === 'rename') {
              if (typeof session !== 'string' || !serving.chats.has(session)) return { kind: 'error', status: 404 }
              if (op === 'show') return { kind: 'json', value: { result: { shown: await pages.show(session) } } }
              if (typeof name !== 'string' || !name.trim()) return { kind: 'error', status: 400 }
              return { kind: 'json', value: { result: { renamed: await renameAsOwner(runtime.value, session, name.trim()) } } }
            }
            if (op !== 'read') return { kind: 'error', status: 400 }
            const answer = await serving.connector.readFront(readWithin(within), ctx.abortSignal, typeof window === 'string' ? window.slice(0, 64) : undefined)
            const result = answer === 'declined' ? { read: false, declined: true } : answer === null ? { read: false }
              : 'unfocused' in answer ? { read: false, ...answer } : { read: true, ...answer }
            return { kind: 'json', value: { result: JSON.parse(JSON.stringify(result)) } }
          },
        },
      },
    })
    bridge.onLive(async ctx => {
      const serving = begin({ home: runtime.value.dataDir, port: () => runtime.value.listening()?.port, send: sendAsOwner(runtime.value) }, settings)
      current = serving
      const failed = (what: string) => (error: unknown) => { if (!ctx.abortSignal?.aborted) reportError(`${dictation.name}: ${what}`, error, ctx) }
      void followChats(runtime.value, serving, ctx).catch(failed('the chats could not be followed'))
      void followQuestions(runtime.value, serving, ctx).catch(failed('the questions could not be followed'))
      try {
        await untilAborted(ctx)
      } finally {
        if (current === serving) current = undefined
        serving.close()
      }
    })
  })
  host.serve(Turns, ({ session }, _principal, _admitted, turns) => {
    turns.open(async () => session, async () => current?.gone(session))
    return { report: async ({ events }) => {
      if (events.some(event => event.kind === 'busy' && !event.busy)) await readInTime(current)
      current?.turn(session, events)
      return null
    } }
  }, { admit: ({ session }, principal) => constant(principal.kind === 'worker' && principal.session === session ? allow({}) : deny('only the chat\u2019s own worker reports its turns')) })
  host.serve(Pages, ({ page }, _principal, _admitted, shown) => {
    const go = shown.events<Go>()
    shown.open(async () => pages.add(page, to => go.emit(to)), async () => pages.remove(page))
    return {
      go,
      opened: constant(thisMac.random()),
      went: async ({ id }) => { pages.went(id); return null },
      shows: async ({ report }) => {
        pages.seen(page, report)
        current?.connector.page(reportFrom(page, report, current.mainOf))
        return null
      },
      next: async ({ report }, ctx) => {
        pages.seen(page, report)
        const serving = current
        if (!serving || serving.connector.stopped) throw invalid('args', `${dictation.name}: not connected to the app`)
        if (!serving.connector.page(reportFrom(page, report, serving.mainOf))) return {}
        const ask = await serving.connector.nextCompose(page, { asking: false }, ctx.abortSignal)
        return ask?.kind === 'read' ? { read: ask.id } : {}
      },
    }
  }, { admit: admitOwner })
})
