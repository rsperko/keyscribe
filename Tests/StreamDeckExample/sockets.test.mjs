import assert from "node:assert/strict";
import { mkdirSync, mkdtempSync, renameSync, rmSync, statSync, writeFileSync } from "node:fs";
import { createServer } from "node:net";
import { join } from "node:path";
import { test } from "node:test";

import { followRecordingSockets } from "../../docs/examples/stream-deck/com.keyscribe.dictation.sdPlugin/sockets.js";

const line = (recording) => `{"protocol":1,"event":"recording","recording":${recording}}\n`;

async function waitFor(what, check) {
  const deadline = Date.now() + 20_000;
  while (!check()) {
    if (Date.now() > deadline) assert.fail(`timed out waiting for ${what}`);
    await new Promise((resolve) => setTimeout(resolve, 5));
  }
}

function setup(t, options = {}) {
  const root = mkdtempSync("/tmp/sd-");
  const closers = [];
  const seen = [];
  const follower = followRecordingSockets({ root, scanMs: 10, onChange: (state) => seen.push(state), ...options });
  t.after(async () => {
    follower.stop();
    for (const close of closers) await close();
    rmSync(root, { recursive: true, force: true });
  });
  const last = () => seen.at(-1) ?? { connected: false, recording: false };
  const settled = (what, connected, recording) =>
    waitFor(what, () => last().connected === connected && last().recording === recording);

  async function app(name, greeting = line(false), { replacing = false } = {}) {
    const folder = join(root, name, "control");
    mkdirSync(folder, { recursive: true });
    const listenAt = join(folder, replacing ? "staged.sock" : "control.sock");
    const clients = new Set();
    const counts = { connections: 0 };
    const server = createServer((client) => {
      counts.connections += 1;
      clients.add(client);
      client.on("close", () => clients.delete(client));
      client.on("error", () => {});
      if (greeting) client.write(greeting);
    });
    await new Promise((resolve) => server.listen(listenAt, resolve));
    if (replacing) renameSync(listenAt, join(folder, "control.sock"));
    const close = () =>
      new Promise((resolve) => {
        for (const client of clients) client.destroy();
        server.close(() => resolve());
      });
    closers.push(close);
    return {
      clients,
      counts,
      say: (text) => clients.forEach((client) => client.write(text)),
      quit: close,
    };
  }
  return { root, seen, app, settled };
}

test("a running build is found under any folder name", async (t) => {
  const { app, settled } = setup(t);
  const build = await app("Some Rebrand");
  await settled("the build to be found", true, false);
  build.say(line(true));
  await settled("recording", true, true);
  build.say(line(false));
  await settled("idle", true, false);
});

test("a build that starts later is found, and found again after it restarts", async (t) => {
  const { app, settled, seen } = setup(t);
  await new Promise((resolve) => setTimeout(resolve, 40));
  assert.deepEqual(seen, []);
  const first = await app("KeyScribe");
  await settled("the build to be found", true, false);
  first.say(line(true));
  await settled("recording", true, true);
  await first.quit();
  await settled("the build to be gone", false, false);
  await app("KeyScribe");
  await settled("the build to be found again", true, false);
});

test("with two builds running, either one recording is recording", async (t) => {
  const { app, settled } = setup(t);
  const one = await app("KeyScribe");
  const two = await app("KeyScribeDev");
  await waitFor("both builds to be connected", () => one.clients.size === 1 && two.clients.size === 1);
  two.say(line(true));
  await settled("recording from the second build", true, true);
  two.say(line(false));
  await settled("idle again", true, false);
  one.say(line(true));
  await settled("recording from the first build", true, true);
  await two.quit();
  one.say(line(false));
  await settled("idle and still connected with one build left", true, false);
  await one.quit();
  await settled("nothing running", false, false);
});

test("a line split across reads, and unknown events and fields, are handled", async (t) => {
  const { app, settled } = setup(t);
  const build = await app("KeyScribe");
  await settled("the build to be found", true, false);
  build.say('{"protocol":1,"event":"something_new","value":3}\n{"protocol":1,"event":"reco');
  build.say('rding","recording":true,"extra":"x"}\n');
  await settled("recording", true, true);
});

test("another program's socket at the same path is never taken for a build", async (t) => {
  const { app, root, seen } = setup(t);
  const noisy = await app("Noisy", "hello there\n");
  const lookalike = await app("Lookalike", '{"recording":true}\n');
  const newer = await app("Newer", '{"protocol":2,"event":"recording","recording":true}\n');
  const greeter = await app("Greeter", '{"protocol":1,"event":"hello"}\n');
  const mistyped = await app("Mistyped", '{"protocol":1,"event":"recording","recording":"yes"}\n');
  await app("Silent", "");
  mkdirSync(join(root, "NoSocket", "control"), { recursive: true });
  writeFileSync(join(root, "NoSocket", "control", "control.sock"), "");
  writeFileSync(join(root, "a-file"), "");
  await waitFor(
    "the strangers to be tried and dropped",
    () => [noisy, lookalike, newer, mistyped].every((stranger) => stranger.counts.connections === 1 && stranger.clients.size === 0)
      && greeter.counts.connections === 1,
  );
  await new Promise((resolve) => setTimeout(resolve, 80));
  assert.deepEqual(seen, []);
  assert.deepEqual(
    [noisy, lookalike, newer, mistyped, greeter].map((stranger) => stranger.counts.connections),
    [1, 1, 1, 1, 1],
    "a stranger is not tried again on every scan",
  );
});

