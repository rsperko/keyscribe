import { existsSync, lstatSync, readdirSync, readFileSync, rmSync, writeFileSync } from "node:fs"
import { dirname, join } from "node:path"
import { fileURLToPath } from "node:url"

export const scratchPrefixes = JSON.parse(readFileSync(join(dirname(fileURLToPath(import.meta.url)), "scratch-prefixes.json"), "utf8")) as {
  instance: string
  agent: string
  keptMarker: string
  keepDays: number
}

export function markKept(folder: string) {
  if (existsSync(folder)) writeFileSync(join(folder, scratchPrefixes.keptMarker), "")
}

export function removeExpiredScratch(root = "/tmp", now = Date.now()) {
  const cutoff = now - scratchPrefixes.keepDays * 86_400_000
  const prefixes = [scratchPrefixes.instance, scratchPrefixes.agent]
  for (const entry of readdirSync(root, { withFileTypes: true })) {
    if (!entry.isDirectory() || !prefixes.some((prefix) => entry.name.startsWith(prefix))) continue
    const folder = join(root, entry.name)
    try {
      const marker = lstatSync(join(folder, scratchPrefixes.keptMarker), { throwIfNoEntry: false })
      if (marker?.isFile() && marker.mtimeMs < cutoff) rmSync(folder, { recursive: true, force: true })
    } catch (error) {
      console.log(`could not remove ${folder}: ${(error as Error).message}`)
    }
  }
}
