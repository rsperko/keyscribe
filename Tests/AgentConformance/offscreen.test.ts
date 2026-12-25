import assert from "node:assert/strict"
import { rmSync } from "node:fs"
import { test } from "node:test"
import { exercises, unavailable } from "./exercises.ts"
import { ClaudeDriver } from "./lib/claude.ts"
import { CodexDriver } from "./lib/codex.ts"
import { CopilotDriver } from "./lib/copilot.ts"
import { OpencodeDriver } from "./lib/opencode.ts"
import { OmpDriver, PiDriver } from "./lib/pi.ts"

test("OFFSCREEN drivers offer no windows and skip exercises that need the front or the clipboard", () => {
  const drivers = [ClaudeDriver, CodexDriver, CopilotDriver, OpencodeDriver, OmpDriver, PiDriver]
  const environment = { OFFSCREEN: "1", AGENT_TERMINAL: "must-not-be-checked", TMUX_BIN: "/not-run/tmux",
    ...Object.fromEntries(["CLAUDE", "CODEX", "COPILOT", "OPENCODE", "OMP", "PI"].map((kind) => [`${kind}_BIN`, "/not-run/agent"])) }
  const saved = Object.fromEntries(Object.keys(environment).map((key) => [key, process.env[key]]))
  Object.assign(process.env, environment)
  try {
    for (const Driver of drivers) {
      const agent = new Driver("test")
      try {
        assert.equal(agent.window, undefined, agent.kind)
        const reason = (id: string) => unavailable(exercises.find((exercise) => exercise.id === id)!, agent, true)
        assert.match(reason("N15")!, /conversation in front/)
        assert.match(reason("I2")!, /clipboard/)
        assert.equal(reason("D2"), undefined)
      } finally { rmSync(agent.root, { recursive: true, force: true }) }
    }
  } finally {
    for (const [key, value] of Object.entries(saved)) if (value === undefined) delete process.env[key]; else process.env[key] = value
  }
})
