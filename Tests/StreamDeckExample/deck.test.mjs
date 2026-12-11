import assert from "node:assert/strict";
import { test } from "node:test";

import { createDeck, settingsProblem } from "../../docs/examples/stream-deck/com.keyscribe.dictation.sdPlugin/deck.js";

const f18 = 'tell application "System Events" to key code 79';
const f19 = 'tell application "System Events" to key code 80';
const f17 = 'tell application "System Events" to key code 64';

const tick = () => new Promise((resolve) => setImmediate(resolve));

function refusal(maybeSent) {
  const error = new Error("refused");
  error.maybeSent = maybeSent;
  return error;
}

function harness({ outcomes = [] } = {}) {
  const sent = [];
  const clock = { now: 0 };
  const pending = [];
  const deck = createDeck({
    now: () => clock.now,
    send: (script) => {
      const outcome = outcomes[sent.length] ?? "delivered";
      sent.push(script);
      return new Promise((resolve, reject) => {
        pending.push(() => (outcome === "delivered" ? resolve() : reject(refusal(outcome === "maybe"))));
      });
    },
  });
  const key = (id, kind, settings = {}) => {
    const handle = { state: null, alerts: 0, setState: (s) => (handle.state = s), showAlert: () => (handle.alerts += 1) };
    deck.appear(id, kind, handle, settings);
    return handle;
  };
  const finishOne = async () => {
    await tick();
    pending.shift()?.();
    await tick();
  };
  const settle = async () => {
    await tick();
    while (pending.length > 0) await finishOne();
  };
  return { deck, sent, clock, key, settle, finishOne };
}

test("a key appears idle, or recording when a dictation is already running", () => {
  const { deck, key } = harness();
  deck.connected(true);
  assert.equal(key("a", "state").state, 0);
  deck.recording(true);
  assert.equal(key("b", "state").state, 1);
  assert.equal(key("c", "dictate", { shortcut: "f18" }).state, 1);
});

test("a tap-to-toggle key sends its shortcut on press and nothing on release", async () => {
  const { deck, key, sent, settle } = harness();
  deck.connected(true);
  const a = key("a", "dictate", { press: "toggle", shortcut: "f18" });
  deck.keyDown("a");
  deck.keyUp("a");
  await settle();
  assert.deepEqual(sent, [f18]);
  assert.equal(a.alerts, 0);
});

test("a key with no press behaviour chosen taps to toggle", async () => {
  const { deck, key, sent, settle } = harness();
  deck.connected(true);
  key("a", "dictate", { shortcut: "f18" });
  deck.keyDown("a");
  await settle();
  assert.deepEqual(sent, [f18]);
});

test("a hold-to-talk key sends start on press and stop on release, in that order", async () => {
  const { deck, key, sent, settle } = harness();
  deck.connected(true);
  key("a", "dictate", { press: "hold", start: "f18", stop: "f19" });
  deck.keyDown("a");
  deck.keyUp("a");
  await tick();
  assert.deepEqual(sent, [f18], "stop waits for start to be delivered");
  await settle();
  assert.deepEqual(sent, [f18, f19]);
});

test("a held key that leaves the page still sends stop", async () => {
  const { deck, key, sent, settle } = harness();
  deck.connected(true);
  key("a", "dictate", { press: "hold", start: "f18", stop: "f19" });
  deck.keyDown("a");
  deck.disappear("a");
  await settle();
  assert.deepEqual(sent, [f18, f19]);
});

test("a released hold still sends stop after the app has gone away", async () => {
  const { deck, key, sent, settle, finishOne } = harness();
  deck.connected(true);
  key("a", "dictate", { press: "hold", start: "f18", stop: "f19" });
  deck.keyDown("a");
  await finishOne();
  deck.connected(false);
  deck.keyUp("a");
  await settle();
  assert.deepEqual(sent, [f18, f19]);
});

test("a press that cannot work alerts and sends nothing", async () => {
  const cases = [
    { name: "app not running", connected: false, settings: { shortcut: "f18" } },
    { name: "no shortcut", connected: true, settings: {} },
    { name: "unsendable shortcut", connected: true, settings: { shortcut: "right_option" } },
    { name: "hold with no stop", connected: true, settings: { press: "hold", start: "f18" } },
    { name: "hold with a bad stop", connected: true, settings: { press: "hold", start: "f18", stop: "k" } },
    { name: "hold starting and stopping on one shortcut", connected: true, settings: { press: "hold", start: "f18", stop: "F18" } },
  ];
  for (const { name, connected, settings } of cases) {
    const { deck, key, sent, settle } = harness();
    deck.connected(connected);
    const a = key("a", "dictate", settings);
    deck.keyDown("a");
    deck.keyUp("a");
    await settle();
    assert.deepEqual(sent, [], name);
    assert.equal(a.alerts, 1, name);
  }
});

