import { watch } from "node:fs"
import { readFile } from "node:fs/promises"
import { request as httpRequest } from "node:http"
import type { Host, Response } from "./core.ts"

export function nodeHost(exec: Host["exec"]): Host {
  return {
    pid: process.pid,
    now: () => Date.now(),
    env: (name) => process.env[name],
    read: (path) => readFile(path, "utf8"),
    readBase64: (path) => readFile(path, "base64"),
    after: (ms, fn) => {
      const timer = setTimeout(fn, ms)
      if (typeof timer.unref === "function") timer.unref()
      return () => clearTimeout(timer)
    },
    exec,
    watch: (folder, changed, broken) => {
      try {
        const watcher = watch(folder, { persistent: false }, () => changed())
        watcher.on("error", () => {
          watcher.close()
          broken()
        })
        return () => watcher.close()
      } catch (err) {
        return null
      }
    },
    post: (socketPath, path, body, token) => {
      let cancel: () => void = () => {}
      const response = new Promise<Response>((resolve, reject) => {
        const req = httpRequest({
          socketPath, path, method: "POST",
          headers: { authorization: "Bearer " + token, "content-type": "application/json", "content-length": Buffer.byteLength(body), connection: "close" },
        }, (res) => {
          const chunks: Buffer[] = []
          res.on("data", (chunk: Buffer) => chunks.push(chunk))
          res.on("end", () => {
            const status = res.statusCode || 0
            resolve({ status, ok: status >= 200 && status < 300, text: Buffer.concat(chunks).toString("utf8") })
          })
          res.on("error", reject)
        })
        req.on("error", reject)
        cancel = () => req.destroy(new Error("cancelled"))
        req.end(body)
      })
      return { response, cancel: () => cancel() }
    },
  }
}
