import { expect, test } from 'claude-code/testing'
import { ask, cleared, dropConnection, ended, harness } from './support'

const command = (id = 'c1', name = 'compact', extra: any = {}) => ({ op: 'command', id, expectedSession: 's1', name, expiresAt: Number.MAX_SAFE_INTEGER, ...extra })
const compacted = { messages: [{ role: 'user', text: 'summary', toolUses: [] }], tokensBefore: 900, tokensAfter: 100 }
const said = (h: any, id = 'c1') => h.events().filter((b: any) => b.request === id && b.op !== 'ack').map((b: any) => b.op === 'refused' ? 'refused:' + b.reason : b.op)
const engineRefusal = 'test: next() passed an argument with messages that are not a list'

function compactions(on: any) {
  const calls: Array<(answer: any) => void> = []
  const engine = { refuses: false, held: false, veto: null as string | null }
  const asked: any[] = []
  on('session.compact', ($: any, e: any) => {
    asked.push(e)
    if (engine.refuses) throw new Error('refused')
    if (engine.veto) return { skip: engine.veto }
    if (!engine.held) return compacted
    return new Promise((resolve) => { calls.push(resolve) })
  })
  return { engine, calls, asked }
}

async function sent(h: any, cmd: any = command()) {
  await h.deliver([cmd])
  await h.clock.advance(1000)
  await h.answerEvents()
}

const ids = (hello: any) => (hello.commands || []).map((c: any) => c.id)
const offered = (h: any) => ids(h.events()[0])

test('the hello lists each host command the connector can run on this Claude Code', async ($, on) => {
  const h = harness(on)
  await h.connect($)
  expect(offered(h)).toEqual(['compact'])
})

for (const version of ['2.1.331', '2.0.999', 'unknown']) {
  test(`a Claude Code ${version}, older than the one compact was verified on, is offered no command and never runs one`, async ($, on) => {
    const h = harness(on)
    const { calls, engine } = compactions(on)
    engine.held = true
    h.live.version = version
    await h.connect($)
    expect(offered(h)).toEqual([])
    await sent(h)
    expect(said(h)).toEqual(['refused:unsupported'])
    expect(calls.length).toBe(0)
  })
}

test('a version read that never answers is given up on, the hello goes out offering nothing, and later hellos neither wait on it nor ask again', async ($, on) => {
  const h = harness(on)
  h.version.held = true
  await $.session.start({ surface: 'terminal', isInteractive: true, cwd: '/work' })
  await h.settle()
  await h.clock.advance(1000)
  await h.settle()
  const hello = h.open('/event')[0]
  expect(hello.body.op).toBe('hello')
  expect(ids(hello.body)).toEqual([])
  hello.answer(200)
  await h.settle()
  await dropConnection(h)
  const again = h.events().filter((b: any) => b.op === 'hello').at(-1)
  expect(ids(again)).toEqual([])
  expect(h.version.reads).toBe(1)
  h.version.release()
  await h.settle()
  await dropConnection(h)
  const answered = h.events().filter((b: any) => b.op === 'hello').at(-1)
  expect(ids(answered)).toEqual(['compact'])
  expect(h.version.reads).toBe(1)
})

test('the hello declares each command with its title, its spoken words, its own name and what words after it become', async ($, on) => {
  const h = harness(on)
  await h.connect($)
  expect(h.events()[0].commands).toEqual([
    { id: 'compact', title: 'Compact the conversation', words: ['compact'], native: '/compact', argument: 'instructions' },
  ])
  expect(h.events()[0].features.some((f: string) => f.startsWith('command:'))).toBe(false)
})

test('the words after a command reach Claude Code as its instructions, and a command with none is asked plainly', async ($, on) => {
  const h = harness(on)
  const { asked } = compactions(on)
  await h.connect($)
  await sent(h, command('c1', 'compact', { argument: 'keep the release plan' }))
  await sent(h, command('c2'))
  expect(said(h, 'c1')).toEqual(['started'])
  expect(said(h, 'c2')).toEqual(['started'])
  expect(asked.map((e) => e.instructions ?? null)).toEqual(['keep the release plan', null])
})

test('a newer Claude Code is offered compact', async ($, on) => {
  const h = harness(on)
  h.live.version = '2.2.0'
  await h.connect($)
  expect(offered(h)).toEqual(['compact'])
})

test('a compaction that runs is started at once, reported no further, and noted in the transcript when it ends', async ($, on) => {
  const h = harness(on)
  const { engine, calls } = compactions(on)
  await h.connect($)
  engine.held = true
  await sent(h)
  expect(said(h)).toEqual(['started'])
  expect(calls.length).toBe(1)
  calls[0](compacted)
  await h.settle()
  await h.answerEvents()
  expect(said(h)).toEqual(['started'])
  expect(h.logs.slice(-1)[0]).toBe('Compacted this conversation, as asked by voice.')
})

test('a compaction that finishes inside the refusal window is started', async ($, on) => {
  const h = harness(on)
  compactions(on)
  await h.connect($)
  await sent(h)
  expect(said(h)).toEqual(['started'])
})

test('a compaction that ends after its session was cleared notes nothing in the new session', async ($, on) => {
  const h = harness(on)
  const { engine, calls } = compactions(on)
  await h.connect($)
  engine.held = true
  await sent(h)
  const logged = h.logs.length
  await cleared($, h, 's2')
  calls[0](compacted)
  await h.settle()
  await h.answerEvents()
  expect(said(h)).toEqual(['started'])
  expect(h.logs.length).toBe(logged)
})

