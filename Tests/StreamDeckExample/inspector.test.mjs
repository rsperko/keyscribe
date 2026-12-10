import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { test } from "node:test";
import vm from "node:vm";

const page = readFileSync(
  new URL("../../docs/examples/stream-deck/com.keyscribe.dictation.sdPlugin/ui/dictate.html", import.meta.url),
  "utf8",
);
const script = page.slice(page.indexOf("<script>") + "<script>".length, page.indexOf("</script>"));
const ids = [...page.matchAll(/\bid="([^"]+)"/g)].map((match) => match[1]);

function open({ settings, connectNow = true } = {}) {
  const elements = Object.fromEntries(
    ids.map((id) => [id, { id, value: id === "press" ? "toggle" : "", hidden: false, textContent: "", tagName: id === "press" ? "SELECT" : "INPUT", listeners: {} }]),
  );
  for (const element of Object.values(elements)) {
    element.addEventListener = (type, listener) => (element.listeners[type] = listener);
  }
  const sockets = [];
  class FakeWebSocket {
    static OPEN = 1;
    constructor(url) {
      this.url = url;
      this.readyState = 0;
      this.sent = [];
      sockets.push(this);
    }
    send(text) {
      assert.equal(this.readyState, FakeWebSocket.OPEN, "sent before the socket opened");
      this.sent.push(JSON.parse(text));
    }
    connect() {
      this.readyState = FakeWebSocket.OPEN;
      this.onopen();
    }
  }
  const context = vm.createContext({ document: { getElementById: (id) => elements[id] }, WebSocket: FakeWebSocket });
  vm.runInContext(`${script}\nglobalThis.connect = connectElgatoStreamDeckSocket;`, context);
  const actionInfo = { action: "com.keyscribe.dictation.dictate", context: "key1", payload: settings === undefined ? {} : { settings } };
  context.connect(28196, "inspector1", "registerPropertyInspector", "{}", JSON.stringify(actionInfo));
  const socket = sockets[0];
  if (connectNow) socket.connect();
  const edit = (id, value) => {
    elements[id].value = value;
    elements[id].listeners[id === "press" ? "change" : "input"]();
  };
  return { elements, socket, edit };
}

const addressed = { action: "com.keyscribe.dictation.dictate", context: "inspector1" };

test("the page registers, then asks the plugin to check the settings it was opened with", () => {
  const { socket, elements } = open({ settings: { press: "hold", start: "f18", stop: "f19" } });
  assert.equal(socket.url, "ws://127.0.0.1:28196");
  assert.deepEqual(socket.sent, [
    { event: "registerPropertyInspector", uuid: "inspector1" },
    { event: "sendToPlugin", ...addressed, payload: { press: "hold", shortcut: "", start: "f18", stop: "f19" } },
  ]);
  assert.deepEqual(
    [elements["shortcut-row"].hidden, elements["start-row"].hidden, elements["stop-row"].hidden],
    [true, false, false],
  );
});

test("a key with no settings yet opens as tap to toggle", () => {
  const { socket, elements } = open();
  assert.equal(elements.press.value, "toggle");
  assert.deepEqual(
    [elements["shortcut-row"].hidden, elements["start-row"].hidden, elements["stop-row"].hidden],
    [false, true, true],
  );
  assert.equal(socket.sent.some((message) => message.event === "setSettings"), false);
});

test("an edit saves the settings for this action and asks the plugin to check them", () => {
  const { socket, edit } = open();
  socket.sent.length = 0;
  edit("shortcut", "control+f18");
  const payload = { press: "toggle", shortcut: "control+f18", start: "", stop: "" };
  assert.deepEqual(socket.sent, [
    { event: "setSettings", ...addressed, payload },
    { event: "sendToPlugin", ...addressed, payload },
  ]);
});

test("an edit made before the socket opens is saved once it opens", () => {
  const { socket, edit } = open({ connectNow: false });
  edit("shortcut", "f18");
  assert.deepEqual(socket.sent, []);
  socket.connect();
  assert.deepEqual(socket.sent.map((message) => message.event), ["registerPropertyInspector", "setSettings", "sendToPlugin"]);
  assert.equal(socket.sent[1].payload.shortcut, "f18");
});

test("switching to hold to talk shows the start and stop fields", () => {
  const { elements, edit } = open();
  edit("press", "hold");
  assert.deepEqual(
    [elements["shortcut-row"].hidden, elements["start-row"].hidden, elements["stop-row"].hidden],
    [true, false, false],
  );
});

test("the plugin's verdict is shown, and cleared when the settings are fine", () => {
  const { socket, elements } = open();
  const say = (message) => socket.onmessage({ data: JSON.stringify(message) });
  say({ event: "sendToPropertyInspector", payload: { problem: "End the shortcut with a function key." } });
  assert.deepEqual([elements.problem.hidden, elements.problem.textContent], [false, "End the shortcut with a function key."]);
  say({ event: "didReceiveSettings", payload: { settings: {} } });
  assert.equal(elements.problem.hidden, false);
  say({ event: "sendToPropertyInspector", payload: { problem: null } });
  assert.deepEqual([elements.problem.hidden, elements.problem.textContent], [true, ""]);
});
