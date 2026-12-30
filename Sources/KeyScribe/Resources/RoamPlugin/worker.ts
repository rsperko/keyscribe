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
  const content = message.content as string | readonly Part[]
  const said = author === undefined || typeof content === 'string' ? textOf(content) : textOf(saidParts(content, entry))
  return { kind: 'input', entry: String(entry.id), author: author?.kind ?? 'none', text: said }
}

export function commitEvents(publication: CommitPublication, main: number): TurnEvent[] {
  const placed: TurnEvent[] = []
  const entries: TurnEvent[] = []
  const busy: TurnEvent[] = []
  for (const change of publication.changes) {
    if (change.type === 'submission' && change.value.status === 'placed' && change.value.requestId !== undefined)
      placed.push({ kind: 'placed', request: change.value.requestId, entry: String(change.value.entry) })
    else if (change.type === 'entry' && change.value.conversationId === main) {
      const event = entryEvent(change.value)
      if (event) entries.push(event)
    } else if (change.type === 'document' && change.kind === 'change' && change.record.kind === LiveDoc.definition.kind && change.conversationId === main)
      busy.push({ kind: 'busy', busy: change.value.run !== undefined })
  }
  return [...placed, ...entries, ...busy]
}

export default defineFacet(host => {
  contribute(host, dictation.id('turns'), self => {
    const { session } = self.registry(WorkerRuntime).value
    const harnesses = self.registry(SessionHarness)
    const settings = self.registry(SessionSettings)
    const turns = self.get(Turns, { session })
    self.onLive(async ctx => {
      let pending: TurnEvent[] = []
      let busy: boolean | undefined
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
        const news = events.filter(event => event.kind !== 'busy' || event.busy !== busy)
        for (const event of news) if (event.kind === 'busy') busy = event.busy
        if (news.length === 0) return
        pending = [...pending, ...news].slice(-pendingLimit)
        void send()
      }
      const attach = (open: OpenHarness | undefined) => {
        detach()
        detach = () => {}
        if (open === undefined) return
        const observation = open.durable.observeCommits({
          advance: publication => {
            const id = main()
            if (id !== undefined) tell(commitEvents(publication, id))
          },
          end: () => {},
        })
        detach = () => observation.detach()
        const id = main()
        if (id === undefined) return
        void open.durable.snapshot(LiveDoc, id, ctx).then(live => {
          if (busy === undefined) tell([{ kind: 'busy', busy: live?.run !== undefined }])
        }, () => undefined)
      }
      const opened = await harnesses.watch(ctx)
      const known = await settings.watch(ctx)
      const heard = await turns.state.watch(ctx)
      try {
        opened.start(async () => attach(harnesses.value))
        known.start(async () => { if (busy === undefined) attach(harnesses.value) })
        heard.start(async call => {
          if (call.kind !== 'value' || call.value.kind !== 'live' || busy === undefined) return
          const now = busy
          busy = undefined
          tell([{ kind: 'busy', busy: now }])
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
