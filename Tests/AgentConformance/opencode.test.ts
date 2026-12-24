import assert from "node:assert/strict"
import { test } from "node:test"
import { openCodeMessages } from "./lib/opencode.ts"

test("OpenCode's newest-first log puts steering in the running turn and ends only on idle records", () => {
  const messages = openCodeMessages([
    { id: "msg_cancelled", type: "idle", outcome: "interrupted" },
    { id: "msg_partial", type: "assistant", content: [] },
    { id: "msg_keyscribe_interrupt", type: "user", text: "List fictional plant names." },
    { id: "msg_done", type: "idle", outcome: "succeeded" },
    { id: "msg_final", type: "assistant", content: [{ type: "reasoning", text: "Follow the updated request." }, { type: "text", text: "cherry" }] },
    { id: "msg_keyscribe_steer", type: "user", text: "Reply with cherry instead." },
    { id: "msg_call", type: "assistant", content: [{ type: "reasoning", text: "Use the tool first." }, { type: "tool" }] },
    { id: "msg_keyscribe_x", type: "user", text: "Read the file." },
    { id: "msg_failed", type: "idle", outcome: "failed" },
    { id: "msg_tui", type: "user", text: "Reply with ready." },
  ])
  assert.deepEqual(messages, [
    { role: "user", text: "Reply with ready.", turn: "msg_tui", mark: undefined },
    { role: "ended", text: "", turn: "msg_tui" },
    { role: "user", text: "Read the file.", turn: "msg_keyscribe_x", mark: "msg_keyscribe_x" },
    { role: "user", text: "Reply with cherry instead.", turn: "msg_keyscribe_x", mark: "msg_keyscribe_steer" },
    { role: "agent", text: "cherry", turn: "msg_keyscribe_x" },
    { role: "ended", text: "", turn: "msg_keyscribe_x" },
    { role: "user", text: "List fictional plant names.", turn: "msg_keyscribe_interrupt", mark: "msg_keyscribe_interrupt" },
    { role: "ended", text: "", turn: "msg_keyscribe_interrupt" },
  ])
  assert.deepEqual(openCodeMessages([
    { id: "msg_reply", type: "assistant", content: [{ type: "text", text: "fig" }] },
    { id: "msg_prompt", type: "user", text: "Reply with fig." },
  ]).map((message) => message.role), ["user", "agent"])
})