test("a shortcut macOS refuses to deliver alerts on the key that sent it", async () => {
  const { deck, key, settle } = harness({ outcomes: ["refused"] });
  deck.connected(true);
  const a = key("a", "dictate", { shortcut: "f18" });
  const b = key("b", "dictate", { shortcut: "f17" });
  deck.keyDown("a");
  await settle();
  assert.equal(a.alerts, 1);
  assert.equal(b.alerts, 0);
});

test("a press queued behind another is not sent once the app has gone away", async () => {
  const { deck, key, sent, settle, finishOne } = harness();
  deck.connected(true);
  const a = key("a", "dictate", { shortcut: "f18" });
  const b = key("b", "dictate", { shortcut: "f17" });
  deck.keyDown("a");
  deck.keyDown("b");
  await tick();
  deck.connected(false);
  await finishOne();
  await settle();
  assert.deepEqual(sent, [f18]);
  assert.deepEqual([a.alerts, b.alerts], [0, 1]);
});

test("a hold sends stop only when its start may have reached the app, whenever the key is released", async () => {
  const starts = [
    { name: "delivered", outcome: "delivered", connected: true, stop: true, alerts: 0 },
    { name: "refused by macOS", outcome: "refused", connected: true, stop: false, alerts: 1 },
    { name: "timed out, so it may have landed", outcome: "maybe", connected: true, stop: true, alerts: 1 },
    { name: "app gone before it was sent", outcome: "delivered", connected: false, stop: false, alerts: 1 },
  ];
  for (const start of starts) {
    for (const release of ["before the start's outcome", "after the start's outcome"]) {
      const name = `${start.name}, released ${release}`;
      const { deck, key, sent, settle, finishOne } = harness({ outcomes: ["delivered", start.outcome] });
      deck.connected(true);
      const blocker = key("blocker", "dictate", { shortcut: "f17" });
      const a = key("a", "dictate", { press: "hold", start: "f18", stop: "f19" });
      deck.keyDown("blocker");
      deck.keyDown("a");
      await tick();
      if (!start.connected) deck.connected(false);
      if (release === "before the start's outcome") deck.keyUp("a");
      await finishOne();
      await finishOne();
      if (release === "after the start's outcome") deck.keyUp("a");
      await settle();
      const expected = [f17, ...(start.connected ? [f18] : []), ...(start.stop ? [f19] : [])];
      assert.deepEqual(sent, expected, name);
      assert.equal(a.alerts, start.alerts, name);
      assert.equal(blocker.alerts, 0, name);
    }
  }
});

test("a recording-state key does nothing when pressed", async () => {
  const { deck, key, sent, settle } = harness();
  deck.connected(true);
  const a = key("a", "state");
  deck.keyDown("a");
  deck.keyUp("a");
  await settle();
  assert.deepEqual(sent, []);
  assert.equal(a.alerts, 0);
});

test("settings changed after the key appeared are the ones a press uses", async () => {
  const { deck, key, sent, settle } = harness();
  deck.connected(true);
  key("a", "dictate", { shortcut: "f18" });
  deck.settings("a", { shortcut: "f17" });
  deck.keyDown("a");
  await settle();
  assert.deepEqual(sent, [f17]);
});

test("which keys light for each way a recording can begin", async () => {
  const cases = [
    { name: "started from the keyboard", press: null, wait: 0, lit: { a: 1, b: 1, s: 1 } },
    { name: "started by key a", press: "a", wait: 500, lit: { a: 1, b: 0, s: 1 } },
    { name: "started by key b", press: "b", wait: 500, lit: { a: 0, b: 1, s: 1 } },
    { name: "a press long before the recording", press: "a", wait: 60_000, lit: { a: 1, b: 1, s: 1 } },
    { name: "a press on the state key", press: "s", wait: 500, lit: { a: 1, b: 1, s: 1 } },
  ];
  for (const { name, press, wait, lit } of cases) {
    const { deck, key, clock } = harness();
    deck.connected(true);
    const keys = {
      a: key("a", "dictate", { shortcut: "f18" }),
      b: key("b", "dictate", { shortcut: "f17" }),
      s: key("s", "state"),
    };
    if (press) deck.keyDown(press);
    await tick();
    clock.now += wait;
    deck.recording(true);
    assert.deepEqual({ a: keys.a.state, b: keys.b.state, s: keys.s.state }, lit, name);
    deck.recording(false);
    assert.deepEqual({ a: keys.a.state, b: keys.b.state, s: keys.s.state }, { a: 0, b: 0, s: 0 }, name);
  }
});

test("the claim runs from when the key was pressed, not from when its shortcut was sent", async () => {
  const { deck, key, clock, finishOne, settle } = harness();
  deck.connected(true);
  const first = key("first", "dictate", { shortcut: "f17" });
  const a = key("a", "dictate", { shortcut: "f18" });
  const b = key("b", "dictate", { shortcut: "f19" });
  deck.keyDown("first");
  deck.keyDown("a");
  await tick();
  clock.now += 4000;
  await finishOne();
  await tick();
  deck.recording(true);
  assert.deepEqual([first.state, a.state, b.state], [1, 1, 1]);
  await settle();
});

