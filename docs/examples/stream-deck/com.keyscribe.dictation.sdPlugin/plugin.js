import streamDeck from "@elgato/streamdeck";
import { execFile } from "node:child_process";
import { homedir } from "node:os";
import { join } from "node:path";

import { createDeck, settingsProblem } from "./deck.js";
import { followRecordingSockets } from "./sockets.js";

const supportRoot = join(homedir(), "Library", "Application Support");
const kinds = { "com.keyscribe.dictation.dictate": "dictate", "com.keyscribe.dictation.state": "state" };

function send(script) {
  return new Promise((resolve, reject) => {
    execFile("/usr/bin/osascript", ["-e", script], { timeout: 5000 }, (error, _stdout, stderr) => {
      if (!error) return resolve();
      streamDeck.logger.error(`shortcut not delivered: ${String(stderr).trim() || error.message}`);
      error.maybeSent = error.killed === true || Boolean(error.signal);
      reject(error);
    });
  });
}

const deck = createDeck({ send, now: () => performance.now() });

streamDeck.actions.onWillAppear((ev) => {
  const kind = kinds[ev.action.manifestId];
  if (!kind || !ev.action.isKey()) return;
  const handle = {
    setState: (state) => ev.action.setState(state).catch(() => {}),
    showAlert: () => ev.action.showAlert().catch(() => {}),
  };
  deck.appear(ev.action.id, kind, handle, ev.payload.settings);
});
streamDeck.actions.onWillDisappear((ev) => deck.disappear(ev.action.id));
streamDeck.actions.onKeyDown((ev) => deck.keyDown(ev.action.id));
streamDeck.actions.onKeyUp((ev) => deck.keyUp(ev.action.id));
streamDeck.settings.onDidReceiveSettings((ev) => deck.settings(ev.action.id, ev.payload.settings));
streamDeck.ui.onSendToPlugin((ev) => {
  const inspector = streamDeck.ui.current;
  if (kinds[ev.action.manifestId] !== "dictate" || inspector?.action.id !== ev.action.id) return;
  inspector.sendToPropertyInspector({ problem: settingsProblem(ev.payload) }).catch(() => {});
});

followRecordingSockets({
  root: supportRoot,
  onChange: ({ connected, recording }) => {
    deck.connected(connected);
    deck.recording(recording);
  },
});
streamDeck.connect();
