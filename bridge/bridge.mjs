#!/usr/bin/env node
// Pi Roam <-> Rex 1:1 Custom Lua Block NDJSON Bridge
// Powers the full Pi Roam interface inside Rex over live Chord WebSocket RPCs.

import crypto from "node:crypto";
import readline from "node:readline";
import {
  HOME,
  PI_INSTANCE,
  findRuntimeNodeModules,
  importFromRuntime,
  connectChord,
  mintOwnerSignInUrl,
  loadTerminalsContract,
  loadSessionDebugContract,
} from "./common.mjs";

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

function safeClone(val) {
  try {
    return JSON.parse(JSON.stringify(val));
  } catch {
    return null;
  }
}

const REX_WIDGET_FENCE_RE = /```rex-widget[^\n]*\r?\n([\s\S]*?)\r?\n```/;

function extractRexWidget(markdown) {
  if (typeof markdown !== "string" || !markdown.includes("```rex-widget")) {
    return null;
  }
  const m = REX_WIDGET_FENCE_RE.exec(markdown);
  if (!m) return null;
  try {
    const spec = JSON.parse(m[1]);
    if (!spec || typeof spec !== "object" || Array.isArray(spec)) return null;
    if (spec.version !== 1 && !Array.isArray(spec.items)) return null;
    return {
      spec,
      fullMatch: m[0],
      start: m.index,
      end: m.index + m[0].length,
    };
  } catch {
    return null;
  }
}

function spliceRexWidgetValues(markdown, newValues) {
  const parsed = extractRexWidget(markdown);
  if (!parsed) {
    throw new Error("Document does not contain a valid ```rex-widget block");
  }
  const prevValues = parsed.spec.values && typeof parsed.spec.values === "object" && !Array.isArray(parsed.spec.values)
    ? parsed.spec.values
    : {};
  const incoming = newValues && typeof newValues === "object" && !Array.isArray(newValues)
    ? newValues
    : {};
  const mergedValues = { ...prevValues, ...incoming };
  const nextSpec = { ...parsed.spec, values: mergedValues };
  const replacement = "```rex-widget\n" + JSON.stringify(nextSpec, null, 2) + "\n```";
  const nextMarkdown = markdown.slice(0, parsed.start) + replacement + markdown.slice(parsed.end);
  return {
    markdown: nextMarkdown,
    spec: nextSpec,
    values: mergedValues,
  };
}

const REX_WIDGET_GUIDE_NAME = "Rex Native Widgets & Browser Guide";
const REX_WIDGET_GUIDE_TEXT = [
  "# Rex Native TUI Widgets & Browser Guide",
  "",
  "## 1. Interactive Controls -> `rex-widget` Doc",
  "For sliders, toggles, selects, buttons, inputs, gauges, sparklines, tables, tuners, or forms, create/update a `pi.markdown-documents.document` with a ```rex-widget v1 JSON block:",
  "",
  "```rex-widget",
  "{",
  '  "version":1,"title":"Controls","subtitle":"Adjust & Apply","notify_on_change":false,',
  '  "defaults":{"temp":0.7,"wire":false,"mode":"PBR","name":"A"},',
  '  "values":{"temp":0.7,"wire":false,"mode":"PBR","name":"A"},',
  '  "items":[',
  '    {"type":"section","label":"Params"},',
  '    {"type":"slider","id":"temp","label":"Temp","min":0,"max":2,"step":0.05,"unit":"K"},',
  '    {"type":"toggle","id":"wire","label":"Wireframe"},',
  '    {"type":"select","id":"mode","label":"Mode","options":["Phong","PBR","Flat"]},',
  '    {"type":"input","id":"name","label":"Label"},',
  '    {"type":"gauge","label":"Done","value":0.78,"text":"78%","tone":"ok"},',
  '    {"type":"sparkline","label":"Frame","values":[12,15,11,9],"unit":"ms"},',
  '    {"type":"table","headers":["Pass","Time"],"rows":[["Shadow","2.1ms"]]},',
  '    {"type":"markdown","text":"Note..."},',
  '    {"type":"buttons","items":[',
  '      {"id":"apply","label":"Apply","style":"primary","notify":true},',
  '      {"id":"reset","label":"Reset","action":"reset"}',
  "    ]}",
  "  ]",
  "}",
  "```",
  "",
  "## 2. Two-Way Loop",
  "Edits update `values` live (surrounding markdown kept). A `notify:true` button sends `[Rex Widget \"<title>\" · action=\"<id>\"]` + JSON `values` to Chat; update gauges/sparklines/tables/notes in the doc.",
  "",
  "## 3. 3D/WebGL/SVG/Canvas (`pi.html-widgets.widget`)",
  "Use HTML widgets only for 2D/3D graphics. Render **on demand** (on events, never idle 60fps `requestAnimationFrame`) for low-CPU rendering in Rex's Ladybird browser; pair a `rex-widget` panel with an on-demand HTML viewport.",
].join("\n");

const DEMO_REX_WIDGET_SPEC = {
  version: 1,
  title: "Shader & Render Controls",
  subtitle: "Adjust controls and press Apply to notify Pi",
  notify_on_change: false,
  defaults: {
    temperature: 0.7,
    exposure: 1.0,
    wireframe: false,
    shading: "PBR",
    label: "Scene A",
  },
  values: {
    temperature: 0.7,
    exposure: 1.0,
    wireframe: false,
    shading: "PBR",
    label: "Scene A",
  },
  items: [
    { type: "section", label: "Lighting & Material" },
    { type: "slider", id: "temperature", label: "Temperature", min: 0, max: 2, step: 0.05, unit: "K" },
    { type: "slider", id: "exposure", label: "Exposure", min: -2, max: 4, step: 0.1, unit: "EV" },
    { type: "toggle", id: "wireframe", label: "Wireframe Overlay" },
    { type: "select", id: "shading", label: "Shading", options: ["Phong", "PBR", "Flat"] },
    { type: "input", id: "label", label: "Scene Label" },
    { type: "section", label: "Live Telemetry" },
    { type: "gauge", label: "Convergence", value: 0.78, text: "78%", tone: "ok" },
    { type: "sparkline", label: "Frame ms", values: [12, 15, 11, 9, 14, 10, 8, 9, 7], unit: "ms" },
    {
      type: "table",
      headers: ["Pass", "Time", "Tris"],
      rows: [
        ["Shadow", "2.1ms", "42k"],
        ["Main", "6.4ms", "128k"],
        ["Post", "1.2ms", "4k"],
      ],
    },
    { type: "markdown", text: "Tip: Use h/l or click slider tracks, Space to toggle, and S or Apply to send values to Pi." },
    {
      type: "buttons",
      items: [
        { id: "apply", label: "Apply & Notify Pi", style: "primary", notify: true },
        { id: "reset", label: "Reset Defaults", action: "reset" },
      ],
    },
  ],
};

const DEMO_REX_WIDGET_MARKDOWN = [
  "# Rex Controls Demo",
  "",
  "This Markdown Document contains an interactive `rex-widget` block. Surrounding Markdown is preserved verbatim whenever controls update.",
  "",
  "```rex-widget",
  JSON.stringify(DEMO_REX_WIDGET_SPEC, null, 2),
  "```",
  "",
  "_Open with `W` from Thing View or click the `⊞` chip in Chat._",
].join("\n");

async function startWatch(watchable, ctx, onUpdate) {
  if (!watchable || typeof watchable.watch !== "function") {
    return { stop: async () => {}, getValue: () => undefined };
  }
  const w = await watchable.watch(ctx);
  let stopped = false;
  const fire = async (val) => {
    if (stopped) return;
    try {
      await onUpdate(val !== undefined ? val : w.value);
    } catch (err) {
      logErr(`watch listener error: ${err?.message || err}`);
    }
  };
  await fire(w.value);
  if (typeof w.start === "function") {
    w.start(async (call) => {
      if (stopped) return;
      if (call && call.kind === "failed") {
        logErr(`watch transient failure: ${call.error?.message || call.error}`);
        return;
      }
      await fire(call && "value" in call ? call.value : w.value);
    });
    if (w.closed && typeof w.closed.then === "function") {
      w.closed
        .then((end) => {
          if (!stopped && end && (end.kind === "failed" || end.kind === "listener_error")) {
            logErr(`watch closed (${end.kind}): ${end.error?.message || end.error}`);
          }
        })
        .catch(() => {});
    }
  } else if (typeof w.subscribe === "function") {
    w.subscribe(() => { fire(w.value); });
  } else if (typeof w[Symbol.asyncIterator] === "function") {
    (async () => {
      try {
        for await (const _ of w) {
          if (stopped) break;
          await fire(w.value);
        }
      } catch {
        // stopped or closed
      }
    })();
  }
  return {
    getValue: () => w.value,
    stop: async () => {
      stopped = true;
      try { await w.stop?.(); } catch {}
    },
  };
}

