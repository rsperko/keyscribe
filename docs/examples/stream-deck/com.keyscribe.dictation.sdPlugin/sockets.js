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
  root, onChange, scanMs = 2000, retryMs = 10_000, greetMs = 5000, list = folders, probe = socketIdentity,
}) {
  const followed = new Map();
  const setAside = new Map();
  let reported = { connected: false, recording: false };
  let stopped = false;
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

  function putAside(name, identity) {
    setAside.set(name, { identity, until: Date.now() + retryMs });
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
      }
      report();
    });
    entry.socket.on("error", () => {});
    entry.socket.on("close", () => letGo(name, entry));
  }

  async function scan() {
    let names = [];
    try {
      names = await list(root);
    } catch {
      names = [];
    }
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
    timer = setTimeout(scan, scanMs);
  }

  scan();
  return {
    stop() {
      stopped = true;
      clearTimeout(timer);
      for (const entry of followed.values()) {
        clearTimeout(entry.greeting);
        entry.socket.destroy();
      }
    },
  };
}
