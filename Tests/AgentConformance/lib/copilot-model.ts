import { randomUUID } from "node:crypto"
import { createServer } from "node:http"
import { join } from "node:path"

export const fakeCopilotModel = "mock-1"

type ModelMessage = { role: string; content?: string | { type: string; text?: string }[] }
type Reply = { text: string; tool?: { name: string; args: Record<string, unknown> } }
const textOf = (message?: ModelMessage) => typeof message?.content === "string" ? message.content : message?.content?.map((part) => part.text ?? "").join("") ?? ""

function shellCommand(project: string, text: string) {
  if (/^Use your shell tool to run the command `sleep 8`, then reply with only the word plum\.$/i.test(text)) return "sleep 8"
  const gate = /then reply with only the word (ready|late): touch (\S+)\/started;/i.exec(text)
  if (!gate) return undefined
  const [, word, folder] = gate
  const kind = word.toLowerCase() === "ready" ? "busy" : "stop"
  const prefix = join(project, `.ks-${kind}-`)
  if (!folder.startsWith(prefix) || !/^[A-Za-z0-9]{6}$/.test(folder.slice(prefix.length))) return undefined
  const tail = kind === "busy" ? `i=0; while [ ! -f ${folder}/release ] && [ $i -lt 900 ]; do sleep 0.2; i=$((i+1)); done` : "sleep 120"
  const command = `touch ${folder}/started; ${tail}`
  return text.endsWith(`: ${command}`) ? command : undefined
}

export function scriptedCopilotReply(messages: ModelMessage[], project: string): Reply {
  const user = messages.findLast((message) => message.role === "user")
  const prompt = textOf(user).replace(/<current_datetime>[^<]*<\/current_datetime>/g, "").trim()
  const toolResult = messages.at(-1)?.role === "tool"
  if (toolResult && /\bshell(?:Id| command)\b/i.test(textOf(messages.at(-1))) && /only the word cherry\b/i.test(prompt)) {
    return { text: "The background command finished." }
  }
  if (!toolResult) {
    const command = shellCommand(project, prompt)
    if (command) return { text: "I will run the command.", tool: { name: "bash", args: { command, description: "Run the conformance command", initial_wait: 20 } } }
    if (/\bask (?:me|the user)\b|\bask a question\b/i.test(prompt)) return {
      text: "I have a question.", tool: { name: "ask_user", args: {
        message: "Which color do you want?", requestedSchema: {
          type: "object", properties: { color: { type: "string", enum: ["red", "blue"] } }, required: ["color"],
        },
      } },
    }
  }
  const exact = /\breply with (?:only the word |exactly )[“"`]?([\w-]+)/gi
  const word = [...prompt.matchAll(exact)].at(-1)?.[1]
  if (word) return { text: word }
  if (/four sentence story about a fox/i.test(prompt)) return { text: "A fox left its den. It followed a stream. At dusk it found a plum. It carried the plum home." }
  return { text: "Noted." }
}

export function fakeCopilotServer(project: string) {
  return createServer(async (request, response) => {
    if (request.method === "GET" && request.url === "/v1/models") {
      response.setHeader("content-type", "application/json")
      response.end(JSON.stringify({ object: "list", data: [{ id: fakeCopilotModel, object: "model" }] }))
      return
    }
    if (request.method !== "POST" || request.url !== "/v1/chat/completions") { response.writeHead(404).end(); return }
    let body = ""
    let input: { stream?: boolean; messages?: ModelMessage[] }
    try {
      for await (const chunk of request) body += chunk
      input = JSON.parse(body)
    } catch { response.writeHead(400).end(); return }
    const { text, tool } = scriptedCopilotReply(input.messages ?? [], project)
    const id = randomUUID()
    const base = { id, created: 1, model: fakeCopilotModel }
    const calls = tool ? [{ id: `call_${id}`, type: "function", function: { name: tool.name, arguments: JSON.stringify(tool.args) } }] : undefined
    const reason = calls ? "tool_calls" : "stop"
    const usage = { prompt_tokens: 1, completion_tokens: 1, total_tokens: 2 }
    if (!input.stream) {
      response.setHeader("content-type", "application/json")
      response.end(JSON.stringify({ ...base, object: "chat.completion", choices: [{ index: 0, message: { role: "assistant", content: text, tool_calls: calls }, finish_reason: reason }], usage }))
      return
    }
    response.setHeader("content-type", "text/event-stream")
    const chunk = (choices: unknown[], counts?: typeof usage) => response.write(`data: ${JSON.stringify({ ...base, object: "chat.completion.chunk", choices, usage: counts })}\n\n`)
    chunk([{ index: 0, delta: { role: "assistant", content: "" }, finish_reason: null }])
    chunk([{ index: 0, delta: { content: text }, finish_reason: null }])
    if (calls) chunk([{ index: 0, delta: { tool_calls: calls.map((call, index) => ({ index, ...call })) }, finish_reason: null }])
    chunk([{ index: 0, delta: {}, finish_reason: reason }])
    chunk([], usage)
    response.end("data: [DONE]\n\n")
  })
}

if (import.meta.main) {
  const server = fakeCopilotServer(process.argv[2])
  server.listen(0, "127.0.0.1", () => {
    const address = server.address()
    if (address && typeof address === "object") process.send?.(address.port)
  })
  process.once("disconnect", () => process.exit(0))
}
