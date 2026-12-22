#!/usr/bin/env node
// Native Rex Terminal <-> Pi Roam Terminal PTY Attacher
// Runs directly inside a real Rex `com.superlogical.terminal.shell` block so Pi Roam's
// managed terminals render with libghostty, your terminal theme, copy mode, and full TTY support.
//
// Usage:
//   node term-attach.mjs --session <sessionId> [--terminal <terminalId>] [--machine <machineId>] [--folder <path>] [--name <title>]

import { findRuntimeNodeModules, importFromRuntime, connectChord, loadTerminalsContract } from "./common.mjs";

const ACK_BATCH = 64 * 1024;
const ACK_DELAY_MS = 50;
const PING_TIMEOUT_MS = 45_000;
const FINAL_CLOSE_CODES = new Set([4000, 4403, 4404]);

function parseArgs(argv) {
  const out = {};
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a.startsWith("--")) {
      const k = a.slice(2);
      const v = argv[i + 1] && !argv[i + 1].startsWith("--") ? argv[++i] : "true";
      out[k] = v;
    }
  }
  return out;
}

async function main() {
  const args = parseArgs(process.argv.slice(2));
  const session = args.session;
  if (!session) {
    process.stderr.write("Usage: term-attach.mjs --session <sessionId> [--terminal <terminalId>] [--machine <machineId>] [--folder <path>]\n");
    process.exit(1);
  }

  const nm = findRuntimeNodeModules();
  const { host, port, WebSocket, v1 } = await connectChord(nm, {
    onError: (e) => process.stderr.write(`\r\n[pi-roam term] chord error: ${e?.message || e}\r\n`),
  });
  const ctx = v1.BACKGROUND_CONTEXT;

  const envMod = await importFromRuntime(nm, "@earendil-works/pi-roam/dist/plugins/environments/contract.js");
  const Terminals = await loadTerminalsContract(nm);

  const termRef = await host.get(Terminals, { session }, ctx);
  let terminalId = args.terminal || "";

  if (!terminalId) {
    let machineId = args.machine || "";
    if (!machineId) {
      const machinesRef = await host.get(envMod.Machines, { workspace: session }, ctx);
      const w = await machinesRef.machines.watch(ctx);
      const rows = w.value?.rows || w.value || [];
      const ready = rows.find((m) => m.access === "use" && m.status === "ready") || rows[0];
      await w.stop?.();
      machinesRef.release?.();
      if (!ready) throw new Error("No usable machine found for session terminal");
      machineId = ready.machine;
    }
    const cols = Math.max(20, Math.min(1000, process.stdout.columns || 100));
    const rows = Math.max(5, Math.min(1000, process.stdout.rows || 30));
    const at = args.folder ? { machine: machineId, folder: args.folder } : { machine: machineId };
    const openPayload = { at, size: { cols, rows } };
    if (args.name && args.name.trim()) openPayload.name = args.name.trim().slice(0, 60);
    const opened = await termRef.open(openPayload, ctx);
    terminalId = opened.terminal;
  }

  if (process.stdin.isTTY) {
    process.stdin.setRawMode(true);
  }
  process.stdin.resume();

  let currentSocket = null;
  let currentDrive = null;
  let expectingSnapshot = false;
  let unackedBytes = 0;
  let ackTimer = null;
  let deadTimer = null;
  let exiting = false;

  const flushAck = () => {
    if (ackTimer) {
      clearTimeout(ackTimer);
      ackTimer = null;
    }
    if (unackedBytes > 0 && currentSocket && currentSocket.readyState === WebSocket.OPEN) {
      const n = unackedBytes;
      unackedBytes = 0;
      try {
        currentSocket.send(JSON.stringify({ type: "ack", bytes: n }));
      } catch {}
    }
  };

  const noteBytes = (len) => {
    unackedBytes += len;
    if (unackedBytes >= ACK_BATCH) {
      flushAck();
    } else if (!ackTimer) {
      ackTimer = setTimeout(flushAck, ACK_DELAY_MS);
    }
  };

  const resetDeadTimer = () => {
    if (deadTimer) clearTimeout(deadTimer);
    deadTimer = setTimeout(() => {
      try { currentSocket?.terminate(); } catch {}
    }, PING_TIMEOUT_MS);
  };

  const sendResize = async () => {
    const cols = Math.max(20, Math.min(1000, process.stdout.columns || 100));
    const rows = Math.max(5, Math.min(1000, process.stdout.rows || 30));
    try {
      const by = currentDrive != null ? { kind: "drive", drive: currentDrive } : { kind: "fit" };
      await termRef.resize({ terminal: terminalId, cols, rows, by }, ctx);
    } catch {
      try {
        await termRef.resize({ terminal: terminalId, cols, rows, by: { kind: "fit" } }, ctx);
      } catch {}
    }
  };

  process.stdout.on("resize", () => { void sendResize(); });

  process.stdin.on("data", (buf) => {
    if (currentSocket && currentSocket.readyState === WebSocket.OPEN) {
      try { currentSocket.send(buf); } catch {}
    }
  });

  const cleanup = async (code = 0) => {
    if (exiting) return;
    exiting = true;
    if (ackTimer) clearTimeout(ackTimer);
    if (deadTimer) clearTimeout(deadTimer);
    try { currentSocket?.close(); } catch {}
    try { if (process.stdin.isTTY) process.stdin.setRawMode(false); } catch {}
    try { termRef.release?.(); } catch {}
    try { await host.close(ctx); } catch {}
    process.exit(code);
  };

  process.on("SIGTERM", () => void cleanup(0));
  process.on("SIGHUP", () => void cleanup(0));

  async function attachLoop() {
    while (!exiting) {
      try {
        const { url } = await termRef.attach({ terminal: terminalId }, ctx);
        const wsUrl = url.startsWith("ws")
          ? url
          : url.startsWith("http")
            ? url.replace(/^http/, "ws")
            : `ws://127.0.0.1:${port}${url}`;
        const ws = new WebSocket(wsUrl);
        ws.binaryType = "nodebuffer";
        currentSocket = ws;
        unackedBytes = 0;
        expectingSnapshot = false;

        const closeCode = await new Promise((resolve) => {
          ws.on("open", () => {
            resetDeadTimer();
            void sendResize();
          });
          ws.on("message", (data, isBinary) => {
            resetDeadTimer();
            if (!isBinary) {
              try {
                const msg = JSON.parse(data.toString("utf8"));
                if (msg.type === "snapshot") {
                  expectingSnapshot = true;
                } else if (msg.type === "driving") {
                  currentDrive = msg.drive ?? null;
                } else if (msg.type === "ended") {
                  process.stdout.write(`\r\n[Pi Roam terminal exited (code ${msg.exitCode ?? "—"})]\r\n`);
                }
              } catch {}
              return;
            }
            const buf = Buffer.isBuffer(data) ? data : Buffer.from(data);
            if (expectingSnapshot) {
              expectingSnapshot = false;
              if (process.stdout.isTTY) {
                process.stdout.write("\x1b[2J\x1b[H");
              }
            }
            process.stdout.write(buf);
            noteBytes(buf.length);
          });
          ws.on("close", (code) => {
            if (deadTimer) clearTimeout(deadTimer);
            if (ackTimer) clearTimeout(ackTimer);
            resolve(code);
          });
          ws.on("error", () => {
            // close follows
          });
        });

        if (exiting || FINAL_CLOSE_CODES.has(closeCode)) {
          await cleanup(0);
          return;
        }
        await new Promise((r) => setTimeout(r, 800));
      } catch (err) {
        if (exiting) return;
        process.stderr.write(`\r\n[pi-roam term] attach error: ${err?.message || err}\r\n`);
        await new Promise((r) => setTimeout(r, 1500));
      }
    }
  }

  await attachLoop();
}

main().catch((err) => {
  process.stderr.write(`[pi-roam term] fatal: ${err?.message || err}\n`);
  process.exit(1);
});
