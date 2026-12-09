"use strict";
// LanAnalyser – Oberfläche (ohne Build-Schritt, reines JavaScript)

const ICONS = {
  router: "🌐", repeater: "📶", switch: "🔀", accesspoint: "📡", pc: "💻", server: "🗄️", nas: "💾",
  printer: "🖨️", phone: "📱", tablet: "📱", tv: "📺", media: "🔊", camera: "📷", smarthome: "💡",
  console: "🎮", plc: "🏭", hypervisor: "🧱", unknown: "❔",
};
const PORT_NAMES = {
  21: "FTP", 22: "SSH", 23: "Telnet", 53: "DNS", 80: "HTTP", 102: "S7", 135: "MS-RPC", 139: "NetBIOS",
  443: "HTTPS", 445: "SMB", 502: "Modbus", 515: "LPD", 548: "AFP", 554: "RTSP", 631: "IPP", 1883: "MQTT",
  2049: "NFS", 3389: "RDP", 5000: "DSM", 5001: "DSM-S", 5353: "mDNS", 5900: "VNC", 5985: "WinRM",
  5986: "WinRM-S", 8006: "Proxmox", 8080: "HTTP-alt", 8123: "HomeAssistant", 8443: "HTTPS-alt",
  9100: "RAW-Druck", 44818: "EtherNet/IP", 49000: "TR-064", 62078: "iDevice",
};

const state = { assets: [], tree: [], settings: null, types: {}, floor: 0, collapsed: new Set(), openAll: null, sort: ["ip", 1] };
const $ = (s, el = document) => el.querySelector(s);
const esc = (s) => String(s ?? "").replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
const icon = (t) => ICONS[t] || ICONS.unknown;
const fmtDate = (s) => (s ? new Date(s).toLocaleString("de-DE", { dateStyle: "short", timeStyle: "short" }) : "–");

async function api(path, opts = {}) {
  const r = await fetch(path, { headers: { "Content-Type": "application/json" }, ...opts,
    body: opts.body && typeof opts.body !== "string" ? JSON.stringify(opts.body) : opts.body });
  if (!r.ok) {
    let msg = r.statusText;
    try { msg = (await r.json()).detail || msg; } catch {}
    throw new Error(typeof msg === "string" ? msg : JSON.stringify(msg));
  }
  return r.json();
}

// ------------------------------------------------------------------ Fritzbox-Fähigkeiten
// ok: true = geht, false = geht nicht (mit Begründung), null = noch nicht geprüft
function cap(key) {
  const c = state.settings?.fritz_caps;
  return (c?.features || []).find((f) => f.key === key) || { ok: null, reason: "", fallback: "" };
}
function unavailCard(title, f, extra = "") {
  return `<h2>${esc(title)}</h2>
    <p class="hint-reason">⚠ ${esc(f.reason || "Nicht verfügbar.")}</p>
    <p class="muted">${esc(f.fallback || "")}${extra}</p>
    <div class="row"><button type="button" class="ghost small" data-fritz-recheck>Fritzbox erneut prüfen</button>
      <button type="button" class="ghost small" data-goto="settings">Fritzbox-Einstellungen</button></div>`;
}
async function refreshCaps() {
  try { state.settings.fritz_caps = await api("/api/fritz"); } catch {}
}
async function fritzRecheck(btn) {
  if (btn) { btn.disabled = true; btn.textContent = "prüfe … (bis 30 s)"; }
  try { state.settings.fritz_caps = await api("/api/fritz/check", { method: "POST" }); }
  catch (e) { if (btn) btn.textContent = "Fehler: " + e.message; }
  renderCaps();
  renderTreeHint();
  capIfacesLoaded = false;
  let v = null;
  try { v = localStorage.getItem("la-view"); } catch {}
  if (v === "capture") { stopCapturePoll(); openCapture(); }
  if (v === "internet") loadInternet();
  if (btn) { btn.disabled = false; btn.textContent = "Fritzbox jetzt prüfen"; }
}
document.addEventListener("click", (e) => {
  const r = e.target.closest("[data-fritz-recheck]");
  if (r) fritzRecheck(r);
  const g = e.target.closest("[data-goto]");
  if (g) show(g.dataset.goto);
});

function renderCaps() {
  const el = $("#fritz-caps");
  const c = state.settings?.fritz_caps;
  if (!el || !c) return;
  let head;
  if (!c.enabled) head = `<p class="muted small">Fritzbox-Abfrage ist aus. LanAnalyser arbeitet nur mit den eigenen Wegen.</p>`;
  else if (!c.checked) head = `<p class="muted small">Noch nicht geprüft. Die Prüfung läuft beim nächsten Scan oder über den Knopf.</p>`;
  else if (!c.reachable) head = `<p class="hint-reason small">⚠ Keine Fritzbox erreichbar${c.error ? " (" + esc(c.error) + ")" : ""}. Die Geräteerkennung läuft trotzdem über die eigenen Wege.</p>`;
  else head = `<p class="small">${esc(c.model || "Fritzbox")} · FRITZ!OS <b>${esc(c.version || c.firmware || "?")}</b>
      ${c.old ? `<span class="warn">– älter als ${esc(c.min_version)}, einige Funktionen fehlen</span>` : `<span class="ok-t">✓</span>`}
      <span class="muted"> · geprüft ${fmtDate(c.checked)}</span></p>`;
  if (c.simulate && c.simulate !== "off") head = `<p class="hint">🧪 Testmodus aktiv: ${esc(c.simulate_label)}</p>` + head;
  el.innerHTML = head + `<ul class="caps-list">${c.features.map((f) => `<li class="${f.ok ? "ok" : f.ok === false ? "no" : "unk"}">
      <span class="ci">${f.ok ? "✓" : f.ok === false ? "✗" : "?"}</span>
      <span><b>${esc(f.label)}</b>${f.ok ? "" : `<br><span class="muted small">${esc(f.reason || "")}${f.ok === false && f.fallback ? " Ersatz: " + esc(f.fallback) : ""}</span>`}</span></li>`).join("")}</ul>`;
}
function renderTestBanner() {
  const c = state.settings?.fritz_caps, el = $("#test-banner");
  if (!el || !c) return;
  el.hidden = !c.simulate || c.simulate === "off";
  if (!el.hidden) el.innerHTML = `🧪 <b>TESTMODUS:</b> ${esc(c.simulate_label)}. Die echte Fritzbox wird dafür (teilweise) nicht abgefragt.
    <button type="button" class="small" id="test-off">Testmodus beenden</button>`;
}
document.addEventListener("click", async (e) => {
  if (!e.target.closest("#test-off")) return;
  state.settings = await api("/api/settings", { method: "PUT", body: { fritz_simulate: "off" } });
  afterSimulateChange();
});
async function afterSimulateChange() {
  renderTestBanner();
  capIfacesLoaded = false;
  // Prüfung läuft im Hintergrund; danach Anzeige aktualisieren
  setTimeout(async () => { await refreshCaps(); renderCaps(); renderTreeHint(); renderTestBanner(); }, 4000);
  setTimeout(async () => { await refreshCaps(); renderCaps(); renderTreeHint(); }, 20000);
  if ($("#settings-form") && document.querySelector("#view-settings.active")) loadSettingsForm();
}

function renderTreeHint() {
  const el = $("#tree-hint");
  if (!el) return;
  const m = cap("mesh");
  el.hidden = m.ok !== false || !state.tree.length;
  if (!el.hidden) el.innerHTML = `ⓘ Mesh-Topologie der Fritzbox nicht verfügbar: ${esc(m.reason)} Geräte ohne SNMP-Switch-Zuordnung hängen deshalb direkt am Router.
    Ziehen eines Geräts auf ein anderes ordnet es von Hand zu.`;
}

// ------------------------------------------------------------------ Navigation
function show(view) {
  document.querySelectorAll("#nav button").forEach((b) => b.classList.toggle("active", b.dataset.view === view));
  document.querySelectorAll(".view").forEach((v) => v.classList.toggle("active", v.id === "view-" + view));
  try { localStorage.setItem("la-view", view); } catch {}
  if (view === "settings") { loadSettingsForm(); refreshCaps().then(renderCaps); loadBackups(); }
  if (view === "scan") loadSchedule();
  if (view === "events") loadEvents();
  if (view === "internet") startInternet(); else stopInternet();
  if (view === "capture") openCapture(); else stopCapturePoll();
}
document.querySelectorAll("#nav button").forEach((b) => b.addEventListener("click", () => show(b.dataset.view)));

async function reload() {
  const [assets, tree] = await Promise.all([api("/api/assets"), api("/api/tree")]);
  state.assets = assets;
  state.tree = tree;
  renderTree();
  renderTreeHint();
  renderTestBanner();
  renderPlan();
  renderList();
  renderStats();
}

function renderStats() {
  const a = state.assets;
  const on = a.filter((x) => x.online).length;
  const weekAgo = Date.now() - 7 * 864e5;
  const fresh = a.filter((x) => x.first_seen && Date.parse(x.first_seen) > weekAgo).length;
  const placed = a.filter((x) => x.floor !== null && x.floor !== undefined).length;
  const last = state.lastScan ? fmtDate(state.lastScan) : "–";
  const nxt = state.nextRun ? fmtDate(state.nextRun.at) : "kein Zeitplan";
  const tiles = [["Geräte", a.length, ""], ["Online", on, "accent"], ["Offline", a.length - on, ""],
    ["Neu (7 Tage)", fresh, ""], ["Platziert", `${placed}/${a.length}`, ""], ["Meldungen", state.unread ?? 0, state.unread ? "warn-v" : ""],
    ["Letzter Scan", last, "small-v"], ["Nächster Scan", nxt, "small-v"]];
  $("#stats").innerHTML = tiles.map(([k, v, c]) => `<div class="stat"><div class="k">${k}</div><div class="v ${c}">${v}</div></div>`).join("");
}

// ------------------------------------------------------------------ 1: Logischer Baum
function matches(n, f) {
  if (!f) return true;
  return [n.name, n.ip, n.vendor, n.model, n.type_label].some((x) => (x || "").toLowerCase().includes(f));
}
function filterTree(nodes, f, showOff) {
  const out = [];
  for (const n of nodes) {
    const kids = filterTree(n.children, f, showOff);
    if ((matches(n, f) && (showOff || n.online)) || kids.length) out.push({ ...n, children: kids });
  }
  return out;
}
function renderTree() {
  const f = $("#tree-filter").value.trim().toLowerCase();
  const nodes = filterTree(state.tree, f, $("#tree-offline").checked);
  const el = $("#tree");
  if (!state.tree.length) {
    el.innerHTML = `<div class="empty">Noch keine Geräte. Starte oben rechts den ersten Scan.</div>`;
    return;
  }
  const rootIds = new Set(state.tree.map((n) => n.id));
  const li = (n, depth) => {
    const has = n.children.length > 0;
    const collapsed = !f && (state.collapsed.has(n.id) || (state.openAll === null && depth >= 1 && !state.collapsed.has(-n.id)));
    const port = n.port && n.port !== "unbekannt" ? `<span class="port" title="Anschluss am übergeordneten Gerät">${esc(n.port)}</span>` : "";
    return `<li><div class="node ${n.online ? "" : "offline"}" data-id="${n.id}" draggable="true" title="Klick: Details · Ziehen: an ein anderes Gerät hängen">
      <span class="caret" data-toggle="${has ? n.id : ""}">${has ? (collapsed ? "▸" : "▾") : ""}</span>
      <span class="dot ${n.online ? "on" : ""}"></span>
      <span class="ico">${icon(n.type)}</span>
      <span class="nm">${esc(n.name)}</span>
      <span class="ip">${esc(n.ip || "")}</span>${port}
      ${has ? `<span class="cnt">${n.children.length} ${n.children.length === 1 ? "Gerät" : "Geräte"}</span>` : ""}
    </div>${has && !collapsed ? `<ul>${n.children.map((c) => li(c, depth + 1)).join("")}</ul>` : ""}</li>`;
  };
  el.innerHTML = `<ul>${nodes.map((n) => li(n, rootIds.has(n.id) ? 0 : 1)).join("")}</ul>`;
}
$("#tree").addEventListener("click", (ev) => {
  const t = ev.target.closest("[data-toggle]");
  if (t && t.dataset.toggle) {
    const id = +t.dataset.toggle;
    const isOpen = t.textContent === "▾";
    // Zustand pro Knoten merken: id = zu, -id = auf
    state.collapsed.delete(id); state.collapsed.delete(-id);
    state.collapsed.add(isOpen ? id : -id);
    renderTree();
    return;
  }
  const n = ev.target.closest(".node");
  if (n) openDrawer(+n.dataset.id);
});
// Ziehen & Ablegen: Gerät an einen anderen Knoten hängen (z. B. hinter einen Switch)
let dragId = null;
$("#tree").addEventListener("dragstart", (e) => {
  const n = e.target.closest(".node");
  if (!n) return;
  dragId = +n.dataset.id;
  e.dataTransfer.effectAllowed = "move";
  e.dataTransfer.setData("text/plain", String(dragId));
  n.classList.add("dragging");
});
$("#tree").addEventListener("dragend", () => {
  dragId = null;
  document.querySelectorAll(".node.dragging, .node.drop").forEach((x) => x.classList.remove("dragging", "drop"));
});
$("#tree").addEventListener("dragover", (e) => {
  const n = e.target.closest(".node");
  if (!n || dragId === null || +n.dataset.id === dragId) return;
  e.preventDefault();
  document.querySelectorAll(".node.drop").forEach((x) => x !== n && x.classList.remove("drop"));
  n.classList.add("drop");
});
$("#tree").addEventListener("dragleave", (e) => {
  const n = e.target.closest(".node");
  if (n && !n.contains(e.relatedTarget)) n.classList.remove("drop");
});
$("#tree").addEventListener("drop", async (e) => {
  const n = e.target.closest(".node");
  if (!n || dragId === null) return;
  e.preventDefault();
  const child = state.assets.find((a) => a.id === dragId), parent = state.assets.find((a) => a.id === +n.dataset.id);
  n.classList.remove("drop");
  const id = dragId;
  dragId = null;
  if (!child || !parent || child.parent_id === parent.id) return;
  const port = prompt(`„${child.display_name}“ an „${parent.display_name}“ hängen.\nPort / Anschluss (optional, z. B. Port 5):`, "");
  if (port === null) return;
  try { await api(`/api/assets/${id}`, { method: "PATCH", body: { parent_id: parent.id, parent_port: port.trim() } }); }
  catch (err) { alert(err.message); return; }
  state.collapsed.delete(parent.id); state.collapsed.add(-parent.id);
  await reload();
});

