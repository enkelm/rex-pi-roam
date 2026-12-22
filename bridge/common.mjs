#!/usr/bin/env node
// Shared Pi Roam runtime discovery, local owner-token auth, and Chord client helper.

import fs from "node:fs";
import fsp from "node:fs/promises";
import net from "node:net";
import os from "node:os";
import path from "node:path";
import { pathToFileURL } from "node:url";

export const HOME = os.homedir();
export const PI_SUPPORT_DIR = process.env.PI_ROAM_SUPPORT_DIR || path.join(HOME, "Library", "Application Support", "Pi");
export const PI_INSTANCE = process.env.PI_ROAM_INSTANCE || "default";
export const INSTANCE_DIR = path.join(PI_SUPPORT_DIR, "pis", PI_INSTANCE);
export const TOKEN_FILE = process.env.PI_ROAM_TOKEN_FILE || path.join(HOME, ".config", "rex", "pi-roam-token");

export function findRuntimeNodeModules() {
  if (process.env.PI_ROAM_NODE_MODULES) return process.env.PI_ROAM_NODE_MODULES;
  const runtimeRoot = path.join(PI_SUPPORT_DIR, "runtime");
  if (!fs.existsSync(runtimeRoot)) {
    throw new Error(`Pi Roam runtime directory not found at ${runtimeRoot}`);
  }
  const entries = fs
    .readdirSync(runtimeRoot, { withFileTypes: true })
    .filter((d) => d.isDirectory())
    .map((d) => {
      const nm = path.join(runtimeRoot, d.name, "pi-roam", "node_modules");
      if (!fs.existsSync(path.join(nm, "@earendil-works", "pi-roam"))) return null;
      return { nm, mtimeMs: fs.statSync(nm).mtimeMs };
    })
    .filter(Boolean)
    .sort((a, b) => b.mtimeMs - a.mtimeMs);
  if (entries.length === 0) {
    throw new Error(`No @earendil-works/pi-roam runtime found under ${runtimeRoot}`);
  }
  return entries[0].nm;
}

export async function importFromRuntime(nm, relPath) {
  return import(pathToFileURL(path.join(nm, relPath)).href);
}

export async function readPort() {
  if (process.env.PI_ROAM_PORT) return Number(process.env.PI_ROAM_PORT);
  try {
    const raw = await fsp.readFile(path.join(INSTANCE_DIR, "port.json"), "utf8");
    const parsed = JSON.parse(raw);
    if (parsed && typeof parsed.port === "number") return parsed.port;
  } catch {
    // default
  }
  return 8799;
}

function queryServerSock(payload) {
  return new Promise((resolve, reject) => {
    const sockPath = path.join(INSTANCE_DIR, "server.sock");
    const conn = net.createConnection(sockPath);
    let buf = "";
    const timer = setTimeout(() => {
      conn.destroy();
      reject(new Error(`Timeout talking to ${sockPath}`));
    }, 8000);
    conn.on("error", (err) => {
      clearTimeout(timer);
      reject(err);
    });
    conn.on("connect", () => conn.write(JSON.stringify(payload) + "\n"));
    conn.on("data", (chunk) => {
      buf += chunk.toString("utf8");
      const nl = buf.indexOf("\n");
      if (nl !== -1) {
        clearTimeout(timer);
        conn.end();
        try { resolve(JSON.parse(buf.slice(0, nl))); } catch (e) { reject(e); }
      }
    });
    conn.on("end", () => {
      clearTimeout(timer);
      if (buf.trim()) {
        try { resolve(JSON.parse(buf.trim())); } catch (e) { reject(e); }
      } else {
        reject(new Error("Empty reply from server.sock"));
      }
    });
  });
}

async function validateToken(port, token) {
  try {
    const res = await fetch(`http://127.0.0.1:${port}/_pi-roam/signed-in`, {
      headers: { Authorization: `Bearer ${token}` },
    });
    return res.status === 200;
  } catch {
    return false;
  }
}

