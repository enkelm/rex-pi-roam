#!/usr/bin/env node
// Pi Roam <-> Rex Custom Lua Block NDJSON Bridge
// Uses Pi Roam's bundled Node runtime, @earendil-works/chord, and @earendil-works/pi-roam/v1 contracts.

import fs from "node:fs";
import fsp from "node:fs/promises";
import net from "node:net";
import os from "node:os";
import path from "node:path";
import crypto from "node:crypto";
import readline from "node:readline";
import { pathToFileURL } from "node:url";

const HOME = os.homedir();
const PI_SUPPORT_DIR = process.env.PI_ROAM_SUPPORT_DIR || path.join(HOME, "Library", "Application Support", "Pi");
const PI_INSTANCE = process.env.PI_ROAM_INSTANCE || "default";
const INSTANCE_DIR = path.join(PI_SUPPORT_DIR, "pis", PI_INSTANCE);
const TOKEN_FILE = process.env.PI_ROAM_TOKEN_FILE || path.join(HOME, ".config", "rex", "pi-roam-token");

function emit(obj) {
  try {
    process.stdout.write(JSON.stringify(obj) + "\n");
  } catch {
    // ignore broken pipe
  }
}

function logErr(msg) {
  try {
    process.stderr.write(`[pi-roam-bridge] ${msg}\n`);
  } catch {
    // ignore
  }
}

function findRuntimeNodeModules() {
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
      const st = fs.statSync(nm);
      return { nm, mtimeMs: st.mtimeMs };
    })
    .filter(Boolean)
    .sort((a, b) => b.mtimeMs - a.mtimeMs);
  if (entries.length === 0) {
    throw new Error(`No @earendil-works/pi-roam runtime found under ${runtimeRoot}`);
  }
  return entries[0].nm;
}

async function importFromRuntime(nm, relPath) {
  return import(pathToFileURL(path.join(nm, relPath)).href);
}

async function readPort() {
  if (process.env.PI_ROAM_PORT) return Number(process.env.PI_ROAM_PORT);
  try {
    const raw = await fsp.readFile(path.join(INSTANCE_DIR, "port.json"), "utf8");
    const parsed = JSON.parse(raw);
    if (parsed && typeof parsed.port === "number") return parsed.port;
  } catch {
    // fall back to default
  }
  return 8799;
}

function resolveSocketPath() {
  const direct = path.join(INSTANCE_DIR, "server.sock");
  if (fs.existsSync(direct)) return direct;
  return direct;
}