$("#tree-filter").addEventListener("input", renderTree);
$("#tree-offline").addEventListener("change", renderTree);
$("#tree-expand").addEventListener("click", () => { state.collapsed.clear(); state.openAll = true; renderTree(); });
$("#tree-collapse").addEventListener("click", () => {
  state.collapsed.clear(); state.openAll = null;
  state.assets.forEach((a) => state.collapsed.add(a.id));
  renderTree();
});

// ------------------------------------------------------------------ 2: Physischer Grundriss
const SVGNS = "http://www.w3.org/2000/svg";
function svgPoint(svg, clientX, clientY) {
  const pt = svg.createSVGPoint();
  pt.x = clientX; pt.y = clientY;
  const p = pt.matrixTransform(svg.getScreenCTM().inverse());
  return { x: Math.round(Math.max(20, Math.min(980, p.x))), y: Math.round(Math.max(20, Math.min(680, p.y))) };
}
function floorsList() { return state.settings?.floors?.length ? state.settings.floors : [{ id: 0, name: "Erdgeschoss" }]; }
function floorName(id) { const f = floorsList().find((x) => x.id === id); return f ? f.name : `Etage ${id + 1}`; }
function renderFloorTabs() {
  const floors = floorsList();
  if (!floors.some((f) => f.id === state.floor)) state.floor = floors[0].id;
  $("#floor-tabs").innerHTML = floors.map((f) => {
    const n = state.assets.filter((a) => a.floor === f.id).length;
    return `<button data-floor="${f.id}" class="${f.id === state.floor ? "active" : ""}">${esc(f.name)} <span class="small">(${n})</span></button>`;
  }).join("");
}
$("#floor-tabs").addEventListener("click", (e) => {
  const b = e.target.closest("button");
  if (!b) return;
  state.floor = +b.dataset.floor;
  renderPlan();
});
function renderPlan() {
  renderFloorTabs();
  const svg = $("#plan");
  const pts = (state.settings?.floorplan || [[40, 40], [960, 40], [960, 360], [440, 360], [440, 660], [40, 660]]);
  const placed = state.assets.filter((a) => a.floor === state.floor);
  svg.innerHTML = `
    <defs><pattern id="grid" width="50" height="50" patternUnits="userSpaceOnUse">
      <path d="M50 0H0V50" fill="none" stroke="var(--line)" stroke-width="1"/></pattern></defs>
    <rect width="1000" height="700" fill="url(#grid)"/>
    <polygon class="house" points="${pts.map((p) => p.join(",")).join(" ")}"/>
    <g class="walls">${floorWalls().map((w, i) => `<polyline class="${w.kind === "line" ? "sketch" : "wall"}" data-wall="${i}" points="${w.points.map((p) => p.join(",")).join(" ")}"/>`).join("")}</g>
    ${state.edit ? editOverlay(pts) : ""}
    ${placed.map((a) => `
      <g class="dev ${a.online ? "" : "offline"}" data-id="${a.id}" transform="translate(${a.x},${a.y})">
        <title>${esc(a.display_name)} – ${esc(a.ip || "")} – ${esc(a.type_label)}</title>
        <circle r="20"/>
        <text class="ico" y="1">${icon(a.type)}</text>
        <text class="lbl" y="38">${esc(a.display_name.length > 22 ? a.display_name.slice(0, 21) + "…" : a.display_name)}</text>
      </g>`).join("")}`;
  // Nicht platzierte Geräte
  const f = $("#unplaced-filter").value.trim().toLowerCase();
  const un = state.assets.filter((a) => a.floor === null || a.floor === undefined);
  $("#unplaced-count").textContent = un.length;
  $("#unplaced").innerHTML = un
    .filter((a) => !f || [a.display_name, a.ip, a.vendor, a.type_label].some((x) => (x || "").toLowerCase().includes(f)))
    .map((a) => `<li draggable="true" data-id="${a.id}"><span>${icon(a.type)}</span><span>${esc(a.display_name)}</span><span class="ip">${esc(a.ip || "")}</span></li>`)
    .join("") || `<li class="muted">Alle Geräte sind platziert.</li>`;
}
$("#unplaced-filter").addEventListener("input", renderPlan);
$("#unplaced").addEventListener("dragstart", (e) => {
  const li = e.target.closest("li[data-id]");
  if (li) e.dataTransfer.setData("text/plain", li.dataset.id);
});
$("#unplaced").addEventListener("click", (e) => {
  const li = e.target.closest("li[data-id]");
  if (li) openDrawer(+li.dataset.id);
});
(() => {
  const svg = $("#plan");
  svg.addEventListener("dragover", (e) => { e.preventDefault(); svg.classList.add("dragover"); });
  svg.addEventListener("dragleave", () => svg.classList.remove("dragover"));
  svg.addEventListener("drop", async (e) => {
    e.preventDefault();
    svg.classList.remove("dragover");
    const id = +e.dataTransfer.getData("text/plain");
    if (!id) return;
    const p = svgPoint(svg, e.clientX, e.clientY);
    await api(`/api/placement/${id}`, { method: "PUT", body: { floor: state.floor, ...p } });
    const a = state.assets.find((x) => x.id === id);
    Object.assign(a, { floor: state.floor, ...p });
    renderPlan();
  });
  // Verschieben platzierter Geräte
  let drag = null;
  svg.addEventListener("pointerdown", (e) => {
    if (state.edit) return;
    const g = e.target.closest(".dev");
    if (!g) return;
    drag = { g, id: +g.dataset.id, moved: false, start: svgPoint(svg, e.clientX, e.clientY) };
    svg.setPointerCapture(e.pointerId);
  });
  svg.addEventListener("pointermove", (e) => {
    if (!drag) return;
    const p = svgPoint(svg, e.clientX, e.clientY);
    if (Math.abs(p.x - drag.start.x) + Math.abs(p.y - drag.start.y) > 3) drag.moved = true;
    if (drag.moved) { drag.g.setAttribute("transform", `translate(${p.x},${p.y})`); drag.pos = p; }
  });
  svg.addEventListener("pointerup", async () => {
    if (!drag) return;
    const d = drag; drag = null;
    if (!d.moved) { openDrawer(d.id); return; }
    await api(`/api/placement/${d.id}`, { method: "PUT", body: { floor: state.floor, ...d.pos } });
    Object.assign(state.assets.find((x) => x.id === d.id), { floor: state.floor, ...d.pos });
  });
})();

// ------------------------------------------------------------------ Grundriss-Editor
const DEFAULT_PLAN = [[40, 40], [960, 40], [960, 360], [440, 360], [440, 660], [40, 660]];
const HINTS = {
  move: "Eckpunkte des Umrisses mit der Maus verschieben.",
  outline: "Klick setzt Eckpunkte, Doppelklick (oder Enter) schließt den Umriss. Esc bricht ab.",
  outlineFree: "Mit gedrückter Maustaste den Umriss frei zeichnen; beim Loslassen wird er geschlossen.",
  wall: "Klick setzt Punkte einer Mauer, Doppelklick (oder Enter) beendet sie. Esc bricht ab.",
  lineFree: "Mit gedrückter Maustaste frei zeichnen (dünne Linie, z. B. Tür, Treppe, Möbel).",
  erase: "Mauer oder Linie anklicken, um sie zu löschen.",
};
state.edit = false;
state.tool = "move";
state.draft = null;      // Punkte der gerade entstehenden Linie
state.cursor = null;
state.undo = [];

function floorWalls() { return (state.settings?.walls || {})[String(state.floor)] || []; }
function snap(v) { return Math.round(v / 10) * 10; }
function pointsAttr(pts) { return pts.map((p) => p.join(",")).join(" "); }

function editOverlay(outline) {
  let out = "";
  if (state.tool === "move") {
    out += outline.map((p, i) => `<circle class="vertex" data-vertex="${i}" cx="${p[0]}" cy="${p[1]}" r="9"/>`).join("");
  }
  if (state.draft && state.draft.length) {
    const pts = state.draft.concat(state.cursor && !state.freehand ? [state.cursor] : []);
    const cls = state.tool === "wall" ? "wall preview" : state.tool === "lineFree" ? "sketch preview" : "outline-preview";
    out += `<polyline class="${cls}" points="${pointsAttr(pts)}"/>`;
    out += state.draft.map((p) => `<circle class="draftpt" cx="${p[0]}" cy="${p[1]}" r="4"/>`).join("");
  }
  return out;
}

function pushUndo() {
  state.undo.push(JSON.stringify({ floorplan: state.settings.floorplan, walls: state.settings.walls || {}, placed: placedSnapshot() }));
  if (state.undo.length > 50) state.undo.shift();
}
function placedSnapshot() { return state.assets.filter((a) => a.floor !== null && a.floor !== undefined).map((a) => ({ id: a.id, floor: a.floor, x: a.x, y: a.y })); }
async function savePlan(withPlacements) {
  state.settings = await api("/api/settings", { method: "PUT", body: { floorplan: state.settings.floorplan, walls: state.settings.walls || {} } });
  if (withPlacements) await api("/api/placement", { method: "PUT", body: placedSnapshot() });
}
async function undo() {
  const last = state.undo.pop();
  if (!last) return;
  const u = JSON.parse(last);
  state.settings.floorplan = u.floorplan;
  state.settings.walls = u.walls;
  for (const p of u.placed) Object.assign(state.assets.find((a) => a.id === p.id) || {}, p);
  await savePlan(true);
  renderPlan();
}

// Ramer-Douglas-Peucker: Freihand-Linien glätten und verkleinern
function simplify(pts, eps = 2.5) {
  if (pts.length < 3) return pts;
  const [a, b] = [pts[0], pts[pts.length - 1]];
  const dx = b[0] - a[0], dy = b[1] - a[1], len = Math.hypot(dx, dy) || 1;
  let idx = 0, max = 0;
  for (let i = 1; i < pts.length - 1; i++) {
    const d = Math.abs(dy * pts[i][0] - dx * pts[i][1] + b[0] * a[1] - b[1] * a[0]) / len;
    if (d > max) { max = d; idx = i; }
  }
  if (max <= eps) return [a, b];
  return simplify(pts.slice(0, idx + 1), eps).slice(0, -1).concat(simplify(pts.slice(idx), eps));
}

function nextPoint(p) {
  let q = [snap(p.x), snap(p.y)];
  const last = state.draft && state.draft[state.draft.length - 1];
  if (last && $("#ed-ortho").checked) {
    if (Math.abs(q[0] - last[0]) >= Math.abs(q[1] - last[1])) q[1] = last[1]; else q[0] = last[0];
  }
  return q;
}

async function finishDraft() {
  const d = (state.draft || []).filter((p, i, arr) => i === 0 || p[0] !== arr[i - 1][0] || p[1] !== arr[i - 1][1]);
  const tool = state.tool;
  state.draft = null; state.cursor = null; state.freehand = false;
  if ((tool === "outline" || tool === "outlineFree") && d.length >= 3) {
    pushUndo();
    state.settings.floorplan = tool === "outlineFree" ? simplify(d).map((p) => p.map(Math.round)) : d;
    await savePlan(false);
  } else if ((tool === "wall" || tool === "lineFree") && d.length >= 2) {
    pushUndo();
    const walls = state.settings.walls || (state.settings.walls = {});
    const key = String(state.floor);
    (walls[key] = walls[key] || []).push({ kind: tool === "wall" ? "wall" : "line", points: tool === "lineFree" ? simplify(d, 1.5).map((p) => p.map(Math.round)) : d });
    await savePlan(false);
  }
  renderPlan();
}

// Drehen/Spiegeln: Umriss, Mauern aller Etagen und alle platzierten Geräte gemeinsam, danach auf die Fläche einpassen
async function transformPlan(fn) {
  pushUndo();
  const tf = (p) => fn(p[0] - 500, p[1] - 350);
  const outline = state.settings.floorplan.map(tf);
  const xs = outline.map((p) => p[0]), ys = outline.map((p) => p[1]);
  const [x0, x1, y0, y1] = [Math.min(...xs), Math.max(...xs), Math.min(...ys), Math.max(...ys)];
  const sc = Math.min(920 / (x1 - x0 || 1), 620 / (y1 - y0 || 1));
  const fit = (p) => [Math.round(500 + (p[0] - (x0 + x1) / 2) * sc), Math.round(350 + (p[1] - (y0 + y1) / 2) * sc)];
  const all = (p) => fit(tf(p));
  state.settings.floorplan = state.settings.floorplan.map(all);
  const walls = state.settings.walls || {};
  for (const k of Object.keys(walls)) walls[k] = walls[k].map((w) => ({ ...w, points: w.points.map(all) }));
  for (const a of state.assets) {
    if (a.floor === null || a.floor === undefined) continue;
    const [x, y] = all([a.x, a.y]);
    a.x = Math.max(20, Math.min(980, x)); a.y = Math.max(20, Math.min(680, y));
  }
  await savePlan(true);
  renderPlan();
}

