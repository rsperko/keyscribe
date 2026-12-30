import { focusedNow, leaseOf, visible, watchPage, type PageNow } from '../PageConnector/front.ts'
import { composerProblem, typesText, typingTarget, type Id } from '../PageConnector/keyscribe.ts'

export * from '../PageConnector/front.ts'

export function editorOf(conversation: Id): HTMLTextAreaElement | undefined {
  return [...document.querySelectorAll<HTMLTextAreaElement>(`textarea[data-conversation="${conversation}"]`)]
    .find(editor => visible(editor) && !editor.disabled && !editor.readOnly)
}

function urlConversation(): number | null {
  try {
    const value = new URL(window.location.href).searchParams.get('conversation')
    if (!value || !/^\d+$/.test(value)) return null
    const id = Number(value)
    return Number.isSafeInteger(id) && id > 0 ? id : null
  } catch {
    return null
  }
}

function shownEditors(): HTMLTextAreaElement[] {
  return [...document.querySelectorAll<HTMLTextAreaElement>('textarea[data-conversation]')].filter(visible)
}

export function composerNow(shown: number | null = null, home = true, drawn = shownEditors()): {
  conversation: Id | null; draft: boolean; newConversation?: boolean; parent?: Id; pageConversation: number | null; problem?: string
  choices?: number[]
} {
  const editors = drawn.filter(editor => !editor.disabled && !editor.readOnly)
  const blocked = [...document.querySelectorAll<HTMLElement>('[role="dialog"], [role="alertdialog"], dialog[open]')].some(visible)
  const focus = document.activeElement as HTMLElement | null
  const elsewhere = typesText(focus) && !editors.some(editor => editor === focus)
  const target = typingTarget(editors.map(editor => ({
    id: Number(editor.dataset.conversation),
    active: document.activeElement === editor,
    sideMode: editor.closest('[data-side-mode="side"]') !== null,
  })), blocked, elsewhere)
  const pageConversation = urlConversation()
  if (target.kind === 'newSideChat') {
    return {
      conversation: null,
      draft: (editorOf(target.parent)?.value.trim() ?? '') !== '',
      newConversation: true,
      parent: target.parent,
      pageConversation,
    }
  }
  if (target.kind === 'conversation') {
    return {
      conversation: target.id,
      draft: (editorOf(target.id)?.value.trim() ?? '') !== '',
      pageConversation,
    }
  }
  const conversation = !blocked && !elsewhere && home && editors.length === 0 ? shown : null
  return {
    conversation,
    draft: false,
    pageConversation,
    problem: composerProblem('Ultimate', { blocked, elsewhere, editors: editors.length, home }),
    ...(!blocked && !elsewhere && editors.length > 1 ? { choices: editors.map(editor => Number(editor.dataset.conversation)) } : {}),
  }
}

export function draftOf(conversation: Id): string {
  const editor = editorOf(conversation)
  if (editor) return editor.value
  try {
    return localStorage.getItem(`ultimate.draft.${conversation}`) ?? ''
  } catch {
    return ''
  }
}

const composerParts = 'textarea[data-conversation], [role="dialog"], [role="alertdialog"], dialog'

export const subscribe = (listener: () => void) => watchPage(listener, composerParts, ['data-conversation', 'data-side-mode'])

export function labelsWanted(shown: number | null, drawn = shownEditors()): number[] {
  const ids = drawn.map(editor => Number(editor.dataset.conversation)).filter(id => Number.isSafeInteger(id) && id > 0)
  return [...new Set(shown === null ? ids : [shown, ...ids])]
}

export function pageNow(shown: number | null, home: boolean): PageNow {
  const drawn = shownEditors()
  const focused = focusedNow()
  return {
    ...composerNow(shown, home, drawn), focused, labelsOf: labelsWanted(shown, drawn), reads: true,
    ...leaseOf(focused, Date.now(), document.visibilityState === 'visible'),
  }
}
