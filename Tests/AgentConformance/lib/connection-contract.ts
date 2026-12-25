import assert from "node:assert/strict"
import { test } from "node:test"

type Command = {
  op: string
  id: string
  expectedSession?: string
  expiresAt?: number
  text?: string
  merge?: boolean
}

type Request = {
  at: number
  path: string
  body: {
    op?: string
    session?: string
    installation?: string
    connection?: string
    instance?: string
    members?: { session: string; instance: string }[]
    wait?: number
    waiting?: { title?: string }
    reason?: string
    request?: string
    answer?: string
  }
  auth: string
  settled: boolean
  cancelled: boolean
  answer: (status: number, text?: string) => void
  fail: (message: string) => void
}

export type ConnectionFixture = {
  session: string
  token: string
  installation: string
  start: () => Promise<void>
  stop: () => void
  requests: readonly Request[]
  now: () => number
  advance: (ms: number) => Promise<void>
  relaunch: (launch: string) => Promise<void>
  deliver: (commands: Command[]) => Promise<void>
  deliveries: () => number
  acceptDictation: () => Promise<void>
  beginTurn: () => Promise<void>
  openPrompt: (title: string) => Promise<void>
  finishTurn: (reply: string) => Promise<void>
  holdSubmission: () => Promise<() => Promise<void>>
}

const hellos = (f: ConnectionFixture) => f.requests.filter(r => r.path === "/event" && r.body.op === "hello" && r.body.session === f.session)
const polls = (f: ConnectionFixture) => f.requests.filter(r => r.path === "/poll" && !r.settled)
const events = (f: ConnectionFixture, op: string) => f.requests.filter(r => r.path === "/event" && r.body.op === op)
const failHellos = (f: ConnectionFixture) => {
  for (const r of f.requests.filter(r => r.path === "/event" && r.body.op === "hello" && !r.settled)) r.fail("connect ECONNREFUSED")
}
const submit = (f: ConnectionFixture, expectedSession = f.session): Command => ({
  op: "submit", id: "dictation", expectedSession, expiresAt: f.now() + 8_000, text: "run the tests", merge: true,
})

async function answerEvents(f: ConnectionFixture, hello = "{}") {
  for (let i = 0; i < 100; i++) {
    const pending = f.requests.filter(r => r.path === "/event" && !r.settled)
    if (!pending.length) return
    for (const r of pending) r.answer(200, r.body.op === "hello" && r.body.session === f.session ? hello : "{}")
    await f.advance(0)
  }
  assert.fail("events did not drain")
}

async function connect(f: ConnectionFixture, hello = "{}") {
  await f.start()
  assert.ok(hellos(f)[0], "no hello for the conversation")
  await answerEvents(f, hello)
  assert.equal(polls(f).length, 1)
}

async function retry(f: ConnectionFixture, previous: Request) {
  for (let waited = 0; waited < 150_000; waited += 500) {
    await f.advance(500)
    const next = hellos(f).at(-1)
    if (next && next !== previous) return next
  }
  assert.fail("the conversation did not say hello again")
}

