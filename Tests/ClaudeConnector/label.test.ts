import { expect, test } from 'claude-code/testing'
import { nextHello } from './reconnecting'
import { harness, cleared } from './support'

test('a label stays until the app is gone, and clears when its ready file goes', async ($, on) => {
  const h = harness(on)
  await h.connect($)
  await h.deliver([{ op: 'status', id: 'r1', expectedSession: 's1', text: 'Dictating' }])
  await h.answerEvents()
  h.ready(undefined)
  h.open('/poll')[0].refuse()
  await h.settle()
  expect(h.statuses).toEqual(['Dictating', undefined])
})

for (const [ending, end] of Object.entries({
  'the app quiets the connector': async (h: any) => {
    await h.deliver([{ op: 'quiet', id: 'q1', expectedSession: 's1' }])
  },
  'the app retires the connector': async (h: any) => {
    await h.deliver([{ op: 'retire', id: 'q1', expectedSession: 's1' }])
  },
  'the session ends': async (h: any, $: any) => {
    await cleared($, h, 's2')
  },
})) {
  test(`a shown label clears once when ${ending}`, async ($, on) => {
    const h = harness(on)
    await h.connect($)
    await h.deliver([{ op: 'status', id: 'r1', expectedSession: 's1', text: 'Dictating' }])
    await h.answerEvents()
    await end(h, $)
    await h.settle()
    expect(h.statuses).toEqual(['Dictating', undefined])
  })
}

test('a ready file that cannot be read is not taken for an app that is gone', async ($, on) => {
  const h = harness(on)
  await h.connect($)
  await h.deliver([{ op: 'status', id: 'r1', expectedSession: 's1', text: 'Dictating' }])
  await h.answerEvents()
  h.unreadable['/tmp/ks-ready.json'] = 'EMFILE: too many open files'
  h.open('/poll')[0].refuse()
  await h.settle()
  expect(h.statuses).toEqual(['Dictating'])
  h.unreadable['/tmp/ks-ready.json'] = undefined
  const hello = await nextHello(h)
  expect(hello.body.label).toBe('Dictating')
  hello.answer(200)
  await h.settle()
  expect(h.statuses).toEqual(['Dictating'])
})

test('a shown label clears when the app relaunches speaking another protocol', async ($, on) => {
  const h = harness(on)
  await h.connect($)
  await h.deliver([{ op: 'status', id: 'r1', expectedSession: 's1', text: 'Dictating' }])
  await h.answerEvents()
  h.ready('L2', 99)
  h.open('/poll')[0].refuse()
  await h.settle()
  expect(h.statuses).toEqual(['Dictating', undefined])
})

test('a label sent in the same poll as a disconnect is never drawn after the disconnect clears the line', async ($, on) => {
  const h = harness(on)
  await h.connect($)
  await h.deliver([{ op: 'status', id: 'r1', expectedSession: 's1', text: 'Dictating' }])
  await h.answerEvents()
  await h.deliver([{ op: 'status', id: 'r2', expectedSession: 's1', text: 'Renamed' }, { op: 'quiet', id: 'q1', expectedSession: 's1' }])
  await h.answerEvents()
  expect(h.statuses.slice(-1)).toEqual([undefined])
  expect(h.statuses.slice(h.statuses.indexOf(undefined))).not.toContain('Renamed')
})

test('a label sent after a disconnect in the same poll is not drawn', async ($, on) => {
  const h = harness(on)
  await h.connect($)
  await h.deliver([{ op: 'status', id: 'r1', expectedSession: 's1', text: 'Dictating' }])
  await h.answerEvents()
  await h.deliver([{ op: 'quiet', id: 'q1', expectedSession: 's1' }, { op: 'status', id: 'r2', expectedSession: 's1', text: 'Renamed' }])
  await h.answerEvents()
  expect(h.statuses.slice(-1)).toEqual([undefined])
  expect(h.statuses).not.toContain('Renamed')
})
