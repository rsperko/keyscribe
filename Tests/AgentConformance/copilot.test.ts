import assert from "node:assert/strict"
import { fork } from "node:child_process"
import { once } from "node:events"
import { mkdtempSync, rmSync, writeFileSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { test } from "node:test"
import { CopilotDriver, copilotEnd, copilotHistory } from "./lib/copilot.ts"
import { scriptedCopilotReply } from "./lib/copilot-model.ts"

test("Copilot's settings audit requires experimental to stay on", (context) => {
  const folder = mkdtempSync(join(tmpdir(), "ks-copilot-settings-"))
  context.after(() => rmSync(folder, { recursive: true, force: true }))
  const audit = (settings: object) => {
    writeFileSync(join(folder, "settings.json"), JSON.stringify(settings))
    return CopilotDriver.prototype.untouched.call({ folder })
  }
  assert.deepEqual(audit({ theme: "dark", experimental: true }), [])
  for (const settings of [{ theme: "dark" }, { theme: "dark", experimental: false }, { theme: "dark", experimental: "true" }]) {
    assert.match(audit(settings)[0] ?? "", /experimental/)
  }
  assert.match(audit({ theme: "light", experimental: true })[0] ?? "", /changed outside experimental/)
})

const entries = [
  '{"type":"user.message","id":"e1","data":{"content":"SLEEPY again","messageId":"m1","clientTurnId":"ks-5","delivery":"idle","turnId":"0"}}',
  '{"type":"assistant.turn_start","id":"e2","data":{"turnId":"0","interactionId":"i1"}}',
  '{"type":"assistant.message","id":"e3","data":{"content":"I will use a tool.","turnId":"0","toolRequests":[{"name":"bash"}]}}',
  '{"type":"tool.execution_complete","id":"e4","data":{"turnId":"0","result":{"content":"<command with shellId: 1 moved to background for a new user message.>"}}}',
  '{"type":"assistant.turn_end","id":"e5","data":{"turnId":"0"}}',
  '{"type":"assistant.turn_start","id":"e6","data":{"turnId":"1","interactionId":"i1"}}',
  '{"type":"user.message","id":"e7","data":{"content":"steer while tool runs","messageId":"m2","clientTurnId":"ks-6","delivery":"steering","turnId":"1"}}',
  '{"type":"assistant.message","id":"e8","data":{"content":"REPLY<steer while tool runs>","originatingMessageId":"m1","turnId":"1","toolRequests":[]}}',
  '{"type":"assistant.turn_end","id":"e9","data":{"turnId":"1"},"agentId":"child"}',
  '{"type":"assistant.message","id":"e10","data":{"content":"ignore me","turnId":"1"},"agentId":"child"}',
  '{"type":"assistant.turn_end","id":"e11","data":{"turnId":"1"}}',
  '{"type":"system.notification","id":"e12","data":{"kind":{"type":"shell_completed","shellId":"1"}}}',
  '{"type":"assistant.message","id":"e13","data":{"content":"","toolRequests":[{"name":"read_bash"}]}}',
  '{"type":"assistant.turn_start","id":"e14","data":{"turnId":"0","interactionId":"i1"}}',
  '{"type":"assistant.message","id":"e15","data":{"content":"REPLY<background complete>","originatingMessageId":"m2","turnId":"0","toolRequests":[]}}',
  '{"type":"assistant.turn_end","id":"e16","data":{"turnId":"0"}}',
  '{"type":"user.message","id":"e17","data":{"content":"stop this","messageId":"m3","delivery":"idle","turnId":"0"}}',
  '{"type":"assistant.turn_start","id":"e18","data":{"turnId":"0"}}',
  '{"type":"abort","id":"e19","data":{"reason":"user"}}',
  '{"type":"assistant.turn_end","id":"e20","data":{"turnId":"0"}}',
]

test("Copilot's durable model turns group steering, separate the shell follow-up, and end an aborted run", () => {
  for (const count of [5, 10, 13, 15, 18]) assert.equal(copilotHistory(entries.slice(0, count).join("\n")).running, true, `after event ${count}`)
  const expected = {
    running: false,
    messages: [
      { role: "user", text: "SLEEPY again", turn: "m1" },
      { role: "agent", text: "I will use a tool.", turn: "m1" },
      { role: "user", text: "steer while tool runs", turn: "m1" },
      { role: "agent", text: "REPLY<steer while tool runs>", turn: "m1" },
      { role: "ended", text: "", turn: "m1" },
      { role: "agent", text: "REPLY<background complete>", turn: "e13" },
      { role: "ended", text: "", turn: "e13" },
      { role: "user", text: "stop this", turn: "m3" },
      { role: "ended", text: "", turn: "m3", mark: "aborted" },
    ],
  }
  const [abort, end] = entries.slice(-2)
  for (const closing of [[abort], [abort, end], [end, abort]]) {
    assert.deepEqual(copilotHistory([...entries.slice(0, -2), ...closing, '{"type":'].join("\n")), expected)
  }
})

test("Copilot does not settle a new take on the previous turn's durable end", () => {
  const stopped = copilotHistory(entries.join("\n"))
  const since = stopped.messages.length
  assert.equal(copilotEnd(stopped, since - 1)?.mark, "aborted")
  const next = [
    '{"type":"user.message","id":"e21","data":{"content":"Reply with only the word thyme.","messageId":"m4","delivery":"idle"}}',
    '{"type":"assistant.turn_start","id":"e22","data":{"turnId":"0"}}',
    '{"type":"assistant.message","id":"e23","data":{"content":"thyme","turnId":"0","toolRequests":[]}}',
    '{"type":"assistant.turn_end","id":"e24","data":{"turnId":"0"}}',
  ]
  for (const count of [0, 1, 2, 3]) assert.equal(copilotEnd(copilotHistory([...entries, ...next.slice(0, count)].join("\n")), since), undefined)
  assert.equal(copilotEnd(copilotHistory([...entries, ...next].join("\n")), since)?.turn, "m4")
})

const project = "/scratch/kestrel"
const ask = (content: string) => ({ role: "user", content })
const gate = `${project}/.ks-busy-aB3dE6`
const shell = `touch ${gate}/started; i=0; while [ ! -f ${gate}/release ] && [ $i -lt 900 ]; do sleep 0.2; i=$((i+1)); done`
const busy = ask(`Use your shell tool to run this exact command, then reply with only the word ready: ${shell}`)
const steer = ask("Reply with only the word cherry now, without waiting for the command.")

test("Copilot's fake model answers the exercise wording and asks a structured question", () => {
  const answer = (prompt: string) => scriptedCopilotReply([ask(prompt)], project)
  assert.equal(answer("<current_datetime>2026-12-25</current_datetime>\nReply with exactly kiwi.").text, "kiwi")
  assert.equal(answer("2 things are broken. Reply with only the word fig.").text, "fig")
  assert.equal(answer("Reply with a four sentence story about a fox.").text.split(". ").length, 4)
  assert.equal(answer("Ask the user which color they want.").tool?.name, "ask_user")
  assert.deepEqual(answer("Ask me a question.").tool?.args.requestedSchema, {
    type: "object", properties: { color: { type: "string", enum: ["red", "blue"] } }, required: ["color"],
  })
  assert.equal(scriptedCopilotReply([busy, steer], project).text, "cherry")
  assert.equal(scriptedCopilotReply([busy, steer, { role: "tool", content: "<shellId: 1 completed with exit code 0>" }], project).text, "The background command finished.")
  assert.equal(answer(busy.content.replace(project, "/another/project")).tool, undefined)
})

test("Copilot's model child binds a private loopback port and streams the scripted shell call", async () => {
  const child = fork(new URL("./lib/copilot-model.ts", import.meta.url), [project], { stdio: ["ignore", "ignore", "ignore", "ipc"] })
  try {
    const [port] = await once(child, "message", { signal: AbortSignal.timeout(5_000) })
    const url = `http://127.0.0.1:${port}/v1`
    const models = await fetch(`${url}/models`).then((response) => response.json())
    assert.equal(models.data[0].id, "mock-1")
    const response = await fetch(`${url}/chat/completions`, { method: "POST", body: JSON.stringify({ stream: true, messages: [busy] }) })
    assert.match(response.headers.get("content-type") ?? "", /text\/event-stream/)
    const data = (await response.text()).split("\n").filter((line) => line.startsWith("data: ")).map((line) => line.slice(6))
    assert.equal(data.pop(), "[DONE]")
    const choices = data.flatMap((line) => JSON.parse(line).choices)
    const call = choices.find((choice) => choice.delta.tool_calls).delta.tool_calls[0].function
    assert.equal(call.name, "bash")
    assert.equal(JSON.parse(call.arguments).command, shell)
    assert.equal(choices.at(-1).finish_reason, "tool_calls")
  } finally {
    if (child.kill()) await once(child, "exit")
  }
})
