import { randomUUID } from "node:crypto"
import { createServer } from "node:http"
import { scriptedCopilotReply } from "./copilot-model.ts"

type ModelMessage = { role: string; content?: string | { type: string; text?: string }[] }
type Reply = { text: string; tool?: { name: string; args: Record<string, unknown> } }

export const roamModel = "mock-1"

const textOf = (message?: ModelMessage) => (typeof message?.content === "string" ? message.content : message?.content?.map((part) => part.text ?? "").join("\n") ?? "")

const askInScript = (open: boolean) =>
  `await tools.pi__things__workspace__ask({ question: "Which color do you want?", ${open ? "" : `choices: ["red", "blue"], `}why: "To paint the door." }); return "asked"`

const saidOf = (message?: ModelMessage) => (Array.isArray(message?.content) ? message.content.findLast((part) => part.type === "text")?.text ?? "" : textOf(message))

export function scriptedRoamReply(messages: ModelMessage[], tools: string[], project: string): Reply {
  const prompt = saidOf(messages.findLast((message) => message.role === "user"))
  if (messages.at(-1)?.role !== "tool") {
    const command = /run (?:the command )?`([^`]+)`/i.exec(prompt)?.[1]
    if (command) return { text: "I will run the command.", tool: { name: "bash", args: { command } } }
    const asked = /\bask (?:me|the user) an? (open )?question\b/i.exec(prompt)
    if (asked) {
      const open = asked[1] !== undefined
      return tools.includes("ask")
        ? { text: "I have a question.", tool: { name: "ask", args: { text: "The door needs paint.",
          questions: [open ? { kind: "text", text: "Which color do you want?" }
            : { kind: "choice", text: "Which color do you want?", options: [{ label: "red" }, { label: "blue" }] }] } } }
        : { text: "I have a question.", tool: { name: "codemode", args: { code: askInScript(open) } } }
    }
    const admin = /\bask for Admin of (\S+)/.exec(prompt)?.[1]
    if (admin) return { text: "I need more rights.", tool: { name: "codemode", args: { code:
      `await tools.pi__things__workspace__ask_elevation({ workspace: ${JSON.stringify(admin)}, why: "To set up the project." }); return "asked"` } } }
    if (/\bgive me a to-do\b/i.test(prompt) && tools.includes("ask_to_do")) {
      return { text: "Something for you.", tool: { name: "ask_to_do", args: { title: "Water the plants", why: "They are dry." } } }
    }
  }
  const { text, tool } = scriptedCopilotReply(messages.map((message) => (message.role === "user" ? { role: "user", content: saidOf(message) } : message)), project)
  return { text, ...(tool?.name === "bash" ? { tool: { name: "bash", args: { command: tool.args.command } } } : {}) }
}

const pictures = (messages: ModelMessage[]) => messages.flatMap((message) => (Array.isArray(message.content) ? message.content : [])).filter((part) => /image/.test(part.type)).length

export function fakeRoamServer(project: string) {
  return createServer(async (request, response) => {
    if (request.method === "GET") {
      response.setHeader("content-type", "application/json")
      response.end(JSON.stringify({ object: "list", data: [{ id: roamModel, object: "model" }] }))
      return
    }
    let body = ""
    for await (const chunk of request) body += chunk
    const input = JSON.parse(body) as { messages: ModelMessage[]; tools?: { function?: { name?: string } }[] }
    const tools = (input.tools ?? []).flatMap((tool) => tool.function?.name ?? [])
    const reply = scriptedRoamReply(input.messages, tools, project)
    const { tool } = reply
    const text = /how many pictures/i.test(textOf(input.messages.findLast((message) => message.role === "user"))) ? `pictures: ${pictures(input.messages)}` : reply.text
    const base = { id: randomUUID(), created: 1, model: roamModel, object: "chat.completion.chunk" }
    response.setHeader("content-type", "text/event-stream")
    const chunk = (choices: unknown[], usage?: object) => response.write(`data: ${JSON.stringify({ ...base, choices, usage })}\n\n`)
    chunk([{ index: 0, delta: { role: "assistant", content: text }, finish_reason: null }])
    if (tool) {
      chunk([{ index: 0, delta: { tool_calls: [{ index: 0, id: `call_${base.id}`, type: "function",
        function: { name: tool.name, arguments: JSON.stringify(tool.args) } }] }, finish_reason: null }])
    }
    chunk([{ index: 0, delta: {}, finish_reason: tool ? "tool_calls" : "stop" }])
    chunk([], { prompt_tokens: 1, completion_tokens: 1, total_tokens: 2 })
    response.end("data: [DONE]\n\n")
  })
}

if (import.meta.main) {
  const server = fakeRoamServer(process.argv[2])
  server.listen(0, "127.0.0.1", () => process.send?.((server.address() as { port: number }).port))
  process.once("disconnect", () => process.exit(0))
}
