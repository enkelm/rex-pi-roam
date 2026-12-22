#!/usr/bin/env node
// Launch an embedded terminal browser (Ladybird / terminal-browser / kb) inside Rex.
// - In `--widget --workspace <ws> --thing <id>` mode, runs a tiny ephemeral loopback
//   chromeless host serving ONLY the standalone `pi.html-widgets.widget` document
//   (ZERO Pi Roam sidebar/header/navigation), with live hot-reload when Pi writes a
//   new version and `pi.send` / error forwarding back to Pi Roam over Chord!
// - In normal `--url <url>` mode, automatically bootstraps Pi Roam owner sign-in into
//   Ladybird's profile when missing/expired so Pi Roam pages never land on "Signed out".

import { execFileSync, spawn } from "node:child_process";
import fs from "node:fs";
import http from "node:http";
import os from "node:os";
import path from "node:path";
import {
  connectChord,
  findRuntimeNodeModules,
  importFromRuntime,
  mintOwnerSignInUrl,
} from "./common.mjs";

function parseArgs(argv) {
  const out = {
    engine: "ladybird",
    bin: "/Applications/Ladybird.app/Contents/MacOS/Ladybird",
    profile: "rex",
    dpr: "1",
    url: "",
    widget: false,
    workspace: "",
    thing: "",
    skipAutoAuth: false,
  };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === "--engine" && argv[i + 1]) out.engine = argv[++i];
    else if (a === "--bin" && argv[i + 1]) out.bin = argv[++i];
    else if (a === "--profile" && argv[i + 1]) out.profile = argv[++i];
    else if (a === "--dpr" && argv[i + 1]) out.dpr = argv[++i];
    else if (a === "--url" && argv[i + 1]) out.url = argv[++i];
    else if (a === "--widget") out.widget = true;
    else if (a === "--workspace" && argv[i + 1]) out.workspace = argv[++i];
    else if (a === "--thing" && argv[i + 1]) out.thing = argv[++i];
    else if (a === "--no-auth") out.skipAutoAuth = true;
    else if (!a.startsWith("-") && !out.url) out.url = a;
  }
  return out;
}