// Parse pi-durable EntryRecord into clean structured items for the Rex Chat UI.
function parseEntryRecord(rec) {
  if (!rec || typeof rec !== "object") return null;
  const kind = rec.kind || "entry";
  const id = rec.id;
  const model = Array.isArray(rec.model) ? rec.model : [];
  const data = rec.data || {};

  if (kind === "pi.harness.input" || kind === "pi.user") {
    const msg = model[0];
    let text = "";
    if (msg && Array.isArray(msg.content)) {
      if (kind === "pi.harness.input") {
        // Positional slicing: skip senderBlock (+ optional chat digest) and trailing mention expansions
        const startIdx = data.chat ? 2 : 1;
        const mentions = Array.isArray(data.mentions) ? data.mentions : [];
        let mentionBlocks = 0;
        for (const m of mentions) mentionBlocks += Number(m?.blocks || 0);
        const endIdx = Math.max(startIdx, msg.content.length - mentionBlocks);
        const slice = msg.content.slice(startIdx, endIdx);
        text = slice
          .map((p) => (typeof p === "string" ? p : p?.text || (p?.type === "image" ? "[image]" : "")))
          .filter(Boolean)
          .join("\n")
          .trim();
      } else {
        text = msg.content
          .map((p) => (typeof p === "string" ? p : p?.text || (p?.type === "image" ? "[image]" : "")))
          .filter(Boolean)
          .join("\n")
          .trim();
      }
    } else if (msg && typeof msg.content === "string") {
      text = msg.content;
    }
    const author = data.author || { kind: "person" };
    const mentionTargets = (Array.isArray(data.mentions) ? data.mentions : [])
      .map((m) => {
        const lbl = m?.label;
        const p = m?.subject?.path || null;
        if (!lbl) return null;
        return p ? { label: String(lbl), path: String(p), type: m?.type || "" } : null;
      })
      .filter(Boolean);
    return {
      id,
      kind,
      role: author.kind === "agent" ? "subagent" : "user",
      authorName: author.name || "",
      text,
      mentions: (data.mentions || []).map((m) => m.label).filter(Boolean),
      mentionTargets,
      timestamp: msg?.timestamp || null,
    };
  }

  if (kind === "pi.sessions.chat") {
    return {
      id,
      kind,
      role: "chat",
      authorName: data.author?.name || "Chat",
      text: String(data.said || ""),
      timestamp: data.sentAt || null,
    };
  }

  if (kind === "pi.assistant") {
    const msg = model[0] || {};
    const blocks = Array.isArray(msg.content) ? msg.content : [];
    const texts = [];
    const thoughts = [];
    const toolCalls = [];
    for (const b of blocks) {
      if (!b || typeof b !== "object") continue;
      if (b.type === "text" && b.text) texts.push(b.text);
      else if (b.type === "thinking" && b.thinking) thoughts.push(b.thinking);
      else if (b.type === "toolCall") {
        toolCalls.push({
          id: b.id,
          name: b.name,
          arguments: safeClone(b.arguments),
        });
      }
    }
    return {
      id,
      kind,
      role: "assistant",
      text: texts.join("\n").trim(),
      thinking: thoughts.join("\n").trim(),
      toolCalls,
      model: msg.responseModel || msg.model || "",
      stopReason: msg.stopReason || "stop",
      errorMessage: msg.errorMessage || "",
      durationMs: msg.durationMs || 0,
      timestamp: msg.timestamp || null,
      usage: safeClone(msg.usage) || null,
    };
  }

  if (kind === "pi.tool-result" || kind === "pi.toolResult") {
    const msg = model[0] || {};
    const rawContent = Array.isArray(msg.content) ? msg.content : [];
    const diagnostics = Array.isArray(data.diagnostics) ? data.diagnostics : [];
    const ownContent = diagnostics.length > 0 ? rawContent.slice(0, -1) : rawContent;
    let outText = ownContent
      .map((p) => (typeof p === "string" ? p : p?.text || (p?.type === "image" ? "[image]" : "")))
      .filter(Boolean)
      .join("\n")
      .trim();

    const lastDiagCode = diagnostics.length > 0 ? diagnostics[diagnostics.length - 1]?.code : undefined;
    let status;
    if (lastDiagCode === "interrupted") status = "interrupted";
    else if (lastDiagCode === "aborted" || lastDiagCode === "abandoned") status = "cancelled";
    else status = msg.isError === true ? "error" : "done";

    const toolName = msg.toolName || "tool";
    let nestedCalls = [];
    if (toolName === "codemode") {
      outText = outText.replace(/^Script (?:completed|failed)\nWall time [\d.]+ seconds\nOutput:(?:\n\n?|$)/, "").trim();
      if (Array.isArray(msg.details?.calls)) {
        nestedCalls = msg.details.calls.map((c) => ({
          id: c?.id ?? null,
          name: c?.name || "call",
          args: typeof c?.args === "string" ? c.args : (c?.args !== undefined ? JSON.stringify(c.args) : ""),
          status: c?.status === "ok" ? "done" : (c?.status || "done"),
          durationMs: Number(c?.durationMs || 0),
          error: c?.error ? String(c.error) : "",
          subject: safeClone(c?.subject) ?? null,
        }));
      }
    }

    return {
      id,
      kind,
      role: "tool",
      toolCallId: msg.toolCallId || "",
      toolName,
      isError: status === "error" || msg.isError === true,
      status,
      durationMs: msg.durationMs || 0,
      text: outText.slice(0, 12000),
      diagnostics: safeClone(diagnostics) || [],
      nestedCalls,
      timestamp: msg.timestamp || null,
    };
  }

  if (kind === "pi.compaction" || kind === "pi.reset") {
    const msg = model[0];
    let summaryText = "";
    if (msg && Array.isArray(msg.content)) {
      summaryText = msg.content
        .map((p) => (typeof p === "string" ? p : p?.text || ""))
        .filter(Boolean)
        .join("\n")
        .trim();
    } else if (msg && typeof msg.content === "string") {
      summaryText = msg.content.trim();
    }
    if (!summaryText && typeof data.summary === "string") summaryText = data.summary.trim();
    if (!summaryText && typeof data.reason === "string") summaryText = data.reason.trim();
    // Strip Pi Roam's internal compaction wrapper tags if present
    summaryText = summaryText
      .replace(/^The conversation history before this point was compacted into the following summary:\s*<summary>\s*/i, "")
      .replace(/\s*<\/summary>\s*$/i, "")
      .trim();
    return {
      id,
      kind,
      role: "marker",
      label: kind === "pi.compaction" ? "Context compacted" : "Context handed off",
      reason: data.reason || "",
      text: summaryText.slice(0, 24000),
      head: rec.head || null,
    };
  }

  if (kind === "pi.vcs.comments") {
    const count = data.drawn?.comments?.length || 0;
    return {
      id,
      kind,
      role: "user",
      authorName: data.author?.name || "Review",
      text: `[Sent ${count} review comment${count === 1 ? "" : "s"}]`,
      timestamp: null,
    };
  }

  return null;
}

// Compute exact Pi Roam composer footer figures: contextUsed, contextWindow, cacheHitPct, totalCost
function computeFigures(view, activeModelChoice, providerModelsList) {
  const docs = view?.docs || {};
  const usageDoc = docs["pi.usage"] || {};
  const rawEntries = Array.isArray(view?.entries) ? view.entries : [];

  let totalCost = 0;
  let totalInput = 0;
  let totalOutput = 0;
  let totalCacheRead = 0;
  let totalCacheWrite = 0;

  const addUsage = (u) => {
    if (!u || typeof u !== "object") return;
    totalInput += Number(u.input || 0);
    totalOutput += Number(u.output || 0);
    totalCacheRead += Number(u.cacheRead || 0);
    totalCacheWrite += Number(u.cacheWrite || 0);
    totalCost += Number(u.cost?.total || 0);
  };

  for (const u of Object.values(usageDoc.models || {})) addUsage(u);
  for (const u of Object.values(usageDoc.tools || {})) addUsage(u);

  let contextUsed = 0;
  let cacheHitPct = null;

  for (let i = rawEntries.length - 1; i >= 0; i--) {
    const rec = rawEntries[i];
    if (rec?.kind === "pi.assistant" && Array.isArray(rec.model) && rec.model[0]) {
      const m = rec.model[0];
      const u = m.usage;
      if (u && cacheHitPct === null) {
        const prompt = Number(u.input || 0) + Number(u.cacheRead || 0) + Number(u.cacheWrite || 0);
        if (prompt > 0) {
          cacheHitPct = Math.round((Number(u.cacheRead || 0) / prompt) * 100);
        }
      }
      if (contextUsed === 0 && u && !["aborted", "error", "deferred"].includes(m.stopReason)) {
        const tot =
          Number(u.totalTokens || 0) ||
          Number(u.input || 0) + Number(u.output || 0) + Number(u.cacheRead || 0) + Number(u.cacheWrite || 0);
        if (tot > 0) contextUsed = tot;
      }
      if (cacheHitPct !== null && contextUsed > 0) break;
    }
    if (rec?.head !== undefined && contextUsed === 0) break;
  }

  let contextWindow = 0;
  if (activeModelChoice && Array.isArray(providerModelsList)) {
    for (const p of providerModelsList) {
      if (p.provider === activeModelChoice.provider) {
        const found = (p.models || []).find((m) => m.model === activeModelChoice.model);
        if (found && found.contextWindow) {
          contextWindow = found.contextWindow;
          break;
        }
      }
    }
  }

  return {
    contextUsed,
    contextWindow,
    cacheHitPct,
    totalCost,
    totalInput,
    totalOutput,
    totalCacheRead,
    totalCacheWrite,
  };
}

function summarizeLive(view, parsedEntries) {
  const live = view?.docs?.["pi.live"] || {};
  const inbox = view?.docs?.["pi.inbox"] || {};
  const busy = Boolean(live.run);
  let streamingText = "";
  let streamingThinking = "";
  const streamingCalls = [];
  const genMsg = live.generation?.message;
  const streamingTimestamp = genMsg?.timestamp || null;
  if (genMsg && Array.isArray(genMsg.content)) {
    for (const b of genMsg.content) {
      if (b?.type === "text" && b.text) streamingText += b.text;
      else if (b?.type === "thinking" && b.thinking) streamingThinking += b.thinking;
      else if (b?.type === "toolCall") streamingCalls.push({ id: b.id, name: b.name });
    }
  }

  // Deduplicate live.streamingText against the latest committed pi.assistant entry
  if (streamingTimestamp && Array.isArray(parsedEntries) && parsedEntries.length > 0) {
    for (let i = parsedEntries.length - 1; i >= 0; i--) {
      const e = parsedEntries[i];
      if (e && e.role === "assistant") {
        if (e.timestamp && e.timestamp === streamingTimestamp) {
          streamingText = "";
          streamingThinking = "";
          streamingCalls.length = 0;
        }
        break;
      }
    }
  }

  const activeTools = (live.tools || []).map((t) => ({
    callId: t.callId,
    name: t.name,
    arguments: safeClone(t.arguments),
    status: t.status,
    output: typeof t.output === "string" ? t.output.slice(-2000) : "",
  }));
  const nestedTools = (Array.isArray(live.nestedTools) ? live.nestedTools : []).map((nt) => {
    const cid = nt?.callId || "";
    const parentCallId = nt?.parentCallId || (cid.includes("/") ? cid.split("/")[0] : "");
    const resolvedStatus =
      nt?.summary !== undefined
        ? (nt.summary?.isError ? "error" : "done")
        : (nt?.status === "sleeping" || nt?.status === "waiting" ? "parked" : (nt?.status || "running"));
    return {
      callId: cid,
      parentCallId,
      name: nt?.name || "tool",
      arguments: safeClone(nt?.arguments),
      status: resolvedStatus,
      output: typeof nt?.output === "string" ? nt.output.slice(-2000) : "",
      summary: safeClone(nt?.summary) || null,
    };
  });
  const queued = (inbox.items || [])
    .filter((it) => it && (it.mode === "steer" || it.mode === "followUp"))
    .map((it) => ({
      id: it.id,
      mode: it.mode,
      text:
        typeof it.content === "string"
          ? it.content
          : Array.isArray(it.content)
            ? it.content.map((p) => p?.text || "").join(" ").trim()
            : "",
    }));

  return {
    busy,
    turns: live.run?.turns || 0,
    startedAt: live.run?.startedAt || null,
    compacting: Array.isArray(live.compactions) && live.compactions.length > 0,
    runFailure: safeClone(live.runFailure) || null,
    compactionFailure: safeClone(live.compactionFailure) || null,
    streamingText,
    streamingThinking,
    streamingCalls,
    streamingTimestamp,
    activeTools,
    nestedTools,
    queued,
  };
}