function setEdit(on) {
  state.edit = on;
  state.draft = null;
  $("#plan-editbar").hidden = !on;
  $("#plan-edit").textContent = on ? "Fertig" : "Grundriss bearbeiten";
  $("#plan-edit").classList.toggle("primary", on);
  $("#plan").classList.toggle("editing", on);
  setTool(state.tool);
}
function setTool(t) {
  state.tool = t; state.draft = null; state.cursor = null;
  document.querySelectorAll("#plan-tools button").forEach((b) => b.classList.toggle("active", b.dataset.tool === t));
  $("#plan-hint").textContent = HINTS[t];
  $("#plan").dataset.tool = t;
  renderPlan();
}
$("#plan-edit").addEventListener("click", () => setEdit(!state.edit));
$("#plan-tools").addEventListener("click", (e) => { const b = e.target.closest("button[data-tool]"); if (b) setTool(b.dataset.tool); });
$("#ed-rotate").addEventListener("click", () => transformPlan((x, y) => [-y, x]));
$("#ed-flip-h").addEventListener("click", () => transformPlan((x, y) => [-x, y]));
$("#ed-flip-v").addEventListener("click", () => transformPlan((x, y) => [x, -y]));
$("#ed-undo").addEventListener("click", undo);
$("#ed-reset").addEventListener("click", async () => {
  if (!confirm("Umriss auf die L-Form zurücksetzen? Mauern und Geräte bleiben.")) return;
  pushUndo(); state.settings.floorplan = DEFAULT_PLAN.map((p) => [...p]); await savePlan(false); renderPlan();
});
$("#ed-clear").addEventListener("click", async () => {
  if (!floorWalls().length || !confirm("Alle Mauern und Linien dieser Etage löschen?")) return;
  pushUndo(); state.settings.walls[String(state.floor)] = []; await savePlan(false); renderPlan();
});

(() => {
  const svg = $("#plan");
  let vdrag = null;
  let lastClick = { t: 0, x: 0, y: 0 };
  svg.addEventListener("pointerdown", (e) => {
    if (!state.edit) return;
    e.preventDefault();  // keine Textauswahl/Drag-Geste des Browsers, die die Zeichnung abbricht
    const p = svgPoint(svg, e.clientX, e.clientY);
    if (state.tool === "move") {
      const v = e.target.closest("[data-vertex]");
      if (v) { pushUndo(); vdrag = +v.dataset.vertex; svg.setPointerCapture(e.pointerId); }
      return;
    }
    if (state.tool === "erase") {
      const w = e.target.closest("[data-wall]");
      if (w) {
        pushUndo();
        state.settings.walls[String(state.floor)].splice(+w.dataset.wall, 1);
        savePlan(false).then(renderPlan);
      }
      return;
    }
    if (state.tool === "outlineFree" || state.tool === "lineFree") {
      state.freehand = true;
      state.draft = [[p.x, p.y]];
      svg.setPointerCapture(e.pointerId);
      renderPlan();
      return;
    }
    // Punkt-Werkzeuge (Umriss, Mauer); Doppelklick selbst erkennen, weil das SVG bei jedem Klick neu gezeichnet wird
    const now = Date.now();
    if (state.draft && state.draft.length && now - lastClick.t < 400 && Math.hypot(e.clientX - lastClick.x, e.clientY - lastClick.y) < 8) {
      lastClick = { t: 0, x: 0, y: 0 };
      finishDraft();
      return;
    }
    lastClick = { t: now, x: e.clientX, y: e.clientY };
    state.draft = state.draft || [];
    state.draft.push(nextPoint(p));
    renderPlan();
  });
  svg.addEventListener("pointermove", (e) => {
    if (!state.edit) return;
    const p = svgPoint(svg, e.clientX, e.clientY);
    if (vdrag !== null) {
      state.settings.floorplan[vdrag] = [snap(p.x), snap(p.y)];
      svg.querySelector(".house").setAttribute("points", pointsAttr(state.settings.floorplan));
      const c = svg.querySelector(`[data-vertex="${vdrag}"]`);
      c.setAttribute("cx", snap(p.x)); c.setAttribute("cy", snap(p.y));
      return;
    }
    if (state.freehand && state.draft) {
      const last = state.draft[state.draft.length - 1];
      if (Math.hypot(p.x - last[0], p.y - last[1]) > 3) { state.draft.push([p.x, p.y]); renderPlan(); }
      return;
    }
    if (state.draft && state.draft.length) { state.cursor = nextPoint(p); renderPlan(); }
  });
  svg.addEventListener("pointercancel", () => { if (state.freehand) finishDraft(); vdrag = null; });
  svg.addEventListener("pointerup", () => {
    if (vdrag !== null) { vdrag = null; savePlan(false); return; }
    if (state.freehand) finishDraft();
  });
  document.addEventListener("keydown", (e) => {
    if (!state.edit) return;
    if (e.key === "Enter" && state.draft) finishDraft();
    if (e.key === "Escape" && state.draft) { state.draft = null; state.cursor = null; renderPlan(); e.stopPropagation(); }
    if ((e.ctrlKey || e.metaKey) && e.key === "z") { e.preventDefault(); undo(); }
  });
})();

// ------------------------------------------------------------------ Geräteliste
const COLS = [
  ["online", "", (a) => `<span class="dot ${a.online ? "on" : ""}"></span>`],
  ["display_name", "Name", (a) => `${icon(a.type)} ${esc(a.display_name)}`],
  ["type_label", "Typ", (a) => esc(a.type_label)],
  ["ip", "IP", (a) => esc(a.ip || "")],
  ["mac", "MAC", (a) => esc(a.mac || "")],
  ["vendor", "Hersteller", (a) => esc(a.vendor || "")],
  ["model", "Modell", (a) => esc(a.model || "")],
  ["conn_type", "Verbindung", (a) => esc(a.conn_type || "")],
  ["last_seen", "Zuletzt gesehen", (a) => fmtDate(a.last_seen)],
];
function ipNum(ip) { return ip ? ip.split(".").reduce((s, x) => s * 256 + +x, 0) : Infinity; }
function renderList() {
  const t = $("#list");
  const [key, dir] = state.sort;
  t.tHead.innerHTML = `<tr>${COLS.map(([k, l]) => `<th data-k="${k}">${l}${k === key ? (dir > 0 ? " ▴" : " ▾") : ""}</th>`).join("")}</tr>`;
  const f = $("#list-filter").value.trim().toLowerCase();
  const rows = state.assets
    .filter((a) => !f || COLS.some(([k]) => String(a[k] ?? "").toLowerCase().includes(f)))
    .sort((a, b) => {
      const va = key === "ip" ? ipNum(a.ip) : (a[key] ?? ""), vb = key === "ip" ? ipNum(b.ip) : (b[key] ?? "");
      return (va > vb ? 1 : va < vb ? -1 : 0) * dir;
    });
  t.tBodies[0].innerHTML = rows.map((a) => `<tr data-id="${a.id}">${COLS.map(([, , fn]) => `<td>${fn(a)}</td>`).join("")}</tr>`).join("");
  $("#list-count").textContent = `${rows.length} von ${state.assets.length} Geräten, ${state.assets.filter((a) => a.online).length} online`;
}
$("#list").addEventListener("click", (e) => {
  const th = e.target.closest("th");
  if (th) {
    state.sort = [th.dataset.k, state.sort[0] === th.dataset.k ? -state.sort[1] : 1];
    renderList();
    return;
  }
  const tr = e.target.closest("tr[data-id]");
  if (tr) openDrawer(+tr.dataset.id);
});
$("#list-filter").addEventListener("input", renderList);

// ------------------------------------------------------------------ SNMP-Details
function fmtUptime(sec) {
  if (!sec && sec !== 0) return "";
  const d = Math.floor(sec / 86400), h = Math.floor((sec % 86400) / 3600);
  return d ? `${d} Tage ${h} h` : `${h} h ${Math.floor((sec % 3600) / 60)} min`;
}
const SUPPLY_COLORS = { black: "#222", schwarz: "#222", cyan: "#00a3e0", magenta: "#d6006e", yellow: "#f2c200", gelb: "#f2c200" };
function supplyColor(sup) {
  const t = ((sup.color || "") + " " + (sup.name || "")).toLowerCase();
  for (const [k, v] of Object.entries(SUPPLY_COLORS)) if (t.includes(k)) return v;
  return "var(--accent)";
}
function snmpSection(a, sn, kv) {
  const sys = sn.system || {}, ent = sn.entity || {}, prt = sn.printer;
  let h = `<h4>SNMP</h4>${kv([
    ["Systemname", esc(sys.name)], ["Beschreibung", esc(sys.descr)], ["Hersteller (SNMP)", esc(sys.vendor)],
    ["Modell", esc(ent.model)], ["Seriennummer", esc(ent.serial)], ["Firmware", esc(ent.firmware || ent.software)],
    ["Standort", esc(sys.location)], ["Kontakt", esc(sys.contact)], ["Laufzeit", fmtUptime(sys.uptime_s)],
    ["CPU-Last", sn.cpu_percent !== undefined && sn.cpu_percent !== null ? sn.cpu_percent + " %" : ""],
    ["Arbeitsspeicher", sn.ram ? `${sn.ram.used_mb} von ${sn.ram.total_mb} MB belegt` : ""],
  ])}`;
  if (prt) {
    h += `<h4>Drucker</h4>`;
    h += prt.supplies.map((x) => {
      const pct = typeof x.percent === "number" ? x.percent : null;
      return `<div class="supply"><span>${esc(x.name)}</span>
        <div class="sbar"><div style="width:${pct ?? 100}%;background:${supplyColor(x)};${pct === null ? "opacity:.3" : ""}"></div></div>
        <span class="small">${pct !== null ? pct + " %" : x.percent === "ok" ? "vorhanden" : "–"}</span></div>`;
    }).join("");
    h += kv([["Seitenzähler", prt.page_count != null ? prt.page_count.toLocaleString("de-DE") : ""], ["Seriennummer", esc(prt.serial)],
             ["Anzeige", esc((prt.display || []).join(" · "))],
             ["Störungen", prt.errors?.length ? `<span class="warn">${esc(prt.errors.join(", "))}</span>` : "keine"],
             ["Meldungen", esc((prt.alerts || []).join(" · "))]]);
    if (prt.trays?.length) {
      h += `<table class="grid mini"><thead><tr><th>Schacht</th><th>Papier</th><th>Füllstand</th></tr></thead><tbody>${prt.trays.map((t) =>
        `<tr><td>${esc(t.name)}</td><td>${esc(t.media || "")}</td><td>${t.capacity && typeof t.level === "number" ? `${t.level} / ${t.capacity}` : esc(t.level ?? "")}</td></tr>`).join("")}</tbody></table>`;
    }
  }
  const phys = (sn.interfaces || []).filter((i) => [6, 62, 69, 117].includes(i.type));
  if (sn.fdb && phys.length) {
    const kids = {};
    state.assets.filter((x) => x.parent_id === a.id && x.link_source === "snmp").forEach((x) => (kids[x.parent_port] = kids[x.parent_port] || []).push(x));
    const lldp = {};
    (sn.lldp || []).forEach((n) => (lldp[n.local_port] = lldp[n.local_port] || []).push(n));
    const counts = {};
    Object.values(sn.fdb).forEach((e) => (counts[e.port] = (counts[e.port] || 0) + 1));
    h += `<h4>Ports (${phys.filter((i) => i.up).length} von ${phys.length} aktiv)</h4>
      <div class="table-wrap"><table class="grid mini"><thead><tr><th></th><th>Port</th><th>Mbit/s</th><th>VLAN</th><th>Angeschlossen</th></tr></thead><tbody>${phys.map((i) => {
        const dev = (kids[i.name] || []).map((x) => `<a href="#" data-open="${x.id}">${esc(x.display_name)}</a>`);
        const devNames = new Set((kids[i.name] || []).map((x) => (x.display_name || "").toLowerCase()));
        const nb = (lldp[i.name] || lldp[i.descr] || []).map((n) => devNames.has((n.remote_name || "").toLowerCase())
          ? `<span class="muted small">LLDP: ${esc(n.remote_port || "")}</span>` : `${esc(n.remote_name)}${n.remote_port ? " (" + esc(n.remote_port) + ")" : ""}`);
        const more = !dev.length && counts[i.name] ? `<span class="muted">${counts[i.name]} MAC${counts[i.name] > 1 ? "s" : ""}</span>` : "";
        return `<tr><td><span class="dot ${i.up ? "on" : ""}"></span></td><td title="${esc(i.descr || "")}">${esc(i.name)}${i.alias ? `<div class="muted small">${esc(i.alias)}</div>` : ""}</td>
          <td>${i.up && i.speed_mbit ? i.speed_mbit : ""}</td><td>${esc(sn.pvid?.[i.name] ?? "")}</td>
          <td class="wrap">${[...dev, ...nb].join(", ") || more}</td></tr>`;
      }).join("")}</tbody></table></div>`;
  }
  if (sn.vlans?.length) h += `<h4>VLANs</h4><div class="chips">${sn.vlans.map((v) => `<span class="chip">${v.id} ${esc(v.name || "")}</span>`).join("")}</div>`;
  if (sn.lldp?.length) h += `<h4>LLDP-Nachbarn</h4><table class="grid mini"><thead><tr><th>Eigener Port</th><th>Nachbar</th><th>Dessen Port</th></tr></thead><tbody>${sn.lldp.map((n) =>
    `<tr><td>${esc(n.local_port)}</td><td>${esc(n.remote_name || n.remote_chassis)}</td><td>${esc(n.remote_port)}</td></tr>`).join("")}</tbody></table>`;
  if (sn.ip_addresses?.length > 1 || sn.routes?.length) {
    h += `<details><summary>IP-Adressen und Routing-Tabelle (${(sn.routes || []).length} Routen)</summary>
      ${(sn.ip_addresses || []).map((x) => `<div class="small">${esc(x.ip)} / ${esc(x.mask)} – ${esc(x.if || "")}</div>`).join("")}
      <table class="grid mini"><thead><tr><th>Ziel</th><th>Next Hop</th><th>Interface</th><th>Art</th></tr></thead><tbody>${(sn.routes || []).map((r) =>
        `<tr><td>${esc(r.dest)}</td><td>${esc(r.next_hop)}</td><td>${esc(r.if || "")}</td><td>${esc(r.proto)}</td></tr>`).join("")}</tbody></table></details>`;
  }
  return h;
}
$("#drawer-body").addEventListener("click", (e) => {
  const l = e.target.closest("[data-open]");
  if (l) { e.preventDefault(); openDrawer(+l.dataset.open); }
});