function readStoredPiToken(profile, origin) {
  const dbPath = path.join(
    os.homedir(),
    "Library",
    "Application Support",
    "Ladybird",
    "Profiles",
    profile,
    "Ladybird.db",
  );
  if (!fs.existsSync(dbPath)) return "";
  try {
    const safeOrigin = origin.replace(/'/g, "''");
    const sql = `SELECT bottle_value FROM WebStorage WHERE storage_key='${safeOrigin}' AND bottle_key='pi.sign-in' LIMIT 1;`;
    const out = execFileSync("/usr/bin/sqlite3", ["-readonly", dbPath, sql], {
      encoding: "utf8",
      timeout: 2000,
      stdio: ["ignore", "pipe", "ignore"],
    });
    return (out || "").trim();
  } catch {
    return "";
  }
}

async function isTokenValid(origin, token) {
  if (!token) return false;
  try {
    const res = await fetch(`${origin}/_pi-roam/signed-in`, {
      headers: { Authorization: `Bearer ${token}` },
    });
    return res.status === 200;
  } catch {
    return false;
  }
}

async function ensureLadybirdSignedIn(opts) {
  if (opts.skipAutoAuth || opts.engine !== "ladybird" || !opts.url) return;
  let parsed;
  try {
    parsed = new URL(opts.url);
  } catch {
    return;
  }
  if (parsed.hostname !== "127.0.0.1" && parsed.hostname !== "localhost") return;
  if (parsed.pathname.startsWith("/_pi-roam/sign-in/")) return;

  const origin = parsed.origin;
  const existing = readStoredPiToken(opts.profile, origin);
  if (await isTokenValid(origin, existing)) return;

  process.stdout.write("Signing Ladybird into Pi Roam…\r\n");
  try {
    const signInUrl = await mintOwnerSignInUrl();
    const tmpShot = path.join(os.tmpdir(), `rex-piroam-lb-auth-${process.pid}.png`);
    try {
      execFileSync(
        opts.bin,
        [
          "--headless=screenshot",
          "--screenshot-delay",
          "2",
          "--screenshot-path",
          tmpShot,
          "--profile",
          opts.profile,
          signInUrl,
        ],
        { timeout: 15000, stdio: "ignore" },
      );
    } finally {
      try { fs.unlinkSync(tmpShot); } catch {}
    }
  } catch (err) {
    process.stderr.write(`Auto sign-in skipped: ${err?.message || err}\r\n`);
  }
}

const WIDGET_CSP = [
  "default-src 'none'",
  "script-src 'unsafe-inline' 'unsafe-eval' 'wasm-unsafe-eval' https:",
  "style-src 'unsafe-inline' https:",
  "img-src data: blob: https:",
  "font-src data: https:",
  "media-src data: blob: https:",
  "connect-src https:",
  "worker-src blob:",
  "frame-src 'none'",
  "object-src 'none'",
  "base-uri 'none'",
  "form-action 'none'",
  "frame-ancestors 'self'",
].join("; ");

function buildHostShellHtml(initialVersion) {
  return `<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Pi Widget</title>
<style>
  html, body { margin: 0; padding: 0; width: 100%; height: 100%; overflow: hidden; background: #0d0f12; }
  iframe { position: fixed; inset: 0; width: 100vw; height: 100vh; border: 0; margin: 0; padding: 0; display: block; }
</style>
</head>
<body>
<iframe id="w" src="/widget?v=${encodeURIComponent(String(initialVersion))}" sandbox="allow-scripts allow-modals"></iframe>
<script>
(() => {
  const channel = "pi.html-widgets";
  const frame = document.getElementById("w");
  let currentVersion = ${JSON.stringify(initialVersion)};

  window.addEventListener("message", async (event) => {
    if (event.source !== frame.contentWindow) return;
    const msg = event.data;
    if (!msg || msg.channel !== channel) return;
    if (msg.kind === "send" && typeof msg.id === "string" && typeof msg.json === "string") {
      try {
        const res = await fetch("/bridge", {
          method: "POST",
          headers: { "content-type": "application/json" },
          body: JSON.stringify({ kind: "send", version: currentVersion, json: msg.json }),
        });
        const data = await res.json().catch(() => ({ ok: res.ok }));
        frame.contentWindow?.postMessage(
          { channel, kind: "sent", id: msg.id, ok: Boolean(data.ok), error: data.error || "" },
          "*"
        );
      } catch (err) {
        frame.contentWindow?.postMessage(
          { channel, kind: "sent", id: msg.id, ok: false, error: String(err) },
          "*"
        );
      }
    } else if (msg.kind === "error" && typeof msg.text === "string") {
      fetch("/bridge", {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({
          kind: "error",
          version: currentVersion,
          source: msg.source || "console",
          text: msg.text,
        }),
      }).catch(() => {});
    }
  });

  try {
    const es = new EventSource("/events");
    es.addEventListener("version", (ev) => {
      const next = Number(ev.data);
      if (Number.isFinite(next) && next > 0 && next !== currentVersion) {
        currentVersion = next;
        frame.src = "/widget?v=" + encodeURIComponent(String(next));
      }
    });
  } catch {}
})();
</script>
</body>
</html>`;
}

async function startStandaloneWidgetHost(workspace, thing) {
  const nm = findRuntimeNodeModules();
  const { host, socket, port, token, v1 } = await connectChord(nm);
  const hw = await importFromRuntime(nm, "@earendil-works/pi-roam/dist/plugins/html-widgets/contract.js");
  const ctx = v1.BACKGROUND_CONTEXT;
  const baseUrl = `http://127.0.0.1:${port}`;
  const ref = await host.get(hw.WidgetKind.contract || hw.WidgetKind, { workspace, thing }, ctx);

  let currentVersion = 1;
  let currentHtml = "<!doctype html><html><body style='background:#111;color:#ccc;font-family:sans-serif;padding:16px'>Loading widget…</body></html>";
  const sseClients = new Set();

  async function refreshHtml(expectedVersion) {
    const fr = await ref.frame(expectedVersion ? { version: expectedVersion } : {}, ctx);
    if (!fr?.url) throw new Error("Widget frame() returned no URL");
    const fetchUrl = fr.url.startsWith("http://") || fr.url.startsWith("https://")
      ? fr.url
      : `${baseUrl}${fr.url.startsWith("/") ? "" : "/"}${fr.url}`;
    const resp = await fetch(fetchUrl, {
      headers: token ? { Authorization: `Bearer ${token}` } : {},
    });
    if (!resp.ok) throw new Error(`HTTP ${resp.status} fetching widget frame`);
    currentHtml = await resp.text();
    currentVersion = fr.version ?? expectedVersion ?? currentVersion;
    for (const res of sseClients) {
      try { res.write(`event: version\ndata: ${currentVersion}\n\n`); } catch {}
    }
  }

  await refreshHtml();

  let newestWatch = null;
  try {
    newestWatch = await ref.newest.watch(ctx);
    const wv = newestWatch.value;
    if (wv?.version && wv.version !== currentVersion) {
      await refreshHtml(wv.version).catch(() => {});
    }
    if (typeof newestWatch.start === "function") {
      newestWatch.start(async () => {
        const nextVer = newestWatch.value?.version;
        if (nextVer && nextVer !== currentVersion) {
          await refreshHtml(nextVer).catch(() => {});
        }
      });
    }
  } catch {}

  const server = http.createServer((req, res) => {
    const parsed = new URL(req.url || "/", "http://127.0.0.1");
    if (req.method === "GET" && parsed.pathname === "/") {
      res.writeHead(200, {
        "content-type": "text/html; charset=utf-8",
        "cache-control": "no-store",
      });
      res.end(buildHostShellHtml(currentVersion));
      return;
    }
    if (req.method === "GET" && parsed.pathname === "/widget") {
      res.writeHead(200, {
        "content-type": "text/html; charset=utf-8",
        "cache-control": "no-store",
        "content-security-policy": WIDGET_CSP,
        "x-frame-options": "SAMEORIGIN",
        "x-content-type-options": "nosniff",
      });
      res.end(currentHtml);
      return;
    }
    if (req.method === "GET" && parsed.pathname === "/events") {
      res.writeHead(200, {
        "content-type": "text/event-stream; charset=utf-8",
        "cache-control": "no-store",
        connection: "keep-alive",
      });
      res.write(`event: version\ndata: ${currentVersion}\n\n`);
      sseClients.add(res);
      req.on("close", () => sseClients.delete(res));
      return;
    }
    if (req.method === "POST" && parsed.pathname === "/bridge") {
      let body = "";
      req.on("data", (chunk) => {
        body += chunk;
        if (body.length > 131072) req.destroy();
      });
      req.on("end", async () => {
        try {
          const msg = JSON.parse(body || "{}");
          if (msg.kind === "send" && typeof ref.send === "function") {
            await ref.send({ version: Number(msg.version) || currentVersion, json: String(msg.json || "null") }, ctx);
            res.writeHead(200, { "content-type": "application/json" });
            res.end(JSON.stringify({ ok: true }));
            return;
          }
          if (msg.kind === "error" && typeof ref.report === "function") {
            const ek = msg.source === "blocked" || msg.source === "uncaught" ? msg.source : "console";
            await ref.report(
              {
                version: Number(msg.version) || currentVersion,
                errors: [{ kind: ek, text: String(msg.text || "").slice(0, 2000) }],
              },
              ctx,
            );
            res.writeHead(200, { "content-type": "application/json" });
            res.end(JSON.stringify({ ok: true }));
            return;
          }
          res.writeHead(200, { "content-type": "application/json" });
          res.end(JSON.stringify({ ok: true }));
        } catch (err) {
          res.writeHead(500, { "content-type": "application/json" });
          res.end(JSON.stringify({ ok: false, error: String(err?.message || err) }));
        }
      });
      return;
    }
    res.writeHead(404);
    res.end("Not found");
  });

  await new Promise((resolve, reject) => {
    server.once("error", reject);
    server.listen(0, "127.0.0.1", () => resolve());
  });

  const addr = server.address();
  const localUrl = `http://127.0.0.1:${addr.port}/`;

  const cleanup = async () => {
    for (const r of sseClients) { try { r.end(); } catch {} }
    sseClients.clear();
    try { await newestWatch?.stop?.(); } catch {}
    try { ref?.release?.(); } catch {}
    try { server.close(); } catch {}
    try { socket?.close?.(); } catch {}
  };

  return { localUrl, cleanup };
}

function buildBrowserCommand(opts, targetUrl) {
  if (opts.engine === "terminal-browser") {
    return { bin: opts.bin || "terminal-browser", args: [targetUrl] };
  }
  if (opts.engine === "kb") {
    return { bin: opts.bin || "kb", args: [targetUrl] };
  }
  return {
    bin: opts.bin || "/Applications/Ladybird.app/Contents/MacOS/Ladybird",
    args: [
      "--headless=terminal",
      "--profile",
      opts.profile || "rex",
      "--device-pixel-ratio",
      String(opts.dpr || "1"),
      targetUrl,
    ],
  };
}

async function main() {
  const opts = parseArgs(process.argv.slice(2));
  let targetUrl = opts.url;
  let cleanup = null;

  if (opts.widget && opts.workspace && opts.thing) {
    const hosted = await startStandaloneWidgetHost(opts.workspace, opts.thing);
    targetUrl = hosted.localUrl;
    cleanup = hosted.cleanup;
  } else {
    if (!targetUrl) {
      process.stderr.write("Usage: browser-open.mjs --url <url> | --widget --workspace <ws> --thing <id>\n");
      process.exit(2);
    }
    await ensureLadybirdSignedIn(opts);
  }

  const { bin, args } = buildBrowserCommand(opts, targetUrl);
  const child = spawn(bin, args, { stdio: "inherit" });

  let finishing = false;
  const finish = async (code) => {
    if (finishing) return;
    finishing = true;
    if (cleanup) await cleanup().catch(() => {});
    process.exit(code);
  };

  for (const sig of ["SIGINT", "SIGTERM", "SIGHUP"]) {
    process.on(sig, () => {
      try { child.kill(sig); } catch {}
    });
  }

  child.on("exit", (code, signal) => {
    finish(signal ? 128 : (code ?? 0));
  });
  child.on("error", (err) => {
    process.stderr.write(`Failed to launch ${bin}: ${err?.message || err}\n`);
    finish(1);
  });
}

main().catch((err) => {
  process.stderr.write(`browser-open failed: ${err?.message || err}\n`);
  process.exit(1);
});