async function main() {
  const nm = findRuntimeNodeModules();

  const v1 = await importFromRuntime(nm, "@earendil-works/pi-roam/dist/src/api/v1/index.js");
  const sessions = await importFromRuntime(nm, "@earendil-works/pi-roam/dist/plugins/sessions/contract.js");
  const md = await importFromRuntime(nm, "@earendil-works/pi-roam/dist/plugins/markdown-documents/contract.js");
  const prompt = await importFromRuntime(nm, "@earendil-works/pi-roam/dist/plugins/prompt/contract.js");
  const tools = await importFromRuntime(nm, "@earendil-works/pi-roam/dist/plugins/tools/contract.js");
  const vcs = await importFromRuntime(nm, "@earendil-works/pi-roam/dist/plugins/vcs/contract.js");
  const terminalsMod = await importFromRuntime(nm, "@earendil-works/pi-roam/dist/plugins/terminals/contract.js");
  const TerminalsContract = await loadTerminalsContract(nm).catch(() => null);
  const SessionDebugContract = await loadSessionDebugContract(nm).catch(() => null);
  const control = await importFromRuntime(nm, "@earendil-works/pi-roam/dist/plugins/control/contract.js");
  const providers = await importFromRuntime(nm, "@earendil-works/pi-roam/dist/plugins/providers/contract.js");
  const providersOwn = await importFromRuntime(nm, "@earendil-works/pi-roam/dist/plugins/providers/own.js").catch(() => ({}));
  const environments = await importFromRuntime(nm, "@earendil-works/pi-roam/dist/plugins/environments/contract.js");
  const filesMod = await importFromRuntime(nm, "@earendil-works/pi-roam/dist/plugins/files/contract.js").catch(() => ({}));
  const searchMod = await importFromRuntime(nm, "@earendil-works/pi-roam/dist/plugins/search/contract.js").catch(() => ({}));
  const sessionsOwn = await importFromRuntime(nm, "@earendil-works/pi-roam/dist/plugins/sessions/own.js").catch(() => ({}));
  const htmlWidgetsMod = await importFromRuntime(nm, "@earendil-works/pi-roam/dist/plugins/html-widgets/contract.js").catch(() => ({}));
  const canvasMod = await importFromRuntime(nm, "@earendil-works/pi-roam/dist/plugins/canvas/contract.js").catch(() => ({}));

  const {
    Workspace,
    ThingsList,
    ThingKindsView,
    RequestInbox,
    Request,
    Me,
    ArchivedList,
    SelectionList,
    MyMarks,
    SessionElevations,
    ShareList,
    PI_WORKSPACE,
    BACKGROUND_CONTEXT: ctx,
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
    "pi.terminals.tools": terminalsMod.TerminalToolsKind,
    "pi.control.tools": control.PluginToolsKind,
  };
  if (htmlWidgetsMod.WidgetKind) {
    KIND_CONTRACTS["pi.html-widgets.widget"] = htmlWidgetsMod.WidgetKind;
  }
  if (canvasMod.BoardKind) {
    KIND_CONTRACTS["pi.canvas.board"] = canvasMod.BoardKind;
  }

  let client = null;
  let port = 8799;
  let authToken = null;
  let meInfo = null;
  let kindsSnapshot = null;
  let inboxSnapshot = [];
  let connected = false;
  let reconnectTimer = null;

  function baseUrlOf() {
    return `http://127.0.0.1:${port}`;
  }

  function stripWidgetBridgeScript(framedHtml) {
    if (typeof framedHtml !== "string") return "";
    // Remove the single bridge <script> injected by Pi Roam's framedPage() helper.
    return framedHtml.replace(
      /<script>\(\(\) => \{\s*const channel = ["'][^"']*html-widgets[^"']*["'];[\s\S]*?post\(\{ kind: "ready" \}\);\s*\}\)\(\);<\/script>/,
      "",
    );
  }

  const subs = new Map(); // subId -> { type, args, stop, push, extra }

  function contractOf(c) {
    return c?.contract || c;
  }

  async function holdAndGet(c, params) {
    return client.get(contractOf(c), params, ctx);
  }

  // Inspect a pi.markdown-documents.document Thing for a valid ```rex-widget block.
  async function inspectDocRexWidget(workspace, thingId) {
    let ref = null;
    try {
      ref = await holdAndGet(md.DocumentKind, { workspace: workspace ?? PI_WORKSPACE, thing: thingId });
      const res = await ref.readText({}, ctx);
      const parsed = extractRexWidget(res?.markdown ?? "");
      if (parsed) {
        return { isRexWidget: true, widgetTitle: parsed.spec.title || null };
      }
      return { isRexWidget: false, widgetTitle: null };
    } catch {
      return { isRexWidget: false, widgetTitle: null };
    } finally {
      try { ref?.release?.(); } catch {}
    }
  }

  function applyRexWidgetMeta(rows, metaMap) {
    if (!Array.isArray(rows) || !metaMap || metaMap.size === 0) return rows;
    return rows.map((r) => {
      if (r && r.kind === "pi.markdown-documents.document" && r.thing) {
        const m = metaMap.get(r.thing);
        if (m && m.isRexWidget) {
          return { ...r, isRexWidget: true, widgetTitle: m.widgetTitle || r.name };
        }
      }
      return r;
    });
  }

  function makeRexWidgetScanner(getWorkspaceId, onMetaUpdated) {
    const metaMap = new Map(); // thingId -> { isRexWidget, widgetTitle, key }
    let scanSeq = 0;

    const scanRows = (rows, ownOnly = false) => {
      const seq = ++scanSeq;
      const wsId = getWorkspaceId();
      const candidates = [];
      for (const r of rows || []) {
        if (!r || r.hidden || r.kind !== "pi.markdown-documents.document" || !r.thing) continue;
        if (ownOnly && r.from && wsId && r.from !== wsId) continue;
        candidates.push(r);
        if (candidates.length >= 12) break;
      }

      const activeIds = new Set(candidates.map((r) => r.thing));
      for (const k of metaMap.keys()) {
        if (!activeIds.has(k)) metaMap.delete(k);
      }
      if (candidates.length === 0) return;

      (async () => {
        let changed = false;
        for (const r of candidates) {
          if (seq !== scanSeq) return;
          const docWs = r.from || wsId || PI_WORKSPACE;
          const cacheKey = `${r.updatedAt ?? r.version ?? r.name ?? ""}`;
          const prev = metaMap.get(r.thing);
          // Refresh if never scanned or metadata key changed; also allow periodic re-check on list update
          const info = await inspectDocRexWidget(docWs, r.thing);
          if (seq !== scanSeq) return;
          const next = { isRexWidget: info.isRexWidget, widgetTitle: info.widgetTitle, key: cacheKey };
          if (!prev || prev.isRexWidget !== next.isRexWidget || prev.widgetTitle !== next.widgetTitle) {
            changed = true;
          }
          metaMap.set(r.thing, next);
        }
        if (changed && seq === scanSeq) onMetaUpdated();
      })().catch(() => {});
    };

    const setDirect = (thingId, spec) => {
      if (!thingId) return;
      const prev = metaMap.get(thingId);
      const next = spec
        ? { isRexWidget: true, widgetTitle: spec.title || null, key: "" }
        : { isRexWidget: false, widgetTitle: null, key: "" };
      metaMap.set(thingId, next);
      if (!prev || prev.isRexWidget !== next.isRexWidget || prev.widgetTitle !== next.widgetTitle) {
        onMetaUpdated();
      }
    };

    return { metaMap, scanRows, setDirect };
  }

  // Helper: fetch all available models for a workspace via SessionModels + ModelProviderModels
  async function loadProviderModels(workspace, agents = "own") {
    if (!providers.SessionModels || !providersOwn.ModelProviderModels) return [];
    const smRef = await holdAndGet(providers.SessionModels, { workspace, agents });
    try {
      const listedW = await smRef.listed.watch(ctx);
      const listed = listedW.value?.rows || listedW.value || [];
      await listedW.stop?.();

      const out = [];
      for (const row of listed) {
        try {
          const pmRef = await holdAndGet(providersOwn.ModelProviderModels, { provider: row.provider });
          const mw = await pmRef.models.watch(ctx);
          const models = safeClone(mw.value?.rows || mw.value || []) || [];
          const providerName = pmRef.providerName?.value || row.name || row.provider;
          await mw.stop?.();
          pmRef.release?.();
          out.push({
            provider: row.provider,
            name: row.name || providerName,
            providerName,
            models,
          });
        } catch (err) {
          logErr(`ModelProviderModels(${row.provider}): ${err?.message || err}`);
        }
      }
      return out;
    } finally {
      smRef.release?.();
    }
  }

  async function resolveConcreteWorkspace(workspace) {
    if (workspace && workspace !== PI_WORKSPACE) return workspace;
    const wsRef = await holdAndGet(Workspace, { workspace: PI_WORKSPACE });
    try {
      const w = await wsRef.info.watch(ctx);
      const id = w.value?.workspace || PI_WORKSPACE;
      await w.stop?.();
      return id;
    } finally {
      wsRef.release?.();
    }
  }

  async function loadMachines(workspace) {
    if (!environments.Machines) return [];
    const concrete = await resolveConcreteWorkspace(workspace);
    const ref = await holdAndGet(environments.Machines, { workspace: concrete });
    try {
      const w = await ref.machines.watch(ctx);
      const rows = safeClone(w.value?.rows || w.value || []) || [];
      await w.stop?.();
      return rows;
    } finally {
      ref.release?.();
    }
  }

  async function loadRecentFolders(machinesList) {
    if (!sessionsOwn.RecentFolders || !Array.isArray(machinesList) || machinesList.length === 0) {
      return [];
    }
    const out = [];
    const seen = new Set();
    for (const m of machinesList) {
      const mid = m?.machine;
      if (!mid) continue;
      let ref = null;
      try {
        ref = await holdAndGet(sessionsOwn.RecentFolders, { machine: mid });
        if (ref?.folders) {
          const w = await ref.folders.watch(ctx);
          const rows = safeClone(w.value?.rows || w.value || []) || [];
          await w.stop?.();
          for (const folder of rows) {
            const fStr = typeof folder === "string" ? folder : folder?.folder;
            if (!fStr) continue;
            const key = `${mid}:${fStr}`;
            if (seen.has(key)) continue;
            seen.add(key);
            out.push({
              machine: mid,
              machineName: m.name || mid,
              folder: fStr,
            });
          }
        }
      } catch (err) {
        logErr(`RecentFolders(${mid}): ${err?.message || err}`);
      } finally {
        try { ref?.release?.(); } catch {}
      }
    }
    return out;
  }

  async function connect() {
    if (reconnectTimer) {
      clearTimeout(reconnectTimer);
      reconnectTimer = null;
    }
    try {
      const res = await connectChord(nm, {
        onError: (err) => logErr(`chord host error: ${err?.message || JSON.stringify(err)}`),
        onClose: () => {
          if (client === res.host) {
            connected = false;
            emit({ event: "status", connected: false, port, baseUrl: baseUrlOf(), instance: PI_INSTANCE, error: "Disconnected; reconnecting…" });
            scheduleReconnect();
          }
        },
      });
      client = res.host;
      port = res.port;
      authToken = res.token;
      connected = true;

      // Global Me
      const meRef = await holdAndGet(Me, {});
      meInfo = safeClone(meRef.me?.value ?? meRef.person?.value ?? meRef.info?.value ?? null);
      if (!meInfo) {
        const obj = {};
        for (const k of Object.keys(meRef)) {
          if (meRef[k] && typeof meRef[k] === "object" && "value" in meRef[k]) obj[k] = meRef[k].value;
        }
        meInfo = safeClone(obj);
      }

      // Global ThingKindsView
      const kindsRef = await holdAndGet(ThingKindsView, {});
      await startWatch(kindsRef.kinds, ctx, (val) => {
        kindsSnapshot = safeClone(val);
        for (const entry of subs.values()) {
          if (entry.type === "rail" && entry.push) entry.push();
        }
      });

      // Global RequestInbox
      const inboxRef = await holdAndGet(RequestInbox, {});
      const inboxW = inboxRef.requests || inboxRef.list || inboxRef.inbox || inboxRef.open;
      if (inboxW) {
        await startWatch(inboxW, ctx, (val) => {
          const rows = Array.isArray(val) ? val : val?.rows || val?.items || [];
          inboxSnapshot = safeClone(rows) || [];
          emit({ event: "inbox", requests: inboxSnapshot });
          for (const entry of subs.values()) {
            if (entry.type === "rail" && entry.push) entry.push();
          }
        });
      }

      emit({ event: "status", connected: true, port, baseUrl: baseUrlOf(), instance: PI_INSTANCE, me: meInfo });

      for (const [subId, entry] of [...subs.entries()]) {
        try { await entry.stop(); } catch {}
        await attachSub(subId, entry.type, entry.args);
      }
    } catch (err) {
      connected = false;
      emit({ event: "status", connected: false, port, baseUrl: baseUrlOf(), instance: PI_INSTANCE, error: String(err?.message || err) });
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

  async function attachSub(subId, type, args = {}) {
    if (subs.has(subId)) {
      await subs.get(subId).stop();
      subs.delete(subId);
    }
    const entry = { type, args, stop: async () => {}, push: null };
    subs.set(subId, entry);
    if (!connected || !client) return;

    // 1. RAIL subscription: Root + expanded Projects + Pinned + Archive + Inbox + Global Models/Machines
    if (type === "rail") {
      const wsWatchers = new Map(); // wsId -> { stop, data: { info, children, things, makes } }
      let pinnedRows = [];
      let archivedRows = [];
      let globalModels = [];
      let globalMachines = [];
      let globalRecentFolders = [];
      const topWatches = [];
      const topRefs = [];
      let debounce = null;

      const pushNow = () => {
        if (debounce) clearTimeout(debounce);
        debounce = setTimeout(() => {
          debounce = null;
          const workspaces = {};
          for (const [id, w] of wsWatchers.entries()) {
            workspaces[id] = w.data;
          }
          emit({
            event: "rail",
            sub: subId,
            data: {
              instance: PI_INSTANCE,
              port,
              baseUrl: baseUrlOf(),
              me: meInfo,
              pinned: pinnedRows,
              archived: archivedRows,
              workspaces,
              inbox: inboxSnapshot,
              models: globalModels,
              machines: globalMachines,
              recentFolders: globalRecentFolders,
            },
          });
        }, 40);
      };
      entry.push = pushNow;

      let loadedGlobalExtras = false;
      const loadGlobalExtras = (rootWsId) => {
        if (loadedGlobalExtras || !rootWsId) return;
        loadedGlobalExtras = true;
        loadProviderModels(rootWsId, "new").then((m) => { globalModels = m; pushNow(); }).catch(() => {});
        loadMachines(rootWsId)
          .then(async (m) => {
            globalMachines = m;
            globalRecentFolders = await loadRecentFolders(m);
            pushNow();
          })
          .catch(() => {});
      };

      const watchWorkspace = async (wsId) => {
        if (wsWatchers.has(wsId)) return;
        const data = { workspace: wsId, info: null, children: [], things: [], makes: [] };
        const localWatches = [];
        const wsRef = await holdAndGet(Workspace, { workspace: wsId });
        const listRef = await holdAndGet(ThingsList, { workspace: wsId, kind: "", from: "" });
        const widgetScanner = makeRexWidgetScanner(
          () => data.info?.workspace || wsId,
          () => {
            data.things = applyRexWidgetMeta(data.things, widgetScanner.metaMap);
            pushNow();
          },
        );
        wsWatchers.set(wsId, {
          data,
          widgetScanner,
          stop: async () => {
            for (const w of localWatches) await w.stop();
            try { wsRef.release?.(); } catch {}
            try { listRef.release?.(); } catch {}
          },
        });
        if (wsRef.info) localWatches.push(await startWatch(wsRef.info, ctx, (v) => {
          data.info = safeClone(v);
          if (wsId === PI_WORKSPACE && data.info?.workspace) loadGlobalExtras(data.info.workspace);
          pushNow();
        }));
        if (wsRef.makes) localWatches.push(await startWatch(wsRef.makes, ctx, (v) => { data.makes = safeClone(v) || []; pushNow(); }));
        if (wsRef.children) localWatches.push(await startWatch(wsRef.children, ctx, (v) => { data.children = safeClone(v?.rows ?? v ?? []) || []; pushNow(); }));
        if (listRef.list) localWatches.push(await startWatch(listRef.list, ctx, (v) => {
          const rawThings = safeClone(v?.rows ?? v ?? []) || [];
          data.things = applyRexWidgetMeta(rawThings, widgetScanner.metaMap);
          widgetScanner.scanRows(rawThings, false);
          pushNow();
        }));
      };

      const syncExpanded = async (expandedIds = []) => {
        const list = Array.isArray(expandedIds) ? expandedIds : [];
        const wanted = new Set([PI_WORKSPACE, ...list]);
        for (const [id, w] of [...wsWatchers.entries()]) {
          if (!wanted.has(id)) {
            await w.stop();
            wsWatchers.delete(id);
          }
        }
        for (const id of wanted) {
          try { await watchWorkspace(id); } catch (err) { logErr(`watchWorkspace(${id}): ${err?.message || err}`); }
        }
        pushNow();
      };
      entry.syncExpanded = syncExpanded;

      // Watch Pinned sessions
      if (SelectionList) {
        try {
          const pinRef = await holdAndGet(SelectionList, {
            screen: `rex-${subId}`,
            selection: "pi.coding.pinned-sessions",
            workspace: PI_WORKSPACE,
          });
          topRefs.push(pinRef);
          if (pinRef.list) {
            topWatches.push(await startWatch(pinRef.list, ctx, (v) => {
              pinnedRows = safeClone(v?.rows ?? v ?? []) || [];
              pushNow();
            }));
          }
        } catch (err) {
          logErr(`SelectionList(pinned): ${err?.message || err}`);
        }
      }

      // Watch Archived workspaces
      if (ArchivedList) {
        try {
          const archRef = await holdAndGet(ArchivedList, { workspace: PI_WORKSPACE, screen: `rex-${subId}` });
          topRefs.push(archRef);
          if (archRef.list) {
            topWatches.push(await startWatch(archRef.list, ctx, (v) => {
              archivedRows = safeClone(v?.rows ?? v ?? []) || [];
              pushNow();
            }));
          }
        } catch (err) {
          logErr(`ArchivedList: ${err?.message || err}`);
        }
      }

      await syncExpanded(args.expanded || []);

      // Load global models + machines + recent folders in background
      loadProviderModels(PI_WORKSPACE, "new").then((m) => { globalModels = m; pushNow(); }).catch(() => {});
      loadMachines(PI_WORKSPACE)
        .then(async (m) => {
          globalMachines = m;
          globalRecentFolders = await loadRecentFolders(m);
          pushNow();
        })
        .catch(() => {});

      entry.stop = async () => {
        if (debounce) clearTimeout(debounce);
        for (const w of topWatches) await w.stop();
        for (const r of topRefs) { try { r.release?.(); } catch {} }
        for (const w of wsWatchers.values()) await w.stop();
        wsWatchers.clear();
      };
      return;
    }

    // 2. SESSION CHAT subscription
    if (type === "session") {
      const session = args.session;
      if (!session) throw new Error("session is required");
      let conversation = String(args.conversation || "1");

      const wsRef = await holdAndGet(Workspace, { workspace: session });
      const thingsRef = await holdAndGet(ThingsList, { workspace: session, kind: "", from: "" });
      const watches = [];
      let convWatches = [];
      let agentRef = null;
      let convRef = null;
      let termRef = null;
      let presenceRef = null;
      let elevRef = null;

      let wsInfo = safeClone(wsRef.info?.value ?? null);
      let sessionThings = [];
      let conversations = [];
      let subagents = [];
      let sessionModel = null;
      let sessionLocation = null;
      let convView = null;
      let convReturned = [];
      let entries = [];
      let firstRawEntryId = null;
      let providerModels = [];
      let machines = [];
      let recentFolders = [];
      let termList = [];
      let presence = { count: 0, first: [] };
      let elevations = [];
      let debounce = null;
      const widgetScanner = makeRexWidgetScanner(
        () => wsInfo?.workspace || session,
        () => {
          sessionThings = applyRexWidgetMeta(sessionThings, widgetScanner.metaMap);
          pushNow();
        },
      );
      entry.notifyRexWidgetDoc = (thingId, spec) => widgetScanner.setDirect(thingId, spec);

      const pushNow = () => {
        if (debounce) clearTimeout(debounce);
        debounce = setTimeout(() => {
          debounce = null;
          const activeMeta = conversations.find((c) => String(c.conversation) === String(conversation)) || conversations[0] || null;
          const activeModel = activeMeta?.model || sessionModel || null;
          const activeLocation = activeMeta?.location || sessionLocation || null;
          const figures = computeFigures(convView, activeModel, providerModels);
          const live = summarizeLive(convView, entries);
          if (activeMeta?.run?.kind === "busy" && activeMeta.run.work) {
            live.work = safeClone(activeMeta.run.work);
            if (!live.startedAt && activeMeta.run.work.startedAt) {
              live.startedAt = activeMeta.run.work.startedAt;
            }
          }
          emit({
            event: "session",
            sub: subId,
            data: {
              session,
              conversation,
              info: wsInfo,
              conversations,
              subagents,
              model: activeModel,
              location: activeLocation,
              things: applyRexWidgetMeta(sessionThings, widgetScanner.metaMap),
              entries,
              firstRawEntryId,
              hasEarlier: Boolean(convView?.before),
              live,
              figures,
              returned: convReturned,
              models: providerModels,
              machines,
              recentFolders,
              terminals: termList,
              presence,
              elevations,
              rawDocs: safeClone(convView?.docs || {}),
            },
          });
        }, 25);
      };

      const attachConversation = async (convKey) => {
        conversation = String(convKey || "1");
        for (const w of convWatches) await w.stop();
        convWatches = [];
        try { convRef?.release?.(); } catch {}
        convRef = await holdAndGet(sessions.AgentConversation, { session, conversation });

        if (convRef.view) {
          convWatches.push(await startWatch(convRef.view, ctx, (v) => {
            convView = safeClone(v);
            const raw = Array.isArray(convView?.entries) ? convView.entries : [];
            firstRawEntryId = raw.length > 0 && raw[0]?.id !== undefined ? raw[0].id : null;
            entries = raw.map(parseEntryRecord).filter(Boolean);
            pushNow();
          }));
        }
        if (convRef.returned) {
          convWatches.push(await startWatch(convRef.returned, ctx, (v) => {
            convReturned = safeClone(v) || [];
            pushNow();
          }));
        }
      };

      if (wsRef.info) watches.push(await startWatch(wsRef.info, ctx, (v) => { wsInfo = safeClone(v); pushNow(); }));
      if (thingsRef.list) {
        watches.push(await startWatch(thingsRef.list, ctx, async (v) => {
          const rows = v?.rows ?? v ?? [];
          const clonedRows = safeClone(rows) || [];
          sessionThings = applyRexWidgetMeta(clonedRows, widgetScanner.metaMap);
          widgetScanner.scanRows(clonedRows, true);
          const agentRow = rows.find((r) => r.kind === "pi.sessions.agent");
          if (agentRow && !agentRef) {
            try {
              agentRef = await holdAndGet(sessions.AgentKind, { workspace: session, thing: agentRow.thing });
              if (agentRef.conversations) {
                watches.push(await startWatch(agentRef.conversations, ctx, (cv) => {
                  conversations = safeClone(cv?.rows ?? cv ?? []) || [];
                  pushNow();
                }));
              }
              if (agentRef.subagents) {
                watches.push(await startWatch(agentRef.subagents, ctx, (sv) => {
                  subagents = safeClone(sv?.rows ?? sv ?? []) || [];
                  pushNow();
                }));
              }
              if (agentRef.model) {
                watches.push(await startWatch(agentRef.model, ctx, (mv) => { sessionModel = safeClone(mv); pushNow(); }));
              }
              if (agentRef.location) {
                watches.push(await startWatch(agentRef.location, ctx, (lv) => { sessionLocation = safeClone(lv); pushNow(); }));
              }
              const mainConv = args.conversation || agentRef.main?.value || "1";
              await attachConversation(String(mainConv));
            } catch (err) {
              logErr(`AgentKind(${session}): ${err?.message || err}`);
              await attachConversation(conversation);
            }
          } else if (!agentRow && !convRef) {
            await attachConversation(conversation);
          }
          pushNow();
        }));
      }

      // Watch session terminals
      if (TerminalsContract) {
        try {
          termRef = await holdAndGet(TerminalsContract, { session });
          if (termRef.terminals) {
            watches.push(await startWatch(termRef.terminals, ctx, (tv) => {
              termList = safeClone(tv?.rows ?? tv ?? []) || [];
              pushNow();
            }));
          }
        } catch (err) {
          logErr(`Terminals(${session}): ${err?.message || err}`);
        }
      }

      // Watch SessionPresence (gracefully ignored if unavailable)
      if (sessions.SessionPresence) {
        try {
          presenceRef = await holdAndGet(sessions.SessionPresence, { session });
          if (presenceRef.count) {
            watches.push(await startWatch(presenceRef.count, ctx, (cv) => {
              presence = { ...presence, count: Number(cv ?? 0) };
              pushNow();
            }));
          }
          if (presenceRef.first) {
            watches.push(await startWatch(presenceRef.first, ctx, (fv) => {
              presence = { ...presence, first: safeClone(fv) || [] };
              pushNow();
            }));
          }
        } catch (err) {
          logErr(`SessionPresence(${session}): ${err?.message || err}`);
        }
      }

      // Watch SessionElevations (gracefully ignored if unavailable)
      if (SessionElevations) {
        try {
          elevRef = await holdAndGet(SessionElevations, { workspace: session });
          if (elevRef.elevations) {
            watches.push(await startWatch(elevRef.elevations, ctx, (ev) => {
              elevations = safeClone(ev?.rows ?? ev ?? []) || [];
              pushNow();
            }));
          }
        } catch (err) {
          logErr(`SessionElevations(${session}): ${err?.message || err}`);
        }
      }

      // Load models, machines & recent folders for this session
      loadProviderModels(session, "own").then((m) => { providerModels = m; pushNow(); }).catch(() => {});
      loadMachines(session)
        .then(async (m) => {
          machines = m;
          recentFolders = await loadRecentFolders(m);
          pushNow();
        })
        .catch(() => {});

      entry.stop = async () => {
        if (debounce) clearTimeout(debounce);
        for (const w of convWatches) await w.stop();
        for (const w of watches) await w.stop();
        try { convRef?.release?.(); } catch {}
        try { agentRef?.release?.(); } catch {}
        try { termRef?.release?.(); } catch {}
        try { presenceRef?.release?.(); } catch {}
        try { elevRef?.release?.(); } catch {}
        try { wsRef.release?.(); } catch {}
        try { thingsRef.release?.(); } catch {}
      };
      return;
    }

    // 3. VCS / CHANGES subscription
    if (type === "vcs") {
      const session = args.session;
      const location = args.location; // { machine, folder }
      if (!session) throw new Error("session is required");
      const vcsRef = await holdAndGet(vcs.Vcs, { session });
      const watches = [];
      let comments = [];
      let stack = null;
      let files = [];
      let range = null;
      let vcsError = null;
      let debounce = null;

      const pushNow = () => {
        if (debounce) clearTimeout(debounce);
        debounce = setTimeout(() => {
          debounce = null;
          emit({
            event: "vcs",
            sub: subId,
            data: { session, location, stack, range, files, comments, error: vcsError },
          });
        }, 40);
      };

      if (vcsRef.comments) {
        watches.push(await startWatch(vcsRef.comments, ctx, (cv) => {
          comments = safeClone(cv?.rows ?? cv ?? []) || [];
          pushNow();
        }));
      }

      const refreshVcs = async () => {
        try {
          if (!location || !location.machine || !location.folder) {
            vcsError = "No working folder configured for this session.";
            pushNow();
            return;
          }
          const stRes = await vcsRef.stack({ at: location }, ctx);
          if (stRes?.kind !== "repository") {
            stack = null;
            files = [];
            vcsError = "Not a Git repository.";
            pushNow();
            return;
          }
          stack = safeClone(stRes.stack);
          vcsError = null;
          const revs = stack?.revisions || [];
          const working = revs.find((r) => r.kind === "working") || revs[0];
          if (working) {
            range = { from: working.revision, to: working.revision };
            const fRes = await vcsRef.files({ at: location, range }, ctx);
            files = safeClone(fRes?.files || []);
          }
          pushNow();
        } catch (err) {
          vcsError = String(err?.message || err);
          pushNow();
        }
      };

      entry.refresh = refreshVcs;
      await refreshVcs();

      entry.stop = async () => {
        if (debounce) clearTimeout(debounce);
        for (const w of watches) await w.stop();
        try { vcsRef.release?.(); } catch {}
      };
      return;
    }

    // 4. THING inspector/editor subscription
    if (type === "thing") {
      const workspace = args.workspace ?? PI_WORKSPACE;
      const thing = args.thing;
      const kind = args.kind;
      if (!thing) throw new Error("thing is required");

      const listRef = await holdAndGet(ThingsList, { workspace, kind: "", from: "" });
      let row = null;
      let content = {};
      let thingRef = null;
      let models = [];
      const watches = [];
      let debounce = null;

      const pushNow = () => {
        if (debounce) clearTimeout(debounce);
        debounce = setTimeout(() => {
          debounce = null;
          emit({
            event: "thing",
            sub: subId,
            data: { workspace, thing, kind: row?.kind || kind, row, content, models },
          });
        }, 30);
      };

      const attachTyped = async (resolvedKind, thingWs) => {
        if (thingRef) return;
        const cDef = KIND_CONTRACTS[resolvedKind];
        if (!cDef) {
          pushNow();
          return;
        }
        try {
          thingRef = await holdAndGet(cDef, { workspace: thingWs, thing });
          if (resolvedKind === "pi.markdown-documents.document") {
            const readDoc = async () => {
              try {
                const res = await thingRef.readText({}, ctx);
                const markdown = res?.markdown ?? "";
                const parsed = extractRexWidget(markdown);
                content = {
                  type: "markdown",
                  markdown,
                  rexWidget: parsed ? parsed.spec : null,
                };
              } catch (err) {
                content = { type: "markdown", error: String(err?.message || err), rexWidget: null };
              }
              pushNow();
            };
            await readDoc();
            if (thingRef.text) watches.push(await startWatch(thingRef.text, ctx, () => readDoc()));
          } else if (resolvedKind === "pi.html-widgets.widget") {
            let lastFetchedVersion = null;
            let cachedHtml = "";
            let readError = null;

            const readWidget = async (forceHtml = false) => {
              const newest = safeClone(thingRef.newest?.value ?? null);
              const errorsObj = safeClone(thingRef.errors?.value ?? null);
              const framesArr = safeClone(thingRef.frames?.value ?? []) || [];
              const presentArr = safeClone(thingRef.present?.value ?? []) || [];
              const version = newest?.version ?? null;

              if (forceHtml || version !== lastFetchedVersion) {
                readError = null;
                let fetched = false;
                if (typeof thingRef.readVersion === "function") {
                  try {
                    const verRes = await thingRef.readVersion({}, ctx);
                    if (verRes && typeof verRes.html === "string") {
                      cachedHtml = verRes.html;
                      lastFetchedVersion = verRes.version ?? version;
                      fetched = true;
                    }
                  } catch {
                    // readVersion may be restricted to agents (`source` tick); fall back to framed route
                  }
                }
                if (!fetched && typeof thingRef.frame === "function") {
                  try {
                    const fr = await thingRef.frame({}, ctx);
                    if (fr?.url) {
                      const fetchUrl = fr.url.startsWith("http://") || fr.url.startsWith("https://")
                        ? fr.url
                        : `${baseUrlOf()}${fr.url.startsWith("/") ? "" : "/"}${fr.url}`;
                      const headers = authToken ? { Authorization: `Bearer ${authToken}` } : {};
                      const resp = await fetch(fetchUrl, { headers });
                      if (resp.ok) {
                        const raw = await resp.text();
                        cachedHtml = stripWidgetBridgeScript(raw);
                        lastFetchedVersion = fr.version ?? version;
                        fetched = true;
                      } else {
                        readError = `HTTP ${resp.status} reading widget frame`;
                      }
                    }
                  } catch (err) {
                    readError = String(err?.message || err);
                  }
                }
              }

              content = {
                type: "html_widget",
                version: lastFetchedVersion ?? version ?? 1,
                writtenAt: newest?.writtenAt ?? null,
                html: cachedHtml,
                errors: Array.isArray(errorsObj?.errors) ? errorsObj.errors : [],
                errorVersion: errorsObj?.version ?? null,
                framesCount: Array.isArray(framesArr) ? framesArr.length : 0,
                presentCount: Array.isArray(presentArr) ? presentArr.length : 0,
                error: readError,
              };
              pushNow();
            };

            if (thingRef.newest) watches.push(await startWatch(thingRef.newest, ctx, () => readWidget(false)));
            if (thingRef.errors) watches.push(await startWatch(thingRef.errors, ctx, () => readWidget(false)));
            if (thingRef.frames) watches.push(await startWatch(thingRef.frames, ctx, () => readWidget(false)));
            if (thingRef.present) watches.push(await startWatch(thingRef.present, ctx, () => readWidget(false)));
            await readWidget(true);
          } else if (resolvedKind === "pi.canvas.board") {
            const readBoard = () => {
              const itemsVal = thingRef.items?.value;
              const rows = Array.isArray(itemsVal) ? itemsVal : (itemsVal?.rows ?? []);
              const hereVal = safeClone(thingRef.here?.value ?? []) || [];
              const byKind = {};
              for (const it of rows) {
                const k = String(it?.kind || it?.type || "item");
                byKind[k] = (byKind[k] || 0) + 1;
              }
              content = {
                type: "canvas",
                itemCount: rows.length,
                byKind,
                hereCount: Array.isArray(hereVal) ? hereVal.length : 0,
                viewers: Array.isArray(hereVal) ? hereVal.map((v) => v?.name || v?.by || "").filter(Boolean) : [],
              };
              pushNow();
            };
            if (thingRef.items) watches.push(await startWatch(thingRef.items, ctx, () => readBoard()));
            if (thingRef.here) watches.push(await startWatch(thingRef.here, ctx, () => readBoard()));
            readBoard();
          } else {
            if (resolvedKind === "pi.sessions.defaults") {
              loadProviderModels(thingWs || PI_WORKSPACE, "new").then((m) => { models = m; pushNow(); }).catch(() => {});
            }
            const readAll = () => {
              const obj = {};
              for (const k of Object.keys(thingRef)) {
                if (k === "state" || k === "release" || k === "retry") continue;
                const m = thingRef[k];
                if (m && typeof m === "object" && "value" in m) obj[k] = safeClone(m.value);
              }
              content = { type: "state", state: obj };
              pushNow();
            };
            readAll();
            for (const k of Object.keys(thingRef)) {
              if (k === "state" || k === "release" || k === "retry") continue;
              const m = thingRef[k];
              if (m && typeof m.watch === "function") {
                watches.push(await startWatch(m, ctx, () => readAll()));
              }
            }
          }
        } catch (err) {
          content = { type: "error", error: String(err?.message || err) };
          pushNow();
        }
      };

      if (listRef.list) {
        watches.push(await startWatch(listRef.list, ctx, async (v) => {
          const rows = v?.rows ?? v ?? [];
          row = safeClone(rows.find((r) => r.thing === thing) || null);
          const resolvedKind = row?.kind || kind;
          const thingWs = row?.from || workspace;
          if (resolvedKind) await attachTyped(resolvedKind, thingWs);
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

    // 5. REQUEST detail subscription
    if (type === "request") {
      const request = args.request;
      if (!request) throw new Error("request is required");
      const reqRef = await holdAndGet(Request, { request });
      const data = await reqRef.read({}, ctx);
      emit({ event: "request", sub: subId, data: safeClone(data) });
      entry.stop = async () => { try { reqRef.release?.(); } catch {} };
      return;
    }

    // 6. PLUGINS manager subscription (ControlPlugins)
    if (type === "plugins") {
      if (!control.ControlPlugins) throw new Error("ControlPlugins contract unavailable");
      const ref = await holdAndGet(control.ControlPlugins, {});
      const watches = [];
      let status = safeClone(ref.status?.value ?? null);
      let plugins = [];
      let failing = [];
      let toApply = Number(ref.toApply?.value ?? 0);
      let updates = safeClone(ref.updates?.value ?? null);
      let supervised = Boolean(ref.supervised?.value);
      let debounce = null;

      const pushNow = () => {
        if (debounce) clearTimeout(debounce);
        debounce = setTimeout(() => {
          debounce = null;
          emit({
            event: "plugins",
            sub: subId,
            data: { status, plugins, failing, toApply, updates, supervised },
          });
        }, 40);
      };

      if (ref.status) watches.push(await startWatch(ref.status, ctx, (v) => { status = safeClone(v); pushNow(); }));
      if (ref.plugins) watches.push(await startWatch(ref.plugins, ctx, (v) => { plugins = safeClone(v?.rows ?? v ?? []) || []; pushNow(); }));
      if (ref.failing) watches.push(await startWatch(ref.failing, ctx, (v) => { failing = safeClone(v?.rows ?? v ?? []) || []; pushNow(); }));
      if (ref.toApply) watches.push(await startWatch(ref.toApply, ctx, (v) => { toApply = Number(v ?? 0); pushNow(); }));
      if (ref.updates) watches.push(await startWatch(ref.updates, ctx, (v) => { updates = safeClone(v); pushNow(); }));
      if (ref.supervised) watches.push(await startWatch(ref.supervised, ctx, (v) => { supervised = Boolean(v); pushNow(); }));
      pushNow();

      entry.stop = async () => {
        if (debounce) clearTimeout(debounce);
        for (const w of watches) await w.stop();
        try { ref.release?.(); } catch {}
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
      if (op === "ping") return reply(true, { connected, port, baseUrl: baseUrlOf(), instance: PI_INSTANCE, me: meInfo });
      if (op === "owner_signin_url") {
        const url = await mintOwnerSignInUrl();
        return reply(true, { url, baseUrl: baseUrlOf(), port });
      }
      if (op === "sub") {
        await attachSub(args.sub, args.type, args);
        return reply(true, { sub: args.sub });
      }
      if (op === "unsub") {
        const existing = subs.get(args.sub);
        if (existing) { await existing.stop(); subs.delete(args.sub); }
        return reply(true, { unsubscribed: args.sub });
      }
      if (op === "rail_expand") {
        const existing = subs.get(args.sub);
        if (existing?.syncExpanded) {
          existing.args.expanded = args.expanded || [];
          await existing.syncExpanded(args.expanded || []);
        }
        return reply(true, { ok: true });
      }
      if (!connected || !client) throw new Error("Not connected to Pi Roam server");

      if (op === "thing_url") {
        const ws = await resolveConcreteWorkspace(args.workspace ?? PI_WORKSPACE);
        const baseUrl = baseUrlOf();
        const thingId = args.thing ? String(args.thing) : "";
        let kind = args.kind ? String(args.kind) : "";
        if (thingId && !kind) {
          try {
            const tl = await holdAndGet(ThingsList, { workspace: ws, kind: "", from: "" });
            try {
              const tw = await tl.list.watch(ctx);
              const rows = tw.value?.rows || tw.value || [];
              await tw.stop?.();
              const match = rows.find((r) => r && r.thing === thingId);
              if (match?.kind) kind = String(match.kind);
            } finally {
              tl.release?.();
            }
          } catch {}
        }
        let url = thingId
          ? `${baseUrl}/at/w/${encodeURIComponent(ws)}/t/${encodeURIComponent(thingId)}`
          : `${baseUrl}/at/w/${encodeURIComponent(ws)}`;
        if (thingId && kind === "pi.canvas.board") {
          url += "?view=pi.canvas.board";
        }
        return reply(true, {
          url,
          baseUrl,
          workspace: ws,
          thing: thingId || null,
          kind: kind || null,
          standaloneWidget: Boolean(thingId && kind === "pi.html-widgets.widget"),
        });
      }

      if (op === "list_models") {
        const models = await loadProviderModels(args.workspace ?? PI_WORKSPACE, args.agents || "new");
        return reply(true, { models });
      }
      if (op === "list_machines") {
        const machines = await loadMachines(args.workspace ?? PI_WORKSPACE);
        const recentFolders = await loadRecentFolders(machines);
        return reply(true, { machines, recentFolders });
      }

      if (op === "make_workspace") {
        const wsRef = await holdAndGet(Workspace, { workspace: args.parent ?? PI_WORKSPACE });
        try {
          const input = args.input ?? (args.kind === "pi.coding.project" ? { folder: args.folder || HOME } : {});
          const res = await wsRef.makeWorkspace(
            { kind: args.kind || "pi.sessions.session", name: args.name, input },
            ctx,
          );
          return reply(true, res);
        } finally { wsRef.release?.(); }
      }

      if (op === "make_thing") {
        const wsRef = await holdAndGet(Workspace, { workspace: args.workspace ?? PI_WORKSPACE });
        try {
          const res = await wsRef.makeThing({ kind: args.kind, name: args.name, input: args.input ?? {} }, ctx);
          return reply(true, res);
        } finally { wsRef.release?.(); }
      }

      if (op === "rename_thing") {
        const wsRef = await holdAndGet(Workspace, { workspace: args.workspace ?? PI_WORKSPACE });
        try { await wsRef.renameThing({ thing: args.thing, name: args.name }, ctx); return reply(true, { ok: true }); }
        finally { wsRef.release?.(); }
      }
      if (op === "remove_thing") {
        const wsRef = await holdAndGet(Workspace, { workspace: args.workspace ?? PI_WORKSPACE });
        try { await wsRef.removeThing({ thing: args.thing }, ctx); return reply(true, { ok: true }); }
        finally { wsRef.release?.(); }
      }
      if (op === "hide_thing") {
        const wsRef = await holdAndGet(Workspace, { workspace: args.workspace ?? PI_WORKSPACE });
        try { await wsRef.hideThing({ thing: args.thing, hidden: Boolean(args.hidden) }, ctx); return reply(true, { ok: true }); }
        finally { wsRef.release?.(); }
      }
      if (op === "rename_workspace") {
        const wsRef = await holdAndGet(Workspace, { workspace: args.workspace });
        try { await wsRef.setName({ name: args.name }, ctx); return reply(true, { ok: true }); }
        finally { wsRef.release?.(); }
      }
      if (op === "archive_workspace") {
        const wsRef = await holdAndGet(Workspace, { workspace: args.parent ?? PI_WORKSPACE });
        try {
          const res = await wsRef.archiveWorkspace({ workspace: args.workspace, archived: args.archived !== false }, ctx);
          return reply(true, res);
        } finally { wsRef.release?.(); }
      }
      if (op === "remove_workspace") {
        const wsRef = await holdAndGet(Workspace, { workspace: args.parent ?? PI_WORKSPACE });
        try { await wsRef.removeWorkspace({ workspace: args.workspace }, ctx); return reply(true, { ok: true }); }
        finally { wsRef.release?.(); }
      }
      if (op === "move_workspace") {
        const parentWs = await resolveConcreteWorkspace(args.parent ?? PI_WORKSPACE);
        const destWs = await resolveConcreteWorkspace(args.to ?? PI_WORKSPACE);
        const wsRef = await holdAndGet(Workspace, { workspace: parentWs });
        try {
          const res = await wsRef.moveWorkspace({ workspace: args.workspace, to: destWs }, ctx);
          return reply(true, res ?? { ok: true });
        } finally { wsRef.release?.(); }
      }
      if (op === "move_thing") {
        const destWs = await resolveConcreteWorkspace(args.to ?? PI_WORKSPACE);
        const fromWs = await resolveConcreteWorkspace(args.from ?? PI_WORKSPACE);
        const wsRef = await holdAndGet(Workspace, { workspace: destWs });
        try {
          await wsRef.moveThing({ thing: args.thing, from: fromWs }, ctx);
          return reply(true, { ok: true });
        } finally { wsRef.release?.(); }
      }

      if (op === "files_search") {
        if (!filesMod.Files) throw new Error("Files contract unavailable");
        const concreteWs = await resolveConcreteWorkspace(args.workspace ?? PI_WORKSPACE);
        const ref = await holdAndGet(filesMod.Files, {
          workspace: concreteWs,
          machine: args.machine,
        });
        try {
          const payload = {
            folder: String(args.folder || ""),
            query: String(args.query || ""),
          };
          if (args.only) payload.only = args.only;
          const res = await ref.search(payload, ctx);
          return reply(true, res);
        } finally { ref.release?.(); }
      }

      if (op === "plugin_switch") {
        if (!control.ControlPlugins) throw new Error("ControlPlugins contract unavailable");
        const ref = await holdAndGet(control.ControlPlugins, {});
        try {
          const name = String(args.plugin || (Array.isArray(args.plugins) ? args.plugins[0] : "") || "");
          if (!name) throw new Error("plugin name is required");
          const res = await ref.switch({
            plugins: [name],
            on: Boolean(args.on),
            others: args.others || "ask",
          }, ctx);
          return reply(true, res);
        } finally { ref.release?.(); }
      }
      if (op === "plugin_apply") {
        if (!control.ControlPlugins) throw new Error("ControlPlugins contract unavailable");
        const ref = await holdAndGet(control.ControlPlugins, {});
        try {
          const res = await ref.apply({}, ctx);
          return reply(true, res);
        } finally { ref.release?.(); }
      }
      if (op === "plugin_check_updates") {
        if (!control.ControlPlugins) throw new Error("ControlPlugins contract unavailable");
        const ref = await holdAndGet(control.ControlPlugins, {});
        try {
          const res = await ref.checkUpdates({}, ctx);
          return reply(true, res);
        } finally { ref.release?.(); }
      }

      if (op === "pin_session") {
        const marksRef = await holdAndGet(MyMarks, {});
        try {
          await marksRef.set({
            workspace: args.session,
            row: args.session,
            mark: "pi.coding.pinned",
            value: Boolean(args.pinned),
          }, ctx);
          return reply(true, { ok: true });
        } finally { marksRef.release?.(); }
      }

      if (op === "mark_read") {
        const marksRef = await holdAndGet(MyMarks, {});
        try {
          await marksRef.set({
            workspace: args.session,
            row: args.session,
            mark: "pi.sessions.read-at",
            value: Number(args.at || Date.now()),
          }, ctx);
          return reply(true, { ok: true });
        } finally { marksRef.release?.(); }
      }

      if (op === "set_model") {
        const listRef = await holdAndGet(ThingsList, { workspace: args.session, kind: "pi.sessions.agent", from: "here" });
        try {
          const lw = await listRef.list.watch(ctx);
          const row = (lw.value?.rows || lw.value || [])[0];
          await lw.stop?.();
          if (!row) throw new Error("Session agent thing not found");
          const agentRef = await holdAndGet(sessions.AgentKind, { workspace: args.session, thing: row.thing });
          try {
            const payload = { model: args.model };
            if (args.conversation) payload.conversation = String(args.conversation);
            await agentRef.setModel(payload, ctx);
            return reply(true, { ok: true });
          } finally { agentRef.release?.(); }
        } finally { listRef.release?.(); }
      }

      if (op === "set_location") {
        const listRef = await holdAndGet(ThingsList, { workspace: args.session, kind: "pi.sessions.agent", from: "here" });
        try {
          const lw = await listRef.list.watch(ctx);
          const row = (lw.value?.rows || lw.value || [])[0];
          await lw.stop?.();
          if (!row) throw new Error("Session agent thing not found");
          const agentRef = await holdAndGet(sessions.AgentKind, { workspace: args.session, thing: row.thing });
          try {
            const payload = { location: args.location };
            if (args.conversation) payload.conversation = String(args.conversation);
            const res = await agentRef.moveLocation(payload, ctx);
            return reply(true, res);
          } finally { agentRef.release?.(); }
        } finally { listRef.release?.(); }
      }

      if (op === "set_defaults") {
        const ref = await holdAndGet(sessions.SessionDefaultsKind, { workspace: args.workspace, thing: args.thing });
        try {
          const res = await ref.setFields(args.fields || {}, ctx);
          return reply(true, res);
        } finally { ref.release?.(); }
      }

      if (op === "search_sessions") {
        if (!searchMod.SessionSearch) throw new Error("SessionSearch contract unavailable");
        const ref = await holdAndGet(searchMod.SessionSearch, {});
        try {
          const hits = await ref.search({ query: String(args.query || ""), limit: Number(args.limit || 30) }, ctx);
          return reply(true, { hits });
        } finally { ref.release?.(); }
      }

      if (op === "doc_write") {
        const mdText = String(args.markdown ?? "");
        const ref = await holdAndGet(md.DocumentKind, { workspace: args.workspace ?? PI_WORKSPACE, thing: args.thing });
        try {
          await ref.writeText({ markdown: mdText }, ctx);
          const parsed = extractRexWidget(mdText);
          for (const subEntry of subs.values()) {
            if (typeof subEntry.notifyRexWidgetDoc === "function") {
              subEntry.notifyRexWidgetDoc(args.thing, parsed ? parsed.spec : null);
            }
          }
          return reply(true, { ok: true });
        } finally { ref.release?.(); }
      }

      if (op === "rex_widget_set_values") {
        const ws = args.workspace ?? PI_WORKSPACE;
        const thingId = args.thing;
        if (!thingId) throw new Error("thing is required");
        const ref = await holdAndGet(md.DocumentKind, { workspace: ws, thing: thingId });
        let spliced;
        try {
          const cur = await ref.readText({}, ctx);
          spliced = spliceRexWidgetValues(cur?.markdown ?? "", args.values || {});
          await ref.writeText({ markdown: spliced.markdown }, ctx);
        } finally {
          try { ref.release?.(); } catch {}
        }

        for (const subEntry of subs.values()) {
          if (typeof subEntry.notifyRexWidgetDoc === "function") {
            subEntry.notifyRexWidgetDoc(thingId, spliced.spec);
          }
        }

        const notifySession = typeof args.notifySession === "string" ? args.notifySession.trim() : "";
        let notified = false;
        if (notifySession !== "") {
          const convRef = await holdAndGet(sessions.AgentConversation, {
            session: notifySession,
            conversation: String(args.notifyConversation || "1"),
          });
          try {
            const widgetTitle = String(spliced.spec?.title || "Widget");
            const actionName = String(args.actionId || "update");
            const msgText = [
              `[Rex Widget "${widgetTitle}" · action="${actionName}"]`,
              "```json",
              JSON.stringify(spliced.values, null, 2),
              "```",
            ].join("\n");
            await convRef.submit({
              parts: [msgText],
              whenBusy: "steer",
              to: "agent",
              requestId: crypto.randomUUID(),
            }, ctx);
            notified = true;
          } finally {
            try { convRef.release?.(); } catch {}
          }
        }

        return reply(true, { ok: true, values: spliced.values, notified });
      }

      if (op === "install_rex_widget_guide") {
        const concreteRoot = await resolveConcreteWorkspace(PI_WORKSPACE);
        const listRef = await holdAndGet(ThingsList, { workspace: PI_WORKSPACE, kind: "pi.prompt.instructions", from: "here" });
        let existing = null;
        try {
          const lw = await listRef.list.watch(ctx);
          const rows = lw.value?.rows ?? lw.value ?? [];
          await lw.stop?.();
          existing = rows.find((r) => r && r.kind === "pi.prompt.instructions" && r.name === REX_WIDGET_GUIDE_NAME && !r.hidden) || null;
        } finally {
          try { listRef.release?.(); } catch {}
        }

        if (existing) {
          const instRef = await holdAndGet(prompt.InstructionsKind, {
            workspace: existing.from || concreteRoot,
            thing: existing.thing,
          });
          try {
            await instRef.set({ text: REX_WIDGET_GUIDE_TEXT }, ctx);
          } finally {
            try { instRef.release?.(); } catch {}
          }
          return reply(true, {
            thing: existing.thing,
            workspace: concreteRoot,
            created: false,
            name: REX_WIDGET_GUIDE_NAME,
          });
        }

        const wsRef = await holdAndGet(Workspace, { workspace: PI_WORKSPACE });
        try {
          const res = await wsRef.makeThing({
            kind: "pi.prompt.instructions",
            name: REX_WIDGET_GUIDE_NAME,
            input: { text: REX_WIDGET_GUIDE_TEXT },
          }, ctx);
          return reply(true, {
            thing: res?.thing,
            workspace: concreteRoot,
            created: true,
            name: REX_WIDGET_GUIDE_NAME,
          });
        } finally {
          try { wsRef.release?.(); } catch {}
        }
      }

      if (op === "create_demo_rex_widget") {
        const ws = args.workspace ?? PI_WORKSPACE;
        const concreteWs = await resolveConcreteWorkspace(ws);
        const wsRef = await holdAndGet(Workspace, { workspace: ws });
        try {
          const res = await wsRef.makeThing({
            kind: "pi.markdown-documents.document",
            name: "Rex Controls Demo",
            input: { markdown: DEMO_REX_WIDGET_MARKDOWN },
          }, ctx);
          if (res?.thing) {
            for (const subEntry of subs.values()) {
              if (typeof subEntry.notifyRexWidgetDoc === "function") {
                subEntry.notifyRexWidgetDoc(res.thing, DEMO_REX_WIDGET_SPEC);
              }
            }
          }
          return reply(true, {
            thing: res?.thing,
            workspace: concreteWs,
            name: "Rex Controls Demo",
          });
        } finally {
          try { wsRef.release?.(); } catch {}
        }
      }
      if (op === "widget_write") {
        if (!htmlWidgetsMod.WidgetKind) throw new Error("WidgetKind contract unavailable");
        const ref = await holdAndGet(htmlWidgetsMod.WidgetKind, { workspace: args.workspace ?? PI_WORKSPACE, thing: args.thing });
        try {
          const version = await ref.writeVersion({ html: String(args.html ?? "") }, ctx);
          return reply(true, { ok: true, version });
        } finally { ref.release?.(); }
      }
      if (op === "write_thing") {
        const kind = String(args.kind || "");
        if (kind === "pi.html-widgets.widget") {
          if (!htmlWidgetsMod.WidgetKind) throw new Error("WidgetKind contract unavailable");
          const ref = await holdAndGet(htmlWidgetsMod.WidgetKind, { workspace: args.workspace ?? PI_WORKSPACE, thing: args.thing });
          try {
            const version = await ref.writeVersion({ html: String(args.html ?? args.content ?? "") }, ctx);
            return reply(true, { ok: true, version });
          } finally { ref.release?.(); }
        }
        if (kind === "pi.markdown-documents.document") {
          const ref = await holdAndGet(md.DocumentKind, { workspace: args.workspace ?? PI_WORKSPACE, thing: args.thing });
          try { await ref.writeText({ markdown: String(args.markdown ?? args.content ?? "") }, ctx); return reply(true, { ok: true }); }
          finally { ref.release?.(); }
        }
        if (kind === "pi.prompt.instructions") {
          const ref = await holdAndGet(prompt.InstructionsKind, { workspace: args.workspace ?? PI_WORKSPACE, thing: args.thing });
          try { await ref.set({ text: String(args.text ?? args.content ?? "") }, ctx); return reply(true, { ok: true }); }
          finally { ref.release?.(); }
        }
        throw new Error(`Unsupported write_thing kind: ${kind}`);
      }
      if (op === "instructions_set") {
        const ref = await holdAndGet(prompt.InstructionsKind, { workspace: args.workspace ?? PI_WORKSPACE, thing: args.thing });
        try { await ref.set({ text: String(args.text ?? "") }, ctx); return reply(true, { ok: true }); }
        finally { ref.release?.(); }
      }
      if (op === "thing_set") {
        const cDef = KIND_CONTRACTS[args.kind];
        if (!cDef) throw new Error(`Unsupported set kind: ${args.kind}`);
        const ref = await holdAndGet(cDef, { workspace: args.workspace ?? PI_WORKSPACE, thing: args.thing });
        try {
          if (args.kind === "pi.sessions.defaults" && typeof ref.setFields === "function") {
            const res = await ref.setFields(args.patch || {}, ctx);
            return reply(true, res);
          }
          if (typeof ref.set !== "function") throw new Error(`${args.kind} has no set() method`);
          await ref.set(args.patch || {}, ctx);
          return reply(true, { ok: true });
        } finally { ref.release?.(); }
      }

      if (op === "chat_submit") {
        const ref = await holdAndGet(sessions.AgentConversation, {
          session: args.session,
          conversation: String(args.conversation || "1"),
        });
        try {
          let parts;
          if (Array.isArray(args.parts) && args.parts.length > 0) {
            parts = args.parts
              .map((p) => {
                if (typeof p === "string") return p;
                if (p && typeof p === "object" && p.kind === "mention" && p.type) {
                  const lbl = String(p.label || "").trim().slice(0, 4096) || "item";
                  return {
                    kind: "mention",
                    type: String(p.type),
                    subject: p.subject,
                    label: lbl,
                  };
                }
                return null;
              })
              .filter((p) => p !== null);
            if (parts.length === 0) parts = [String(args.text || "")];
          } else {
            parts = [String(args.text || "")];
          }
          const res = await ref.submit({
            parts,
            whenBusy: args.whenBusy || "steer",
            to: args.to || "agent",
            requestId: args.requestId || crypto.randomUUID(),
          }, ctx);
          return reply(true, res);
        } finally { ref.release?.(); }
      }
      if (op === "chat_abort") {
        const ref = await holdAndGet(sessions.AgentConversation, {
          session: args.session,
          conversation: String(args.conversation || "1"),
        });
        try { await ref.abort({}, ctx); return reply(true, { ok: true }); }
        finally { ref.release?.(); }
      }
      if (op === "chat_compact") {
        const ref = await holdAndGet(sessions.AgentConversation, {
          session: args.session,
          conversation: String(args.conversation || "1"),
        });
        try {
          const res = await ref.compact(args.instructions ? { instructions: args.instructions } : {}, ctx);
          return reply(true, res);
        } finally { ref.release?.(); }
      }
      if (op === "chat_withdraw") {
        const ref = await holdAndGet(sessions.AgentConversation, {
          session: args.session,
          conversation: String(args.conversation || "1"),
        });
        try {
          const res = await ref.withdraw({ item: Number(args.item) }, ctx);
          return reply(true, res);
        } finally { ref.release?.(); }
      }
      if (op === "chat_load_earlier") {
        const ref = await holdAndGet(sessions.AgentConversation, {
          session: args.session,
          conversation: String(args.conversation || "1"),
        });
        try {
          const query = {
            order: "descending",
            limit: Math.min(100, Math.max(1, Number(args.limit || 50))),
          };
          if (args.maxEntry !== undefined && args.maxEntry !== null) {
            query.maxEntry = Number(args.maxEntry);
          }
          const page = await ref.entries(query, ctx);
          const rawItems = Array.isArray(page?.items) ? page.items : [];
          const sorted = [...rawItems].sort((a, b) => Number(a?.id || 0) - Number(b?.id || 0));
          const parsed = sorted.map(parseEntryRecord).filter(Boolean);
          const firstId = sorted.length > 0 && sorted[0]?.id !== undefined ? sorted[0].id : null;
          return reply(true, {
            entries: parsed,
            firstId,
            more: Boolean(page?.more),
          });
        } finally { ref.release?.(); }
      }

      if (op === "request_answer") {
        const ref = await holdAndGet(Request, { request: args.request });
        try { const res = await ref.answer({ answer: args.answer }, ctx); return reply(true, res); }
        finally { ref.release?.(); }
      }

      if (op === "vcs_patch") {
        const ref = await holdAndGet(vcs.Vcs, { session: args.session });
        try {
          const res = await ref.patch({
            at: args.location,
            range: args.range,
            path: args.path,
            previous: args.previous,
          }, ctx);
          return reply(true, res);
        } finally { ref.release?.(); }
      }
      if (op === "vcs_comment") {
        const ref = await holdAndGet(vcs.Vcs, { session: args.session });
        try {
          const res = await ref.comment({ at: args.location, anchor: args.anchor, body: args.body }, ctx);
          return reply(true, res);
        } finally { ref.release?.(); }
      }
      if (op === "vcs_send") {
        const ref = await holdAndGet(vcs.Vcs, { session: args.session });
        try {
          const res = await ref.send({ requestId: crypto.randomUUID() }, ctx);
          return reply(true, res);
        } finally { ref.release?.(); }
      }

      if (op === "vcs_refresh") {
        const existing = subs.get(args.sub);
        if (existing?.refresh) await existing.refresh();
        return reply(true, { ok: true });
      }

      if (op === "session_debug") {
        if (!SessionDebugContract) {
          return reply(true, { overview: null, conversation: null, tasks: null, error: "SessionDebug contract unavailable" });
        }
        const session = args.session;
        if (!session) throw new Error("session is required");
        const convKey = String(args.conversation || "1");
        const timeoutMs = Math.max(1500, Math.min(15000, Number(args.timeoutMs || 5000)));
        const ac = new AbortController();
        const timer = setTimeout(() => ac.abort(new Error("Session info (pi.debug) timed out — is the plugin enabled in /plugins?")), timeoutMs);
        const dbgCtx = typeof v1.withAbortSignal === "function" ? v1.withAbortSignal(ac.signal, ctx) : ctx;
        let ref = null;
        try {
          ref = await client.get(contractOf(SessionDebugContract), { session }, dbgCtx);
          let overview = null;
          let conversation = null;
          let tasks = null;
          let errMsg = null;

          try {
            overview = safeClone(await ref.overview({}, dbgCtx));
          } catch (e) {
            errMsg = e?.message || String(e);
          }
          try {
            conversation = safeClone(await ref.conversation({ conversation: convKey }, dbgCtx));
          } catch (e) {
            if (!errMsg) errMsg = e?.message || String(e);
          }
          try {
            if (ref.tasks && typeof ref.tasks.watch === "function") {
              const tw = await ref.tasks.watch(dbgCtx);
              tasks = safeClone(tw.value ?? ref.tasks.value ?? null);
              await tw.stop?.();
            } else if (ref.tasks && "value" in ref.tasks) {
              tasks = safeClone(ref.tasks.value ?? null);
            }
          } catch (e) {
            if (!errMsg) errMsg = e?.message || String(e);
          }
          return reply(true, { overview, conversation, tasks, error: errMsg });
        } catch (err) {
          const msg = ac.signal.aborted
            ? (ac.signal.reason?.message || "Session info (pi.debug) unavailable — enable 'Session info' in /plugins")
            : String(err?.message || err);
          return reply(true, {
            overview: null,
            conversation: null,
            tasks: null,
            error: msg,
          });
        } finally {
          clearTimeout(timer);
          try { ref?.release?.(); } catch {}
        }
      }

      if (op === "share_list") {
        if (!ShareList) throw new Error("ShareList contract unavailable");
        const concreteWs = await resolveConcreteWorkspace(args.workspace ?? PI_WORKSPACE);
        const ref = await holdAndGet(ShareList, { workspace: concreteWs, thing: String(args.thing || "") });
        let rows = [];
        try {
          if (ref.list) {
            const w = await ref.list.watch(ctx);
            rows = safeClone(w.value?.rows ?? w.value ?? []) || [];
            await w.stop?.();
          }
        } finally {
          try { ref.release?.(); } catch {}
        }
        let here = null;
        if (sessions.SessionHere && concreteWs && !args.thing) {
          let href = null;
          try {
            href = await holdAndGet(sessions.SessionHere, { session: concreteWs });
            if (href.list) {
              const hw = await href.list.watch(ctx);
              here = safeClone(hw.value?.rows ?? hw.value ?? []) || [];
              await hw.stop?.();
            }
          } catch {
            // optional
          } finally {
            try { href?.release?.(); } catch {}
          }
        }
        return reply(true, { rows, here });
      }

      if (op === "take_back_elevation") {
        if (!SessionElevations) throw new Error("SessionElevations contract unavailable");
        const ws = args.session || args.workspace;
        const targetWorkspace = args.targetWorkspace;
        if (!ws || !targetWorkspace) throw new Error("session and targetWorkspace are required");
        const ref = await holdAndGet(SessionElevations, { workspace: ws });
        try {
          await ref.takeBack({ workspace: targetWorkspace }, ctx);
          return reply(true, { ok: true });
        } finally {
          try { ref.release?.(); } catch {}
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
    try { handleCommand(JSON.parse(trimmed)); }
    catch (err) { emit({ event: "error", error: `Bad JSON command: ${err?.message || err}` }); }
  });
  rl.on("close", async () => {
    for (const [, entry] of subs) { try { await entry.stop(); } catch {} }
    try { await client?.close(ctx); } catch {}
    process.exit(0);
  });

  await connect();
}

main().catch((err) => {
  emit({ event: "status", connected: false, error: String(err?.message || err) });
  logErr(err?.stack || String(err));
  process.exit(1);
});