// ------------------------------------------------------------------ Windows-Details
function table(cols, rows, id) {
  return `<div class="table-wrap"><table class="grid mini" ${id ? `id="${id}"` : ""}><thead><tr>${cols.map((c) => `<th>${c}</th>`).join("")}</tr></thead>
    <tbody>${rows.map((r) => `<tr>${r.map((c) => `<td class="wrap">${c ?? ""}</td>`).join("")}</tr>`).join("")}</tbody></table></div>`;
}
function sect(title, body, open = false) { return body ? `<details ${open ? "open" : ""}><summary>${title}</summary>${body}</details>` : ""; }
const yes = (v) => (v === true ? "ja" : v === false ? "nein" : "");
function windowsSection(a, w, kv) {
  const s = w.system || {}, b = w.bios || {}, o = w.os || {}, m = w.memory || {}, lic = w.licenses || {};
  const ramGb = s.total_ram_bytes ? (s.total_ram_bytes / 2 ** 30).toFixed(1) + " GB" : "";
  let h = "";
  h += sect("Hardware", kv([
    ["Hersteller", esc(s.manufacturer)], ["Modell", esc(s.model)], ["Seriennummer", esc(s.serial)], ["UUID", esc(s.uuid)],
    ["Domäne / Arbeitsgruppe", esc(s.part_of_domain ? s.domain + " (Domäne)" : s.workgroup)],
    ["Prozessor", (w.cpu || []).map((c) => `${esc(c.name)}<div class="muted small">${c.cores} Kerne / ${c.threads} Threads, ${c.max_mhz} MHz</div>`).join("")],
    ["Arbeitsspeicher", `${ramGb}${m.modules ? ` · ${m.modules.length} von ${m.slots_total || "?"} Steckplätzen belegt` : ""}`],
    ["Mainboard", esc([b.board_vendor, b.board_product].filter(Boolean).join(" "))], ["Mainboard-Seriennr.", esc(b.board_serial)],
    ["BIOS", esc([b.vendor, b.version].filter(Boolean).join(" "))], ["BIOS-Datum", esc((b.release_date || "").slice(0, 10))],
    ["Grafik", (w.gpu || []).map((g) => `${esc(g.name)}${g.resolution ? ` <span class="muted small">${esc(g.resolution)}</span>` : ""}`).join("<br>")],
  ]) + (m.modules?.length ? table(["Steckplatz", "Größe", "Typ", "Takt", "Hersteller / Teilenr."], m.modules.map((x) =>
    [esc(x.slot), x.size_gb + " GB", esc(x.type || ""), (x.configured_mhz || x.speed_mhz || "") + " MHz", esc([x.manufacturer, x.part_number].filter(Boolean).join(" "))])) : ""), true);
  const smartBad = (w.smart || []).filter((x) => x.predict_failure);
  h += sect(`Datenträger${smartBad.length ? ' <span class="warn">SMART-Warnung</span>' : ""}`,
    table(["Laufwerk", "Größe", "Art", "Zustand", "Seriennr."], (w.disks || []).map((d) => [esc(d.model), d.size_gb + " GB",
      esc([d.media, d.bus].filter((x) => x && x !== "Unspecified").join(" / ")),
      esc(d.health || d.status) + (d.temperature_c ? ` · ${d.temperature_c} °C` : "") + (d.wear_percent != null ? ` · Verschleiß ${d.wear_percent} %` : ""), esc(d.serial)])) +
    table(["Partition", "Dateisystem", "Größe", "Frei"], (w.volumes || []).map((v) => [esc(v.drive + (v.label ? " " + v.label : "")), esc(v.fs), v.size_gb + " GB",
      `${v.free_gb} GB <div class="sbar small-bar"><div style="width:${Math.round(100 - (100 * v.free_gb) / (v.size_gb || 1))}%;background:${v.free_gb / (v.size_gb || 1) < 0.1 ? "var(--warn)" : "var(--accent)"}"></div></div>`])) +
    (w.errors?.smart ? `<p class="muted small">SMART: ${esc(w.errors.smart)}</p>` : ""));
  h += sect(`Monitore und Peripherie (${(w.monitors || []).length + (w.peripherals || []).length})`,
    table(["Monitor", "Seriennr.", "Baujahr"], (w.monitors || []).map((x) => [esc([x.manufacturer, x.model].filter(Boolean).join(" ")), esc(x.serial), x.year ? `${x.year}${x.week ? " / KW " + x.week : ""}` : ""])) +
    table(["Klasse", "Gerät", "Hersteller"], (w.peripherals || []).map((x) => [esc(x.class), esc(x.name), esc(x.manufacturer)])));
  h += sect("Betriebssystem", kv([
    ["System", esc(o.caption)], ["Version", esc([o.display_version, o.version].filter(Boolean).join(" · "))],
    ["Build", esc(o.build + (o.ubr ? "." + o.ubr : ""))], ["Edition", esc(o.edition)], ["Architektur", esc(o.architecture)],
    ["Installiert am", fmtDate(o.install_date)], ["Letzter Start", fmtDate(o.last_boot)], ["Sprache", esc(o.language)],
  ]) + table(["Netzwerkkarte", "IP / Maske", "Gateway / DNS", "MAC"], (w.network || []).map((n) => [esc(n.name) + (n.dhcp ? ' <span class="muted small">DHCP</span>' : ""),
      esc((n.ip || []).filter((x) => !x.includes(":")).join(", ")) + `<div class="muted small">${esc((n.subnet || []).filter((x) => x.includes(".")).join(", "))}</div>`,
      esc((n.gateway || []).join(", ")) + `<div class="muted small">${esc((n.dns || []).join(", "))}</div>`, esc(n.mac)])) +
    ((w.connections || []).length ? `<p class="muted small">${w.connections.length} aktive Verbindungen</p>` + table(["Prozess", "Gegenstelle"], w.connections.slice(0, 40).map((c) => [esc(c.process), esc(c.remote)])) : ""));
  const ch = w.changes;
  h += sect(`Software (${(w.software || []).length})${ch && (ch.added.length + ch.removed.length + ch.updated.length) ? ` <span class="badge">${ch.added.length + ch.removed.length + ch.updated.length} Änderungen</span>` : ""}`,
    (ch && (ch.added.length || ch.removed.length || ch.updated.length) ? `<div class="changes">Seit ${fmtDate(ch.since)}:
      ${ch.added.map((x) => `<div class="add">+ ${esc(x)}</div>`).join("")}${ch.removed.map((x) => `<div class="del">− ${esc(x)}</div>`).join("")}${ch.updated.map((x) => `<div>↑ ${esc(x)}</div>`).join("")}</div>` : "") +
    `<input type="search" placeholder="Software filtern …" data-filter="sw-${a.id}" class="filter">` +
    table(["Name", "Version", "Hersteller", "Installiert"], (w.software || []).map((x) => [esc(x.name) + (x.location ? `<div class="muted small">${esc(x.location)}</div>` : ""), esc(x.version), esc(x.publisher),
      x.install_date && /^\d{8}$/.test(x.install_date) ? `${x.install_date.slice(6)}.${x.install_date.slice(4, 6)}.${x.install_date.slice(0, 4)}` : esc(x.install_date || "")]), `sw-${a.id}`));
  const miss = w.missing_updates;
  h += sect(`Updates (${(w.hotfixes || []).length} installiert${miss ? `, <span class="${miss.length ? "warn" : ""}">${miss.length} fehlen</span>` : ""})`,
    (miss ? (miss.length ? table(["Fehlendes Update", "KB", "Schwere"], miss.map((u) => [esc(u.title), esc(u.kb), esc(u.severity || (u.security ? "Sicherheit" : ""))])) : "<p>Keine fehlenden Updates gefunden.</p>")
      : `<p class="muted small">Fehlende Updates werden nur gesucht, wenn das in den Einstellungen eingeschaltet ist.</p>`) +
    table(["Hotfix", "Art", "Installiert"], (w.hotfixes || []).map((x) => [esc(x.id), esc(x.description), esc((x.installed_on || "").slice(0, 10))])) +
    ((w.update_history || []).length ? `<p class="muted small">Letzte Update-Vorgänge</p>` + table(["Update", "Datum", "Ergebnis"], w.update_history.slice(0, 25).map((x) => [esc(x.title), fmtDate(x.date), esc(x.result)])) : ""));
  h += sect("Lizenzen", kv([["Windows-Key (BIOS/OEM)", `<code>${esc(lic.windows_oem_key || "")}</code>`], ["Windows-Key (Registry)", `<code>${esc(lic.windows_registry_key || "")}</code>`]]) +
    table(["Produkt", "Teil-Key", "Status", "Kanal"], (lic.products || []).map((x) => [esc(x.name), `<code>…${esc(x.partial_key)}</code>`, esc(x.status), esc(x.channel)])) +
    `<p class="muted small">Office ab 2016/Microsoft 365 speichert nur die letzten 5 Zeichen des Keys. „Registry“-Keys wie VK7JG-… sind generische Keys bei digitaler Lizenz.</p>`);
  const def = w.defender || {};
  const bl = w.bitlocker || [];
  h += sect("Sicherheit", table(["Virenschutz", "Aktiv", "Aktuell"], (w.antivirus || []).map((x) => [esc(x.name), yes(x.enabled), yes(x.up_to_date)])) +
    kv([["Defender Echtzeitschutz", yes(def.realtime)], ["Signaturen", def.signature_version ? `${esc(def.signature_version)} (${def.signature_age_days} Tage alt)` : ""],
        ["Letzter Schnellscan", fmtDate(def.last_quick_scan)], ["Manipulationsschutz", yes(def.tamper_protection)],
        ["Firewall", (w.firewall || []).map((f) => `${esc(f.profile)}: ${f.enabled ? "an" : '<span class="warn">aus</span>'}`).join(" · ")],
        ["TPM", w.tpm ? `${w.tpm.present ? "vorhanden" : "nicht vorhanden"}${w.tpm.version ? " (" + esc(String(w.tpm.version).split(",")[0]) + ")" : ""}` : ""],
        ["Secure Boot", yes(w.secure_boot)]]) +
    (bl.length ? table(["Laufwerk", "BitLocker", "Verschlüsselt"], bl.map((v) => [esc(v.drive), esc(v.protection), (v.percent ?? "") + " %"])) +
      (bl.some((v) => (v.recovery_keys || []).some((k) => k.stored)) ? `<button id="bl-show">Wiederherstellungsschlüssel anzeigen</button><div id="bl-keys" class="small"></div>` : "")
      : w.errors?.bitlocker ? `<p class="muted small">BitLocker: nur mit Adminrechten lesbar.</p>` : ""));
  const run = (w.services || []).filter((x) => x.state === "Running");
  h += sect(`Autostart (${(w.autostart || []).length}) und Dienste (${run.length} laufen)`,
    table(["Autostart", "Befehl", "Ort"], (w.autostart || []).map((x) => [esc(x.name), `<span class="small">${esc(x.command)}</span>`, esc(x.location)])) +
    `<input type="search" placeholder="Dienste filtern …" data-filter="svc-${a.id}" class="filter">` +
    table(["Dienst", "Status", "Start"], (w.services || []).map((x) => [esc(x.display) + `<div class="muted small">${esc(x.name)}</div>`, x.state === "Running" ? "läuft" : esc(x.state), esc(x.start)]), `svc-${a.id}`));
  h += sect("Benutzer", kv([["Angemeldet", esc((w.logged_on || []).map((u) => u.user).join(", "))],
      ["Zuletzt aktiv", esc((w.profiles || [])[0] ? `${w.profiles[0].user} (${fmtDate(w.profiles[0].last_use)})` : "")]]) +
    table(["Lokales Konto", "Aktiv", "Letzte Anmeldung"], (w.local_users || []).map((u) => [esc(u.name) + (u.description ? `<div class="muted small">${esc(u.description)}</div>` : ""), yes(u.enabled), fmtDate(u.last_logon)])) +
    table(["Gruppe", "Mitglieder"], (w.local_groups || []).map((g) => [esc(g.name), esc((g.members || []).join(", "))])) +
    table(["Profil", "Zuletzt benutzt"], (w.profiles || []).map((p) => [esc(p.user), fmtDate(p.last_use)])));
  const ev = w.events || [];
  h += sect(`Ereignisse der letzten 7 Tage (${ev.filter((e) => e.level && !/warn/i.test(e.level)).length} Fehler, ${ev.filter((e) => /warn/i.test(e.level || "")).length} Warnungen)`,
    table(["Zeit", "Quelle", "Meldung"], ev.map((e) => [fmtDate(e.time), `${esc(e.source)}<div class="muted small">${esc(e.level)} · ${e.id}</div>`, `<span class="small">${esc(e.message)}</span>`])));
  const errs = Object.entries(w.errors || {}).filter(([k]) => !["smart", "bitlocker"].includes(k));
  if (errs.length) h += sect(`Nicht lesbar (${errs.length})`, errs.map(([k, v]) => `<div class="small"><b>${esc(k)}</b>: ${esc(v)}</div>`).join(""));
  return h;
}