const cases = {
  handshake: ["hello authenticates and keeps one poll", async f => {
    await connect(f)
    const [hello] = hellos(f)
    assert.equal(hello.auth, f.token)
    assert.equal(hello.body.installation, f.installation)
    const poll = polls(f)[0].body
    assert.equal(poll.connection, hello.body.connection)
    const member = poll.members?.find(m => m.session === f.session) ?? poll
    assert.equal(member.session, f.session)
    assert.equal(member.instance, hello.body.instance)
    await f.deliver([])
    await answerEvents(f)
    assert.equal(polls(f).length, 1)
    assert.equal(hellos(f).length, 1)
  }],
  backoff: ["unanswered and failed hellos retry with growing waits", async f => {
    await f.start()
    const [first] = hellos(f)
    const second = await retry(f, first)
    assert.equal(first.cancelled, true)
    failHellos(f)
    const third = await retry(f, second)
    failHellos(f)
    const fourth = await retry(f, third)
    assert.ok(fourth.at - third.at > third.at - second.at, "the retry wait did not grow")
    await answerEvents(f)
    assert.equal(polls(f).length, 1)
  }],
  relaunch: ["an unreachable bridge is tried promptly when a new launch is named", async f => {
    await f.start()
    let [hello] = hellos(f)
    for (let i = 0; i < 2; i++) {
      failHellos(f)
      hello = await retry(f, hello)
    }
    failHellos(f)
    await f.advance(0)
    await f.relaunch("L2")
    assert.equal(hellos(f).length, 4)
    await answerEvents(f)
    assert.equal(polls(f).length, 1)
  }],
  refusal: ["a refused hello goes quiet for that launch and retries once on relaunch", async f => {
    await f.start()
    for (const status of [403, 426]) {
      const count = hellos(f).length
      for (const r of f.requests.filter(r => r.body.op === "hello" && !r.settled)) r.answer(status)
      await f.advance(0)
      await f.advance(120_000)
      assert.equal(hellos(f).length, count, `hello retried after HTTP ${status}`)
      assert.equal(polls(f).length, 0)
      await f.relaunch(`L${status}`)
      assert.equal(hellos(f).length, count + 1)
    }
    await answerEvents(f)
    assert.equal(polls(f).length, 1)
    await f.advance(60_000)
    assert.equal(hellos(f).length, 3)
  }],
  retire: ["retire ends the connector even across app launches", async f => {
    await connect(f)
    await f.deliver([{ op: "retire", id: "retire" }])
    const count = f.requests.length
    await f.relaunch("L2")
    await f.advance(120_000)
    assert.equal(f.requests.length, count)
    assert.equal(polls(f).length, 0)
  }],
  deadline: ["a poll past its deadline reconnects", async f => {
    await connect(f)
    const [poll] = polls(f)
    const [hello] = hellos(f)
    assert.ok(poll.body.wait && poll.body.wait > 0)
    await f.advance(poll.body.wait * 1_000)
    assert.equal(poll.cancelled, true)
    if (hellos(f).length === 1) await retry(f, hello)
    await answerEvents(f)
    assert.notEqual(hellos(f).at(-1)?.body.connection, hello.body.connection)
    assert.equal(polls(f).length, 1)
  }],
  lostEvent: ["a lost event reconnects without acting on a pending old command", async f => {
    await connect(f)
    const release = await f.holdSubmission()
    await f.deliver([submit(f)])
    await answerEvents(f)
    await f.beginTurn()
    const started = events(f, "turnStarted").at(-1)
    assert.ok(started && !started.settled, "no turn event to lose")
    const [oldPoll] = polls(f)
    started.answer(409)
    await f.advance(0)
    if (!oldPoll.settled) oldPoll.answer(409)
    await f.advance(0)
    const [hello] = hellos(f)
    if (hellos(f).length === 1) await retry(f, hello)
    await answerEvents(f)
    await release()
    assert.equal(polls(f).length, 1)
    assert.notEqual(polls(f)[0], oldPoll)
    assert.equal(f.deliveries(), 0)
  }],
  duplicate: ["a command id on one connection acts once", async f => {
    await connect(f)
    const command = submit(f)
    await f.deliver([command])
    await answerEvents(f)
    assert.equal(f.deliveries(), 1)
    await f.acceptDictation()
    await f.finishTurn("done")
    await answerEvents(f)
    await f.deliver([command])
    await answerEvents(f)
    assert.equal(f.deliveries(), 1)
  }],
  quiet: ["a quiet hello stops observing and admit gives a full hello", async f => {
    await connect(f, JSON.stringify({ quiet: true }))
    const count = events(f, "turnComplete").length
    await f.beginTurn()
    await f.openPrompt("Choose a database")
    await answerEvents(f)
    assert.equal(events(f, "turnComplete").length, count)
    assert.equal(events(f, "turnStarted").length, 0)
    assert.equal(events(f, "waiting").length, 0)
    await f.deliver([{ op: "admit", id: "admit", expectedSession: f.session }])
    await answerEvents(f)
    assert.equal(hellos(f).length, 2)
    assert.equal(hellos(f)[1].body.installation, f.installation)
    assert.equal(hellos(f)[1].body.waiting?.title, "Choose a database")
    await f.finishTurn("for the app")
    await answerEvents(f)
    assert.equal(events(f, "turnComplete").at(-1)?.body.answer, "for the app")
  }],
  wrongSession: ["a command for another session is refused without acting", async f => {
    await connect(f)
    await f.deliver([submit(f, "unknown conversation")])
    await answerEvents(f)
    assert.equal(f.deliveries(), 0)
    assert.equal(events(f, "refused").find(r => r.body.request === "dictation")?.body.reason, "sessionChanged")
  }],
  receipt: ["a dictation is confirmed and only a lost receipt is sent again", async f => {
    await connect(f)
    await f.deliver([submit(f)])
    await f.acceptDictation()
    const [hello] = hellos(f)
    const receipts = () => events(f, "submitted").filter(r => r.body.request === "dictation")
    while (!receipts().length) {
      const pending = f.requests.find(r => r.path === "/event" && !r.settled)
      assert.ok(pending, "the connector did not confirm the delivery")
      pending.answer(200)
      await f.advance(0)
    }
    assert.equal(receipts().length, 1)
    const [oldPoll] = polls(f)
    receipts()[0].answer(409)
    await f.advance(0)
    if (!oldPoll.settled) oldPoll.answer(409)
    await f.advance(0)
    if (hellos(f).length === 1) await retry(f, hello)
    await answerEvents(f)
    assert.equal(receipts().length, 2)
    assert.notEqual(receipts()[1].body.connection, receipts()[0].body.connection)
    const greeted = hellos(f).at(-1)!
    polls(f)[0].fail("connection lost again")
    await retry(f, greeted)
    await answerEvents(f)
    assert.equal(receipts().length, 2)
    assert.equal(f.deliveries(), 1)
  }],
  longReply: ["a very long reply crosses bounded with its beginning and ending", async f => {
    await connect(f)
    await f.beginTurn()
    await f.finishTurn("beginning " + '\n"\\'.repeat(12_000) + " ending")
    await answerEvents(f)
    const answer = events(f, "turnComplete").at(-1)?.body.answer
    assert.ok(typeof answer === "string")
    assert.ok(answer.startsWith("beginning "))
    assert.ok(answer.endsWith(" ending"))
    assert.ok(JSON.stringify(answer).length <= 8 * 1024)
  }],
} satisfies Record<string, [string, (fixture: ConnectionFixture) => Promise<void>]>

export function connectionContract(adapter: string, create: () => ConnectionFixture, omitted: readonly (keyof typeof cases)[] = []) {
  for (const [key, [name, exercise]] of Object.entries(cases)) {
    test(`${adapter}: ${name}`, { skip: omitted.some(omission => omission === key) }, async () => {
      const fixture = create()
      try { await exercise(fixture) } finally { fixture.stop() }
    })
  }
}
