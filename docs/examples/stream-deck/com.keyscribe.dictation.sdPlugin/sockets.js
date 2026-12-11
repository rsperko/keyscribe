import { watch as fsWatch } from "node:fs";
import { readdir, stat } from "node:fs/promises";
import { createConnection } from "node:net";
import { join } from "node:path";

const protocol = 1;

function parse(line) {
  try {
    const message = JSON.parse(line);
    return typeof message === "object" && message !== null ? message : null;
  } catch {
    return null;
  }
}

function isRecordingLine(message) {
  return message.event === "recording" && typeof message.recording === "boolean";
}

function isForeign(message) {
  if (message === null || message.protocol !== protocol || typeof message.event !== "string") return true;
  return message.event === "recording" && typeof message.recording !== "boolean";
}

async function socketIdentity(path) {
  const info = await stat(path);
  return info.isSocket() ? `${info.dev}:${info.ino}` : null;
}

async function folders(root) {
  const entries = await readdir(root, { withFileTypes: true });
  return entries.filter((entry) => entry.isDirectory()).map((entry) => entry.name);
}

export function followRecordingSockets({
  root, onChange, scanMs = 2000, retryMs = 10_000, greetMs = 5000, reconnectMs = 500, list = folders, probe = socketIdentity,
  watch = fsWatch,
}) {
  const followed = new Map();
  const setAside = new Map();
  const retries = new Map();
  const backoff = new Map();
  const queued = new Set();
  let reported = { connected: false, recording: false };
  let stopped = false;
  let watching = false;
  let draining = false;
  let watcher;
  let timer;

  function report() {
    if (stopped) return;
    const builds = [...followed.values()].filter((entry) => entry.isBuild);
    const next = { connected: builds.length > 0, recording: builds.some((entry) => entry.recording) };
    if (next.connected === reported.connected && next.recording === reported.recording) return;
    reported = next;
    onChange(next);
  }

  const socketPath = (name) => join(root, name, "control", "control.sock");

  function later(name, delay, { clearsAside = false } = {}) {
    clearTimeout(retries.get(name));
    const retry = setTimeout(() => {
      if (retries.get(name) === retry) retries.delete(name);
      if (clearsAside) setAside.delete(name);
      look(name);
    }, delay);
    retries.set(name, retry);
  }

  function putAside(name, identity) {
    setAside.set(name, { identity, until: Date.now() + retryMs });
    if (watching) later(name, retryMs, { clearsAside: true });
  }

  function reconnect(name) {
    if (!watching || stopped) return;
    const delay = backoff.get(name) ?? reconnectMs;
    backoff.set(name, Math.min(delay * 2, retryMs));
    later(name, delay);
  }

  function look(name) {
    queued.add(name);
    if (!draining) drain();
  }

  async function drain() {
    draining = true;
    while (queued.size > 0 && !stopped) {
      const names = [...queued];
      queued.clear();
      await check(names);
    }
    draining = false;
  }

  async function identityOf(name) {
    try {
      return await probe(socketPath(name));
    } catch (error) {
      if (error?.code === "ENOENT" || error?.code === "ENOTDIR") return null;
      if (!followed.has(name)) putAside(name, null);
      return undefined;
    }
  }

  function letGo(name, entry) {
    clearTimeout(entry.greeting);
    entry.socket.destroy();
    if (followed.get(name) !== entry) return;
    followed.delete(name);
    report();
  }

  function follow(name, identity) {
    const entry = { identity, isBuild: false, recording: false, socket: createConnection(socketPath(name)) };
    const giveUp = () => {
      putAside(name, identity);
      letGo(name, entry);
    };
    entry.greeting = setTimeout(giveUp, greetMs);
    followed.set(name, entry);
    let pending = "";
    entry.socket.setEncoding("utf8");
    entry.socket.on("data", (chunk) => {
      pending += chunk;
      let newline;
      while ((newline = pending.indexOf("\n")) >= 0) {
        const message = parse(pending.slice(0, newline));
        pending = pending.slice(newline + 1);
        if (isForeign(message)) {
          if (entry.isBuild) continue;
          giveUp();
          return;
        }
        if (!isRecordingLine(message)) continue;
        clearTimeout(entry.greeting);
        entry.isBuild = true;
        entry.recording = message.recording;
        backoff.delete(name);
        clearTimeout(retries.get(name));
        retries.delete(name);
      }
      report();
    });
    entry.socket.on("error", () => {});
    entry.socket.on("close", () => {
      const dropped = followed.get(name) === entry;
      letGo(name, entry);
      if (dropped) reconnect(name);
    });
  }

  async function check(names) {
    const waiting = (name) => {
      const aside = setAside.get(name);
      return aside !== undefined && aside.identity === null && aside.until > Date.now();
    };
    const candidates = names.filter((name) => !waiting(name));
    const identities = await Promise.all(candidates.map(identityOf));
    if (stopped) return;
    candidates.forEach((name, index) => {
      const identity = identities[index];
      if (identity === undefined) return;
      const entry = followed.get(name);
      if (entry !== undefined && entry.identity !== identity) letGo(name, entry);
      if (identity === null || followed.has(name)) return;
      const aside = setAside.get(name);
      if (aside !== undefined && aside.identity === identity && aside.until > Date.now()) return;
      follow(name, identity);
    });
  }

  async function scan() {
    if (!watching && timer !== undefined) startWatching();
    let names = [];
    try {
      names = await list(root);
    } catch {
      names = [];
    }
    if (stopped) return;
    for (const name of [...followed.keys()]) if (!names.includes(name)) names.push(name);
    names.forEach(look);
    if (!watching) timer = setTimeout(scan, scanMs);
  }

  function fallBackToScanning() {
    if (stopped || !watching) return;
    watching = false;
    watcher.close();
    for (const retry of retries.values()) clearTimeout(retry);
    retries.clear();
    timer = setTimeout(scan, scanMs);
  }

  function startWatching() {
    try {
      const started = watch(root, { recursive: true }, (_event, path) => {
        if (!path) return void scan();
        const parts = String(path).split("/");
        if (parts.length === 1 || (parts[1] === "control" && parts.length <= 3)) look(parts[0]);
      });
      started.on("error", fallBackToScanning);
      watcher = started;
      watching = true;
      setAside.clear();
    } catch {
      watching = false;
    }
  }

  startWatching();
  scan();
  return {
    stop() {
      stopped = true;
      clearTimeout(timer);
      for (const retry of retries.values()) clearTimeout(retry);
      watcher?.close();
      for (const entry of followed.values()) {
        clearTimeout(entry.greeting);
        entry.socket.destroy();
      }
    },
  };
}
