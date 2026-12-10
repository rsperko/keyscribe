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

async function isSocket(path) {
  return (await stat(path)).isSocket();
}

async function folders(root) {
  const entries = await readdir(root, { withFileTypes: true });
  return entries.filter((entry) => entry.isDirectory()).map((entry) => entry.name);
}

export function followRecordingSockets({ root, onChange, scanMs = 2000, retryMs = 60_000, list = folders, probe = isSocket }) {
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

  async function hasSocket(name) {
    try {
      return await probe(socketPath(name));
    } catch (error) {
      if (error?.code !== "ENOENT" && error?.code !== "ENOTDIR") setAside.set(name, Date.now() + retryMs);
      return false;
    }
  }

  function follow(name) {
    const entry = { isBuild: false, recording: false, socket: createConnection(socketPath(name)) };
    followed.set(name, entry);
    let pending = "";
    entry.socket.setEncoding("utf8");
    entry.socket.on("data", (chunk) => {
      pending += chunk;
      let newline;
      while ((newline = pending.indexOf("\n")) >= 0) {
        const line = pending.slice(0, newline);
        pending = pending.slice(newline + 1);
        const message = parse(line);
        if (isForeign(message)) {
          if (entry.isBuild) continue;
          setAside.set(name, Date.now() + retryMs);
          entry.socket.destroy();
          return;
        }
        if (!isRecordingLine(message)) continue;
        entry.isBuild = true;
        entry.recording = message.recording;
      }
      report();
    });
    entry.socket.on("error", () => {});
    entry.socket.on("close", () => {
      followed.delete(name);
      report();
    });
  }

  async function scan() {
    let names = [];
    try {
      names = await list(root);
    } catch {
      names = [];
    }
    const candidates = names.filter((name) => !followed.has(name) && !(setAside.get(name) > Date.now()));
    const present = await Promise.all(candidates.map(hasSocket));
    if (stopped) return;
    candidates.forEach((name, index) => {
      if (present[index] && !followed.has(name)) follow(name);
    });
    timer = setTimeout(scan, scanMs);
  }

  scan();
  return {
    stop() {
      stopped = true;
      clearTimeout(timer);
      for (const entry of followed.values()) entry.socket.destroy();
    },
  };
}
