import { automatedBrowser, type Id, type PageView } from './keyscribe.ts'

export const heartbeat = 5000
export const shownRenew = 60_000

export function visible(editor: HTMLElement): boolean {
  return editor.getClientRects().length > 0 && !editor.closest('[inert], [aria-hidden="true"]')
}

const focusEvents = ['focus', 'blur', 'focusin', 'focusout', 'visibilitychange', 'input']

function touches(records: MutationRecord[], parts: string): boolean {
  for (const record of records) {
    if (record.type === 'attributes') return true
    for (const nodes of [record.addedNodes, record.removedNodes])
      for (const node of nodes)
        if (node instanceof Element && (node.matches(parts) || node.querySelector(parts) !== null)) return true
  }
  return false
}

export function watchPage(listener: () => void, parts: string, attributes: string[]) {
  let focus = document.activeElement
  let pending: number | null = null
  const notify = () => {
    if (pending !== null) window.clearTimeout(pending)
    pending = null
    focus = document.activeElement
    listener()
  }
  const settled = () => {
    if (pending === null) pending = window.setTimeout(notify, 0)
  }
  const handlers = new Map<string, () => void>(focusEvents.map(name => [name, name === 'focusout' || name === 'blur' ? settled : notify]))
  for (const [name, handler] of handlers) window.addEventListener(name, handler, true)
  const observer = new MutationObserver((records) => {
    if (document.activeElement !== focus || touches(records, parts)) notify()
  })
  observer.observe(document.body, { childList: true, subtree: true, attributes: true,
    attributeFilter: ['inert', 'hidden', 'aria-hidden', 'disabled', 'readonly', 'open', ...attributes] })
  const reread = window.setInterval(() => {
    if (document.visibilityState === 'visible') notify()
  }, heartbeat)
  return () => {
    for (const [name, handler] of handlers) window.removeEventListener(name, handler, true)
    if (pending !== null) window.clearTimeout(pending)
    observer.disconnect()
    window.clearInterval(reread)
  }
}

const automated = automatedBrowser(navigator)
export const focusedNow = () => !automated && document.visibilityState === 'visible' && document.hasFocus()
const roles = new Set([
  'alertdialog', 'application', 'button', 'checkbox', 'combobox', 'dialog', 'document', 'grid', 'gridcell', 'link', 'listbox',
  'main', 'menu', 'menuitem', 'navigation', 'option', 'radio', 'region', 'searchbox', 'slider', 'switch', 'tab', 'tabpanel',
  'textbox', 'toolbar', 'tree', 'treeitem',
])
const tagShape = /^[a-z][a-z0-9-]{0,31}$/

export const viewNow = (): PageView => viewOf(document.activeElement, document.hasFocus(), document.visibilityState)

export function viewOf(active: Element | null, hasFocus: boolean, visibility: string): PageView {
  const tag = active?.tagName.toLowerCase()
  const role = active?.getAttribute('role')?.trim().toLowerCase()
  return {
    hasFocus, visibility: visibility === 'visible' || visibility === 'hidden' ? visibility : 'unknown',
    ...(tag && tagShape.test(tag) ? { active: tag } : {}),
    ...(role ? { role: roles.has(role) ? role : 'other' } : {}),
  }
}

export type Shown = {
  conversation: Id | null; draft: boolean; newConversation?: boolean; parent?: Id; pageConversation: Id | null; problem?: string; focused: boolean
  choices?: Id[]; reads?: boolean; view?: PageView
}

export type PageNow = Shown & { labelsOf: Id[]; lease?: number; hidden?: boolean }

export const leaseOf = (focused: boolean, now: number, visible = true): { lease?: number; hidden?: boolean } =>
  focused ? {} : { lease: Math.floor(now / shownRenew), ...(visible ? {} : { hidden: true }) }

export function reportOf(now: PageNow): Shown {
  const report: Partial<PageNow> = { ...now }
  delete report.labelsOf
  return report as Shown
}

let labels: Record<string, string> = {}
const labelListeners = new Set<() => void>()

export function showLabels(next: Record<string, string> | undefined) {
  const value = next ?? {}
  if (JSON.stringify(value) === JSON.stringify(labels)) return
  labels = value
  for (const listener of labelListeners) listener()
}

export function labelsFor(ids: Id[]): Record<string, string> {
  return Object.fromEntries(ids.filter(id => labels[String(id)] !== undefined).map(id => [String(id), labels[String(id)]]))
}

export function labelOf(conversation: Id | null): string | null {
  return conversation === null ? null : labels[String(conversation)] ?? null
}

export function subscribeLabels(listener: () => void) {
  labelListeners.add(listener)
  return () => { labelListeners.delete(listener) }
}

export const readsTheFront = (ask: unknown) => (ask as { kind?: string } | null)?.kind === 'read'

export const retryPause = 250
export const reportRetryPause = 2000
export const retryLimit = 10000

type Labels = Record<string, string>

export type Reporting<Ask> = {
  report: Shown
  labelsOf: Id[]
  signal: AbortSignal
  tell: (labelsOf: Id[], report: Shown) => Promise<{ labels?: Labels }>
  ask: (asking: boolean, labelsOf: Id[], labels: Labels, report: Shown) => Promise<{ ask: Ask | null; labels?: Labels }>
  handle: (ask: Ask) => Promise<Shown | void>
}

const later = (ms: number) => new Promise((resolve) => window.setTimeout(resolve, ms))

export async function keepReporting<Ask>({ report: first, labelsOf, signal, tell, ask, handle }: Reporting<Ask>) {
  let report = first
  let pause = first.focused ? retryPause : reportRetryPause
  while (!signal.aborted) {
    const asking = report.focused && (report.draft || report.newConversation === true)
    let given: Ask | null = null
    try {
      if (report.focused) {
        const answer = await ask(asking, labelsOf, labelsFor(labelsOf), report)
        if (signal.aborted) return
        showLabels(answer.labels)
        given = answer.ask
      } else {
        const answer = await tell(labelsOf, report)
        if (!signal.aborted) showLabels(answer.labels)
        return
      }
      pause = retryPause
    } catch {
      if (signal.aborted) return
      await later(pause)
      pause = Math.min(pause * 2, retryLimit)
      continue
    }
    if (given && (asking || readsTheFront(given)) && !signal.aborted) report = (await handle(given)) ?? report
  }
}
