import { defineFacet, uuidv7, withAbortSignal } from '@earendil-works/pi-roam/v1'
import type { WorkspaceId } from '@earendil-works/pi-roam/v1'
import { pageHold, useAction, useEvents, useHeld, useLinks } from '@earendil-works/pi-roam/v1/web'
import { composerPart } from '@earendil-works/pi-roam/v1/web/transcript'
import type { ComposerButtonProps } from '@earendil-works/pi-roam/v1/web/transcript'
import { useEffect, useSyncExternalStore } from 'react'
import { keepReporting, viewNow } from '../PageConnector/front.ts'
import type { Shown } from '../PageConnector/front.ts'
import { Pages } from './own.ts'
import { addressed, chatMark, onThisMac, pageNow, subscribe } from './page.ts'
import { dictation } from './plugin.ts'

const page = uuidv7()
let seq = 0
let focusedAt = 0

function Reporter() {
  const hold = useHeld(Pages, { page }, ['opened'])
  const pages = hold.kind === 'ready' ? hold.held.plain : undefined
  const opened = hold.kind === 'ready' ? hold.held.data.opened : undefined
  const { overlap } = useAction()
  const links = useLinks()
  const now = useSyncExternalStore(subscribe, () => JSON.stringify(pageNow()))

  useEffect(() => {
    if (pages === undefined) return
    const controller = new AbortController()
    const { signal } = controller
    const report = (shown: Shown, read?: string) => {
      if (shown.focused) focusedAt = Date.now()
      return { ...shown, seq: ++seq, focusedAt, view: viewNow(), ...(read === undefined ? {} : { read }) }
    }
    const call = async <T,>(run: (ctx: Parameters<Parameters<typeof overlap>[0]>[0]) => Promise<T>) => {
      const answer = await overlap(ctx => run(withAbortSignal(signal, ctx)))
      if (answer.kind !== 'done') throw new Error('not answered')
      return answer.value
    }
    void keepReporting<{ kind: 'read'; id: string }>({
      report: JSON.parse(now) as Shown,
      labelsOf: [],
      signal,
      tell: async (_labels, shown) => { await call(ctx => pages.shows({ report: report(shown) }, ctx)); return {} },
      ask: async (_asking, _labelsOf, _labels, shown) => {
        const { read } = await call(ctx => pages.next({ report: report(shown) }, ctx))
        return { ask: read === undefined ? null : { kind: 'read', id: read } }
      },
      handle: async ({ id }) => {
        const fresh = pageNow()
        await call(ctx => pages.shows({ report: report(fresh, id) }, ctx)).catch(() => undefined)
        return fresh
      },
    })
    return () => controller.abort()
  }, [now, pages, opened, overlap])

  useEvents(pages?.go, ({ value: { id, session } }) => {
    links.open({ kind: 'workspace', workspace: session as unknown as WorkspaceId })
    const went = () => {
      if (addressed() !== session) return false
      void overlap(ctx => pages!.went({ id }, ctx))
      return true
    }
    if (!went()) window.setTimeout(went, 0)
  })

  return null
}

function ChatMark({ where }: ComposerButtonProps) {
  return <span hidden {...{ [chatMark]: `${where.session ?? ''}/${where.conversation ?? ''}` }} />
}

export default defineFacet((_host, self) => {
  if (!onThisMac()) return
  pageHold(self, Reporter)
  composerPart(self, { slot: 'controls', part: dictation.id('chat'), component: ChatMark })
})
