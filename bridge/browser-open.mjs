#!/usr/bin/env node
// Launch Ladybird in Rex terminal mode, automatically bootstrapping Pi Roam owner
// sign-in into the Ladybird profile if missing or expired so Pi Roam widgets/canvases
// never land on the "Signed out" screen.

import { execFileSync, spawn } from "node:child_process";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { mintOwnerSignInUrl } from "./common.mjs";

function parseArgs(argv) {
  const out = {
    bin: "/Applications/Ladybird.app/Contents/MacOS/Ladybird",
    profile: "rex",
    dpr: "1",
    url: "",
    skipAutoAuth: false,
  };
  for (let i = 0; i < argv.length; i++) {
    const a = argv[i];
    if (a === "--bin" && argv[i + 1]) out.bin = argv[++i];
    else if (a === "--profile" && argv[i + 1]) out.profile = argv[++i];
    else if (a === "--dpr" && argv[i + 1]) out.dpr = argv[++i];
    else if (a === "--url" && argv[i + 1]) out.url = argv[++i];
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
  if (opts.skipAutoAuth || !opts.url) return;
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

async function main() {
  const opts = parseArgs(process.argv.slice(2));
  if (!opts.url) {
    process.stderr.write("Usage: browser-open.mjs --url <url> [--bin <path>] [--profile rex] [--dpr 1]\n");
    process.exit(2);
  }

  await ensureLadybirdSignedIn(opts);

  const child = spawn(
    opts.bin,
    [
      "--headless=terminal",
      "--profile",
      opts.profile,
      "--device-pixel-ratio",
      String(opts.dpr || "1"),
      opts.url,
    ],
    { stdio: "inherit" },
  );

  for (const sig of ["SIGINT", "SIGTERM", "SIGHUP"]) {
    process.on(sig, () => {
      try { child.kill(sig); } catch {}
    });
  }

  child.on("exit", (code, signal) => {
    if (signal) process.exit(128);
    process.exit(code ?? 0);
  });
  child.on("error", (err) => {
    process.stderr.write(`Failed to launch Ladybird: ${err?.message || err}\n`);
    process.exit(1);
  });
}

main();