function queryServerSock(payload) {
  return new Promise((resolve, reject) => {
    const sockPath = resolveSocketPath();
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
    conn.on("connect", () => {
      conn.write(JSON.stringify(payload) + "\n");
    });
    conn.on("data", (chunk) => {
      buf += chunk.toString("utf8");
      const nl = buf.indexOf("\n");
      if (nl !== -1) {
        clearTimeout(timer);
        conn.end();
        try {
          resolve(JSON.parse(buf.slice(0, nl)));
        } catch (err) {
          reject(err);
        }
      }
    });
    conn.on("end", () => {
      clearTimeout(timer);
      if (buf.trim()) {
        try {
          resolve(JSON.parse(buf.trim()));
        } catch (err) {
          reject(err);
        }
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

async function loadOrBootstrapToken(port) {
  try {
    const existing = (await fsp.readFile(TOKEN_FILE, "utf8")).trim();
    if (existing && (await validateToken(port, existing))) {
      return existing;
    }
  } catch {
    // no cached token yet
  }

  // Bootstrap owner sign-in token via local Unix socket (0700 dir)
  const ans = await queryServerSock({ kind: "command", name: "owner-link" });
  const link = ans?.value ?? ans?.link ?? (typeof ans === "string" ? ans : null);
  const urlStr = typeof link === "string" ? link : link?.url || link?.link;
  if (!urlStr || typeof urlStr !== "string") {
    throw new Error(`Unexpected owner-link answer: ${JSON.stringify(ans)}`);
  }
  const hashIdx = urlStr.indexOf("#");
  if (hashIdx === -1) {
    throw new Error("owner-link URL missing fragment token");
  }
  const oneTime = urlStr.slice(hashIdx + 1).trim();
  const res = await fetch(`http://127.0.0.1:${port}/_pi-roam/sign-in/owner/`, {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      "User-Agent": "Rex Pi Roam/1.0 (macOS)",
    },
    body: JSON.stringify({ token: oneTime }),
  });
  if (!res.ok) {
    throw new Error(`Owner sign-in failed with HTTP ${res.status}`);
  }
  const body = await res.json();
  if (!body?.token) {
    throw new Error("Owner sign-in response missing token");
  }
  await fsp.mkdir(path.dirname(TOKEN_FILE), { recursive: true, mode: 0o700 });
  await fsp.writeFile(TOKEN_FILE, body.token + "\n", { mode: 0o600 });
  try {
    await fsp.chmod(TOKEN_FILE, 0o600);
  } catch {
    // best-effort
  }
  return body.token;
}

function safeClone(val) {
  try {
    return JSON.parse(JSON.stringify(val));
  } catch {
    return null;
  }
}

// Helper: watch a Chord watchable (either plain state or Followed state)
// Calls onUpdate(value) immediately and on every subsequent change.
async function startWatch(watchable, ctx, onUpdate) {
  if (!watchable || typeof watchable.watch !== "function") {
    return { stop: async () => {}, getValue: () => undefined };
  }
  const w = await watchable.watch(ctx);
  let stopped = false;
  const emitNow = () => {
    if (!stopped) onUpdate(w.value);
  };
  emitNow();

  // Chord watch handles support async iteration OR subscribe/onChange depending on version.
  if (typeof w.subscribe === "function") {
    w.subscribe(() => emitNow());
  } else if (typeof w[Symbol.asyncIterator] === "function") {
    (async () => {
      try {
        for await (const _ of w) {
          if (stopped) break;
          emitNow();
        }
      } catch {
        // stopped or disconnected
      }
    })();
  }
  return {
    getValue: () => w.value,
    stop: async () => {
      stopped = true;
      try {
        await w.stop?.();
      } catch {
        // ignore
      }
    },
  };
}

function extractEntryText(entry) {
  if (!entry || typeof entry !== "object") return null;
  const kind = entry.kind || entry.type || "entry";
  const role = entry.role || entry.message?.role || kind;
  const parts = [];
  const collectContent = (c) => {
    if (typeof c === "string") {
      parts.push(c);
    } else if (Array.isArray(c)) {
      for (const item of c) {
        if (typeof item === "string") {
          parts.push(item);
        } else if (item && typeof item === "object") {
          if (typeof item.text === "string") parts.push(item.text);
          else if (item.type === "thinking" && typeof item.thinking === "string") {
            parts.push(`[thinking] ${item.thinking.slice(0, 200)}`);
          } else if (item.type === "toolCall" || item.kind === "toolCall") {
            parts.push(`[tool:${item.name || item.toolName || "call"}]`);
          } else if (item.type === "toolResult" || item.kind === "toolResult") {
            parts.push(`[result:${item.name || item.toolName || ""}]`);
          } else if (item.kind === "mention" && item.label) {
            parts.push(`@${item.label}`);
          }
        }
      }
    }
  };
  if (entry.message) {
    collectContent(entry.message.content ?? entry.message.parts ?? entry.message.text);
  } else if (entry.parts) {
    collectContent(entry.parts);
  } else if (entry.content !== undefined) {
    collectContent(entry.content);
  } else if (typeof entry.text === "string") {
    parts.push(entry.text);
  } else if (typeof entry.summary === "string") {
    parts.push(entry.summary);
  }
  return {
    id: entry.id ?? entry.entry ?? null,
    kind,
    role,
    text: parts.join("\n").trim(),
    timestamp: entry.timestamp ?? entry.at ?? entry.createdAt ?? null,
  };
}

async function main() {
  const nm = findRuntimeNodeModules();
  const chord = await importFromRuntime(nm, "@earendil-works/chord/dist/index.js");
  const wsLinkMod = await importFromRuntime(nm, "@earendil-works/chord/dist/link/websocket.js");
  const wsPkg = await importFromRuntime(nm, "ws/wrapper.mjs");
  const WebSocket = wsPkg.default || wsPkg.WebSocket || wsPkg;

  const v1 = await importFromRuntime(nm, "@earendil-works/pi-roam/dist/src/api/v1/index.js");
  const sessions = await importFromRuntime(nm, "@earendil-works/pi-roam/dist/plugins/sessions/contract.js");
  const md = await importFromRuntime(nm, "@earendil-works/pi-roam/dist/plugins/markdown-documents/contract.js");
  const prompt = await importFromRuntime(nm, "@earendil-works/pi-roam/dist/plugins/prompt/contract.js");
  const tools = await importFromRuntime(nm, "@earendil-works/pi-roam/dist/plugins/tools/contract.js");
  const coding = await importFromRuntime(nm, "@earendil-works/pi-roam/dist/plugins/coding/contract.js");
  const vcs = await importFromRuntime(nm, "@earendil-works/pi-roam/dist/plugins/vcs/contract.js");
  const terminals = await importFromRuntime(nm, "@earendil-works/pi-roam/dist/plugins/terminals/contract.js");
  const control = await importFromRuntime(nm, "@earendil-works/pi-roam/dist/plugins/control/contract.js");

  const {
    Workspace,
    ThingsList,
    ThingKindsView,
    RequestInbox,
    Request,
    Me,
    RolePlaces,
    PI_WORKSPACE,
    BACKGROUND_CONTEXT,
  } = v1;

  const KIND_CONTRACTS = {
    "pi.markdown-documents.document": md.DocumentKind,
    "pi.prompt.instructions": prompt.InstructionsKind,
    "pi.prompt.agents-files": prompt.AgentsFilesKind,
    "pi.prompt.skills": prompt.SkillsKind,
    "pi.prompt.templates": prompt.TemplatesKind,
    "pi.tools.coding": tools.CodingToolsKind,
    "pi.sessions.defaults": sessions.SessionDefaultsKind,
    "pi.sessions.agent": sessions.AgentKind,
    "pi.vcs.tools": vcs.ReviewToolsKind,
    "pi.terminals.tools": terminals.TerminalToolsKind,
    "pi.control.tools": control.PluginToolsKind,
  };

  let client = null;
  let port = await readPort();
  let meInfo = null;
  let kindsSnapshot = null;
  let inboxSnapshot = [];
  let connected = false;
  let reconnectTimer = null;

  const subs = new Map(); // subId -> { stop: () => Promise<void>, type, args }

  function contractOf(kindOrContract) {
    return kindOrContract?.contract || kindOrContract;
  }

  async function holdAndGet(contractOrKind, params) {
    const c = contractOf(contractOrKind);
    return client.get(c, params, BACKGROUND_CONTEXT);
  }

  async function connect() {
    if (reconnectTimer) {
      clearTimeout(reconnectTimer);
      reconnectTimer = null;
    }
    try {
      port = await readPort();
      const token = await loadOrBootstrapToken(port);
      const socket = new WebSocket(`ws://127.0.0.1:${port}/chord`, {
        headers: { Authorization: `Bearer ${token}` },
      });

      await new Promise((resolve, reject) => {
        const onOpen = () => {
          cleanup();
          resolve();
        };
        const onErr = (err) => {
          cleanup();
          reject(err);
        };
        const cleanup = () => {
          socket.off("open", onOpen);
          socket.off("error", onErr);
        };
        socket.on("open", onOpen);
        socket.on("error", onErr);
      });

      const host = chord.createHost({
        onError: (err) => logErr(`chord host error: ${err?.message || JSON.stringify(err)}`),
      });
      host.connect(wsLinkMod.webSocketLink(socket), { principal: { kind: "server" } }, BACKGROUND_CONTEXT);
      await host.load([], BACKGROUND_CONTEXT);

      client = host;
      connected = true;

      socket.on("close", () => {
        if (client === host) {
          connected = false;
          emit({ event: "status", connected: false, port, error: "Disconnected from Pi Roam; reconnecting…" });
          scheduleReconnect();
        }
      });

      // Prime Me + ThingKindsView + RequestInbox globally
      const meRef = await holdAndGet(Me, {});
      meInfo = safeClone(meRef.me?.value ?? meRef.person?.value ?? meRef.info?.value ?? null);
      if (!meInfo) {
        // inspect all enumerable state keys on meRef
        const obj = {};
        for (const k of Object.keys(meRef)) {
          if (meRef[k] && typeof meRef[k] === "object" && "value" in meRef[k]) {
            obj[k] = meRef[k].value;
          }
        }
        meInfo = safeClone(obj);
      }

      const kindsRef = await holdAndGet(ThingKindsView, {});
      await startWatch(kindsRef.kinds, BACKGROUND_CONTEXT, (val) => {
        kindsSnapshot = safeClone(val);
        broadcastKinds();
      });

      const inboxRef = await holdAndGet(RequestInbox, {});
      const inboxWatchable = inboxRef.requests || inboxRef.list || inboxRef.inbox || inboxRef.open;
      if (inboxWatchable) {
        await startWatch(inboxWatchable, BACKGROUND_CONTEXT, (val) => {
          const rows = Array.isArray(val) ? val : val?.rows || val?.items || [];
          inboxSnapshot = safeClone(rows) || [];
          emit({ event: "inbox", requests: inboxSnapshot });
        });
      }

      emit({ event: "status", connected: true, port, me: meInfo });

      // Re-attach existing subscriptions after reconnect
      for (const [subId, entry] of [...subs.entries()]) {
        try {
          await entry.stop();
        } catch {}
        await attachSub(subId, entry.type, entry.args);
      }
    } catch (err) {
      connected = false;
      emit({ event: "status", connected: false, port, error: String(err?.message || err) });
      scheduleReconnect();
    }
  }

  function scheduleReconnect() {
    if (reconnectTimer) return;
    reconnectTimer = setTimeout(() => {
      reconnectTimer = null;
      connect();
    }, 3000);
  }

  function broadcastKinds() {
    for (const [subId, entry] of subs.entries()) {
      if (entry.type === "explorer" && entry.push) entry.push();
    }
  }

  async function attachSub(subId, type, args) {
    if (subs.has(subId)) {
      await subs.get(subId).stop();
      subs.delete(subId);
    }
    const entry = { type, args, stop: async () => {}, push: null };
    subs.set(subId, entry);

    if (!connected || !client) return;

    if (type === "explorer") {
      const workspace = args?.workspace ?? PI_WORKSPACE;
      const wsRef = await holdAndGet(Workspace, { workspace });
      const listRef = await holdAndGet(ThingsList, { workspace, kind: "", from: "" });

      let wsInfo = safeClone(wsRef.info?.value ?? null);
      let wsMakes = safeClone(wsRef.makes?.value ?? []);
      let wsChildren = [];
      let wsThings = [];
      let debounce = null;

      const pushNow = () => {
        if (debounce) clearTimeout(debounce);
        debounce = setTimeout(() => {
          debounce = null;
          emit({
            event: "explorer",
            sub: subId,
            data: {
              workspace,
              info: wsInfo,
              makes: wsMakes,
              children: wsChildren,
              things: wsThings,
              kinds: kindsSnapshot,
              inbox: inboxSnapshot,
              me: meInfo,
            },
          });
        }, 30);
      };
      entry.push = pushNow;

      const watches = [];
      if (wsRef.info) {
        watches.push(await startWatch(wsRef.info, BACKGROUND_CONTEXT, (v) => { wsInfo = safeClone(v); pushNow(); }));
      }
      if (wsRef.makes) {
        watches.push(await startWatch(wsRef.makes, BACKGROUND_CONTEXT, (v) => { wsMakes = safeClone(v) || []; pushNow(); }));
      }
      if (wsRef.children) {
        watches.push(await startWatch(wsRef.children, BACKGROUND_CONTEXT, (v) => {
          wsChildren = safeClone(v?.rows ?? v ?? []) || [];
          pushNow();
        }));
      }
      if (listRef.list) {
        watches.push(await startWatch(listRef.list, BACKGROUND_CONTEXT, (v) => {
          wsThings = safeClone(v?.rows ?? v ?? []) || [];
          pushNow();
        }));
      }

      pushNow();
      entry.stop = async () => {
        if (debounce) clearTimeout(debounce);
        for (const w of watches) await w.stop();
        try { wsRef.release?.(); } catch {}
        try { listRef.release?.(); } catch {}
      };
      return;
    }

    if (type === "session") {
      const session = args?.session;
      if (!session) throw new Error("session is required");
      let conversation = args?.conversation || "1";

      const wsRef = await holdAndGet(Workspace, { workspace: session });
      const agentListRef = await holdAndGet(ThingsList, {
        workspace: session,
        kind: "pi.sessions.agent",
        from: "here",
      });

      let wsInfo = safeClone(wsRef.info?.value ?? null);
      let conversations = [];
      let convView = null;
      let convReturned = [];
      let entries = [];
      let agentRef = null;
      let convRef = null;
      const watches = [];
      let convWatches = [];
      let debounce = null;

      const pushNow = () => {
        if (debounce) clearTimeout(debounce);
        debounce = setTimeout(() => {
          debounce = null;
          emit({
            event: "session",
            sub: subId,
            data: {
              session,
              conversation,
              info: wsInfo,
              conversations,
              entries,
              view: convView,
              returned: convReturned,
            },
          });
        }, 40);
      };

      const attachConversation = async (convKey) => {
        conversation = convKey || "1";
        for (const w of convWatches) await w.stop();
        convWatches = [];
        try { convRef?.release?.(); } catch {}
        convRef = await holdAndGet(sessions.AgentConversation, { session, conversation });

        const refreshEntries = async () => {
          try {
            const page = await convRef.entries({ order: "descending", limit: 60 }, BACKGROUND_CONTEXT);
            const rawItems = Array.isArray(page?.items) ? [...page.items].reverse() : [];
            entries = rawItems.map(extractEntryText).filter(Boolean);
            pushNow();
          } catch (err) {
            logErr(`entries(${session}/${conversation}): ${err?.message || err}`);
          }
        };

        if (convRef.view) {
          convWatches.push(await startWatch(convRef.view, BACKGROUND_CONTEXT, (v) => {
            convView = safeClone(v);
            refreshEntries();
            pushNow();
          }));
        }
        if (convRef.returned) {
          convWatches.push(await startWatch(convRef.returned, BACKGROUND_CONTEXT, (v) => {
            convReturned = safeClone(v) || [];
            pushNow();
          }));
        }
        await refreshEntries();
      };

      if (wsRef.info) {
        watches.push(await startWatch(wsRef.info, BACKGROUND_CONTEXT, (v) => { wsInfo = safeClone(v); pushNow(); }));
      }
      if (agentListRef.list) {
        const w = await startWatch(agentListRef.list, BACKGROUND_CONTEXT, async (v) => {
          const rows = v?.rows ?? v ?? [];
          const agentRow = rows[0];
          if (agentRow && !agentRef) {
            try {
              agentRef = await holdAndGet(sessions.AgentKind, { workspace: session, thing: agentRow.thing });
              if (agentRef.conversations) {
                watches.push(await startWatch(agentRef.conversations, BACKGROUND_CONTEXT, (cv) => {
                  conversations = safeClone(cv?.rows ?? cv ?? []) || [];
                  pushNow();
                }));
              }
              const mainConv = args?.conversation || agentRef.main?.value || "1";
              await attachConversation(String(mainConv));
            } catch (err) {
              logErr(`AgentKind attach: ${err?.message || err}`);
              await attachConversation(conversation);
            }
          } else if (!agentRow && !convRef) {
            await attachConversation(conversation);
          }
        });
        watches.push(w);
      }

      entry.convRefGetter = () => convRef;
      entry.switchConversation = attachConversation;
      entry.stop = async () => {
        if (debounce) clearTimeout(debounce);
        for (const w of convWatches) await w.stop();
        for (const w of watches) await w.stop();
        try { convRef?.release?.(); } catch {}
        try { agentRef?.release?.(); } catch {}
        try { wsRef.release?.(); } catch {}
        try { agentListRef.release?.(); } catch {}
      };
      return;
    }

    if (type === "thing") {
      const workspace = args?.workspace ?? PI_WORKSPACE;
      const thing = args?.thing;
      const kind = args?.kind;
      if (!thing) throw new Error("thing is required");

      const listRef = await holdAndGet(ThingsList, { workspace, kind: "", from: "" });
      let row = null;
      let content = {};
      let thingRef = null;
      const watches = [];
      let debounce = null;

      const pushNow = () => {
        if (debounce) clearTimeout(debounce);
        debounce = setTimeout(() => {
          debounce = null;
          emit({
            event: "thing",
            sub: subId,
            data: {
              workspace,
              thing,
              kind: row?.kind || kind,
              row,
              content,
            },
          });
        }, 30);
      };

      const attachTypedThing = async (resolvedKind, thingWorkspace) => {
        if (thingRef) return;
        const cDef = KIND_CONTRACTS[resolvedKind];
        if (!cDef) {
          pushNow();
          return;
        }
        try {
          thingRef = await holdAndGet(cDef, { workspace: thingWorkspace, thing });
          if (resolvedKind === "pi.markdown-documents.document") {
            const readDoc = async () => {
              try {
                const res = await thingRef.readText({}, BACKGROUND_CONTEXT);
                content = { type: "markdown", markdown: res?.markdown ?? "" };
                pushNow();
              } catch (err) {
                content = { type: "markdown", error: String(err?.message || err) };
                pushNow();
              }
            };
            await readDoc();
            if (thingRef.text) {
              watches.push(await startWatch(thingRef.text, BACKGROUND_CONTEXT, () => { readDoc(); }));
            }
          } else {
            // Watch all state members generically
            const readAllState = () => {
              const obj = {};
              for (const k of Object.keys(thingRef)) {
                if (k === "state" || k === "release" || k === "retry") continue;
                const member = thingRef[k];
                if (member && typeof member === "object" && "value" in member) {
                  obj[k] = safeClone(member.value);
                }
              }
              content = { type: "state", state: obj };
              pushNow();
            };
            readAllState();
            for (const k of Object.keys(thingRef)) {
              if (k === "state" || k === "release" || k === "retry") continue;
              const member = thingRef[k];
              if (member && typeof member.watch === "function") {
                watches.push(await startWatch(member, BACKGROUND_CONTEXT, () => readAllState()));
              }
            }
          }
        } catch (err) {
          content = { type: "error", error: String(err?.message || err) };
          pushNow();
        }
      };

      if (listRef.list) {
        watches.push(await startWatch(listRef.list, BACKGROUND_CONTEXT, async (v) => {
          const rows = v?.rows ?? v ?? [];
          row = safeClone(rows.find((r) => r.thing === thing) || null);
          const resolvedKind = row?.kind || kind;
          const thingWs = row?.from || workspace;
          if (resolvedKind) await attachTypedThing(resolvedKind, thingWs);
          pushNow();
        }));
      }

      entry.stop = async () => {
        if (debounce) clearTimeout(debounce);
        for (const w of watches) await w.stop();
        try { thingRef?.release?.(); } catch {}
        try { listRef.release?.(); } catch {}
      };
      return;
    }

    if (type === "request") {
      const request = args?.request;
      if (!request) throw new Error("request is required");
      const reqRef = await holdAndGet(Request, { request });
      const data = await reqRef.read({}, BACKGROUND_CONTEXT);
      emit({ event: "request", sub: subId, data: safeClone(data) });
      entry.stop = async () => {
        try { reqRef.release?.(); } catch {}
      };
      return;
    }
  }

  async function handleCommand(msg) {
    const { id, op, args = {} } = msg;
    const reply = (ok, resultOrError) => {
      if (id === undefined || id === null) return;
      if (ok) emit({ id, ok: true, result: safeClone(resultOrError) });
      else emit({ id, ok: false, error: String(resultOrError?.message || resultOrError) });
    };

    try {
      if (op === "ping") {
        return reply(true, { connected, port, me: meInfo });
      }
      if (op === "sub") {
        await attachSub(args.sub, args.type, args);
        return reply(true, { sub: args.sub });
      }
      if (op === "unsub") {
        const existing = subs.get(args.sub);
        if (existing) {
          await existing.stop();
          subs.delete(args.sub);
        }
        return reply(true, { unsubscribed: args.sub });
      }

      if (!connected || !client) {
        throw new Error("Not connected to Pi Roam server");
      }

      if (op === "make_workspace") {
        const wsRef = await holdAndGet(Workspace, { workspace: args.parent ?? PI_WORKSPACE });
        try {
          const input = args.input ?? (args.kind === "pi.coding.project"
            ? { folder: args.folder || HOME }
            : {});
          const res = await wsRef.makeWorkspace(
            { kind: args.kind || "pi.sessions.session", name: args.name, input },
            BACKGROUND_CONTEXT,
          );
          return reply(true, res);
        } finally {
          wsRef.release?.();
        }
      }

      if (op === "make_thing") {
        const wsRef = await holdAndGet(Workspace, { workspace: args.workspace ?? PI_WORKSPACE });
        try {
          const res = await wsRef.makeThing(
            { kind: args.kind, name: args.name, input: args.input ?? {} },
            BACKGROUND_CONTEXT,
          );
          return reply(true, res);
        } finally {
          wsRef.release?.();
        }
      }

      if (op === "rename_thing") {
        const wsRef = await holdAndGet(Workspace, { workspace: args.workspace ?? PI_WORKSPACE });
        try {
          await wsRef.renameThing({ thing: args.thing, name: args.name }, BACKGROUND_CONTEXT);
          return reply(true, { ok: true });
        } finally {
          wsRef.release?.();
        }
      }

      if (op === "remove_thing") {
        const wsRef = await holdAndGet(Workspace, { workspace: args.workspace ?? PI_WORKSPACE });
        try {
          await wsRef.removeThing({ thing: args.thing }, BACKGROUND_CONTEXT);
          return reply(true, { ok: true });
        } finally {
          wsRef.release?.();
        }
      }

      if (op === "hide_thing") {
        const wsRef = await holdAndGet(Workspace, { workspace: args.workspace ?? PI_WORKSPACE });
        try {
          await wsRef.hideThing({ thing: args.thing, hidden: Boolean(args.hidden) }, BACKGROUND_CONTEXT);
          return reply(true, { ok: true });
        } finally {
          wsRef.release?.();
        }
      }

      if (op === "rename_workspace") {
        const wsRef = await holdAndGet(Workspace, { workspace: args.workspace });
        try {
          await wsRef.setName({ name: args.name }, BACKGROUND_CONTEXT);
          return reply(true, { ok: true });
        } finally {
          wsRef.release?.();
        }
      }

      if (op === "archive_workspace") {
        const wsRef = await holdAndGet(Workspace, { workspace: args.parent ?? PI_WORKSPACE });
        try {
          await wsRef.archiveWorkspace({ workspace: args.workspace }, BACKGROUND_CONTEXT);
          return reply(true, { ok: true });
        } finally {
          wsRef.release?.();
        }
      }

      if (op === "doc_write") {
        const ref = await holdAndGet(md.DocumentKind, { workspace: args.workspace ?? PI_WORKSPACE, thing: args.thing });
        try {
          await ref.writeText({ markdown: String(args.markdown ?? "") }, BACKGROUND_CONTEXT);
          return reply(true, { ok: true });
        } finally {
          ref.release?.();
        }
      }

      if (op === "instructions_set") {
        const ref = await holdAndGet(prompt.InstructionsKind, { workspace: args.workspace ?? PI_WORKSPACE, thing: args.thing });
        try {
          await ref.set({ text: String(args.text ?? "") }, BACKGROUND_CONTEXT);
          return reply(true, { ok: true });
        } finally {
          ref.release?.();
        }
      }

      if (op === "thing_set") {
        const cDef = KIND_CONTRACTS[args.kind];
        if (!cDef) throw new Error(`Unsupported set kind: ${args.kind}`);
        const ref = await holdAndGet(cDef, { workspace: args.workspace ?? PI_WORKSPACE, thing: args.thing });
        try {
          if (typeof ref.set !== "function") throw new Error(`${args.kind} has no set() method`);
          await ref.set(args.patch || {}, BACKGROUND_CONTEXT);
          return reply(true, { ok: true });
        } finally {
          ref.release?.();
        }
      }

      if (op === "chat_submit") {
        const ref = await holdAndGet(sessions.AgentConversation, {
          session: args.session,
          conversation: String(args.conversation || "1"),
        });
        try {
          const res = await ref.submit(
            {
              parts: [String(args.text || "")],
              whenBusy: args.whenBusy || "steer",
              to: args.to || "agent",
              requestId: args.requestId || crypto.randomUUID(),
            },
            BACKGROUND_CONTEXT,
          );
          return reply(true, res);
        } finally {
          ref.release?.();
        }
      }

      if (op === "chat_abort") {
        const ref = await holdAndGet(sessions.AgentConversation, {
          session: args.session,
          conversation: String(args.conversation || "1"),
        });
        try {
          await ref.abort({}, BACKGROUND_CONTEXT);
          return reply(true, { ok: true });
        } finally {
          ref.release?.();
        }
      }

      if (op === "chat_compact") {
        const ref = await holdAndGet(sessions.AgentConversation, {
          session: args.session,
          conversation: String(args.conversation || "1"),
        });
        try {
          const res = await ref.compact(
            args.instructions ? { instructions: args.instructions } : {},
            BACKGROUND_CONTEXT,
          );
          return reply(true, res);
        } finally {
          ref.release?.();
        }
      }

      if (op === "request_answer") {
        const ref = await holdAndGet(Request, { request: args.request });
        try {
          const res = await ref.answer({ answer: args.answer }, BACKGROUND_CONTEXT);
          return reply(true, res);
        } finally {
          ref.release?.();
        }
      }

      throw new Error(`Unknown op: ${op}`);
    } catch (err) {
      reply(false, err);
    }
  }

  const rl = readline.createInterface({ input: process.stdin, crlfDelay: Infinity });
  rl.on("line", (line) => {
    const trimmed = line.trim();
    if (!trimmed) return;
    try {
      const msg = JSON.parse(trimmed);
      handleCommand(msg);
    } catch (err) {
      emit({ event: "error", error: `Bad JSON command: ${err?.message || err}` });
    }
  });
  rl.on("close", async () => {
    for (const [, entry] of subs) {
      try { await entry.stop(); } catch {}
    }
    try { await client?.close(BACKGROUND_CONTEXT); } catch {}
    process.exit(0);
  });

  await connect();
}

main().catch((err) => {
  emit({ event: "status", connected: false, error: String(err?.message || err) });
  logErr(err?.stack || String(err));
  process.exit(1);
});
