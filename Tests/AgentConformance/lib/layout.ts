import { mkdirSync, readdirSync, readFileSync, writeFileSync } from "node:fs"
import { dirname, join } from "node:path"
import { fileURLToPath } from "node:url"

const resources = join(dirname(fileURLToPath(import.meta.url)), "../../../Sources/KeyScribe/Resources")

export function layOutPageConnector(connector: string, folder: string, change: (name: string, text: string) => string = (_name, text) => text) {
  mkdirSync(folder, { recursive: true })
  for (const from of [connector, "PageConnector"]) {
    for (const name of readdirSync(join(resources, from))) {
      const text = readFileSync(join(resources, from, name), "utf8").replaceAll("../PageConnector/", "./")
      writeFileSync(join(folder, name), change(name, text))
    }
  }
}

if (import.meta.main) layOutPageConnector(process.argv[2], process.argv[3])