// ------------------------------------------------------------------ Online-Verlauf (eigene Scans)
function renderPresence(p) {
  const el = $("#dev-presence");
  if (!el || !p) return;
  if (!p.scans) {
    el.innerHTML = `<h4>Online-Verlauf</h4><p class="muted small">Noch keine Daten. LanAnalyser merkt sich ab jetzt bei jedem Scan, welche Geräte da sind.
      So bleiben auch Geräte bekannt, die gerade offline sind, ganz ohne Fritzbox.</p>`;
    return;
  }
  const bars = p.days.map((d) => {
    const r = d.scans ? d.seen / d.scans : null;
    const h = r === null ? 4 : Math.max(4, Math.round(r * 36));
    const cls = r === null ? "none" : r === 0 ? "zero" : "";
    const day = new Date(d.day + "T12:00").toLocaleDateString("de-DE", { weekday: "short", day: "2-digit", month: "2-digit" });
    return `<div class="pb ${cls}" title="${day}: ${d.scans ? `in ${d.seen} von ${d.scans} Scans gesehen` : "kein Scan"}"><i style="height:${h}px"></i></div>`;
  }).join("");
  el.innerHTML = `<h4>Online-Verlauf (letzte 14 Tage, eigene Scans)</h4>
    <div class="presence">${bars}</div>
    <p class="muted small">In ${p.seen} von ${p.scans} Scans gesehen (${Math.round((p.ratio || 0) * 100)} %) · zuletzt gesehen ${fmtDate(p.last_seen)}.
      Dafür braucht es keine Fritzbox; je öfter gescannt wird (Zeitplan), desto genauer.</p>`;
}

// ------------------------------------------------------------------ Detailansicht
async function openDrawer(id) {
  const a = await api(`/api/assets/${id}`);
  const d = a.snapshots.discovery?.data || {};
  const fritz = a.snapshots.fritzbox?.data;
  const sn = a.snapshots.snmp?.data;
  const win = a.snapshots.windows?.data;
  const canWin = win || a.type === "pc" || a.type === "server" || (d.ports || []).includes(5985) || a.is_self;
  const parentOpts = state.assets
    .filter((x) => x.id !== id)
    .sort((x, y) => x.display_name.localeCompare(y.display_name))
    .map((x) => `<option value="${x.id}" ${a.link_source === "manual" && x.id === a.parent_id ? "selected" : ""}>${esc(x.display_name)} ${x.ip ? "(" + esc(x.ip) + ")" : ""}</option>`)
    .join("");
  const kv = (pairs) => `<div class="kv">${pairs.filter(([, v]) => v !== null && v !== undefined && v !== "").map(([k, v]) => `<div>${k}</div><div>${v}</div>`).join("")}</div>`;
  const nm = d.names || {};
  const ssdpDesc = d.ssdp?.description || {};
  $("#drawer-body").innerHTML = `
    <h2><span>${icon(a.type)}</span>${esc(a.display_name)}</h2>
    <div class="muted"><span class="dot ${a.online ? "on" : ""}" style="display:inline-block"></span> ${a.online ? "online" : "offline"} · zuletzt gesehen ${fmtDate(a.last_seen)}</div>

    <h4>Übersicht</h4>
    ${kv([["Typ", esc(a.type_label)], ["Hersteller", esc(a.vendor)], ["Modell", esc(a.model)], ["Seriennummer", esc(a.serial)],
          ["Firmware", esc(a.firmware)], ["Betriebssystem", esc(a.os)], ["Arbeitsgruppe", esc(a.workgroup)],
          ["Zuerst gesehen", fmtDate(a.first_seen)], ["Dieser Rechner", a.is_self ? "ja" : ""]])}

    <h4>Netzwerk</h4>
    ${a.interfaces.map((i) => kv([["IP", esc(i.ip)], ["MAC", esc(i.mac)], ["MAC-Hersteller", esc(i.vendor)],
        ["Verbindung", i.conn_type ? esc(i.conn_type) : cap("wlan").ok === false ? `<span class="muted" title="${esc(cap("wlan").reason)}">unbekannt (LAN/WLAN liefert nur die Fritzbox ab ${esc(state.settings?.fritz_caps?.min_version || "FRITZ!OS 8.40")}; bei Windows-Rechnern kommt es aus dem Inventar)</span>` : ""]])).join("<hr>")}
    ${kv([["Angeschlossen an", a.parent_id ? esc(state.assets.find((x) => x.id === a.parent_id)?.display_name) + (a.parent_port ? " · " + esc(a.parent_port) : "") : "–"],
          ["Quelle", { "fritzbox-mesh": "Fritzbox-Mesh", snmp: "Switch-MAC-Tabelle (SNMP)", gateway: "Annahme: direkt am Router", manual: "von Hand" }[a.link_source] || ""]])}
    ${d.ports?.length ? `<h4>Offene Ports</h4><div class="chips">${d.ports.map((p) => `<span class="chip">${p} ${PORT_NAMES[p] || ""}</span>`).join("")}</div>` : ""}

    <h4>Gefundene Namen</h4>
    ${kv([["Fritzbox", esc(nm.fritzbox)], ["NetBIOS", esc(nm.netbios)], ["mDNS", esc(nm.mdns)], ["UPnP", esc(nm.upnp)], ["DNS", esc(nm.dns)]])}
    ${d.mdns?.services?.length ? `<h4>mDNS-Dienste</h4><div class="chips">${d.mdns.services.map((s) => `<span class="chip">${esc(s)}</span>`).join("")}</div>` : ""}
    ${Object.keys(ssdpDesc).length ? `<h4>UPnP-Beschreibung</h4>${kv(Object.entries(ssdpDesc).map(([k, v]) => [esc(k), esc(v)]))}` : ""}
    ${fritz ? `<h4>Fritzbox</h4>${kv([["Modell", esc(fritz.model)], ["Firmware", esc(fritz.firmware)], ["Seriennummer", esc(fritz.serial)],
              ["Laufzeit", fritz.uptime_s ? Math.round(fritz.uptime_s / 3600) + " h" : ""], ["WAN-IP", esc(fritz.wan_ip)], ["WAN-Status", esc(fritz.wan_status)]])}` : ""}

    ${sn ? snmpSection(a, sn, kv) : ""}
    ${canWin ? `<h4>Windows-Inventar</h4><div class="row"><button id="win-run">${win ? "Neu abrufen" : "Inventar abrufen"}</button>
      <span class="muted small" id="win-state">${win ? "Stand " + fmtDate(win.collected_at) + (win.mode === "remote" ? " (WinRM)" : " (lokal)") + (win.run_as && !win.run_as.admin ? " · ohne Adminrechte" : "") : ""}</span></div>` : ""}
    ${win ? windowsSection(a, win, kv) : ""}
    <div id="dev-presence"></div>
    <div id="dev-events"></div>

    <h4>Bearbeiten</h4>
    <label>Eigener Name <input id="ed-name" value="${esc(a.custom_name || "")}" placeholder="${esc(a.name || "")}"></label>
    <label>Typ <select id="ed-type">${Object.entries(state.types).map(([k, v]) => `<option value="${k}" ${k === a.type ? "selected" : ""}>${icon(k)} ${esc(v)}</option>`).join("")}</select></label>
    <label>Hängt an (logische Ansicht) <select id="ed-parent"><option value="">– automatisch${a.link_source !== "manual" && a.parent_id ? " (" + esc(state.assets.find((x) => x.id === a.parent_id)?.display_name || "") + ")" : ""} –</option>${parentOpts}</select></label>
    <label>Port / Anschluss <input id="ed-port" value="${esc(a.link_source === "manual" ? a.parent_port || "" : "")}" placeholder="z. B. LAN 2 oder Port 5"></label>
    <label>Notizen <textarea id="ed-notes" rows="3">${esc(a.notes || "")}</textarea></label>
    <label class="check"><input type="checkbox" id="ed-notify" ${a.notify === 0 ? "" : "checked"}> Meldungen für dieses Gerät (neu, offline, Software …)</label>
    <p class="muted small">Grundriss: ${a.floor !== null && a.floor !== undefined ? esc(floorName(a.floor)) : "nicht platziert"}</p>
    <div class="row">
      <button class="primary" id="ed-save">Speichern</button>
      ${a.floor !== null && a.floor !== undefined ? `<button id="ed-unplace">Vom Grundriss nehmen</button>` : ""}
      <button class="danger" id="ed-delete">Löschen</button>
    </div>`;
  $("#drawer").classList.remove("hidden");
  api(`/api/assets/${id}/presence?days=14`).then(renderPresence).catch(() => {});
  api(`/api/events?asset_id=${id}&limit=15`).then((r) => {
    if (r.events.length) $("#dev-events").innerHTML = `<h4>Meldungen</h4><div class="ev-list mini">${r.events.map(evRow).join("")}</div>`;
  }).catch(() => {});
  const wr = $("#win-run");
  if (wr) wr.onclick = async () => {
    try { await api(`/api/assets/${id}/windows`, { method: "POST" }); } catch (e) { $("#win-state").textContent = e.message; return; }
    wr.disabled = true;
    $("#win-state").textContent = "Wird abgerufen … (bis zu einigen Minuten)";
    const poll = async () => {
      const st = await api(`/api/assets/${id}/windows`);
      if (st.running) { setTimeout(poll, 2000); return; }
      if (st.error) { wr.disabled = false; $("#win-state").textContent = "Fehler: " + st.error; return; }
      await reload();
      openDrawer(id);
    };
    setTimeout(poll, 2000);
  };
  const bk = $("#bl-show");
  if (bk) bk.onclick = async () => {
    const keys = await api(`/api/assets/${id}/bitlocker`);
    $("#bl-keys").innerHTML = Object.entries(keys).map(([drv, ks]) => ks.map((k) => `<div><b>${esc(drv)}</b> <code>${esc(k.key)}</code></div>`).join("")).join("") || "Keine Schlüssel gespeichert.";
  };
  document.querySelectorAll("#drawer [data-filter]").forEach((inp) => inp.addEventListener("input", () => {
    const f = inp.value.toLowerCase();
    document.querySelectorAll(`#${inp.dataset.filter} tbody tr`).forEach((tr) => { tr.hidden = f && !tr.textContent.toLowerCase().includes(f); });
  }));
  $("#ed-save").onclick = async () => {
    const parent = $("#ed-parent").value;
    const body = { custom_name: $("#ed-name").value, notes: $("#ed-notes").value, notify: $("#ed-notify").checked };
    if ($("#ed-type").value !== a.type) body.type = $("#ed-type").value;
    if (parent) { body.parent_id = +parent; body.parent_port = $("#ed-port").value; }
    else if (a.link_source === "manual") body.reset_parent = true;
    try { await api(`/api/assets/${id}`, { method: "PATCH", body }); } catch (e) { alert(e.message); return; }
    await reload();
    openDrawer(id);
  };
  const un = $("#ed-unplace");
  if (un) un.onclick = async () => { await api(`/api/placement/${id}`, { method: "DELETE" }); await reload(); openDrawer(id); };
  $("#ed-delete").onclick = async () => {
    if (!confirm(`„${a.display_name}“ wirklich löschen? Beim nächsten Scan taucht es wieder auf, falls es noch im Netz ist.`)) return;
    await api(`/api/assets/${id}`, { method: "DELETE" });
    $("#drawer").classList.add("hidden");
    reload();
  };
}
$("#drawer-close").addEventListener("click", () => $("#drawer").classList.add("hidden"));
document.addEventListener("keydown", (e) => { if (e.key === "Escape") $("#drawer").classList.add("hidden"); });

