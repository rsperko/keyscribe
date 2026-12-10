import { keystrokeScript, parseShortcut } from "./shortcut.js";

const claimWindowMs = 3000;

function scriptFor(text, label) {
  try {
    return keystrokeScript(parseShortcut(text));
  } catch (error) {
    throw new Error(label ? `${label}: ${error.message}` : error.message);
  }
}

function plan(settings) {
  if (settings?.press !== "hold") return { down: scriptFor(settings?.shortcut), up: null };
  const down = scriptFor(settings.start, "Start shortcut");
  const up = scriptFor(settings.stop, "Stop shortcut");
  if (down === up) throw new Error("Start and stop need different shortcuts, each added to the mode with its own press style.");
  return { down, up };
}

export function settingsProblem(settings) {
  try {
    plan(settings);
    return null;
  } catch (error) {
    return error.message;
  }
}

export function createDeck({ send, now }) {
  const keys = new Map();
  const held = new Map();
  let isConnected = false;
  let isRecording = false;
  let owner = null;
  let lastPress = null;
  let queue = Promise.resolve();

  const isLit = (id, key) => isRecording && (key.kind === "state" || owner === null || owner === id);

  function show() {
    for (const [id, key] of keys) key.handle.setState(isLit(id, key) ? 1 : 0);
  }

  const alert = (id) => keys.get(id)?.handle.showAlert();

  function enqueue(job) {
    queue = queue.then(job).catch(() => {});
  }

  function press(id, script) {
    const outcome = { maySend: true };
    const mine = { id, at: now() };
    enqueue(async () => {
      if (!isConnected) {
        outcome.maySend = false;
        alert(id);
        return;
      }
      lastPress = mine;
      try {
        await send(script);
      } catch (error) {
        outcome.maySend = error?.maybeSent === true;
        if (!outcome.maySend && lastPress === mine) lastPress = null;
        alert(id);
      }
    });
    return outcome;
  }

  function claimant() {
    if (!lastPress || now() - lastPress.at > claimWindowMs) return null;
    return keys.get(lastPress.id)?.kind === "dictate" ? lastPress.id : null;
  }

  function release(id) {
    const hold = held.get(id);
    if (hold === undefined) return;
    held.delete(id);
    enqueue(async () => {
      if (!hold.start.maySend) return;
      try {
        await send(hold.up);
      } catch {
        alert(id);
      }
    });
  }

  return {
    appear(id, kind, handle, settings) {
      const key = { kind, handle, settings };
      keys.set(id, key);
      handle.setState(isLit(id, key) ? 1 : 0);
    },
    disappear(id) {
      release(id);
      keys.delete(id);
      if (owner === id) owner = null;
      show();
    },
    settings(id, settings) {
      const key = keys.get(id);
      if (key) key.settings = settings;
    },
    connected(value) {
      if (value === isConnected) return;
      isConnected = value;
      if (!value) {
        isRecording = false;
        owner = null;
      }
      show();
    },
    recording(active) {
      if (active === isRecording) return;
      isRecording = active;
      owner = active ? claimant() : null;
      show();
    },
    keyDown(id) {
      const key = keys.get(id);
      if (key?.kind !== "dictate") return;
      let steps;
      try {
        if (!isConnected) throw new Error("not running");
        steps = plan(key.settings);
      } catch {
        key.handle.showAlert();
        return;
      }
      const start = press(id, steps.down);
      if (steps.up) held.set(id, { up: steps.up, start });
    },
    keyUp: release,
  };
}
