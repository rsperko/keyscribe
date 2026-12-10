import assert from "node:assert/strict";
import { test } from "node:test";

import { keystrokeScript, parseShortcut } from "../../docs/examples/stream-deck/com.keyscribe.dictation.sdPlugin/shortcut.js";

test("a bare function key parses to its fixed key code", () => {
  assert.deepEqual(parseShortcut("f18"), { keyCode: 79, modifiers: [] });
  assert.deepEqual(parseShortcut("F13"), { keyCode: 105, modifiers: [] });
  assert.deepEqual(parseShortcut("f20"), { keyCode: 90, modifiers: [] });
});

test("modifiers parse in any order, case and spacing, with the aliases the app accepts", () => {
  const expected = { keyCode: 79, modifiers: ["control", "option", "shift", "command"] };
  assert.deepEqual(parseShortcut("control+option+shift+command+f18"), expected);
  assert.deepEqual(parseShortcut(" Cmd + SHIFT + alt + ctrl + F18 "), expected);
});

test("every function key the app binds has a key code", () => {
  for (let n = 1; n <= 20; n += 1) {
    assert.equal(typeof parseShortcut(`f${n}`).keyCode, "number", `f${n}`);
  }
});

test("a shortcut the plugin cannot send is refused with a reason a user can act on", () => {
  const refused = {
    "": /enter the shortcut/i,
    "   ": /enter the shortcut/i,
    "control+": /enter the shortcut/i,
    "control+option": /function key/i,
    "control+option+d": /function key/i,
    "f21": /function key/i,
    "fn": /cannot send/i,
    "globe": /cannot send/i,
    "hyper": /cannot send/i,
    "hyper+f18": /cannot send/i,
    "constructor": /not a key this plugin knows/i,
    "__proto__+f18": /not a key this plugin knows/i,
    "tostring": /not a key this plugin knows/i,
    "right_option": /cannot send/i,
    "left_command+f18": /cannot send/i,
    "mouse3": /cannot send/i,
    "control+control+f18": /twice/i,
    "f17+f18": /one key/i,
    "control+banana+f18": /banana/,
  };
  for (const [text, reason] of Object.entries(refused)) {
    assert.throws(() => parseShortcut(text), { message: reason }, JSON.stringify(text));
  }
  assert.throws(() => parseShortcut(undefined), { message: /enter the shortcut/i });
});

test("the script names only a key code and fixed modifier words", () => {
  assert.equal(
    keystrokeScript({ keyCode: 79, modifiers: [] }),
    'tell application "System Events" to key code 79',
  );
  assert.equal(
    keystrokeScript({ keyCode: 79, modifiers: ["control", "command"] }),
    'tell application "System Events" to key code 79 using {control down, command down}',
  );
});

test("a script is never built from anything but a parsed shortcut", () => {
  assert.throws(() => keystrokeScript({ keyCode: '79" & (do shell script "id") & "', modifiers: [] }));
  assert.throws(() => keystrokeScript({ keyCode: 79, modifiers: ['command down} & (do shell script "id") & {'] }));
});