// ------------------------------------------------------------------ Scan
let wasRunning = false;
async function pollScan() {
  let s;
  try { s = await api("/api/scan"); } catch { setTimeout(pollScan, 3000); return; }
  $("#scan-btn").disabled = s.running;
  $("#scan-btn").textContent = s.running ? "Scan läuft …" : "▷ Scan starten";
  const lastDone = (s.history || []).find((h) => h.finished);
  const nextAt = s.next_run?.at || null;
  if ((lastDone && lastDone.finished !== state.lastScan) || state.unread !== s.unread || (state.nextRun?.at || null) !== nextAt) {
    if (lastDone) state.lastScan = lastDone.finished;
    if (state.unread !== undefined && s.unread > state.unread && $("#view-events").classList.contains("active")) loadEvents();
    state.unread = s.unread; state.nextRun = s.next_run; renderStats();
    const bd = $("#ev-badge"); bd.hidden = !s.unread; bd.textContent = s.unread;
  }
  const pct = s.progress ? Math.round((100 * s.progress[0]) / s.progress[1]) : s.running ? 5 : 0;
  $("#scan-mini").textContent = s.running ? `${s.phase}${s.progress ? " " + pct + " %" : ""}` : "";
  $("#scan-phase").textContent = s.phase ? s.phase + (s.progress ? ` – ${s.progress[0]} / ${s.progress[1]}` : "") : "Noch kein Scan in dieser Sitzung.";
  $("#scan-bar").style.width = (s.running ? Math.max(pct, 3) : s.phase === "fertig" ? 100 : 0) + "%";
  const logEl = $("#scan-log");
  const atBottom = logEl.scrollTop + logEl.clientHeight >= logEl.scrollHeight - 10;
  logEl.textContent = s.log.join("\n");
  if (atBottom) logEl.scrollTop = logEl.scrollHeight;
  $("#scan-history tbody").innerHTML = s.history.map((h) => {
    let sum = {};
    try { sum = JSON.parse(h.summary || "{}"); } catch {}
    return `<tr><td>${fmtDate(h.started)}</td><td>${fmtDate(h.finished)}</td><td>${esc(h.trigger || "manuell")}</td><td>${esc(h.status)}</td><td>${sum.seen !== undefined ? `${sum.seen} Geräte, ${sum.new} neu` : ""}</td></tr>`;
  }).join("");
  if (wasRunning && !s.running) reload();
  wasRunning = s.running;
  setTimeout(pollScan, s.running ? 1000 : 5000);
}
$("#scan-btn").addEventListener("click", async () => {
  try { await api("/api/scan", { method: "POST" }); } catch (e) { alert(e.message); }
  show("scan");
  wasRunning = true;
});

// ------------------------------------------------------------------ Einstellungen
function loadSettingsForm() {
  const s = state.settings, f = $("#settings-form");
  if (!s) return;
  f.networks.value = (s.networks || []).join("\n");
  f.port_check.checked = s.port_check;
  f.fritz_enabled.checked = s.fritz_enabled;
  f.fritz_host.value = s.fritz_host || "";
  f.fritz_user.value = s.fritz_user || "";
  f.fritz_password.value = "";
  f.snmp_enabled.checked = s.snmp_enabled;
  f.windows_enabled.checked = s.windows_enabled;
  f.windows_missing_updates.checked = s.windows_missing_updates;
  f.windows_user.value = s.windows_user || "";
  f.windows_password.value = "";
  $("#win-pw-state").textContent = s.windows_password_set ? "Ein Passwort ist gespeichert. Leer lassen, um es zu behalten." : "Noch kein Passwort gespeichert (nur dieser Rechner wird gelesen).";
  f.snmp_communities.value = "";
  $("#snmp-state").textContent = s.snmp_communities_count
    ? `${s.snmp_communities_count} Community gespeichert. Leer lassen, um sie zu behalten.`
    : "Keine eigene Community gespeichert, es wird „public“ versucht.";
  $("#fritz-pw-state").textContent = s.fritz_password_set ? "Ein Passwort ist gespeichert. Leer lassen, um es zu behalten." : "Noch kein Passwort gespeichert.";
  state.floorDraft = floorsList().map((x) => ({ ...x }));
  renderFloorEditor();
  f.floorplan.value = (s.floorplan || []).map((p) => p.join(",")).join("\n");
  const opts = s.fritz_caps?.simulate_options || [{ key: "off", label: "aus" }];
  f.fritz_simulate.innerHTML = opts.map((o) => `<option value="${esc(o.key)}">${esc(o.label)}</option>`).join("");
  f.fritz_simulate.value = s.fritz_simulate || "off";
  renderCaps();
}
$("#fritz-check").addEventListener("click", (e) => fritzRecheck(e.currentTarget));
$("#settings-form").addEventListener("submit", async (e) => {
  e.preventDefault();
  const f = e.target;
  const body = {
    networks: f.networks.value.split(/\s+/).filter(Boolean),
    port_check: f.port_check.checked,
    fritz_enabled: f.fritz_enabled.checked,
    fritz_host: f.fritz_host.value.trim(),
    fritz_user: f.fritz_user.value.trim(),
    fritz_simulate: f.fritz_simulate.value,
    floors: state.floorDraft.map((x, i) => ({ id: x.id ?? null, name: x.name.trim() || `Etage ${i + 1}` })),
    floorplan: f.floorplan.value.split("\n").map((l) => l.split(/[,;\s]+/).filter(Boolean).map(Number)).filter((p) => p.length === 2 && p.every(Number.isFinite)),
  };
  if (f.fritz_password.value) body.fritz_password = f.fritz_password.value;
  body.snmp_enabled = f.snmp_enabled.checked;
  body.windows_enabled = f.windows_enabled.checked;
  body.windows_missing_updates = f.windows_missing_updates.checked;
  body.windows_user = f.windows_user.value.trim();
  if (f.windows_password.value) body.windows_password = f.windows_password.value;
  if (f.snmp_communities.value.trim()) body.snmp_communities = f.snmp_communities.value.split("\n");
  const gone = floorsList().filter((x) => !state.floorDraft.some((d) => d.id === x.id));
  if (gone.length) {
    const cnt = state.assets.filter((a) => gone.some((g) => g.id === a.floor)).length;
    if (!confirm(`Etage(n) ${gone.map((g) => "„" + g.name + "“").join(", ")} löschen?` + (cnt ? ` ${cnt} Gerät(e) darauf werden wieder „nicht platziert“.` : ""))) return;
  }
  try {
    state.settings = await api("/api/settings", { method: "PUT", body });
    $("#settings-msg").textContent = "Gespeichert.";
    setTimeout(() => refreshCaps().then(renderCaps), 15000);
    afterSimulateChange();  // Fritzbox wird nach Änderungen im Hintergrund geprüft
    loadSettingsForm();
    await reload();
  } catch (err) {
    $("#settings-msg").textContent = "Fehler: " + err.message;
  }
  setTimeout(() => ($("#settings-msg").textContent = ""), 4000);
});

function renderFloorEditor() {
  const d = state.floorDraft || [];
  $("#floor-list").innerHTML = d.map((x, i) => `<li data-i="${i}">
      <input value="${esc(x.name)}" data-act="name" maxlength="40">
      <button type="button" data-act="up" title="nach oben" ${i === 0 ? "disabled" : ""}>↑</button>
      <button type="button" data-act="down" title="nach unten" ${i === d.length - 1 ? "disabled" : ""}>↓</button>
      <button type="button" data-act="del" title="Etage löschen" class="danger" ${d.length === 1 ? "disabled" : ""}>✕</button>
    </li>`).join("");
}
$("#floor-list").addEventListener("input", (e) => {
  const li = e.target.closest("li");
  if (li && e.target.dataset.act === "name") state.floorDraft[+li.dataset.i].name = e.target.value;
});
$("#floor-list").addEventListener("click", (e) => {
  const b = e.target.closest("button[data-act]");
  if (!b) return;
  const i = +b.closest("li").dataset.i, d = state.floorDraft;
  if (b.dataset.act === "up" && i > 0) [d[i - 1], d[i]] = [d[i], d[i - 1]];
  if (b.dataset.act === "down" && i < d.length - 1) [d[i + 1], d[i]] = [d[i], d[i + 1]];
  if (b.dataset.act === "del" && d.length > 1) d.splice(i, 1);
  renderFloorEditor();
});
$("#floor-add").addEventListener("click", () => {
  state.floorDraft.push({ id: null, name: "" });
  renderFloorEditor();
  $("#floor-list li:last-child input").focus();
});

// ------------------------------------------------------------------ Zeitplan
const DAY_NAMES = ["Mo", "Di", "Mi", "Do", "Fr", "Sa", "So"];
const EVERY = [[5, "5 Minuten"], [10, "10 Minuten"], [15, "15 Minuten"], [20, "20 Minuten"], [30, "30 Minuten"], [60, "1 Stunde"],
  [120, "2 Stunden"], [180, "3 Stunden"], [240, "4 Stunden"], [360, "6 Stunden"], [480, "8 Stunden"], [720, "12 Stunden"]];
const ALL = [0, 1, 2, 3, 4, 5, 6], WORK = [0, 1, 2, 3, 4];
const iv = (name, days, every, from, to, inventory = false) => ({ name, days, mode: "interval", every, from, to, inventory });
const at = (name, days, times, inventory = true) => ({ name, days, mode: "times", times, inventory });
const PRESETS = [
  iv("Alle 5 Minuten", ALL, 5, "00:00", "24:00"),
  iv("Alle 15 Minuten", ALL, 15, "00:00", "24:00"),
  iv("Jede volle Stunde", ALL, 60, "00:00", "24:00"),
  iv("Mo, Di, Fr jede volle Stunde", [0, 1, 4], 60, "00:00", "24:00"),
  iv("Werktags 7–19 Uhr alle 30 Minuten", WORK, 30, "07:00", "19:00"),
  iv("Werktags 8–18 Uhr stündlich", WORK, 60, "08:00", "18:00"),
  iv("Wochenende alle 2 Stunden", [5, 6], 120, "08:00", "22:00"),
  iv("Nachts alle 4 Stunden", ALL, 240, "00:00", "06:00"),
  at("Täglich 03:00 mit Windows-Inventar", ALL, ["03:00"]),
  at("Täglich 08:00 und 18:00", ALL, ["08:00", "18:00"]),
  at("Werktags 12:00 mit Windows-Inventar", WORK, ["12:00"]),
  at("Sonntags 22:00 mit Windows-Inventar", [6], ["22:00"]),
];
let schedTimer = null;

function daysText(d) {
  const k = d.join(",");
  if (k === "0,1,2,3,4,5,6") return "täglich";
  if (k === "0,1,2,3,4") return "Mo–Fr";
  if (k === "5,6") return "Sa+So";
  return d.map((x) => DAY_NAMES[x]).join(", ");
}
function ruleText(r) {
  const when = r.mode === "times" ? `um ${(r.times || []).join(", ")} Uhr`
    : (+r.every === 60 ? "stündlich" : `alle ${(EVERY.find((e) => e[0] === +r.every) || [0, r.every + " Min."])[1]}`) + (r.from === "00:00" && r.to === "24:00" ? " rund um die Uhr" : ` von ${r.from} bis ${r.to} Uhr`);
  return `${daysText(r.days)} ${when}${r.inventory ? ", mit Windows-Inventar" : ""}`;
}

