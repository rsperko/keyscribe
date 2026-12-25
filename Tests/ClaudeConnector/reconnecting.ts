import { expect, test } from 'claude-code/testing'
import { type Request, briefly, harness } from './support'

const losses: Record<string, (h: any, $: any) => Promise<void> | void> = {
  'the host cuts the poll off': (h) => {
    const poll = h.open('/poll')[0]
    expect(poll.timeoutMs).toBeUndefined()
    poll.fail('$.http.fetch(http://keyscribe/poll) aborted: no complete answer within 30000ms')
  },
  'the poll is refused': (h) => h.open('/poll')[0].refuse(),
  'the poll outlives its deadline': (h) => h.clock.advance(310000),
  'the app answers the poll with an error': (h) => h.open('/poll')[0].answer(500),
  'the app does not take an event': async (h, $) => {
    await h.typed($)
    await h.settle()
    h.open('/event')[0].answer(500)
  },
}

const reconnects: Record<string, { meet: (h: any, hello: Request) => Promise<void> | void, keeps: boolean }> = {
  'the app takes the hello': { meet: (h, hello) => hello.answer(200), keeps: true },
  'the hello is late, then the app takes the next one': {
    meet: async (h, hello) => {
      await h.clock.advance(2000)
      await h.settle()
      hello.answer(200)
      await h.settle()
      const next = await nextHello(h)
      expect(next.body.label).toBe(hello.body.label)
      next.answer(200)
    },
    keeps: true,
  },
  'the hello fails for a reason other than a refusal, then the app takes the next one': {
    meet: async (h, hello) => {
      hello.fail('socket hang up')
      await h.settle()
      const next = await nextHello(h)
      expect(next.body.label).toBe(hello.body.label)
      next.answer(200)
    },
    keeps: true,
  },
  'the app crashed': { meet: (h, hello) => hello.refuse(), keeps: false },
  'the app refuses the hello': { meet: (h, hello) => hello.answer(401), keeps: false },
  'the app does not know the installation': { meet: (h, hello) => hello.answer(403), keeps: false },
}

const hostFetchCutoffSeconds = 30

export async function nextHello(h: any) {
  for (let i = 0; i < 200 && !h.open('/event').some((r: Request) => r.body.op === 'hello'); i++) {
    await h.settle(briefly)
    await h.clock.advance(1000)
    if (i === hostFetchCutoffSeconds) {
      for (const poll of h.open('/poll')) poll.fail('$.http.fetch(http://keyscribe/poll) aborted: no complete answer within 30000ms')
    }
  }
  await h.settle()
  return h.open('/event').find((r: Request) => r.body.op === 'hello')
}

export function reconnecting(labeled: boolean) {
  for (const [loss, lose] of Object.entries(losses)) {
    for (const [reconnect, { meet, keeps }] of Object.entries(reconnects)) {
      test(`${labeled ? 'a shown label' : 'no label'}: ${loss}, then ${reconnect}`, { timeoutMs: 60000 }, async ($, on) => {
        const h = harness(on)
        await h.connect($)
        if (labeled) {
          await h.deliver([{ op: 'status', id: 'r1', expectedSession: 's1', text: 'Dictating' }])
          await h.answerEvents()
        }
        const before = h.statuses.slice()
        await lose(h, $)
        await h.settle()
        expect(h.statuses).toEqual(before)
        const hello = await nextHello(h)
        expect(hello.body.label).toBe(labeled ? 'Dictating' : undefined)
        await meet(h, hello)
        await h.settle()
        expect(h.statuses).toEqual(labeled && !keeps ? ['Dictating', undefined] : before)
      })
    }
  }
}