export async function mintOwnerSignInUrl() {
  const ans = await queryServerSock({ kind: "command", name: "owner-link" });
  const link = ans?.value ?? ans?.link ?? (typeof ans === "string" ? ans : null);
  const urlStr = typeof link === "string" ? link : link?.url || link?.link;
  if (!urlStr || typeof urlStr !== "string") {
    throw new Error(`Unexpected owner-link answer: ${JSON.stringify(ans)}`);
  }
  const hashIdx = urlStr.indexOf("#");
  if (hashIdx === -1) throw new Error("owner-link URL missing fragment token");
  return urlStr;
}

export async function loadOrBootstrapToken(port) {
  try {
    const existing = (await fsp.readFile(TOKEN_FILE, "utf8")).trim();
    if (existing && (await validateToken(port, existing))) return existing;
  } catch {
    // not cached yet
  }

  const urlStr = await mintOwnerSignInUrl();
  const hashIdx = urlStr.indexOf("#");
  const oneTime = urlStr.slice(hashIdx + 1).trim();

  const res = await fetch(`http://127.0.0.1:${port}/_pi-roam/sign-in/owner/`, {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      "User-Agent": "Rex Pi Roam/1.0 (macOS)",
    },
    body: JSON.stringify({ token: oneTime }),
  });
  if (!res.ok) throw new Error(`Owner sign-in failed with HTTP ${res.status}`);
  const body = await res.json();
  if (!body?.token) throw new Error("Owner sign-in response missing token");

  await fsp.mkdir(path.dirname(TOKEN_FILE), { recursive: true, mode: 0o700 });
  await fsp.writeFile(TOKEN_FILE, body.token + "\n", { mode: 0o600 });
  try { await fsp.chmod(TOKEN_FILE, 0o600); } catch {}
  return body.token;
}

export async function connectChord(nm, { onError, onClose } = {}) {
  const chord = await importFromRuntime(nm, "@earendil-works/chord/dist/index.js");
  const wsLinkMod = await importFromRuntime(nm, "@earendil-works/chord/dist/link/websocket.js");
  const wsPkg = await importFromRuntime(nm, "ws/wrapper.mjs");
  const WebSocket = wsPkg.default || wsPkg.WebSocket || wsPkg;
  const v1 = await importFromRuntime(nm, "@earendil-works/pi-roam/dist/src/api/v1/index.js");

  const port = await readPort();
  const token = await loadOrBootstrapToken(port);
  const socket = new WebSocket(`ws://127.0.0.1:${port}/chord`, {
    headers: { Authorization: `Bearer ${token}` },
  });

  await new Promise((resolve, reject) => {
    const onOpen = () => { cleanup(); resolve(); };
    const onErr = (err) => { cleanup(); reject(err); };
    const cleanup = () => {
      socket.off("open", onOpen);
      socket.off("error", onErr);
    };
    socket.on("open", onOpen);
    socket.on("error", onErr);
  });

  const host = chord.createHost({
    onError: (err) => onError?.(err),
  });
  host.connect(wsLinkMod.webSocketLink(socket), { principal: { kind: "server" } }, v1.BACKGROUND_CONTEXT);
  await host.load([], v1.BACKGROUND_CONTEXT);

  if (onClose) socket.on("close", onClose);
  return { host, socket, port, token, WebSocket, v1, chord };
}