async function loadSchedule() {
  const s = await api("/api/schedule");
  state.sched = { enabled: s.enabled, rules: s.rules.map((r) => ({ ...r })) };
  $("#sched-enabled").checked = s.enabled;
  $("#sched-preset").innerHTML = `<option value="">+ Regel aus Vorlage …</option>` + PRESETS.map((p, i) => `<option value="${i}">${esc(p.name)}</option>`).join("");
  renderRules();
  renderNext(s.next);
}
function renderRules() {
  const rs = state.sched.rules;
  $("#sched-rules").innerHTML = rs.length ? rs.map((r, i) => `
    <div class="rule ${r.enabled ? "" : "off"}" data-i="${i}">
      <div class="rule-top">
        <label class="check" title="Regel aktiv"><input type="checkbox" data-k="enabled" ${r.enabled ? "checked" : ""}></label>
        <input class="rule-name" data-k="name" value="${esc(r.name || "")}" placeholder="Name (optional)" maxlength="60">
        <span class="rule-sum">${esc(ruleText(r))}</span>
        <button type="button" class="danger" data-act="del" title="Regel löschen">✕</button>
      </div>
      <div class="rule-body">
        <div class="days">${DAY_NAMES.map((d, k) => `<button type="button" data-day="${k}" class="${r.days.includes(k) ? "on" : ""}">${d}</button>`).join("")}
          <span class="sep"></span>
          <button type="button" data-days="0,1,2,3,4" class="ghost">Mo–Fr</button><button type="button" data-days="5,6" class="ghost">Sa+So</button><button type="button" data-days="0,1,2,3,4,5,6" class="ghost">Alle</button>
        </div>
        <div class="when">
          <select data-k="mode"><option value="interval" ${r.mode !== "times" ? "selected" : ""}>wiederholen alle</option><option value="times" ${r.mode === "times" ? "selected" : ""}>zu festen Uhrzeiten</option></select>
          ${r.mode === "times"
            ? `<input data-k="times" class="times" value="${esc((r.times || []).join(", "))}" placeholder="z. B. 08:00, 12:30, 18:00">`
            : `<select data-k="every">${EVERY.map(([m, t]) => `<option value="${m}" ${+r.every === m ? "selected" : ""}>${t}</option>`).join("")}</select>
               <span class="muted">von</span><input data-k="from" class="hm" value="${esc(r.from || "00:00")}" maxlength="5">
               <span class="muted">bis</span><input data-k="to" class="hm" value="${esc(r.to || "24:00")}" maxlength="5"> <span class="muted">Uhr</span>`}
          <label class="check"><input type="checkbox" data-k="inventory" ${r.inventory ? "checked" : ""}> mit Windows-Inventar</label>
        </div>
      </div>
    </div>`).join("") : `<p class="muted">Noch keine Regel. Wähle eine Vorlage oder lege eine eigene Regel an.</p>`;
}
function renderNext(next, err) {
  $("#sched-next").innerHTML = err ? `<span class="warn">${esc(err)}</span>`
    : !$("#sched-enabled").checked ? "Zeitplan ist ausgeschaltet."
    : next?.length ? next.map((n) => `<div><b>${new Date(n.at).toLocaleString("de-DE", { weekday: "short", day: "2-digit", month: "2-digit", hour: "2-digit", minute: "2-digit" })}</b> · ${esc(n.rule)}${n.inventory ? " · mit Windows" : ""}</div>`).join("")
    : "Keine Läufe in den nächsten 8 Tagen.";
}
function previewSoon() {
  clearTimeout(schedTimer);
  schedTimer = setTimeout(async () => {
    try { renderNext((await api("/api/schedule/preview", { method: "POST", body: { rules: state.sched.rules.filter((r) => r.enabled) } })).next); }
    catch (e) { renderNext(null, e.message); }
  }, 300);
}
function ruleChanged(i, rerender = true) {
  const el = document.querySelector(`.rule[data-i="${i}"] .rule-sum`);
  if (el) el.textContent = ruleText(state.sched.rules[i]);
  if (rerender) renderRules();
  previewSoon();
}
$("#sched-rules").addEventListener("input", (e) => {
  const k = e.target.dataset.k, box = e.target.closest(".rule");
  if (!k || !box) return;
  const i = +box.dataset.i, r = state.sched.rules[i];
  if (e.target.type === "checkbox") r[k] = e.target.checked;
  else if (k === "every") r.every = +e.target.value;
  else if (k === "times") r.times = e.target.value.split(/[,;\s]+/).filter(Boolean);
  else r[k] = e.target.value;
  if (k === "mode") {
    if (r.mode === "times" && !r.times?.length) r.times = ["08:00"];
    if (r.mode === "interval") { r.every ||= 60; r.from ||= "00:00"; r.to ||= "24:00"; }
  }
  ruleChanged(i, k === "mode" || k === "enabled");
});
$("#sched-rules").addEventListener("click", (e) => {
  const b = e.target.closest("button");
  const box = e.target.closest(".rule");
  if (!b || !box) return;
  const i = +box.dataset.i, r = state.sched.rules[i];
  if (b.dataset.act === "del") { state.sched.rules.splice(i, 1); renderRules(); previewSoon(); return; }
  if (b.dataset.day !== undefined) {
    const d = +b.dataset.day;
    r.days = r.days.includes(d) ? r.days.filter((x) => x !== d) : [...r.days, d].sort();
  }
  if (b.dataset.days) r.days = b.dataset.days.split(",").map(Number);
  ruleChanged(i);
});
$("#sched-preset").addEventListener("change", (e) => {
  const p = PRESETS[+e.target.value];
  e.target.value = "";
  if (!p) return;
  state.sched.rules.push({ ...structuredClone(p), enabled: true });
  renderRules(); previewSoon();
});
$("#sched-add").addEventListener("click", () => {
  state.sched.rules.push(iv("", WORK, 60, "08:00", "18:00"));
  state.sched.rules.at(-1).enabled = true;
  renderRules(); previewSoon();
});
$("#sched-enabled").addEventListener("change", previewSoon);
$("#sched-save").addEventListener("click", async () => {
  try {
    const s = await api("/api/schedule", { method: "PUT", body: { enabled: $("#sched-enabled").checked, rules: state.sched.rules } });
    state.sched = { enabled: s.enabled, rules: s.rules };
    renderRules(); renderNext(s.next);
    state.nextRun = s.next[0] || null; renderStats();
    $("#sched-msg").textContent = "Gespeichert.";
  } catch (err) { $("#sched-msg").textContent = "Fehler: " + err.message; }
  setTimeout(() => ($("#sched-msg").textContent = ""), 4000);
});

// ------------------------------------------------------------------ Meldungen
const EV_ICONS = { new: "＋", offline: "○", online: "●", ip: "⇄", software: "▤", updates: "⟳", disk: "◔", security: "⚠", scan_error: "✕" };
function evRow(e) {
  const d = e.data || {};
  let more = "";
  if (e.kind === "software") {
    const part = (t, l) => (l?.length ? `<div><b>${t}:</b> ${l.map(esc).join(" · ")}</div>` : "");
    more = part("neu", d.added) + part("aktualisiert", d.updated) + part("entfernt", d.removed);
  } else if (e.kind === "updates" && d.titles) more = d.titles.map((t) => `<div>${esc(t)}</div>`).join("");
  return `<div class="ev k-${e.kind} ${e.seen ? "" : "unread"}" ${e.asset_id ? `data-asset="${e.asset_id}"` : ""}>
    <span class="ev-ico">${EV_ICONS[e.kind] || "•"}</span>
    <div class="ev-main"><div class="ev-text">${esc(e.text)}</div>
      ${more ? `<details class="ev-more"><summary>Details</summary>${more}</details>` : ""}</div>
    <span class="ev-meta"><span class="ev-kind">${esc((state.evKinds || {})[e.kind] || e.kind)}</span><span>${fmtDate(e.ts)}</span></span>
  </div>`;
}
async function loadEvents() {
  const r = await api(`/api/events?limit=500`);
  state.events = r.events; state.evKinds = r.kinds;
  const sel = $("#ev-kind"), cur = sel.value;
  sel.innerHTML = `<option value="">Alle Arten</option>` + Object.entries(r.kinds).map(([k, v]) => `<option value="${k}">${esc(v)}</option>`).join("");
  sel.value = cur;
  const f = $("#ev-config");
  $("#ev-kinds").innerHTML = Object.entries(r.kinds).map(([k, v]) =>
    `<label class="check"><input type="checkbox" name="kind" value="${k}" ${r.config.events_enabled.includes(k) ? "checked" : ""}> ${EV_ICONS[k]} ${esc(v)}</label>`).join("");
  f.offline_after_min.value = String(r.config.offline_after_min);
  f.disk_free_percent.value = r.config.disk_free_percent;
  f.events_keep_days.value = r.config.events_keep_days;
  renderEvents();
}
function renderEvents() {
  const k = $("#ev-kind").value, q = $("#ev-filter").value.toLowerCase();
  const list = (state.events || []).filter((e) => (!k || e.kind === k) && (!q || e.text.toLowerCase().includes(q)));
  $("#ev-count").textContent = `${list.length} Meldung${list.length === 1 ? "" : "en"}`;
  let day = "", html = "";
  for (const e of list) {
    const d = new Date(e.ts).toLocaleDateString("de-DE", { weekday: "long", day: "2-digit", month: "long", year: "numeric" });
    if (d !== day) { html += `<div class="ev-day">${d}</div>`; day = d; }
    html += evRow(e);
  }
  $("#ev-list").innerHTML = html || `<div class="card muted">Keine Meldungen. Sie entstehen bei jedem Scan, z. B. wenn ein neues Gerät auftaucht, eines verschwindet oder sich Software ändert.</div>`;
}
$("#ev-kind").addEventListener("change", renderEvents);
$("#ev-filter").addEventListener("input", renderEvents);
document.addEventListener("click", (e) => {
  const row = e.target.closest(".ev[data-asset]");
  if (row && !e.target.closest("details")) openDrawer(+row.dataset.asset);
});
$("#ev-seen").addEventListener("click", async () => {
  await api("/api/events/seen", { method: "POST" });
  state.unread = 0; $("#ev-badge").hidden = true; renderStats(); loadEvents();
});
$("#ev-clear").addEventListener("click", async () => {
  if (!confirm("Alle Meldungen löschen?")) return;
  await api("/api/events", { method: "DELETE" });
  state.unread = 0; $("#ev-badge").hidden = true; renderStats(); loadEvents();
});
$("#ev-config").addEventListener("submit", async (e) => {
  e.preventDefault();
  const f = e.target;
  try {
    await api("/api/events/config", { method: "PUT", body: {
      events_enabled: [...f.querySelectorAll("input[name=kind]:checked")].map((x) => x.value),
      offline_after_min: +f.offline_after_min.value, disk_free_percent: +f.disk_free_percent.value, events_keep_days: +f.events_keep_days.value } });
    $("#ev-msg").textContent = "Gespeichert.";
  } catch (err) { $("#ev-msg").textContent = "Fehler: " + err.message; }
  setTimeout(() => ($("#ev-msg").textContent = ""), 4000);
});

// ------------------------------------------------------------------ Ende
$("#quit-btn").addEventListener("click", async () => {
  const running = $("#scan-btn").disabled;
  if (!confirm("LanAnalyser komplett beenden?" + (running ? "\nEin laufender Scan wird abgebrochen." : "") +
    "\nDer Zeitplan läuft erst nach dem nächsten Start wieder.")) return;
  let r = {};
  try { r = await api("/api/shutdown", { method: "POST" }); } catch {}
  document.body.innerHTML = `<div class="bye"><div class="kicker">&gt;_ LanAnalyser</div><h1>Beendet.</h1>
    <p class="muted">${r.docker ? "Der Container wurde gestoppt. Neu starten auf dem Server mit <code>docker compose up -d</code>."
      : "Alle Teile von LanAnalyser sind beendet. Du kannst dieses Browserfenster schließen.<br>Neu starten über die Verknüpfung „LanAnalyser“."}</p></div>`;
  setTimeout(() => window.close(), 400);
});

// ------------------------------------------------------------------ Lizenz
async function ensureLicensed() {
  let st;
  try { st = await api("/api/license"); } catch { return true; }  // bei Fehler nicht aussperren
  if (st.licensed) return true;
  $("#license-gate").classList.remove("hidden");
  $("#lic-id").textContent = st.machine_id;
  $("#lic-copy").onclick = () => navigator.clipboard.writeText(st.machine_id)
    .then(() => $("#lic-msg").textContent = "Geräte-ID kopiert.").catch(() => {});
  return new Promise((resolve) => {
    $("#lic-unlock").onclick = async () => {
      try {
        await api("/api/license", { method: "POST", body: { key: $("#lic-key").value } });
        $("#license-gate").classList.add("hidden");
        resolve(true);
      } catch (e) { $("#lic-msg").textContent = e.message; }
    };
  });
}

// ------------------------------------------------------------------ Internet
let netTimer = null;
function fmtRate(bps) {
  bps = bps || 0;
  if (bps >= 1e9) return (bps / 1e9).toFixed(2) + " Gbit/s";
  if (bps >= 1e6) return (bps / 1e6).toFixed(1) + " Mbit/s";
  if (bps >= 1e3) return (bps / 1e3).toFixed(0) + " kbit/s";
  return bps + " bit/s";
}
function fmtBytes(b) {
  b = b || 0;
  if (b >= 1e12) return (b / 1e12).toFixed(2) + " TB";
  if (b >= 1e9) return (b / 1e9).toFixed(2) + " GB";
  if (b >= 1e6) return (b / 1e6).toFixed(1) + " MB";
  if (b >= 1e3) return (b / 1e3).toFixed(0) + " kB";
  return b + " B";
}
function startInternet() {
  if (netTimer) return;
  loadInternet();
  netTimer = setInterval(loadInternet, 2000);
}
function stopInternet() { if (netTimer) { clearInterval(netTimer); netTimer = null; } }

// ------------------------------------------------------------------ Paketmitschnitt
let capTimer = null;
let capIfacesLoaded = false;

async function openCapture() {
  if (!capIfacesLoaded) {
    capIfacesLoaded = true;
    $("#cap-iface").innerHTML = `<option value="">— wird geladen —</option>`;
    try {
      const r = await api("/api/capture/interfaces");
      const opts = (r.interfaces || []).filter((i) => i.id);
      $("#cap-unavail").hidden = !!opts.length;
      $("#cap-start").disabled = !opts.length;
      if (!opts.length) {
        const err = (r.interfaces && r.interfaces[0] && r.interfaces[0].error) || "keine Schnittstelle gefunden";
        $("#cap-iface").innerHTML = `<option value="">nicht verfügbar</option>`;
        $("#cap-unavail").innerHTML = unavailCard("Paketmitschnitt nicht verfügbar",
          { reason: err, fallback: "Den gesamten Verkehr sieht nur der Router." },
          " Ohne Fritzbox: Switch mit Port-Spiegelung und Wireshark. Gespeicherte Aufzeichnungen unten lassen sich weiter ansehen.");
      } else {
        const groups = {};
        opts.forEach((i) => { (groups[i.group || "Schnittstellen"] ||= []).push(i); });
        $("#cap-iface").innerHTML = Object.entries(groups).map(([g, items]) =>
          `<optgroup label="${esc(g)}">` +
          items.map((i) => `<option value="${esc(i.id)}">${esc(i.label)}</option>`).join("") +
          `</optgroup>`).join("");
      }
    } catch {
      capIfacesLoaded = false;
      $("#cap-iface").innerHTML = `<option value="">Fehler beim Laden</option>`;
    }
  }
  loadCaptureStatus();
  loadCaptureFiles();
  capTimer = setInterval(loadCaptureStatus, 1500);
}
function stopCapturePoll() { if (capTimer) { clearInterval(capTimer); capTimer = null; } }

async function loadCaptureStatus() {
  let s;
  try { s = (await api("/api/capture")).status; } catch { return; }
  const running = s.running;
  $("#cap-start").hidden = running;
  $("#cap-stop").hidden = !running;
  $("#cap-iface").disabled = running;
  $("#cap-seconds").disabled = running;
  if (running) {
    $("#cap-status").textContent = `läuft … ${s.label || s.iface}, ${fmtBytes(s.bytes)} (${s.elapsed || 0}/${s.seconds}s)`;
  } else if (s.error) {
    $("#cap-status").textContent = "Fehler: " + s.error;
  } else if (s.done) {
    $("#cap-status").textContent = `fertig: ${fmtBytes(s.bytes)} gespeichert`;
    loadCaptureFiles();
  } else {
    $("#cap-status").textContent = "";
  }
}

