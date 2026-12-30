import { contribute, defineFacet, PI_WORKSPACE, Request, RequestInbox, withTicks, Workspace } from '@earendil-works/pi-roam/v1'
import type { Ctx, PiRoamPrincipal, SessionId, WorkspaceId } from '@earendil-works/pi-roam/v1'
import { inputAuthor, saidParts } from '@earendil-works/pi-roam/v1/harness'
import { Http, People, ServerRuntime } from '@earendil-works/pi-roam/v1/server'
import type { EntryRecord } from '@earendil-works/pi-roam/v1/server'
import { AgentConversation, ROOT_MAIN, SessionWorkspace } from '@earendil-works/pi-roam/v1/sessions'
import { driver } from './plugin.ts'

type Asked = { op?: string; name?: string; session?: string; text?: string; parent?: string; kind?: string; input?: unknown; answer?: unknown; thing?: string }

const textOf = (content: unknown) =>
  typeof content === 'string' ? content : (content as { type: string; text?: string }[]).flatMap(part => (part.type === 'text' ? [part.text ?? ''] : [])).join('\n')

const secret = process.env.CONFORMANCE_DRIVER_SECRET

export default defineFacet(host => {
  contribute(host, driver.id('route'), self => {
    const runtime = self.registry(ServerRuntime)
    const act = async (asked: Asked, owner: Ctx<PiRoamPrincipal>): Promise<unknown> => {
      const session = asked.session as SessionId
      if (asked.op === 'make') {
        const at = withTicks(await owner.get(Workspace, { workspace: (asked.parent ?? PI_WORKSPACE) as WorkspaceId }), 'make')!
        return at.makeWorkspace({ kind: (asked.kind ?? SessionWorkspace.name) as never, name: asked.name!, input: asked.input ?? {} }, owner)
      }
      if (asked.op === 'rename') {
        await withTicks(await owner.get(Workspace, { workspace: session as unknown as WorkspaceId }), 'rename')!.setName({ name: asked.name! }, owner)
        return null
      }
      if (asked.op === 'thing') {
        const at = withTicks(await owner.get(Workspace, { workspace: PI_WORKSPACE }), 'make')!
        return at.makeThing({ kind: asked.kind as never, name: asked.name!, input: asked.input }, owner)
      }
      if (asked.op === 'unmake') {
        await withTicks(await owner.get(Workspace, { workspace: PI_WORKSPACE }), 'move')!.removeThing({ thing: asked.thing as never }, owner)
        return null
      }
      if (asked.op === 'name') {
        const place = await owner.get(Workspace, { workspace: session as unknown as WorkspaceId })
        return place.info.value.name
      }
      if (asked.op === 'decline' || asked.op === 'answer') {
        const { rows } = await (await owner.get(RequestInbox, {})).actionablePage({ limit: 100 }, owner)
        const { request } = rows.find(row => row.conversation?.session === session)!
        const card = await owner.get(Request, { request })
        if (asked.op === 'answer') await withTicks(card, 'respond')!.answer({ answer: asked.answer }, owner)
        else await card.decline({}, owner)
        return null
      }
      const conversation = await owner.get(AgentConversation, { session, conversation: ROOT_MAIN })
      if (asked.op === 'say') {
        await withTicks(conversation, 'send')!.submit({ parts: [asked.text!], whenBusy: 'steer', requestId: crypto.randomUUID() }, owner)
        return null
      }
      if (asked.op === 'stop') {
        await withTicks(conversation, 'stop')!.abort(owner)
        return null
      }
      const read = withTicks(conversation, 'read')!
      const entries: EntryRecord[] = []
      for (let more = true; more;) {
        const page = await read.entries({ limit: 100, ...(entries.length ? { maxEntry: (entries[0].id - 1) as never } : {}) }, owner)
        const items = (page.items as EntryRecord[]).toSorted((a, b) => a.id - b.id)
        entries.unshift(...items)
        more = page.more
      }
      return entries.flatMap(entry => {
        const message = entry.model?.[0]
        if (message?.role === 'user') {
          const author = inputAuthor(entry)
          return [{ role: 'user', author: author ?? null, text: textOf(author ? saidParts(message.content as never, entry) : message.content), entry: entry.id }]
        }
        if (message?.role === 'assistant') return [{ role: 'assistant', text: textOf(message.content), stop: message.stopReason, entry: entry.id }]
        return []
      })
    }
    self.contribute(Http, {
      routes: {
        [`POST ${driver.route('do')}`]: {
          public: true,
          handler: async (request, ctx) => {
            if (!secret || request.headers.get('authorization') !== `Bearer ${secret}`) return { kind: 'error', status: 401 }
            const asked = await request.json() as Asked
            const value = await runtime.value.host.root(async root => {
              const { person, name } = await (await root.get(People, {})).owner({}, root)
              return runtime.value.host.root(owner => act(asked, owner), root, { principal: { kind: 'person', person, name } })
            }, ctx)
            return { kind: 'json', value: JSON.parse(JSON.stringify(value ?? null)) }
          },
        },
      },
    })
  })
})
