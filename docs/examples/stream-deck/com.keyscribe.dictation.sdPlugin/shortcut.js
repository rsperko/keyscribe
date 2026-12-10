const modifierOrder = ["control", "option", "shift", "command"];

const modifierTokens = {
  control: ["control"],
  ctrl: ["control"],
  option: ["option"],
  alt: ["option"],
  shift: ["shift"],
  command: ["command"],
  cmd: ["command"],
};

const functionKeyCodes = {
  f1: 122, f2: 120, f3: 99, f4: 118, f5: 96, f6: 97, f7: 98, f8: 100, f9: 101, f10: 109,
  f11: 103, f12: 111, f13: 105, f14: 107, f15: 113, f16: 106, f17: 64, f18: 79, f19: 80, f20: 90,
};

const unsendable = /^(fn|globe|hyper|mouse\d+|(left|right)_(control|ctrl|option|alt|shift|command|cmd))$/;
const otherKey = /^(.|f\d+|space|tab|return|delete|escape|forward_delete|home|end|page_up|page_down|up|down|left|right|keypad_\w+)$/u;

const example = "control+option+f18";

export function parseShortcut(text) {
  const tokens = String(text ?? "").split("+").map((token) => token.trim().toLowerCase());
  if (tokens.some((token) => token === "")) {
    throw new Error(`Enter the shortcut you added to the mode, such as ${example}.`);
  }
  const modifiers = new Set();
  const keys = [];
  for (const token of tokens) {
    if (Object.hasOwn(modifierTokens, token)) {
      for (const modifier of modifierTokens[token]) {
        if (modifiers.has(modifier)) throw new Error(`"${modifier}" is in the shortcut twice.`);
        modifiers.add(modifier);
      }
    } else if (Object.hasOwn(functionKeyCodes, token)) {
      keys.push(token);
    } else if (unsendable.test(token)) {
      throw new Error(`Stream Deck cannot send "${token}". Add a shortcut with a function key, such as ${example}, to the mode.`);
    } else if (otherKey.test(token)) {
      throw new Error(`Use a function key, f1 to f20, in place of "${token}": it is the same key on every keyboard layout.`);
    } else {
      throw new Error(`"${token}" is not a key this plugin knows. Use modifiers and a function key, such as ${example}.`);
    }
  }
  if (keys.length > 1) throw new Error(`A shortcut has one key, and this one has ${keys.join(" and ")}.`);
  if (keys.length === 0) throw new Error(`End the shortcut with a function key, f1 to f20, such as ${example}.`);
  return { keyCode: functionKeyCodes[keys[0]], modifiers: modifierOrder.filter((modifier) => modifiers.has(modifier)) };
}

export function keystrokeScript({ keyCode, modifiers }) {
  if (!Object.values(functionKeyCodes).includes(keyCode)) throw new Error("not a parsed shortcut");
  if (!Array.isArray(modifiers) || modifiers.some((modifier) => !modifierOrder.includes(modifier))) {
    throw new Error("not a parsed shortcut");
  }
  const press = `tell application "System Events" to key code ${keyCode}`;
  return modifiers.length === 0 ? press : `${press} using {${modifiers.map((modifier) => `${modifier} down`).join(", ")}}`;
}