async function loadCaptureFiles() {
  let files;
  try { files = (await api("/api/capture")).files; } catch { return; }
  $("#cap-files tbody").innerHTML = (files || []).map((f) => `<tr>
    <td>${esc(f.name)}</td><td>${esc(f.time)}</td><td>${fmtBytes(f.bytes)}</td>
    <td class="row">
      <button class="ghost small" data-cap-view="${esc(f.name)}">Anzeigen</button>
      <a class="ghost small btn" href="/api/capture/file/${encodeURIComponent(f.name)}" download>Download</a>
      <button class="danger small" data-cap-del="${esc(f.name)}">Löschen</button>
    </td></tr>`).join("") || `<tr><td colspan="4" class="muted">Noch keine Aufzeichnungen.</td></tr>`;
}

async function viewCapture(name) {
  $("#cap-viewer").hidden = false;
  $("#cap-view-name").textContent = name;
  $("#cap-view-info").textContent = "wird gelesen …";
  $("#cap-packets tbody").innerHTML = "";
  let r;
  try { r = await api(`/api/capture/view/${encodeURIComponent(name)}?limit=1000`); } catch { $("#cap-view-info").textContent = "Fehler beim Lesen."; return; }
  if (r.error) { $("#cap-view-info").textContent = r.error; return; }
  $("#cap-view-info").textContent = `${r.count} Pakete${r.more ? "+ (gekürzt)" : ""} · Linktype ${r.linktype}`;
  $("#cap-packets tbody").innerHTML = (r.rows || []).map((p) => `<tr>
    <td>${p.no}</td><td>${p.t.toFixed(6)}</td><td>${esc(p.src)}</td><td>${esc(p.dst)}</td>
    <td>${esc(p.proto)}</td><td>${p.len}</td><td>${esc(p.info)}</td></tr>`).join("")
    || `<tr><td colspan="7" class="muted">Keine lesbaren Pakete (evtl. pcapng → in Wireshark öffnen).</td></tr>`;
  $("#cap-viewer").scrollIntoView({ behavior: "smooth", block: "start" });
}

$("#cap-start").addEventListener("click", async () => {
  const iface = $("#cap-iface").value;
  if (!iface) return;
  const seconds = +$("#cap-seconds").value;
  const filter = $("#cap-filter").value.trim();
  $("#cap-status").textContent = "wird gestartet …";
  try {
    const r = await api("/api/capture/start", { method: "POST", body: { iface, seconds, filter } });
    if (r && r.error) $("#cap-status").textContent = r.error;
  } catch (e) { $("#cap-status").textContent = "Fehler: " + e.message; }
  loadCaptureStatus();
});
$("#cap-stop").addEventListener("click", () => api("/api/capture/stop", { method: "POST" }).then(loadCaptureStatus));
$("#cap-refresh").addEventListener("click", loadCaptureFiles);
$("#cap-files").addEventListener("click", (e) => {
  const v = e.target.closest("[data-cap-view]"); const d = e.target.closest("[data-cap-del]");
  if (v) viewCapture(v.dataset.capView);
  if (d && confirm("Diese Aufzeichnung löschen?")) api(`/api/capture/${encodeURIComponent(d.dataset.capDel)}`, { method: "DELETE" }).then(loadCaptureFiles);
});

$("#net-enable").addEventListener("click", async () => {
  state.settings = await api("/api/settings", { method: "PUT", body: { internet_enabled: true } });
  loadInternet();
});
$("#net-reset").addEventListener("click", async () => {
  if (!confirm("Den aufsummierten Verbrauch pro Gerät löschen?")) return;
  await api("/api/internet", { method: "DELETE" });
  loadInternet();
});

async function loadInternet() {
  let s;
  try { s = await api("/api/internet"); } catch { return; }
  const tc = s.caps?.traffic_total || {};
  const unavailable = s.fritz_enabled === false || (tc.ok === false && !(s.total && s.total.total_recv != null));
  $("#net-unavail").hidden = !unavailable;
  if (unavailable) {
    $("#net-off").hidden = true;
    $("#net-live").hidden = true;
    $("#net-unavail").innerHTML = unavailCard("Internet-Auslastung nicht verfügbar",
      { reason: s.fritz_enabled === false ? "Fritzbox-Abfrage ist in den Einstellungen ausgeschaltet." : tc.reason,
        fallback: "Die Auslastung der Internetleitung kennt nur der Router." },
      " Ohne Fritzbox ginge das nur mit einem Switch mit Port-Spiegelung oder einem Rechner zwischen Netz und Router.");
    return;
  }
  const off = !s.enabled;
  $("#net-off").hidden = !off;
  $("#net-live").hidden = off;
  if (off) return;

  const t = s.total || {};
  const tiles = [
    ["Download jetzt", fmtRate(t.down_bps), "accent"],
    ["Upload jetzt", fmtRate(t.up_bps), ""],
    ["Leitung max.", t.down_max ? fmtRate(t.down_max) + " / " + fmtRate(t.up_max) : "–", "small-v"],
    ["Empfangen gesamt", fmtBytes(t.total_recv), "small-v"],
    ["Gesendet gesamt", fmtBytes(t.total_sent), "small-v"],
  ];
  $("#net-tiles").innerHTML = tiles.map(([k, v, c]) => `<div class="stat"><div class="k">${k}</div><div class="v ${c}">${v}</div></div>`).join("");
  $("#net-state").textContent = s.error ? "Fehler: " + s.error : s.running ? `aktiv, alle ${s.interval}s` : "wird gestartet …";
  drawNetGraph(s.graph || []);

  // Pro-Gerät
  const note = $("#net-pd-note");
  if (!s.perdevice) note.textContent = "Pro-Gerät-Abfrage ist aus.";
  else note.textContent = s.note || (s.perdevice_ok === false ? "Pro-Gerät-Daten von der Fritzbox nicht verfügbar." : "");
  const rows = (s.devices || []).map((d) => `<tr>
    <td>${esc(d.name)}${d.mac ? ` <span class="muted">${esc(d.mac)}</span>` : ""}</td>
    <td>${fmtRate(d.down_bps)}</td><td>${fmtRate(d.up_bps)}</td>
    <td>${fmtBytes(d.today_down + d.today_up)}</td><td>${fmtBytes(d.total_down + d.total_up)}</td></tr>`).join("");
  const pd = s.caps?.traffic_device || {};
  $("#net-devices tbody").innerHTML = rows || (s.perdevice && pd.ok === false
    ? `<tr><td colspan="5" class="muted">Verbrauch pro Gerät nicht verfügbar: ${esc(pd.reason)} Die Gesamtauslastung oben funktioniert trotzdem.</td></tr>`
    : `<tr><td colspan="5" class="muted">Noch keine Pro-Gerät-Daten.</td></tr>`);
}

function drawNetGraph(g) {
  const W = 1000, H = 220, svg = $("#net-graph");
  if (!g.length) { svg.innerHTML = ""; return; }
  const max = Math.max(1, ...g.map((p) => Math.max(p.down_bps, p.up_bps)));
  const n = g.length, dx = n > 1 ? W / (n - 1) : W;
  const path = (key) => g.map((p, i) => `${i ? "L" : "M"}${(i * dx).toFixed(1)},${(H - (p[key] / max) * (H - 10)).toFixed(1)}`).join(" ");
  const area = (key) => path(key) + ` L${W},${H} L0,${H} Z`;
  svg.innerHTML =
    `<path d="${area("down_bps")}" fill="var(--accent-soft)" stroke="none"/>` +
    `<path d="${path("down_bps")}" fill="none" stroke="var(--accent)" stroke-width="2"/>` +
    `<path d="${path("up_bps")}" fill="none" stroke="var(--warn)" stroke-width="2"/>` +
    `<text x="6" y="16" fill="var(--muted)" font-size="13" font-family="var(--mono)">max ${fmtRate(max)}</text>`;
}

// ------------------------------------------------------------------ Start
(async () => {
  if (!(await ensureLicensed())) return;
  const [meta, settings] = await Promise.all([api("/api/meta"), api("/api/settings")]);
  state.types = meta.types;
  state.settings = settings;
  await reload();
  let v = "logical";
  try { v = localStorage.getItem("la-view") || v; } catch {}
  show(v);
  pollScan();
})();

// ------------------------------------------------------------------ Datensicherung
const BK_KIND = { "vor-leeren": "vor dem Leeren", "vor-wiederherstellen": "automatisch" };
async function loadBackups() {
  let d;
  try { d = await api("/api/backups"); } catch (e) { $("#bk-msg").textContent = "Fehler: " + e.message; return; }
  const inp = $("#bk-dir");
  if (document.activeElement !== inp) { inp.value = d.custom ? d.dir : ""; inp.placeholder = "Standard: " + d.default_dir; }
  inp.title = "Aktuell: " + d.dir;
  const c = d.current || {};
  $("#bk-current").textContent = `Aktuell: ${c.devices ?? 0} Geräte · ${c.scans ?? 0} Scans · ${c.events ?? 0} Meldungen`;
  $("#bk-list tbody").innerHTML = d.items.length ? d.items.map((b) => `<tr data-bk="${esc(b.name)}" title="${esc(b.name)}">
      <td>${fmtDate(b.created)}</td>
      <td>${esc(b.label || "")}${BK_KIND[b.kind] ? `<span class="bk-kind">${BK_KIND[b.kind]}</span>` : ""}${b.valid ? "" : ' <span class="muted">(unvollständig)</span>'}</td>
      <td>${b.counts?.devices ?? "–"}</td><td>${b.counts?.scans ?? "–"}</td><td>${fmtBytes(b.size)}</td>
      <td class="bk-btns"><button type="button" class="small" data-bk-act="restore" ${b.valid ? "" : "disabled"}>Wiederherstellen</button>
        <a class="small" href="/api/backups/${encodeURIComponent(b.name)}/download" download><button type="button" class="ghost small" tabindex="-1">⤓</button></a>
        <button type="button" class="ghost small danger" data-bk-act="del" title="Sicherung löschen">✕</button></td></tr>`).join("")
    : `<tr><td colspan="6" class="muted">Noch keine Sicherung in ${esc(d.dir)}</td></tr>`;
}
function bkMsg(t, keep) {
  $("#bk-msg").textContent = t;
  if (!keep) setTimeout(() => { if ($("#bk-msg").textContent === t) $("#bk-msg").textContent = ""; }, 6000);
}
async function bkCreate(clear) {
  if (clear && !confirm("Erst sichern und dann alle Geräte, Details, Scan-Verlauf, Meldungen und den Verbrauch löschen?\n\nEinstellungen, Zugangsdaten, Lizenz, Etagen, Grundriss und Zeitplan bleiben. Die Sicherung kannst du jederzeit wiederherstellen.")) return;
  const btns = ["#bk-create", "#bk-clear"].map((s) => $(s));
  btns.forEach((b) => (b.disabled = true));
  bkMsg(clear ? "sichere und leere …" : "sichere …", true);
  try {
    const r = await api("/api/backups", { method: "POST", body: { label: $("#bk-label").value, clear } });
    $("#bk-label").value = "";
    bkMsg(clear ? `Gesichert als ${r.backup.name} und geleert. Jetzt einen Scan starten.` : `Gesichert als ${r.backup.name}.`);
    if (clear) await reload();
  } catch (e) { bkMsg("Fehler: " + e.message); }
  btns.forEach((b) => (b.disabled = false));
  loadBackups();
}
$("#bk-create").addEventListener("click", () => bkCreate(false));
$("#bk-clear").addEventListener("click", () => bkCreate(true));
async function bkSetDir(dir) {
  try { await api("/api/backups/dir", { method: "PUT", body: { dir } }); bkMsg(dir ? "Backup-Ordner übernommen." : "Standardordner wird verwendet."); }
  catch (e) { bkMsg("Fehler: " + e.message); }
  $("#bk-dir").blur();
  loadBackups();
}
$("#bk-dir-save").addEventListener("click", () => bkSetDir($("#bk-dir").value));
$("#bk-dir-default").addEventListener("click", () => { $("#bk-dir").value = ""; bkSetDir(""); });
$("#bk-list").addEventListener("click", async (e) => {
  const b = e.target.closest("[data-bk-act]");
  if (!b) return;
  const name = b.closest("tr").dataset.bk;
  if (b.dataset.bkAct === "del") {
    if (!confirm(`Sicherung „${name}“ endgültig löschen?`)) return;
    try { await api(`/api/backups/${encodeURIComponent(name)}`, { method: "DELETE" }); } catch (err) { bkMsg("Fehler: " + err.message); }
    return loadBackups();
  }
  if (!confirm(`Den aktuellen Stand durch die Sicherung „${name}“ ersetzen?\n\nDer aktuelle Stand wird vorher automatisch gesichert. Lizenz und Backup-Ordner dieses Rechners bleiben.`)) return;
  b.disabled = true; bkMsg("stelle wieder her …", true);
  try {
    await api(`/api/backups/${encodeURIComponent(name)}/restore`, { method: "POST" });
    state.settings = await api("/api/settings");
    loadSettingsForm();
    await reload();
    bkMsg("Wiederhergestellt. Der vorherige Stand liegt als automatische Sicherung oben in der Liste.");
  } catch (err) { bkMsg("Fehler: " + err.message); }
  loadBackups();
});