test("which key a recording lights, for each fate of the press before it and each moment the recording is reported", async () => {
  const fates = [
    { name: "delivered", outcome: "delivered", connected: true, early: [1, 0], earlySettled: [1, 0], late: [1, 0] },
    { name: "refused by macOS", outcome: "refused", connected: true, early: [1, 0], earlySettled: [1, 1], late: [1, 1] },
    { name: "timed out", outcome: "maybe", connected: true, early: [1, 0], earlySettled: [1, 0], late: [1, 0] },
    { name: "app gone when it came to be sent", outcome: "delivered", connected: false, early: [1, 0], earlySettled: [0, 0], late: [1, 1] },
  ];
  for (const fate of fates) {
    for (const moment of ["before the shortcut is sent", "after the shortcut's fate is known"]) {
      const name = `${fate.name}, recording reported ${moment}`;
      const { deck, key, clock, settle } = harness({ outcomes: ["delivered", fate.outcome] });
      deck.connected(true);
      key("stalled", "dictate", { shortcut: "f17" });
      const a = key("a", "dictate", { shortcut: "f18" });
      const b = key("b", "dictate", { shortcut: "f19" });
      const lights = () => [a.state, b.state];
      deck.keyDown("stalled");
      await tick();
      clock.now += 4000;
      deck.keyDown("a");
      await tick();
      if (moment === "before the shortcut is sent") {
        deck.recording(true);
        assert.deepEqual(lights(), fate.early, name);
        if (!fate.connected) deck.connected(false);
        await settle();
        assert.deepEqual(lights(), fate.earlySettled, `${name}, once the shortcut's fate is known`);
        continue;
      }
      if (!fate.connected) deck.connected(false);
      await settle();
      deck.connected(true);
      deck.recording(true);
      assert.deepEqual(lights(), fate.late, name);
    }
  }
});

test("a press that sent nothing does not claim the recording that follows", async () => {
  const cases = [
    { name: "no shortcut", settings: {}, outcomes: [] },
    { name: "refused by macOS", settings: { shortcut: "f18" }, outcomes: ["refused"] },
  ];
  for (const { name, settings, outcomes } of cases) {
    const { deck, key, settle } = harness({ outcomes });
    deck.connected(true);
    const a = key("a", "dictate", settings);
    const b = key("b", "dictate", { shortcut: "f17" });
    deck.keyDown("a");
    await settle();
    deck.recording(true);
    assert.deepEqual([a.state, b.state], [1, 1], name);
  }
});

test("the key that started a recording keeps it until the recording ends", async () => {
  const { deck, key, clock, settle } = harness();
  deck.connected(true);
  const a = key("a", "dictate", { shortcut: "f18" });
  const b = key("b", "dictate", { shortcut: "f17" });
  deck.keyDown("a");
  await settle();
  deck.recording(true);
  clock.now += 10_000;
  deck.keyDown("b");
  await settle();
  assert.deepEqual([a.state, b.state], [1, 0]);
  deck.recording(false);
  deck.recording(true);
  assert.deepEqual([a.state, b.state], [0, 1]);
});

test("removing the key that started a recording lights the rest", async () => {
  const { deck, key, settle } = harness();
  deck.connected(true);
  key("a", "dictate", { shortcut: "f18" });
  const b = key("b", "dictate", { shortcut: "f17" });
  deck.keyDown("a");
  await settle();
  deck.recording(true);
  assert.equal(b.state, 0);
  deck.disappear("a");
  assert.equal(b.state, 1);
});

test("losing the app turns every key idle", () => {
  const { deck, key } = harness();
  deck.connected(true);
  const a = key("a", "dictate", { shortcut: "f18" });
  const s = key("s", "state");
  deck.recording(true);
  deck.connected(false);
  assert.deepEqual([a.state, s.state], [0, 0]);
  deck.connected(true);
  assert.deepEqual([a.state, s.state], [0, 0]);
});

test("a settings problem is named for the field that has it, and absent when a press would work", () => {
  assert.equal(settingsProblem({ shortcut: "control+f18" }), null);
  assert.equal(settingsProblem({ press: "hold", start: "f18", stop: "f19" }), null);
  assert.match(settingsProblem({}), /enter the shortcut/i);
  assert.match(settingsProblem({ press: "hold", start: "f18" }), /^Stop shortcut: /);
  assert.match(settingsProblem({ press: "hold", start: "d", stop: "f19" }), /^Start shortcut: /);
  assert.match(settingsProblem({ press: "hold", start: "f18", stop: "f18" }), /different/i);
});