test("a build whose first line is an event this plugin does not know is still found by its recording line", async (t) => {
  const { app, settled } = setup(t);
  const build = await app("KeyScribe", '{"protocol":1,"event":"earlier_event"}\n' + line(true));
  await settled("the build to be found recording", true, true);
  build.say(line(false));
  await settled("idle", true, false);
});

test("nothing is reported after the follower is stopped", async () => {
  const root = mkdtempSync("/tmp/sd-");
  mkdirSync(join(root, "KeyScribe", "control"), { recursive: true });
  const clients = new Set();
  const server = createServer((client) => {
    clients.add(client);
    client.on("error", () => {});
    client.write(line(true));
  });
  await new Promise((resolve) => server.listen(join(root, "KeyScribe", "control", "control.sock"), resolve));
  const seen = [];
  const follower = followRecordingSockets({ root, scanMs: 10, onChange: (state) => seen.push(state) });
  await waitFor("recording", () => seen.at(-1)?.recording === true);
  follower.stop();
  await waitFor("the server to see the follower leave", () => [...clients].every((client) => client.destroyed));
  await new Promise((resolve) => setTimeout(resolve, 40));
  assert.deepEqual(seen, [{ connected: true, recording: true }]);
  await new Promise((resolve) => server.close(resolve));
  rmSync(root, { recursive: true, force: true });
});

test("a path that was another program's is tried again later, and a build there is found", async (t) => {
  const { app, settled } = setup(t, { retryMs: 60 });
  const stranger = await app("Scribe", "hello there\n");
  await waitFor("the stranger to be tried twice", () => stranger.counts.connections >= 2);
  await stranger.quit();
  await app("Scribe");
  await settled("the build to be found", true, false);
});

test("a socket that never says it is a build is let go", async (t) => {
  const { app, seen } = setup(t, { greetMs: 40 });
  const silent = await app("Silent", "");
  const chatty = await app("Chatty", '{"protocol":1,"event":"hello"}\n');
  await waitFor("both to be tried", () => silent.counts.connections === 1 && chatty.counts.connections === 1);
  await waitFor("both to be let go", () => silent.clients.size === 0 && chatty.clients.size === 0);
  assert.deepEqual(seen, []);
});

test("a build that replaces the socket at a path is found, whatever held that path before", async (t) => {
  const before = [
    { name: "a silent program still holding its connection", greeting: "" },
    { name: "a program set aside for speaking another protocol", greeting: "hello there\n" },
    { name: "an older build still holding its connection and reporting a recording", greeting: line(true) },
  ];
  for (const { name, greeting } of before) {
    const { app, settled } = setup(t);
    const old = await app("KeyScribe", greeting);
    await waitFor(`${name} to be tried`, () => old.counts.connections >= 1);
    if (greeting === line(true)) await settled(`${name} to be followed`, true, true);
    await app("KeyScribe", line(false), { replacing: true });
    await settled(`the new build to be found after ${name}`, true, false);
  }
});

test("a look that fails does not drop a build that is still connected", async (t) => {
  const look = { failing: false, failures: 0 };
  const probe = async (path) => {
    if (look.failing) {
      look.failures += 1;
      const error = new Error("denied");
      error.code = "EACCES";
      throw error;
    }
    const info = statSync(path);
    return info.isSocket() ? `${info.dev}:${info.ino}` : null;
  };
  const { app, settled, seen } = setup(t, { probe, retryMs: 20 });
  const build = await app("KeyScribe", line(true));
  await settled("the build to be found recording", true, true);
  look.failing = true;
  await waitFor("several failed looks", () => look.failures >= 3);
  assert.deepEqual(seen.at(-1), { connected: true, recording: true });
  build.say(line(false));
  await settled("the still-connected build to report idle", true, false);
  assert.equal(build.counts.connections, 1);
});

test("a folder that refused a look is asked again later", async (t) => {
  const asked = [];
  const follower = followRecordingSockets({
    root: "/tmp/sd-unused",
    scanMs: 10,
    retryMs: 60,
    onChange: () => {},
    list: async () => ["Guarded"],
    probe: async (path) => {
      asked.push(path);
      const error = new Error("denied");
      error.code = "EACCES";
      throw error;
    },
  });
  t.after(() => follower.stop());
  await waitFor("a second look", () => asked.length >= 2);
});

test("a folder the plugin may not look inside is asked once, not on every scan", async (t) => {
  const asked = [];
  const follower = followRecordingSockets({
    root: "/tmp/sd-unused",
    scanMs: 10,
    onChange: () => {},
    list: async () => ["Guarded", "Plain"],
    probe: async (path) => {
      asked.push(path);
      const error = new Error("denied");
      error.code = path.includes("Guarded") ? "EPERM" : "ENOENT";
      throw error;
    },
  });
  t.after(() => follower.stop());
  await waitFor("several scans", () => asked.filter((path) => path.includes("Plain")).length >= 4);
  assert.equal(asked.filter((path) => path.includes("Guarded")).length, 1);
});

test("a missing root folder is not an error", async (t) => {
  const seen = [];
  const follower = followRecordingSockets({ root: "/tmp/sd-does-not-exist", scanMs: 10, onChange: (state) => seen.push(state) });
  t.after(() => follower.stop());
  await new Promise((resolve) => setTimeout(resolve, 40));
  assert.deepEqual(seen, []);
});
