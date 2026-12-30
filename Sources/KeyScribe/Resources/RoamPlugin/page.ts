import { focusedNow, leaseOf, visible, watchPage } from '../PageConnector/front.ts'
import type { Shown } from '../PageConnector/front.ts'
import { composerProblem, typesText, typingTarget } from '../PageConnector/keyscribe.ts'
import { dictation } from './plugin.ts'

const app = 'Pi Roam'
const loopback = new Set(['localhost', '127.0.0.1', '[::1]'])

export const chatMark = `data-${dictation.name.replace(/\./g, '-')}-chat`
export const onThisMac = (host = window.location.hostname) => loopback.has(host) || host.endsWith('.localhost')

type Box = { editor: HTMLElement; session: string; conversation: string }

const writable = (element: Element | null) => element instanceof HTMLElement && typesText({
  tagName: element.tagName, type: (element as HTMLInputElement).type, role: element.getAttribute('role'),
  isContentEditable: element.isContentEditable, disabled: (element as HTMLInputElement).disabled, readOnly: (element as HTMLInputElement).readOnly,
})

function boxes(): Box[] {
  return [...document.querySelectorAll<HTMLElement>(`[${chatMark}]`)].flatMap(mark => {
    const [session = '', conversation = ''] = (mark.getAttribute(chatMark) ?? '').split('/')
    const composer = mark.closest('[data-composer]')
    const editor = [...composer?.querySelectorAll<HTMLElement>('textarea, [contenteditable]') ?? []].find(found => visible(found) && writable(found))
    return editor ? [{ editor, session, conversation }] : []
  })
}

function addressed(): string | null {
  return /\/w\/(?:[0-9a-f-]{36}\/)*([0-9a-f-]{36})(?:\/|$)/i.exec(window.location.pathname)?.[1] ?? null
}

export type RoamShown = Shown & { key?: string }

export function shownNow(drawn = boxes()): Omit<RoamShown, 'focused'> {
  const blocked = [...document.querySelectorAll<HTMLElement>('[role="dialog"], [role="alertdialog"], dialog[open]')].some(visible)
  const focus = document.activeElement
  const elsewhere = writable(focus) && !drawn.some(box => box.editor === focus)
  const target = typingTarget(drawn.map(({ editor }, index) => ({ id: index, active: editor === focus })), blocked, elsewhere)
  const chosen = target.kind === 'conversation' ? drawn[Number(target.id)] : undefined
  const pageConversation = addressed()
  if (chosen?.session) return { conversation: chosen.session, key: chosen.conversation, draft: false, pageConversation }
  return {
    conversation: null, draft: false, pageConversation,
    problem: chosen ? `${app} shows the box for a new conversation. Open a conversation, or say its name.`
      : composerProblem(app, { blocked, elsewhere, editors: drawn.length, home: drawn.length > 0 }),
    ...(!blocked && !elsewhere && drawn.length > 1 ? { choices: drawn.map(box => box.session).filter(id => id !== '') } : {}),
  }
}

export function pageNow(): RoamShown {
  const focused = focusedNow()
  return { ...shownNow(), focused, reads: true, ...leaseOf(focused, Date.now(), document.visibilityState === 'visible') }
}

export const subscribe = (listener: () => void) => watchPage(listener, `[${chatMark}], [role="dialog"], [role="alertdialog"], dialog`, [chatMark])
