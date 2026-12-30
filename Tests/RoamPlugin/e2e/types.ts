import { writeFileSync } from "node:fs"
import { join } from "node:path"

const [folder, pi, types] = process.argv.slice(2)
const built = join(pi, "dist")
const root = "@earendil-works/pi-roam/v1"
const paths: Record<string, string[]> = {
  react: [join(types, "node_modules/@types/react")],
  "react/jsx-runtime": [join(types, "node_modules/@types/react/jsx-runtime.d.ts")],
  [root]: [join(built, "src/api/v1/index.d.ts")],
  [`${root}/*`]: [join(built, "plugins/*/contract.d.ts")],
}
for (const host of ["server", "worker", "web"]) {
  paths[`${root}/${host}`] = [join(built, `src/api/v1/${host}.d.ts`)]
  paths[`${root}/${host}/*`] = [join(built, `plugins/*/contract.${host}.d.ts`)]
}
writeFileSync(join(folder, "package.json"), JSON.stringify({ type: "module" }))
writeFileSync(join(folder, "tsconfig.json"), JSON.stringify({
  compilerOptions: {
    strict: true, target: "ES2024", lib: ["ES2024", "DOM", "DOM.Iterable"], module: "NodeNext", moduleResolution: "NodeNext", jsx: "react-jsx",
    noEmit: true, allowImportingTsExtensions: true, verbatimModuleSyntax: true, skipLibCheck: true, types: ["node"],
    typeRoots: [join(types, "node_modules/@types")], paths,
  },
  include: ["plugin/*.ts", "plugin/*.tsx"],
}))
