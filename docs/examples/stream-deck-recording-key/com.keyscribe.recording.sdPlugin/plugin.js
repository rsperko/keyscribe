import streamDeck from "@elgato/streamdeck";
import { createConnection } from "node:net";
import { homedir } from "node:os";
import { join } from "node:path";

const app = "KeyScribe";
const socketPath = join(homedir(), "Library", "Application Support", app, "control", "control.sock");
const keys = new Map();
let recording = false;

function show() {
  for (const action of keys.values()) action.setState(recording ? 1 : 0);
}

function listen() {
  const socket = createConnection(socketPath);
  let pending = "";
  socket.setEncoding("utf8");
  socket.on("data", (chunk) => {
    pending += chunk;
    let newline;
    while ((newline = pending.indexOf("\n")) >= 0) {
      const line = pending.slice(0, newline);
      pending = pending.slice(newline + 1);
      let message;
      try {
        message = JSON.parse(line);
      } catch {
        continue;
      }
      if (message.event !== "recording" || typeof message.recording !== "boolean") continue;
      recording = message.recording;
      show();
    }
  });
  socket.on("error", () => {});
  socket.on("close", () => {
    recording = false;
    show();
    setTimeout(listen, 2000);
  });
}

streamDeck.actions.onWillAppear((ev) => {
  if (!ev.action.isKey()) return;
  keys.set(ev.action.id, ev.action);
  ev.action.setState(recording ? 1 : 0);
});
streamDeck.actions.onWillDisappear((ev) => keys.delete(ev.action.id));

listen();
streamDeck.connect();