for (const [end, settle, note] of [
  ['finishes', (calls: any[]) => calls[0](compacted), 'Compacted this conversation, as asked by voice.'],
  ['is vetoed', (calls: any[]) => calls[0]({ skip: 'vetoed late' }), /^Couldn’t compact this conversation, as asked by voice: /],
] as const) {
  test(`a compaction that ${end} after the connection to the app dropped and came back is still noted in its conversation`, async ($, on) => {
    const h = harness(on)
    const { engine, calls } = compactions(on)
    await h.connect($)
    engine.held = true
    await sent(h)
    await dropConnection(h)
    settle(calls)
    await h.settle()
    await h.answerEvents()
    expect(said(h)).toEqual(['started'])
    expect(h.logs.slice(-1)[0]).toMatch(note)
  })
}

const refusals: Array<[string, (e: any) => void, string, string]> = [
  ['a rejection', (e) => { e.refuses = true }, 'refused:failed', engineRefusal],
  ['a veto', (e) => { e.veto = 'held by the release plugin' }, 'refused:skipped', 'held by the release plugin'],
]
for (const [why, setUp, outcome, detail] of refusals) {
  test(`Claude Code refusing at once for ${why} is a refusal with its reason, and nothing starts or is noted`, async ($, on) => {
    const h = harness(on)
    const { engine } = compactions(on)
    await h.connect($)
    setUp(engine)
    const logged = h.logs.length
    await sent(h)
    expect(said(h)).toEqual([outcome])
    expect(h.events().find((b: any) => b.op === 'refused').detail).toBe(detail)
    expect(h.logs.length).toBe(logged)
  })
}

for (const [end, outcome] of [['is vetoed', 'refused:skipped']] as const) {
  test(`a compaction that ${end} after it started is noted in the transcript and not reported`, async ($, on) => {
    const h = harness(on)
    const { engine, calls } = compactions(on)
    await h.connect($)
    engine.held = true
    await sent(h)
    calls[0]({ skip: 'vetoed late' })
    await h.settle()
    await h.answerEvents()
    expect(said(h)).toEqual(['started'])
    expect(h.logs.slice(-1)[0]).toMatch(/^Couldn’t compact this conversation, as asked by voice: /)
  })
}

const neverRun: Array<[string, any, string]> = [
  ['a command the connector does not offer', command('c1', 'clear'), 'refused:unsupported'],
  ['an expired command', command('c1', 'compact', { expiresAt: 0 }), 'refused:expired'],
  ['a command for another session', command('c1', 'compact', { expectedSession: 's2' }), 'refused:sessionChanged'],
  ['a command while quiet', command(), 'refused:disconnected'],
]
for (const [what, cmd, outcome] of neverRun) {
  test(`${what} never runs`, async ($, on) => {
    const h = harness(on)
    const { calls, engine } = compactions(on)
    engine.held = true
    await h.connect($)
    if (outcome === 'refused:disconnected') {
      await h.deliver([{ op: 'quiet', id: 'q1', expectedSession: 's1' }])
      await h.answerEvents()
    }
    await sent(h, cmd)
    expect(said(h)).toEqual([outcome])
    expect(calls.length).toBe(0)
  })
}

test('a command delivered twice on one connection runs once', async ($, on) => {
  const h = harness(on)
  const { calls, engine } = compactions(on)
  engine.held = true
  await h.connect($)
  await h.deliver([command(), command()])
  await h.clock.advance(1000)
  await h.answerEvents()
  expect(calls.length).toBe(1)
  expect(said(h)).toEqual(['started'])
})

const states = ['idle', 'working', 'waiting'] as const
const afters = ['turnStart', 'turnEnd', 'dialog', 'draft', 'disconnect', 'nothing'] as const
for (const state of states) {
  for (const after of afters) {
    test(`a command arriving ${state} is decided then, and ${after} afterwards changes nothing`, async ($, on) => {
      const h = harness(on)
      const { engine, calls } = compactions(on)
      await h.connect($)
      engine.held = true
      if (state !== 'idle') {
        await $.turn.start({ text: 'work', turnId: 't1' })
        engine.refuses = true
      }
      if (state === 'waiting') void ask($)
      await h.settle()
      await h.answerEvents()
      await sent(h)
      const atArrival = said(h)
      expect(atArrival).toEqual(state === 'idle' ? ['started'] : ['refused:failed'])
      if (after === 'turnStart') await $.turn.start({ text: 'more', turnId: 't2' })
      if (after === 'turnEnd' && state !== 'idle') {
        await $.turn.complete(ended())
        engine.refuses = false
      }
      if (after === 'dialog') void ask($)
      if (after === 'draft') h.box.text = 'half a thought'
      if (after === 'disconnect') await dropConnection(h)
      await h.settle()
      await h.answerEvents()
      await h.clock.advance(5000)
      await h.answerEvents()
      expect(calls.length).toBe(state === 'idle' ? 1 : 0)
      expect(said(h)).toEqual(atArrival)
      if (state === 'idle') {
        calls[0](compacted)
        await h.settle()
        await h.answerEvents()
        expect(said(h)).toEqual(['started'])
      }
      expect(h.submits).toEqual([])
      expect(h.box.text).toBe(after === 'draft' ? 'half a thought' : '')
    })
  }
}
