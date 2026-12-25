import assert from "node:assert/strict"
import { chmodSync, existsSync, mkdirSync, mkdtempSync, rmSync, utimesSync } from "node:fs"
import { tmpdir } from "node:os"
import { join } from "node:path"
import { test } from "node:test"
import { markKept, removeExpiredScratch, scratchPrefixes } from "./lib/scratch.ts"

test("only conformance folders with an expired keep marker are removed", (t) => {
  const root = mkdtempSync(join(tmpdir(), "ks-retention-"))
  t.after(() => rmSync(root, { recursive: true, force: true }))
  const now = Date.now()
  const cutoff = now - 7 * 86_400_000
  for (const [name, markerTime, remains] of [
    ["ks-conf-expired", cutoff - 1000, false],
    ["kc-expired", cutoff - 1000, false],
    ["kc-recent", cutoff + 1000, true],
    ["ks-conf-unmarked", null, true],
    ["unrelated-expired", cutoff - 1000, true],
  ] as const) {
    const folder = join(root, name)
    mkdirSync(folder)
    if (markerTime !== null) {
      markKept(folder)
      const at = new Date(markerTime)
      utimesSync(join(folder, scratchPrefixes.keptMarker), at, at)
    }
    removeExpiredScratch(root, now)
    assert.equal(existsSync(folder), remains, name)
  }
})

test("a folder that cannot be read never stops the run", (t) => {
  const root = mkdtempSync(join(tmpdir(), "ks-retention-"))
  const shut = join(root, "kc-shut")
  mkdirSync(shut)
  chmodSync(shut, 0)
  t.after(() => {
    chmodSync(shut, 0o700)
    rmSync(root, { recursive: true, force: true })
  })
  removeExpiredScratch(root)
  assert.equal(existsSync(shut), true)
})