// Mirror Pi Roam's internal `Terminals` contract (defined in plugins/terminals/own.ts,
// not emitted to dist/plugins/terminals/own.js) using runtime v1 + contract builders.
export async function loadTerminalsContract(nm) {
  const v1 = await importFromRuntime(nm, "@earendil-works/pi-roam/dist/src/api/v1/index.js");
  const termPluginMod = await importFromRuntime(nm, "@earendil-works/pi-roam/dist/plugins/terminals/plugin.js");
  const termContract = await importFromRuntime(nm, "@earendil-works/pi-roam/dist/plugins/terminals/contract.js");
  const envContract = await importFromRuntime(nm, "@earendil-works/pi-roam/dist/plugins/environments/contract.js");
  const harnessContract = await importFromRuntime(nm, "@earendil-works/pi-roam/dist/plugins/harness/contract.js");

  const {
    bool,
    Caller,
    EpochMs,
    int,
    listOf,
    lit,
    method,
    nul,
    obj,
    oneOf,
    opt,
    Server,
    SessionId,
    str,
    TypedPath,
    union,
  } = v1;

  const TERMINAL_SIZE = { cols: int({ min: 1, max: 1000 }), rows: int({ min: 1, max: 1000 }) };
  const TerminalSize = obj(TERMINAL_SIZE);
  const TerminalRun = union([
    obj({ kind: lit("running") }),
    obj({ kind: lit("ended"), at: EpochMs, exitCode: union([int(), nul()]) }),
  ]);
  const TerminalRow = obj({
    terminal: termContract.TerminalId,
    number: int({ min: 1 }),
    name: str(),
    location: harnessContract.Location,
    opener: Caller,
    openedAt: EpochMs,
    run: TerminalRun,
  });
  const TerminalScreen = obj({
    terminal: termContract.TerminalId,
    title: str(),
    reachable: bool(),
    outputAt: EpochMs,
  });
  const TerminalPlace = obj({ machine: envContract.MachineId, folder: opt(TypedPath) });
  const ColorScheme = oneOf("light", "dark");
  const TerminalName = str({ min: 1, max: 60, pattern: "^[^\\n\\r]+$" });
  const Closed = union([obj({ kind: lit("closed") }), obj({ kind: lit("busy"), program: str() })]);
  const ResizeBy = union([obj({ kind: lit("drive"), drive: int({ min: 1 }) }), obj({ kind: lit("fit") })]);
  const PAGE_COLORS = {
    foreground: int({ min: 0, max: 0xffffff }),
    background: int({ min: 0, max: 0xffffff }),
  };

  return termPluginMod.terminalsPlugin.remote("terminals", {
    version: 1,
    params: { session: SessionId },
    hostAddress: () => Server(),
    admission: obj({}),
    state: {
      terminals: listOf(TerminalRow),
      screens: listOf(TerminalScreen),
    },
    methods: {
      open: method(
        obj({
          at: TerminalPlace,
          name: opt(TerminalName),
          size: TerminalSize,
          scheme: opt(ColorScheme),
        }),
        obj({ terminal: termContract.TerminalId }),
      ),
      attach: method(obj({ terminal: termContract.TerminalId }), obj({ url: str() })),
      close: method(obj({ terminal: termContract.TerminalId, force: opt(bool()) }), Closed),
      rename: method(obj({ terminal: termContract.TerminalId, name: union([TerminalName, lit("")]) })),
      resize: method(obj({ terminal: termContract.TerminalId, ...TERMINAL_SIZE, by: ResizeBy })),
      theme: method(obj({ terminal: termContract.TerminalId, ...PAGE_COLORS })),
    },
  });
}

// Mirror Pi Roam's internal `SessionDebug` contract (defined in plugins/debug/own.ts).
export async function loadSessionDebugContract(nm) {
  const v1 = await importFromRuntime(nm, "@earendil-works/pi-roam/dist/src/api/v1/index.js");
  const debugPluginMod = await importFromRuntime(nm, "@earendil-works/pi-roam/dist/plugins/debug/plugin.js");
  const harnessContract = await importFromRuntime(nm, "@earendil-works/pi-roam/dist/plugins/harness/contract.js");

  const { int, method, obj, opt, Session, SessionId, unknown, whileFollowed } = v1;
  const StepsQuery = obj({
    conversation: harnessContract.ConversationKey,
    before: opt(int({ min: 1 })),
    limit: int({ min: 1, max: 200 }),
  });
  const EntryQuery = obj({
    conversation: harnessContract.ConversationKey,
    entry: int({ min: 1 }),
  });

  return debugPluginMod.debugPlugin.remote("session-debug", {
    version: 1,
    params: { session: SessionId },
    hostAddress: ({ session }) => Session({ session }),
    admission: obj({}),
    state: {
      tasks: whileFollowed(unknown()),
    },
    methods: {
      overview: method(obj({}), unknown()),
      conversation: method(obj({ conversation: harnessContract.ConversationKey }), unknown()),
      steps: method(StepsQuery, unknown()),
      entry: method(EntryQuery, unknown()),
      inspect: method(obj({}), unknown()),
    },
    ticks: {
      configure: { gives: ["tasks", "overview", "conversation", "steps", "entry", "inspect"] },
    },
  });
}
