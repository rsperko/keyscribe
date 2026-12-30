import { arr, bool, lit, method, nul, num, obj, opt, Server, SessionId, str, union, unknown } from '@earendil-works/pi-roam/v1'
import type { Static } from '@earendil-works/pi-roam/v1'
import { dictation } from './plugin.ts'

export const TurnEvent = union([
  obj({ kind: lit('placed'), request: str(), entry: str() }),
  obj({ kind: lit('input'), entry: str(), author: str(), text: str() }),
  obj({ kind: lit('reply'), text: str(), stop: str() }),
  obj({ kind: lit('busy'), busy: bool(), since: opt(num()) }),
])
export type TurnEvent = Static<typeof TurnEvent>

export const Turns = dictation.remote('turns', {
  version: 1,
  params: { session: SessionId },
  hostAddress: () => Server(),
  admission: obj({}),
  state: {},
  methods: { report: method(obj({ events: arr(TurnEvent) }), nul()) },
}, { linger: false })

export const Go = obj({ id: str(), session: SessionId })
export type Go = Static<typeof Go>

export const Pages = dictation.remote('pages', {
  version: 1,
  params: { page: str({ min: 1, max: 64 }) },
  hostAddress: () => Server(),
  admission: obj({}),
  state: { opened: str() },
  events: { go: Go },
  methods: {
    went: method(obj({ id: str() }), nul()),
    shows: method(obj({ report: unknown() }), nul()),
    next: method(obj({ report: unknown() }), obj({ read: opt(str()) })),
  },
}, { linger: false })
