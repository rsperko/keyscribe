import { contribute, defineFacet, untilAborted } from '@earendil-works/pi-roam/v1'
import { conversationId, inputAuthor, saidParts } from '@earendil-works/pi-roam/v1/harness'
import { LiveDoc, WorkerRuntime } from '@earendil-works/pi-roam/v1/worker'
import type { CommitPublication, EntryRecord } from '@earendil-works/pi-roam/v1/worker'
import { SessionHarness, SessionSettings } from '@earendil-works/pi-roam/v1/worker/harness'
import type { OpenHarness } from '@earendil-works/pi-roam/v1/worker/harness'
import { Turns } from './own.ts'
import type { TurnEvent } from './own.ts'
import { dictation } from './plugin.ts'

const pendingLimit = 1000

type Part = { readonly type: string; readonly text?: string }

const textOf = (content: string | readonly Part[] | undefined): string =>
  typeof content === 'string' ? content : (content ?? []).flatMap(part => (part.type === 'text' && part.text ? [part.text] : [])).join('\n')

export function entryEvent(entry: EntryRecord): TurnEvent | undefined {
  const message = entry.model?.[0]
  if (message?.role === 'assistant') {
    const stop = message.stopReason
    return { kind: 'reply', stop, text: stop === 'toolUse' ? '' : textOf(message.content as readonly Part[]) }
  }
  if (message?.role !== 'user') return undefined
  const author = inputAuthor(entry)
  if (author === undefined) return undefined
  const content = message.content as string | readonly Part[]
  return { kind: 'input', entry: String(entry.id), author: author.kind, text: textOf(typeof content === 'string' ? content : saidParts(content, entry)) }
}

export const startOf = (first: EntryRecord | undefined): number | undefined => first?.model?.[0]?.timestamp

export type Run = { first: number | undefined; since: number }

export function commitEvents(publication: CommitPublication, main: number, known: Run | undefined, now: number): { events: TurnEvent[]; run: Run | undefined } {
  const placed: TurnEvent[] = []
  const entries: { id: number; event: TurnEvent }[] = []
  let run = known
  let ended: TurnEvent[] = []
  for (const change of publication.changes) {
    if (change.type === 'submission' && change.value.status === 'placed' && change.value.requestId !== undefined)
      placed.push({ kind: 'placed', request: change.value.requestId, entry: String(change.value.entry) })
    else if (change.type === 'entry' && change.value.conversationId === main) {
      const event = entryEvent(change.value)
      if (event) entries.push({ id: change.value.id, event })
    } else if (change.type === 'document' && change.kind === 'change' && change.record.kind === LiveDoc.definition.kind && change.conversationId === main) {
      const live = change.value.run as { first?: number } | undefined
      const same = live && known && (live.first === undefined || known.first === undefined || live.first === known.first)
      if (known && !same) ended = [{ kind: 'busy', busy: false }]
      run = live && { first: live.first ?? known?.first, since: same ? known.since : now }
    }
  }
  const next = ended.length > 0 ? run?.first ?? Infinity : Infinity
  return {
    run,
    events: [
      ...placed, ...entries.filter(({ id }) => id < next).map(({ event }) => event), ...ended,
      ...entries.filter(({ id }) => id >= next).map(({ event }) => event),
      ...(run && run.since !== known?.since ? [{ kind: 'busy', busy: true, since: run.since } as const] : []),
    ],
  }
}

export default defineFacet(host => {
  contribute(host, dictation.id('turns'), self => {
    const { session } = self.registry(WorkerRuntime).value
    const harnesses = self.registry(SessionHarness)
    const settings = self.registry(SessionSettings)
    const turns = self.get(Turns, { session })
    self.onLive(async ctx => {
      let pending: TurnEvent[] = []
      let run: Run | undefined
      let seen = false
      let sending = false
      let detach = () => {}
      const main = () => {
        const now = settings.value
        return now?.known ? conversationId(now.main) : undefined
      }
      const send = async () => {
        if (sending) return
        sending = true
        while (pending.length > 0 && !ctx.abortSignal?.aborted) {
          const events = pending
          pending = []
          await turns.report({ events }, ctx).catch(() => undefined)
        }
        sending = false
      }
      const tell = (events: TurnEvent[]) => {
        if (events.length === 0) return
        pending = [...pending, ...events].slice(-pendingLimit)
        void send()
      }
      const state = (): TurnEvent => (run ? { kind: 'busy', busy: true, since: run.since } : { kind: 'busy', busy: false })
      const attach = (open: OpenHarness | undefined) => {
        detach()
        detach = () => {}
        if (open === undefined) return
        const observation = open.durable.observeCommits({
          advance: publication => {
            const id = main()
            if (id === undefined) return
            const now = commitEvents(publication, id, run, Date.now())
            run = now.run
            tell(now.events)
          },
          end: () => {},
        })
        detach = () => observation.detach()
        const id = main()
        if (id === undefined) return
        void (async () => {
          const live = await open.durable.snapshot(LiveDoc, id, ctx)
          if (seen) return
          const found = run ??= live?.run && { first: live.run.first, since: Date.now() }
          const first = found?.first as EntryRecord['id'] | undefined
          const began = first === undefined ? undefined
            : await (await open.durable.conversation(id, ctx))?.entries({ minEntryId: first, maxEntryId: first }, 1, undefined, ctx)
          if (seen) return
          seen = true
          if (run && run.since === found?.since) run = { ...run, since: startOf(began?.items[0]) ?? run.since }
          tell([state()])
        })().catch(() => undefined)
      }
      const opened = await harnesses.watch(ctx)
      const known = await settings.watch(ctx)
      const heard = await turns.state.watch(ctx)
      try {
        opened.start(async () => attach(harnesses.value))
        known.start(async () => { if (!seen) attach(harnesses.value) })
        heard.start(async call => {
          if (call.kind === 'value' && call.value.kind === 'live' && seen) tell([state()])
        })
        attach(harnesses.value)
        await untilAborted(ctx)
      } finally {
        detach()
        await Promise.all([opened.stop(), known.stop(), heard.stop()])
      }
    })
  })
})
