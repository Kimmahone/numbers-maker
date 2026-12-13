// 넘버스 교과서 메이커(가제) 화면. 일은 Mac 앱 안의 엔진이 하고, 여기서는 고르고 보여 줍니다.
"use strict";

const TOKEN = new URLSearchParams(location.search).get("t") || "";
const $ = (id) => document.getElementById(id);

function h(tag, attrs, ...kids) {
  const el = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs || {})) {
    if (v == null || v === false) continue;
    if (k === "class") el.className = v;
    else if (k === "text") el.textContent = v;
    else if (k === "style") Object.assign(el.style, v);
    else if (k.startsWith("on")) el.addEventListener(k.slice(2), v);
    else el.setAttribute(k, v === true ? "" : String(v));
  }
  for (const c of kids.flat()) {
    if (c == null || c === false) continue;
    el.append(c.nodeType ? c : document.createTextNode(String(c)));
  }
  return el;
}

async function api(path, body) {
  const r = await fetch(path, {
    method: "POST",
    headers: { "Content-Type": "application/json", "X-NTB-Token": TOKEN },
    body: JSON.stringify(body || {}),
  });
  let d = null;
  try { d = await r.json(); } catch { d = null; }
  if (!r.ok) throw new Error((d && d.error) || `요청이 실패했습니다(${r.status}).`);
  return d;
}

const thumbURL = (book, unit, w) =>
  `/thumb?t=${encodeURIComponent(TOKEN)}&s=${encodeURIComponent(book.id)}&u=${unit}&w=${w}&r=${book.rev}`;

// ── 상태 ──────────────────────────────────────────────
const S = {
  info: null,
  books: [],
  sheets: [],          // {key, name, blocks: [{source, units: [..], off: Set, scale: {단위: 배율}}]}
  sel: null,
  pick: null,          // 시트 안에서 고른 쪽 {key, items: Set("묶음:단위"), anchor}
  view: { thumb: 118 },
  plan: { mode: "toc", every: 8, ranges: "", how: "" },
  layout: { mode: "spread", perRow: 4, pageHeight: 800, gapX: 80, gapY: 160, margin: 100, firstLeft: false },
  deco: { title: true, goal: false, goalText: "학습 목표: ", pageNumbers: false, lock: true },
  output: { dir: null, baseName: null, mode: "single", quality: "normal", app: "new", verify: true },
  job: null,
  adding: null,        // "+ 다른 책" 칸을 연 시트
  undo: [],
};
let keySeq = 1;
const book = (id) => S.books.find((b) => b.id === id);
const sheetOf = (key) => S.sheets.find((s) => s.key === key);

// ── 알림 ──────────────────────────────────────────────
let toastTimer = 0;
function toast(msg, opts = {}) {
  const t = $("toast");
  t.replaceChildren(h("span", { text: msg }));
  if (opts.action) t.append(h("button", { class: "btn secondary", type: "button", onclick: () => { t.hidden = true; opts.action.fn(); } }, opts.action.label));
  t.classList.toggle("err", !!opts.err);
  t.hidden = false;
  clearTimeout(toastTimer);
  if (!opts.sticky) toastTimer = setTimeout(() => { t.hidden = true; }, opts.err ? 9000 : 5000);
}
const fail = (e) => toast(e.message || String(e), { err: true });

// ── 되돌리기 ──────────────────────────────────────────
const snap = () => JSON.stringify({ sheets: S.sheets.map((s) => ({ ...s, blocks: s.blocks.map((b) => ({ ...b, off: [...b.off] })) })), sel: S.sel });
function remember() { S.undo.push(snap()); if (S.undo.length > 30) S.undo.shift(); }
function undo() {
  const last = S.undo.pop();
  if (!last) return toast("되돌릴 것이 없습니다.");
  const o = JSON.parse(last);
  S.sheets = o.sheets.map((s) => ({ ...s, blocks: s.blocks.map((b) => ({ ...b, off: new Set(b.off) })) }));
  S.sel = o.sel;
  changed();
  toast("되돌렸습니다.");
}

// ── 시트 계산 ─────────────────────────────────────────
function keptUnits(b) { return b.units.filter((u) => !b.off.has(u)); }
function scaleOf(b, u) { return (b.scale && b.scale[u]) || 1; }
function sheetCount(s) { return s.blocks.reduce((n, b) => n + keptUnits(b).length, 0); }
function jobSheets(list) {
  return list
    .map((s) => ({
      name: s.name.trim() || "시트",
      blocks: s.blocks.map((b) => { const units = keptUnits(b); return { source: b.source, units, scale: units.map((u) => scaleOf(b, u)) }; })
        .filter((b) => b.units.length && book(b.source)),
    }))
    .filter((s) => s.blocks.length);
}
function job(list = S.sheets) {
  return { sheets: jobSheets(list), layout: { ...S.layout, perRow: Math.round(S.layout.perRow) }, deco: { ...S.deco }, output: { ...S.output } };
}
/** 보이는 쪽 번호. 번호가 없는 쪽(표지 등)은 PDF 순서를 괄호로 보입니다. */
function label(bk, u) { const l = bk.units[u] && bk.units[u].label; return l || `(${u + 1})`; }
function rangeName(bk, units) {
  if (!units.length) return "빈 시트";
  const a = label(bk, units[0]), b = label(bk, units[units.length - 1]);
  return a === b ? `${a}쪽` : `${a}-${b}쪽`;
}
function pushBlock(blocks, b) {
  const last = blocks[blocks.length - 1];
  if (last && last.source === b.source && last.units.length && b.units.length && b.units[0] === last.units[last.units.length - 1] + 1) {
    last.units = last.units.concat(b.units);
    b.off.forEach((u) => last.off.add(u));
    last.scale = { ...(last.scale || {}), ...(b.scale || {}) };
  } else blocks.push(b);
}
/** "12-15, 18" → 단위 번호. 보이는 쪽 번호(label)로 찾고, 없으면 순서로. */
function parsePages(bk, text) {
  const byLabel = new Map();
  bk.units.forEach((u, i) => { if (u.label && !byLabel.has(u.label)) byLabel.set(u.label, i); });
  const out = [];
  const parts = text.split(/[,;\s]+/).filter(Boolean);
  if (!parts.length) throw new Error("넣을 쪽 번호를 써 주세요. (예: 12-15, 18)");
  for (const part of parts) {
    const m = part.match(/^(\d+)(?:[-~–](\d+))?(?:쪽)?$/);
    if (!m) throw new Error(`"${part}"를 읽지 못했습니다. 12-15, 18처럼 써 주세요.`);
    const a = +m[1], b = m[2] ? +m[2] : a;
    if (b < a) throw new Error(`"${part}": 앞 번호가 더 큽니다.`);
    if (b - a > 2000) throw new Error(`"${part}": 범위가 너무 넓습니다.`);
    for (let n = a; n <= b; n++) {
      const k = byLabel.has(String(n)) ? byLabel.get(String(n)) : n - 1;
      if (k < 0 || k >= bk.units.length) throw new Error(`${n}쪽이 없습니다. 「${bk.name}」: ${label(bk, 0)}~${label(bk, bk.units.length - 1)}쪽`);
      if (!out.includes(k)) out.push(k);
    }
  }
  return out;
}
/** 책 설정(나누기·돌리기 등)이 바뀌어 단위 번호가 달라지면, 같은 PDF 쪽을 가리키도록 옮깁니다(순서·뺌·크기 유지). */
function remap(oldBk, newBk) {
  const byPage = new Map();
  newBk.units.forEach((u, i) => { if (!byPage.has(u.p)) byPage.set(u.p, []); byPage.get(u.p).push(i); });
  for (const s of S.sheets) for (const b of s.blocks) {
    if (b.source !== newBk.id) continue;
    const units = [], off = new Set(), scale = {};
    for (const u of b.units) {
      const ou = oldBk.units[u];
      if (!ou) continue;
      let to = byPage.get(ou.p) || [];
      if (ou.part !== "full" && to.length > 1) to = to.filter((i) => newBk.units[i].part === ou.part);
      for (const t of to) {
        if (units.includes(t)) continue;
        units.push(t);
        if (b.off.has(u)) off.add(t);
        if (b.scale && b.scale[u]) scale[t] = b.scale[u];
      }
    }
    b.units = units; b.off = off; b.scale = scale;
  }
  if (oldBk.units.length !== newBk.units.length) S.pick = null;
}
/** 펼침면에서 왼쪽 쪽인지(배치 계산과 같은 규칙) */
function isLeft(bk, u) {
  const n = u + 1 + (bk.opts.offset || 0);
  return S.layout.firstLeft ? Math.abs(n % 2) === 1 : n % 2 === 0;
}

// ── 책 ────────────────────────────────────────────────
const OFFICE = /\.(pptx?|ppsx?|key|docx?|pages|rtf)$/i;
let adding = 0;
async function addPaths(paths) {
  if (!paths || !paths.length) return;
  const office = paths.some((p) => OFFICE.test(p));
  adding++;
  toast(office
    ? "파일을 넣는 중입니다. PPT·Word는 Keynote·Pages로 PDF를 만들어 넣습니다(처음에는 '제어 허용' 창이 뜰 수 있습니다. 허용을 눌러 주세요)."
    : "파일을 넣는 중입니다…", { sticky: true });
  try {
    const { job: id } = await api("/api/sources/add", { paths });
    let d, last = "";
    for (;;) {
      d = await api("/api/sources/add/status", { job: id });
      if (d.done) break;
      if (d.message && d.message !== last) { last = d.message; toast(`${d.message}…${office ? " (처음에는 '제어 허용' 창이 뜰 수 있습니다. 허용을 눌러 주세요)" : ""}`, { sticky: true }); }
      await new Promise((r) => setTimeout(r, 400));
    }
    await gotBooks(d);
  } catch (e) { fail(e); }
  finally { adding--; }
}
async function pickBooks() {
  try { const d = await api("/api/sources/pick"); addPaths(d.paths || []); } catch (e) { fail(e); }
}
async function gotBooks(d) {
  const first = S.books.length === 0;
  for (const s of d.sources || []) S.books.push(s);
  const errs = (d.errors || []).map((e) => e.message).join(" / ");
  if (!(d.sources || []).length) { renderAll(); if (errs) toast(errs, { err: true }); return; }
  const names = d.sources.map((s) => s.name).join(", ");
  let msg;
  if (first) {
    await autoPlan(false);
    msg = `넣었습니다: ${names}`;
  } else {
    msg = `넣었습니다: ${names} · 시트의 「+ 다른 책」이나 「쪽 둘러보기」로 함께 놓을 수 있습니다.`;
  }
  const sp = d.sources.find((s) => s.spreadLikely);
  if (sp) msg += " · 가로 쪽은 그대로 한 장씩 놓았습니다. 두 쪽을 한 장으로 스캔한 책이면 01 책에서 「두 쪽 한 장 나누기」를 켜세요.";
  renderAll();
  toast(errs ? `${msg} · 넣지 못함: ${errs}` : msg, { err: !!errs });
}
async function setBookOpt(id, patch) {
  const old = book(id);
  if (!old) return;
  try {
    const nb = await api("/api/sources/update", { id, opts: patch });
    remap(old, nb);
    S.books[S.books.indexOf(old)] = nb;
    renderAll();
  } catch (e) { fail(e); }
}
async function removeBook(id) {
  const bk = book(id);
  try { await api("/api/sources/remove", { id }); } catch (e) { return fail(e); }
  S.books = S.books.filter((b) => b.id !== id);
  remember();
  for (const s of S.sheets) s.blocks = s.blocks.filter((b) => b.source !== id);
  S.sheets = S.sheets.filter((s) => s.blocks.length);
  S.undo = [];  // 지운 책은 되돌릴 수 없어서 기록을 비웁니다.
  if (!S.sheets.length && S.books.length) await autoPlan(false);
  else if (!sheetOf(S.sel)) S.sel = S.sheets[0] ? S.sheets[0].key : null;
  renderAll();
  toast(`뺐습니다: ${bk ? bk.name : "책"}`);
}
async function makeMain(id) {
  const bk = book(id);
  S.books = [bk, ...S.books.filter((b) => b !== bk)];
  api("/api/sources/order", { ids: S.books.map((b) => b.id) }).catch(() => {});
  await autoPlan(true);
  renderAll();
}

// ── 시트 나누기 ───────────────────────────────────────
/** 목차가 없는 책에서 '목차대로'를 고르면 몇 쪽씩으로 나눕니다(고른 값은 그대로 둡니다). */
function effMode() {
  const main = S.books[0];
  const noToc = main && !(main.toc || []).length;
  return noToc && (S.plan.mode === "toc" || S.plan.mode === "toc2") ? "every" : S.plan.mode;
}
async function autoPlan(keepUndo) {
  const main = S.books[0];
  if (!main) { S.sheets = []; S.sel = null; return changed(); }
  try {
    const d = await api("/api/plan", { source: main.id, mode: effMode(), every: Math.max(1, Math.round(S.plan.every)), text: S.plan.ranges });
    if (keepUndo && S.sheets.length) remember();
    S.sheets = d.sheets.map((s) => ({ key: keySeq++, name: s.name, blocks: [{ source: main.id, units: s.units, off: new Set() }] }));
    S.plan.how = d.how;
    S.sel = S.sheets[0] ? S.sheets[0].key : null;
    S.adding = null;
    changed();
    saveSettings();
    if (keepUndo && S.undo.length) toast(`${d.how}: 시트 ${S.sheets.length}장으로 나눴습니다.`, { action: { label: "되돌리기", fn: undo } });
  } catch (e) { fail(e); }
}

function splitAt(key, bi, pos) {
  const i = S.sheets.findIndex((s) => s.key === key);
  const s = S.sheets[i];
  const b = s.blocks[bi];
  remember();
  const tail = b.units.slice(pos);
  const nb = { source: b.source, units: tail, off: new Set(tail.filter((u) => b.off.has(u))) };
  const rest = [nb, ...s.blocks.slice(bi + 1)];
  b.units = b.units.slice(0, pos);
  b.off = new Set(b.units.filter((u) => b.off.has(u)));
  s.blocks = s.blocks.slice(0, bi + 1);
  const bk = book(b.source);
  const entry = (bk.toc || []).filter((t) => t.unit === tail[0]).sort((x, y) => y.level - x.level)[0];
  const ns = { key: keySeq++, name: entry && entry.title ? entry.title : rangeName(bk, tail), blocks: rest };
  S.sheets.splice(i + 1, 0, ns);
  S.sel = ns.key;
  changed();
  toast(`시트를 둘로 나눴습니다: ${ns.name}`, { action: { label: "되돌리기", fn: undo } });
}
function mergeUp(key) {
  const i = S.sheets.findIndex((s) => s.key === key);
  if (i < 1) return;
  remember();
  const [s] = S.sheets.splice(i, 1);
  for (const b of s.blocks) pushBlock(S.sheets[i - 1].blocks, b);
  S.sel = S.sheets[i - 1].key;
  changed();
  toast(`위 시트와 합쳤습니다: 「${s.name}」`, { action: { label: "되돌리기", fn: undo } });
}
function moveSheet(key, d) {
  const i = S.sheets.findIndex((s) => s.key === key), j = i + d;
  if (j < 0 || j >= S.sheets.length) return;
  remember();
  [S.sheets[i], S.sheets[j]] = [S.sheets[j], S.sheets[i]];
  changed();
  requestAnimationFrame(() => { const el = document.querySelector(`[data-sheet="${key}"] .sheet-no`); if (el) el.focus(); });
}
function deleteSheet(key) {
  remember();
  const i = S.sheets.findIndex((s) => s.key === key);
  const [s] = S.sheets.splice(i, 1);
  if (S.sel === key) S.sel = S.sheets[Math.min(i, S.sheets.length - 1)] ? S.sheets[Math.min(i, S.sheets.length - 1)].key : null;
  changed();
  toast(`「${s.name}」 시트를 지웠습니다.`, { action: { label: "되돌리기", fn: undo } });
}
function removeBlock(key, bi) {
  const s = sheetOf(key);
  remember();
  s.blocks.splice(bi, 1);
  if (!s.blocks.length) S.sheets = S.sheets.filter((x) => x !== s);
  changed();
  toast("이 책 묶음을 시트에서 뺐습니다.", { action: { label: "되돌리기", fn: undo } });
}
function addOther(key, sourceId, text) {
  const bk = book(sourceId);
  try {
    const units = parsePages(bk, text);
    remember();
    pushBlock(sheetOf(key).blocks, { source: bk.id, units, off: new Set() });
    S.adding = null;
    changed();
  } catch (e) { fail(e); }
}
function toggleOff(key, bi, u) {
  const b = sheetOf(key).blocks[bi];
  if (b.off.has(u)) b.off.delete(u); else b.off.add(u);
  paintThumb(key, bi, u);
  changed({ sheets: false });
  const head = document.querySelector(`[data-sheet="${key}"] .sheet-count`);
  if (head) head.textContent = `${sheetCount(sheetOf(key))}쪽`;
}
function select(key) {
  if (S.sel === key) return;
  S.sel = key;
  if (S.pick && S.pick.key !== key) { S.pick = null; paintPick(); }
  for (const el of document.querySelectorAll(".sheet")) el.classList.toggle("sel", +el.dataset.sheet === key);
  refreshPreview();
}

// ── 쪽 고르기(시트 안) ────────────────────────────────
const pid = (bi, u) => `${bi}:${u}`;
/** 고른 쪽을 시트 순서대로: [{bi, pos, u, b}] */
function picked() {
  if (!S.pick) return [];
  const s = sheetOf(S.pick.key);
  if (!s) return [];
  const out = [];
  s.blocks.forEach((b, bi) => b.units.forEach((u, pos) => { if (S.pick.items.has(pid(bi, u))) out.push({ bi, pos, u, b }); }));
  return out;
}
function pickThumb(key, bi, pos, e) {
  const s = sheetOf(key);
  select(key);
  const id = pid(bi, s.blocks[bi].units[pos]);
  if (!S.pick || S.pick.key !== key) S.pick = { key, items: new Set(), anchor: null };
  const P = S.pick;
  if (e.shiftKey && P.anchor) {
    const flat = s.blocks.flatMap((b, i) => b.units.map((u) => pid(i, u)));
    const a = flat.indexOf(P.anchor), z = flat.indexOf(id);
    if (!(e.metaKey || e.ctrlKey)) P.items.clear();
    if (a >= 0 && z >= 0) for (let i = Math.min(a, z); i <= Math.max(a, z); i++) P.items.add(flat[i]);
  } else if (e.metaKey || e.ctrlKey) {
    if (P.items.has(id)) P.items.delete(id); else P.items.add(id);
    P.anchor = id;
  } else {
    const again = P.items.size === 1 && P.items.has(id);
    P.items.clear();
    if (!again) P.items.add(id);   // 한 번 더 누르면 고르기를 풉니다.
    P.anchor = id;
  }
  if (!P.items.size) S.pick = null;
  paintPick();
}
function clearPick() { if (S.pick) { S.pick = null; paintPick(); } }
/** 시트 그림을 다시 그리지 않고 고른 표시만 바꿉니다. */
function paintPick() {
  for (const fig of document.querySelectorAll(".sheet .thumb")) {
    const on = !!(S.pick && +fig.dataset.sheet === S.pick.key && S.pick.items.has(fig.dataset.id));
    fig.classList.toggle("picked", on);
    const b = fig.querySelector(".pg");
    if (b) b.setAttribute("aria-pressed", on ? "true" : "false");
  }
  renderPageBar();
}
function paintThumb(key, bi, u) {
  const fig = document.querySelector(`.sheet .thumb[data-sheet="${key}"][data-id="${pid(bi, u)}"]`);
  if (!fig) return;
  const b = sheetOf(key).blocks[bi];
  const out = b.off.has(u);
  fig.classList.toggle("out", out);
  const x = fig.querySelector(".x");
  x.textContent = out ? "↺" : "×";
  x.title = out ? "다시 넣기" : "이 쪽 빼기";
  x.setAttribute("aria-label", `${label(book(b.source), u)}쪽 ${out ? "다시 넣기" : "빼기"}`);
  const sc = scaleOf(b, u);
  const badge = fig.querySelector(".badge");
  badge.textContent = sc !== 1 ? `${Math.round(sc * 100)}%` : "";
  badge.hidden = sc === 1;
}

/** 고른 쪽 도구: 크기·돌리기·자리·보내기·빼기·크게 보기 */
function renderPageBar() {
  const bar = $("pagebar");
  const list = picked();
  if (!list.length) { bar.hidden = true; bar.replaceChildren(); return; }
  bar.hidden = false;
  const s = sheetOf(S.pick.key);
  const scales = [...new Set(list.map((x) => scaleOf(x.b, x.u)))];
  const cur = scales[0];
  const allOut = list.every((x) => x.b.off.has(x.u));
  const send = h("select", { "aria-label": "고른 쪽을 다른 시트로 보내기", onchange: (e) => { const v = e.target.value; e.target.value = ""; if (v) sendPicked(v); } },
    h("option", { value: "", text: "다른 시트로…" }),
    S.sheets.map((t, i) => t.key === s.key ? null : h("option", { value: String(t.key), text: `${String(i + 1).padStart(2, "0")} ${t.name}` })),
    h("option", { value: "new", text: "＋ 새 시트로" }));
  const one = list.length === 1 ? label(book(list[0].b.source), list[0].u) : null;
  bar.replaceChildren(
    h("span", { class: "pb-count" }, h("b", { class: "mono", text: String(list.length) }), one ? `쪽 고름 (${one}쪽)` : "쪽 고름"),
    h("div", { class: "pb-group", role: "group", "aria-label": "크기" }, h("span", { class: "pb-label", text: "크기" }),
      h("div", { class: "stepper small" },
        h("button", { type: "button", "aria-label": "작게", disabled: cur <= 0.3 && scales.length === 1, onclick: () => scalePicked(-0.1) }, "−"),
        h("output", { text: scales.length > 1 ? "섞임" : `${Math.round(cur * 100)}%` }),
        h("button", { type: "button", "aria-label": "크게", disabled: cur >= 3 && scales.length === 1, onclick: () => scalePicked(0.1) }, "+")),
      h("button", { class: "tool", type: "button", disabled: scales.length === 1 && cur === 1, onclick: () => scalePicked(0) }, "100%")),
    h("div", { class: "pb-group", role: "group", "aria-label": "돌리기" }, h("span", { class: "pb-label", text: "돌리기" }),
      h("button", { class: "tool", type: "button", title: "왼쪽으로 돌리기", "aria-label": "왼쪽으로 90도 돌리기", onclick: () => rotatePages(pagesOf(list), -90) }, "⟲"),
      h("button", { class: "tool", type: "button", title: "오른쪽으로 돌리기", "aria-label": "오른쪽으로 90도 돌리기", onclick: () => rotatePages(pagesOf(list), 90) }, "⟳")),
    h("div", { class: "pb-group", role: "group", "aria-label": "자리 옮기기" }, h("span", { class: "pb-label", text: "자리" }),
      h("button", { class: "tool", type: "button", title: "앞으로", "aria-label": "앞으로 한 칸", onclick: () => movePicked(-1) }, "←"),
      h("button", { class: "tool", type: "button", title: "뒤로", "aria-label": "뒤로 한 칸", onclick: () => movePicked(1) }, "→")),
    send,
    h("button", { class: "tool", type: "button", onclick: () => offPicked(!allOut) }, allOut ? "다시 넣기" : "빼기"),
    h("button", { class: "tool", type: "button", onclick: () => openViewer(list[0].b.source, list[0].b.units, list[0].pos) }, "크게 보기"),
    h("button", { class: "tool ghost", type: "button", "aria-label": "고르기 풀기", title: "고르기 풀기 (esc)", onclick: clearPick }, "✕"));
}
/** 고른 쪽 → 책마다 PDF 쪽 번호 */
function pagesOf(list) {
  const m = new Map();
  for (const x of list) {
    const bk = book(x.b.source);
    if (!bk) continue;
    if (!m.has(bk.id)) m.set(bk.id, new Set());
    m.get(bk.id).add(bk.units[x.u].p);
  }
  return m;
}
function scalePicked(d) {
  const list = picked();
  if (!list.length) return;
  remember();
  const base = scaleOf(list[0].b, list[0].u);
  const v = d === 0 ? 1 : Math.round(Math.min(3, Math.max(0.3, base + d)) * 10) / 10;
  for (const x of list) {
    x.b.scale = x.b.scale || {};
    if (v === 1) delete x.b.scale[x.u]; else x.b.scale[x.u] = v;
    paintThumb(S.pick.key, x.bi, x.u);
  }
  renderPageBar();
  changed({ sheets: false });
}
function offPicked(out) {
  const list = picked();
  remember();
  for (const x of list) { if (out) x.b.off.add(x.u); else x.b.off.delete(x.u); paintThumb(S.pick.key, x.bi, x.u); }
  const head = document.querySelector(`[data-sheet="${S.pick.key}"] .sheet-count`);
  if (head) head.textContent = `${sheetCount(sheetOf(S.pick.key))}쪽`;
  renderPageBar();
  changed({ sheets: false });
}
function movePicked(d) {
  const s = sheetOf(S.pick.key);
  const list = picked();
  if (!list.length) return;
  remember();
  let moved = false;
  for (const b of s.blocks) {
    const bi = s.blocks.indexOf(b);
    const on = (u) => S.pick.items.has(pid(bi, u));
    const order = d < 0 ? b.units.map((_, i) => i) : b.units.map((_, i) => b.units.length - 1 - i);
    for (const i of order) {
      const j = i + d;
      if (!on(b.units[i]) || j < 0 || j >= b.units.length || on(b.units[j])) continue;
      [b.units[i], b.units[j]] = [b.units[j], b.units[i]];
      moved = true;
    }
  }
  if (!moved) { S.undo.pop(); return toast(d < 0 ? "이미 맨 앞입니다." : "이미 맨 뒤입니다."); }
  changed();
}
function sendPicked(to) {
  const s = sheetOf(S.pick.key);
  const list = picked();
  if (!list.length) return;
  remember();
  const moving = list.map((x) => ({ source: x.b.source, u: x.u, off: x.b.off.has(x.u), sc: scaleOf(x.b, x.u) }));
  for (const x of list) x.b.units = x.b.units.filter((u) => u !== x.u);
  s.blocks = s.blocks.filter((b) => b.units.length);
  const blocks = [];
  for (const m of moving) {
    const nb = { source: m.source, units: [m.u], off: new Set(m.off ? [m.u] : []), scale: m.sc !== 1 ? { [m.u]: m.sc } : {} };
    const last = blocks[blocks.length - 1];
    if (last && last.source === m.source) { last.units.push(m.u); if (m.off) last.off.add(m.u); Object.assign(last.scale, nb.scale); } else blocks.push(nb);
  }
  let target;
  if (to === "new") {
    const bk = book(moving[0].source);
    target = { key: keySeq++, name: rangeName(bk, blocks[0].units), blocks: [] };
    S.sheets.splice(S.sheets.indexOf(s) + 1, 0, target);
  } else target = sheetOf(+to);
  for (const b of blocks) pushBlock(target.blocks, b);
  if (!s.blocks.length) S.sheets = S.sheets.filter((x) => x !== s);
  S.pick = null;
  S.sel = target.key;
  changed();
  toast(`${moving.length}쪽을 「${target.name}」 시트로 옮겼습니다.`, { action: { label: "되돌리기", fn: undo } });
  requestAnimationFrame(() => { const el = document.querySelector(`[data-sheet="${target.key}"]`); if (el) el.scrollIntoView({ block: "nearest" }); });
}
/** PDF 쪽 돌리기. 이 쪽이 놓인 모든 시트에 함께 적용됩니다. pages: Map(책 → Set(PDF 쪽)) */
async function rotatePages(pages, by) {
  try {
    for (const [id, set] of pages) {
      const old = book(id);
      const nb = await api("/api/sources/rotate", { id, pages: [...set], by });
      remap(old, nb);
      S.books[S.books.indexOf(old)] = nb;
    }
  } catch (e) { return fail(e); }
  renderAll();
  if (B.open) renderBrowser();
  if (V.open) drawViewer();
}

// ── 그리기 ────────────────────────────────────────────
function renderAll() {
  const has = S.books.length > 0;
  $("hero").hidden = has;
  $("work").hidden = !has;
  renderTop();
  if (!has) return;
  renderBooks();
  renderPlan();
  renderSheets();
  renderSettings();
  renderMake();
  refreshPreview();
  refreshEstimate();
}

function renderTop() {
  if (S.info) { $("brand").textContent = S.info.name; document.title = S.info.name; }
  const js = jobSheets(S.sheets);
  $("n-books").textContent = S.books.length ? `${S.books.length}권` : "";
  $("n-sheets").textContent = js.length ? `${js.length}장` : "";
  $("nav-books").classList.toggle("done", S.books.length > 0);
  $("nav-sheets").classList.toggle("done", js.length > 0);
  const running = S.job && S.job.state === "running";
  const can = js.length > 0 && !running && numbersReady();
  $("make-top").disabled = !can;
  $("make").disabled = !can;
  $("make-top").textContent = running ? "만드는 중…" : "Numbers로 만들기";
  $("make").textContent = running ? "만드는 중…" : "Numbers로 만들기";
}

function check(label, small, checked, onchange) {
  return h("label", { class: "check" },
    h("input", { type: "checkbox", checked, onchange: (e) => onchange(e.target.checked) }),
    h("span", {}, label, small ? h("small", { text: small }) : null));
}

const KIND = { pdf: "PDF", images: "그림", slides: "슬라이드", doc: "문서" };
const anchors = {};  // 책마다 "PDF n쪽이 책 m쪽"에서 사용자가 쓴 n
function renderBooks() {
  const box = $("books");
  box.replaceChildren(...S.books.map((bk, i) => {
    const o = bk.opts;
    const tocN = (bk.toc || []).length;
    const anchor = Math.min(bk.units.length, anchors[bk.id] || (o.offset < 0 ? 1 - o.offset : 1));  // 기본: 책 1쪽이 되는 PDF 쪽
    const kindName = KIND[bk.kind] || "PDF";
    const pdfIn = h("input", { class: "input small mono", type: "number", min: 1, max: bk.units.length, value: anchor, "aria-label": o.split ? "나눈 쪽 순서" : `${kindName} 쪽` });
    const bookIn = h("input", { class: "input small mono", type: "number", value: anchor + o.offset, "aria-label": "책 쪽 번호" });
    const applyOffset = () => {
      const p = parseInt(pdfIn.value, 10), n = parseInt(bookIn.value, 10);
      if (!Number.isFinite(p) || !Number.isFinite(n) || p < 1 || p > bk.units.length) return;
      anchors[bk.id] = p;
      if (n - p !== o.offset) setBookOpt(bk.id, { offset: n - p });
    };
    pdfIn.addEventListener("change", applyOffset);
    bookIn.addEventListener("change", applyOffset);
    const crop = Math.round(o.crop * 100);
    const wides = bk.units.filter((u) => u.wide).length;
    const turned = bk.units.filter((u) => u.rot).length;
    const canSplit = bk.kind === "pdf" || bk.kind === "images";
    return h("article", { class: `book${i === 0 ? " main" : ""}`, title: bk.path },
      h("div", { class: "book-head" },
        h("div", { class: "tags" },
          h("span", { class: "tag", text: i === 0 ? "주 교재" : "함께 쓰는 책" }),
          h("span", { class: "tag kind", text: bk.kind === "images" && bk.files > 1 ? `그림 ${bk.files}장` : kindName })),
        h("div", { class: "book-name", text: bk.name }),
        h("div", { class: "book-meta", text: [
          `${bk.pageCount}쪽`,
          tocN ? `목차 ${tocN}개` : null,
          wides ? (wides === bk.units.length ? "모두 가로" : `가로 ${wides}쪽`) : null,
          turned ? `돌림 ${turned}쪽` : null,
          bk.units.length !== bk.pageCount ? `그림 ${bk.units.length}장` : null,
        ].filter(Boolean).join(" · ") })),
      h("div", { class: "book-body" },
        h("button", { class: "btn secondary browse", type: "button", onclick: () => openBrowser(bk.id) }, "쪽 둘러보기", h("small", { class: "mono", text: `${bk.units.length}` })),
        canSplit ? check("두 쪽 한 장 나누기", bk.spreadLikely && !o.split ? "가로 쪽이 많습니다. 펼침면으로 스캔한 책이면 켜세요" : "가로로 넓은 쪽을 반으로 나눕니다", o.split, (v) => setBookOpt(bk.id, { split: v })) : null,
        bk.hasTrim ? check("재단선 빼기", "인쇄용 여백과 재단 표시를 뺍니다", o.trim, (v) => setBookOpt(bk.id, { trim: v })) : null,
        h("div", { class: "row" }, "가장자리 자르기",
          h("div", { class: "stepper" },
            h("button", { type: "button", "aria-label": "덜 자르기", disabled: crop <= 0, onclick: () => setBookOpt(bk.id, { crop: Math.max(0, crop - 1) / 100 }) }, "−"),
            h("output", { text: `${crop}%` }),
            h("button", { type: "button", "aria-label": "더 자르기", disabled: crop >= 20, onclick: () => setBookOpt(bk.id, { crop: Math.min(20, crop + 1) / 100 }) }, "+"))),
        h("div", { class: "row" }, "쪽 번호 맞추기"),
        h("div", { class: "row pair" }, o.split ? "나눈" : kindName, pdfIn, h("span", { class: "nw", text: "쪽 = 책" }), bookIn, "쪽")),
      h("div", { class: "book-actions" },
        i > 0 ? h("button", { class: "tool", type: "button", onclick: () => makeMain(bk.id) }, "주 교재로") : null,
        h("button", { class: "tool danger", type: "button", onclick: () => removeBook(bk.id) }, "빼기")));
  }));
}

function renderPlan() {
  const mode = effMode();
  for (const b of $("plan-mode").querySelectorAll("button")) b.setAttribute("aria-pressed", b.dataset.v === mode ? "true" : "false");
  $("every-wrap").hidden = mode !== "every";
  $("ranges-wrap").hidden = S.plan.mode !== "ranges";
  $("every").value = S.plan.every;
  if (document.activeElement !== $("ranges")) $("ranges").value = S.plan.ranges;
  const main = S.books[0];
  const noToc = main && !(main.toc || []).length;
  for (const b of $("plan-mode").querySelectorAll('[data-v="toc"], [data-v="toc2"]')) {
    b.disabled = !!noToc;
    b.title = noToc ? "이 파일에는 목차(책갈피)가 없습니다" : "";
  }
  const how = $("how");
  how.replaceChildren();
  if (S.plan.how) how.append(h("b", { text: S.plan.how }), " — 쪽을 눌러 고르면 크기·돌리기·옮기기를 합니다(⇧ 이어서, ⌘ 골라서). ×로 빼고, 쪽 사이 ✂로 시트를 나눕니다.");
  const js = jobSheets(S.sheets);
  $("sheet-sum").textContent = js.length ? `시트 ${js.length}장 · 쪽 ${js.reduce((n, s) => n + s.blocks.reduce((m, b) => m + b.units.length, 0), 0)}개` : "";
}

const io = "IntersectionObserver" in window ? new IntersectionObserver((ents) => {
  for (const e of ents) if (e.isIntersecting) { const img = e.target; img.src = img.dataset.src; io.unobserve(img); }
}, { root: null, rootMargin: "400px" }) : null;
/** 쪽 그림의 긴 변(px): 보일 높이 × 가로 비율 × 화면 배율 */
function thumbW(bk, u, hpx) {
  const un = bk.units[u];
  const a = un ? un.w / Math.max(1, un.h) : 0.7;
  return Math.min(1800, Math.max(80, Math.ceil((hpx * Math.max(1, a) * (window.devicePixelRatio || 1)) / 40) * 40));
}
function lazyImg(src, alt, cls) {
  const img = h("img", { alt, class: cls, decoding: "async" });
  if (io) { img.dataset.src = src; io.observe(img); } else img.src = src;
  return img;
}

function renderSheets() {
  const box = $("sheets");
  if (io) io.disconnect();
  const sc = $("col-sheets").scrollTop;
  box.style.setProperty("--th", `${S.view.thumb}px`);
  if (S.pick && !sheetOf(S.pick.key)) S.pick = null;
  if (S.pick) {
    const ok = new Set(sheetOf(S.pick.key).blocks.flatMap((b, bi) => b.units.map((u) => pid(bi, u))));
    for (const id of [...S.pick.items]) if (!ok.has(id)) S.pick.items.delete(id);
    if (!S.pick.items.size) S.pick = null;
  }
  if (!S.sheets.length) {
    box.replaceChildren(h("p", { class: "muted", text: "시트가 없습니다. 위에서 나누는 방법을 고르세요." }));
    return;
  }
  box.replaceChildren(...S.sheets.map((s, si) => {
    const nameIn = h("input", { class: "sheet-name", value: s.name, "aria-label": `시트 ${si + 1} 이름`, title: "눌러서 시트 이름 고치기", placeholder: "시트 이름", maxlength: 60 });
    nameIn.addEventListener("input", () => { s.name = nameIn.value; changed({ sheets: false }); });
    nameIn.addEventListener("focus", () => select(s.key));
    const el = h("article", { class: `sheet${s.key === S.sel ? " sel" : ""}`, "data-sheet": s.key },
      h("div", { class: "sheet-head" },
        h("button", { class: "sheet-no", type: "button", "aria-label": `시트 ${si + 1} 보기`, title: "이 시트 미리보기", onclick: () => select(s.key) }, String(si + 1).padStart(2, "0")),
        nameIn,
        h("span", { class: "sheet-count mono", text: `${sheetCount(s)}쪽` }),
        h("div", { class: "sheet-tools" },
          h("button", { class: "tool", type: "button", title: "위로", "aria-label": "시트를 위로", disabled: si === 0, onclick: () => moveSheet(s.key, -1) }, "↑"),
          h("button", { class: "tool", type: "button", title: "아래로", "aria-label": "시트를 아래로", disabled: si === S.sheets.length - 1, onclick: () => moveSheet(s.key, 1) }, "↓"),
          si > 0 ? h("button", { class: "tool", type: "button", onclick: () => mergeUp(s.key) }, "위와 합치기") : null,
          h("button", { class: "tool", type: "button", "aria-expanded": S.adding === s.key ? "true" : "false", onclick: () => { S.adding = S.adding === s.key ? null : s.key; select(s.key); renderSheets(); } }, "+ 다른 책"),
          h("button", { class: "tool danger", type: "button", onclick: () => deleteSheet(s.key) }, "지우기"))),
      s.blocks.map((b, bi) => renderBlock(s, b, bi)),
      S.adding === s.key ? renderAddForm(s) : null);
    el.addEventListener("click", (e) => { if (!e.target.closest("button, input, select")) select(s.key); });
    return el;
  }));
  $("col-sheets").scrollTop = sc;
  renderPageBar();
}

function renderBlock(s, b, bi) {
  const bk = book(b.source);
  if (!bk) return null;
  const many = s.blocks.length > 1 || b.source !== (S.books[0] && S.books[0].id);
  const row = h("div", { class: "thumbs" });
  b.units.forEach((u, pos) => {
    if (pos > 0) {
      const paired = bk.kind === "pdf" || bk.kind === "doc";  // 사진·슬라이드는 짝을 짓지 않습니다.
      const tight = S.layout.mode === "spread" && paired && b.units[pos - 1] === u - 1 && !bk.units[u].wide && !bk.units[u - 1].wide && isLeft(bk, u - 1) && !isLeft(bk, u);
      row.append(h("button", { class: `cut${tight ? " tight" : ""}`, type: "button", title: "여기서 시트 나누기", "aria-label": `${label(bk, u)}쪽 앞에서 시트 나누기`, onclick: () => splitAt(s.key, bi, pos) }, "✂"));
    }
    const out = b.off.has(u);
    const id = pid(bi, u);
    const on = !!(S.pick && S.pick.key === s.key && S.pick.items.has(id));
    const sc = scaleOf(b, u);
    const un = bk.units[u];
    const th = S.view.thumb;
    const fig = h("figure", { class: `thumb${out ? " out" : ""}${on ? " picked" : ""}${un.wide ? " wide" : ""}`, "data-sheet": s.key, "data-id": id });
    const img = lazyImg(thumbURL(bk, u, thumbW(bk, u, th)), `${label(bk, u)}쪽`);
    img.style.width = `${Math.round(th * un.w / Math.max(1, un.h))}px`;
    fig.append(
      h("button", { class: "pg", type: "button", "aria-pressed": on ? "true" : "false", "aria-label": `${label(bk, u)}쪽 고르기`, title: "눌러서 고르기 · 두 번 눌러 크게 보기",
        onclick: (e) => pickThumb(s.key, bi, pos, e), ondblclick: () => openViewer(bk.id, b.units, pos) },
        img,
        h("span", { class: "badge mono", text: sc !== 1 ? `${Math.round(sc * 100)}%` : "", hidden: sc === 1 })),
      h("button", { class: "x", type: "button", title: out ? "다시 넣기" : "이 쪽 빼기", "aria-label": `${label(bk, u)}쪽 ${out ? "다시 넣기" : "빼기"}`, onclick: () => toggleOff(s.key, bi, u) }, out ? "↺" : "×"),
      h("figcaption", { text: label(bk, u) }));
    row.append(fig);
  });
  return h("div", { class: "block" },
    many ? h("div", { class: "block-head" }, h("span", { class: "tag", text: bk.name }), `${rangeName(bk, b.units)}`,
      s.blocks.length > 1 ? h("button", { class: "tool danger", type: "button", onclick: () => removeBlock(s.key, bi) }, "이 묶음 빼기") : null) : null,
    row);
}

function renderAddForm(s) {
  const sel = h("select", { "aria-label": "넣을 책" }, S.books.map((bk) => h("option", { value: bk.id, text: bk.name })));
  if (S.books.length > 1) sel.value = S.books[1].id;
  const pages = h("input", { placeholder: "쪽: 12-15, 18", "aria-label": "넣을 쪽 번호", autocomplete: "off" });
  const go = () => addOther(s.key, sel.value, pages.value);
  pages.addEventListener("keydown", (e) => { if (e.key === "Enter") go(); });
  requestAnimationFrame(() => pages.focus());
  return h("div", { class: "other-form" },
    "이 시트 끝에", sel, pages,
    h("button", { class: "tool", type: "button", onclick: go }, "넣기"),
    h("button", { class: "tool", type: "button", onclick: () => { S.adding = null; renderSheets(); } }, "닫기"),
    S.books.length < 2 ? h("span", { class: "muted", text: "다른 파일을 01 책에 넣으면 여기서 고를 수 있습니다." }) : null);
}

function getKey(path) { const [a, b] = path.split("."); return S[a][b]; }
function setKey(path, v) { const [a, b] = path.split("."); S[a][b] = v; }

function renderSettings() {
  for (const g of document.querySelectorAll(".seg[data-key]")) {
    const cur = String(getKey(g.dataset.key));
    for (const b of g.querySelectorAll("button")) b.setAttribute("aria-pressed", b.dataset.v === cur ? "true" : "false");
  }
  for (const c of document.querySelectorAll('input[type="checkbox"][data-key]')) c.checked = !!getKey(c.dataset.key);
  for (const b of $("thumb-size").querySelectorAll("button")) b.setAttribute("aria-pressed", +b.dataset.v === S.view.thumb ? "true" : "false");
  $("row-n").textContent = S.layout.perRow;
  $("row-unit").textContent = S.layout.mode === "spread" ? "펼침면" : "쪽";
  $("first-left-wrap").hidden = S.layout.mode !== "spread";
  $("goal-wrap").hidden = !S.deco.goal;
  if (document.activeElement !== $("goal-text")) $("goal-text").value = S.deco.goalText;
  const main = S.books[0];
  $("base-name").placeholder = main ? main.name : "";
  if (document.activeElement !== $("base-name")) $("base-name").value = S.output.baseName || "";
  $("dir").textContent = S.output.dir || (main ? `넣은 파일과 같은 폴더 · ${main.folder}` : "넣은 파일과 같은 폴더");
  const n = S.info && S.info.numbers;
  const both = bothNumbers();
  $("app-wrap").hidden = !both;
  if (both) {
    $("app-new").textContent = `Numbers ${n.new.version}`;
    $("app-legacy").textContent = `이전 ${n.legacy.version}`;
  }
}

// 고른 Numbers가 이 Mac에 없으면 설치된 쪽으로 바꿉니다(예전 Numbers만 있는 Mac 등).
function fitNumbersApp() {
  const n = S.info && S.info.numbers;
  if (!n) return;
  const has = (k) => n[k] && n[k].installed;
  const other = S.output.app === "legacy" ? "new" : "legacy";
  if (!has(S.output.app) && has(other)) S.output.app = other;
}
function bothNumbers() {
  const n = S.info && S.info.numbers;
  return !!(n && n.new && n.new.installed && n.legacy && n.legacy.installed);
}

function numbersReady() {
  const n = S.info && S.info.numbers;
  if (!n) return true;
  return S.output.app === "legacy" ? n.legacy && n.legacy.installed : n.new && n.new.installed;
}

const phases = [["render", "쪽 그림"], ["numbers", "Numbers에 넣기"], ["save", "저장"], ["verify", "다시 열어 확인"]];
function secs(t) { t = Math.round(t || 0); return t < 60 ? `${t}초` : `${Math.floor(t / 60)}분 ${t % 60}초`; }
const baseName = (p) => p.split("/").pop();

function renderMake() {
  const js = jobSheets(S.sheets);
  $("s-sheets").textContent = js.length;
  $("s-images").textContent = js.reduce((n, s) => n + s.blocks.reduce((m, b) => m + b.units.length, 0), 0);
  const warn = $("numbers-warn");
  warn.replaceChildren();
  if (S.info && !numbersReady()) warn.append(h("div", { class: "warn", text: "이 Mac에서 Numbers를 찾지 못했습니다. App Store에서 Numbers를 설치한 뒤 다시 열어 주세요." }));
  if (S.output.app === "legacy" && bothNumbers()) warn.append(h("div", { class: "warn", text: "이전 Numbers는 '새로운 버전 사용' 안내 창이 뜨면 저장에서 멈출 수 있습니다. 가능하면 새 Numbers를 쓰세요." }));

  const box = $("job");
  const j = S.job;
  box.replaceChildren();
  $("make").hidden = !!(j && j.state === "running");
  if (!j || j.state === "idle") return;
  if (j.state === "running") {
    const pi = Math.max(0, phases.findIndex((p) => p[0] === j.phase));
    const within = j.total ? j.done / j.total : 0;
    const spans = [[0, 40], [40, 88], [88, 93], [93, 100]];
    const pct = Math.round(spans[pi][0] + (spans[pi][1] - spans[pi][0]) * (j.phase === "render" || j.phase === "numbers" ? within : 0.5));
    const bar = h("div", { class: "progress", role: "progressbar", "aria-valuemin": 0, "aria-valuemax": 100, "aria-valuenow": pct }, h("i", { style: { width: `${pct}%` } }), h("span", { text: `${pct}%` }));
    box.append(h("div", { class: "jobbox" },
      h("div", { class: "phases" }, phases.map((p, i) => h("span", { class: i === pi ? "on" : i < pi ? "past" : "" }, h("b", { class: "mono", text: String(i + 1).padStart(2, "0") }), p[1]))),
      bar,
      h("p", { class: "jobmsg", text: j.message }),
      h("p", { class: "hint", text: `${secs(j.elapsed)} 지남 · 만드는 동안 Numbers 창을 건드리지 말아 주세요.` }),
      h("button", { class: "btn secondary", type: "button", onclick: cancelJob }, "멈추기")));
    return;
  }
  if (j.state === "done") {
    const outs = j.outputs || [];
    const sheets = outs.reduce((n, o) => n + o.sheets, 0), imgs = outs.reduce((n, o) => n + o.images, 0);
    const ok = outs.filter((o) => o.verified === true).length;
    const mb = outs.reduce((n, o) => n + o.mb, 0);
    const list = outs.map((o) => h("div", { class: "out" },
        h("b", { text: baseName(o.path) }),
        h("span", { text: `${o.mb.toFixed(1)}MB · ${o.verified === true ? "확인 ✓ " : o.verified === false ? "확인 ✗ " : ""}${o.detail || (o.verified == null ? "확인은 건너뛰었습니다" : "")}` }),
        h("div", { class: "acts" },
          h("button", { class: "linkish", type: "button", onclick: () => api("/api/open", { path: o.path }).catch(fail) }, "Numbers에서 열기"),
          h("button", { class: "linkish", type: "button", onclick: () => api("/api/reveal", { path: o.path }).catch(fail) }, "Finder에서 보기"))));
    box.append(h("div", { class: "panel lime result" },
      h("div", { class: "mono", text: `완성 · ${secs(j.elapsed)}` }),
      h("h3", { text: `시트 ${sheets}장 · 쪽 ${imgs}개` }),
      outs.length > 3
        ? [h("div", { class: "out" },
            h("b", { text: `파일 ${outs.length}개 · ${mb.toFixed(1)}MB` }),
            h("span", { text: outs.every((o) => o.verified == null) ? "확인은 건너뛰었습니다" : ok === outs.length ? "모두 다시 열어 확인 ✓" : `확인 ✓ ${ok}개 / ${outs.length}개` }),
            h("div", { class: "acts" }, h("button", { class: "linkish", type: "button", onclick: () => api("/api/reveal", { path: outs[0].path }).catch(fail) }, "Finder에서 폴더 보기"))),
           h("details", {}, h("summary", { text: "파일마다 보기" }), list)]
        : list));
    return;
  }
  box.append(h("div", { class: j.state === "error" ? "warn" : "jobbox", text: j.message }));
}

// ── 미리보기 ──────────────────────────────────────────
let prevTimer = 0, prevSeq = 0;
function refreshPreview() { clearTimeout(prevTimer); prevTimer = setTimeout(drawPreview, 120); }
async function drawPreview() {
  const s = sheetOf(S.sel) || S.sheets[0];
  const canvas = $("canvas");
  const seq = ++prevSeq;
  if (!s || !jobSheets([s]).length) {
    canvas.replaceChildren(); canvas.style.width = "0px"; canvas.style.height = "0px";
    $("prev-name").textContent = ""; $("prev-size").textContent = ""; $("prev-count").textContent = s ? "남은 쪽이 없습니다" : "";
    return;
  }
  let L;
  try { [L] = await api("/api/layout", job([s])); } catch (e) { return fail(e); }
  if (seq !== prevSeq || !L) return;
  const cw = $("preview").clientWidth;
  const k = Math.min(1, cw / L.width);
  canvas.style.width = `${Math.round(L.width * k)}px`;
  canvas.style.height = `${Math.round(L.height * k)}px`;
  const dpr = window.devicePixelRatio || 1;
  let imgs = 0, texts = 0;
  canvas.replaceChildren(...L.items.map((it) => {
    const pos = { left: `${it.x * k}px`, top: `${it.y * k}px`, width: `${it.w * k}px`, height: `${it.h * k}px` };
    if (it.kind === "image") {
      imgs++;
      const bk = book(it.source);
      const want = Math.min(600, Math.max(80, Math.ceil((Math.max(it.w, it.h) * k * dpr) / 40) * 40));
      return h("img", { class: "pi", alt: "", src: bk ? thumbURL(bk, it.unit, want) : "", style: pos });
    }
    texts++;
    return h("div", { class: `pt ${it.kind}`, text: it.text || "", style: { ...pos, fontSize: `${Math.max(2, (it.size || 30) * k)}px` } });
  }));
  $("prev-name").textContent = `${String(S.sheets.indexOf(s) + 1).padStart(2, "0")} · ${s.name.trim() || "시트"}`;
  $("prev-size").textContent = `${Math.round(L.width).toLocaleString()} × ${Math.round(L.height).toLocaleString()} pt`;
  $("prev-count").textContent = `그림 ${imgs} · 글상자 ${texts}`;
}

// ── 쪽 둘러보기 ───────────────────────────────────────
// 책 한 권의 모든 쪽을 훑어보고, 필요한 쪽만 골라 시트로 만들거나 PDF로 뽑습니다.
const B = { open: false, id: null, size: 150, picked: new Set(), last: null };
const BSIZES = [["작게", 96], ["보통", 150], ["크게", 240]];
function openBrowser(id) {
  B.id = id || (S.books[0] && S.books[0].id);
  if (!book(B.id)) return;
  B.picked = new Set(); B.last = null;
  B.open = true;
  renderBrowser();
  const d = $("browser");
  if (!d.open) d.showModal();
  requestAnimationFrame(() => { $("br-grid").scrollTop = 0; });
}
/** 이 책의 쪽이 들어 있는 시트 번호(처음 것) */
function sheetNoByUnit(bk) {
  const m = new Map();
  S.sheets.forEach((s, i) => s.blocks.forEach((b) => { if (b.source === bk.id) b.units.forEach((u) => { if (!m.has(u) && !b.off.has(u)) m.set(u, i + 1); }); }));
  return m;
}
let bio = null;
function renderBrowser() {
  const bk = book(B.id);
  if (!bk) return closeBrowser();
  const where = sheetNoByUnit(bk);
  // 머리
  const bookSel = S.books.length > 1
    ? h("select", { "aria-label": "볼 책", onchange: (e) => openBrowser(e.target.value) }, S.books.map((b) => h("option", { value: b.id, text: b.name, selected: b.id === bk.id })))
    : h("b", { class: "br-name", text: bk.name });
  $("br-head").replaceChildren(
    h("span", { class: "no mono", text: "쪽" }), bookSel,
    h("span", { class: "muted mono", text: `${bk.units.length}쪽${where.size < bk.units.length ? ` · 시트에 없는 쪽 ${bk.units.length - where.size}` : ""}` }),
    h("div", { class: "seg br-size", role: "group", "aria-label": "쪽 그림 크기" }, BSIZES.map(([t, v]) =>
      h("button", { type: "button", "aria-pressed": B.size === v ? "true" : "false", onclick: () => { B.size = v; renderBrowser(); } }, t))),
    h("button", { class: "tool", type: "button", onclick: closeBrowser }, "닫기"));
  // 옆: 목차·쪽 번호로 고르기
  const toc = bk.toc || [];
  const rangeIn = h("input", { class: "input", placeholder: "예: 12-15, 18", "aria-label": "고를 쪽 번호", autocomplete: "off" });
  const pickRange = () => {
    try { B.picked = new Set(parsePages(bk, rangeIn.value)); B.last = null; paintBrowser(); const first = Math.min(...B.picked); jumpTo(first); }
    catch (e) { fail(e); }
  };
  rangeIn.addEventListener("keydown", (e) => { if (e.key === "Enter") pickRange(); });
  $("br-side").replaceChildren(
    h("div", { class: "field" }, h("label", { class: "label", text: "쪽 번호로 고르기" }), rangeIn,
      h("button", { class: "tool", type: "button", onclick: pickRange }, "고르기")),
    toc.length ? h("div", { class: "br-toc" }, h("div", { class: "label", text: "목차" }),
      toc.map((t) => h("button", { class: `toc-item l${Math.min(3, t.level)}`, type: "button", title: "이 쪽으로 가기 · ⇧ 이 단원 쪽 모두 고르기",
        onclick: (e) => { if (e.shiftKey) pickTocRange(bk, t); jumpTo(t.unit); } },
        h("span", { text: t.title || "(제목 없음)" }), h("span", { class: "mono", text: label(bk, t.unit) })))) : h("p", { class: "muted", text: "목차(책갈피)가 없는 파일입니다." }));
  // 쪽 그림들
  if (bio) bio.disconnect();
  const grid = $("br-grid");
  bio = "IntersectionObserver" in window ? new IntersectionObserver((ents) => {
    for (const e of ents) if (e.isIntersecting) { const img = e.target; img.src = img.dataset.src; bio.unobserve(img); }
  }, { root: grid, rootMargin: "600px" }) : null;
  grid.style.setProperty("--bh", `${B.size}px`);
  grid.replaceChildren(...bk.units.map((un, u) => {
    const img = h("img", { alt: `${label(bk, u)}쪽`, decoding: "async" });
    img.style.width = `${Math.round(B.size * un.w / Math.max(1, un.h))}px`;
    const src = thumbURL(bk, u, thumbW(bk, u, B.size));
    if (bio) { img.dataset.src = src; bio.observe(img); } else img.src = src;
    const n = where.get(u);
    return h("figure", { class: `bthumb${B.picked.has(u) ? " picked" : ""}`, "data-u": u },
      h("button", { type: "button", "aria-pressed": B.picked.has(u) ? "true" : "false", "aria-label": `${label(bk, u)}쪽 고르기`, title: "눌러서 고르기 · ⇧ 이어서 · 두 번 눌러 크게 보기",
        onclick: (e) => pickBrowse(u, e), ondblclick: () => openViewer(bk.id, bk.units.map((_, i) => i), u) },
        img, h("span", { class: "check-mark", "aria-hidden": "true", text: "✓" })),
      h("figcaption", {}, h("span", { class: "mono", text: label(bk, u) }), n ? h("span", { class: "in-sheet mono", title: `${n}번 시트에 있음`, text: String(n).padStart(2, "0") }) : h("span", { class: "in-sheet none", title: "시트에 없음", text: "–" })));
  }));
  paintBrowser();
}
function pickTocRange(bk, t) {
  const toc = bk.toc || [];
  const next = toc.find((x) => x.unit > t.unit && x.level <= t.level);
  const end = next ? next.unit - 1 : bk.units.length - 1;
  for (let u = t.unit; u <= end; u++) B.picked.add(u);
  paintBrowser();
}
function jumpTo(u) {
  const el = $("br-grid").querySelector(`[data-u="${u}"]`);
  if (!el) return;
  el.scrollIntoView({ block: "center" });
  el.classList.add("flash");
  setTimeout(() => el.classList.remove("flash"), 900);
}
function pickBrowse(u, e) {
  if (e.shiftKey && B.last != null) {
    for (let i = Math.min(B.last, u); i <= Math.max(B.last, u); i++) B.picked.add(i);
  } else if (B.picked.has(u)) B.picked.delete(u); else B.picked.add(u);
  B.last = u;
  paintBrowser();
}
function paintBrowser() {
  for (const f of $("br-grid").querySelectorAll(".bthumb")) {
    const on = B.picked.has(+f.dataset.u);
    f.classList.toggle("picked", on);
    f.querySelector("button").setAttribute("aria-pressed", on ? "true" : "false");
  }
  const bk = book(B.id);
  const list = [...B.picked].sort((a, b) => a - b);
  const n = list.length;
  const cur = sheetOf(S.sel);
  const dis = !n;
  $("br-foot").replaceChildren(
    h("span", { class: "pb-count" }, h("b", { class: "mono", text: String(n) }), n ? `쪽 고름 · ${rangeText(bk, list)}` : "쪽을 눌러 고르세요"),
    h("button", { class: "tool", type: "button", onclick: () => { B.picked = new Set(bk.units.map((_, i) => i)); paintBrowser(); } }, "모두"),
    h("button", { class: "tool", type: "button", disabled: dis, onclick: () => { B.picked.clear(); paintBrowser(); } }, "풀기"),
    h("div", { class: "pb-group" }, h("span", { class: "pb-label", text: "돌리기" }),
      h("button", { class: "tool", type: "button", disabled: dis, "aria-label": "왼쪽으로 90도 돌리기", onclick: () => rotatePages(new Map([[bk.id, new Set(list.map((u) => bk.units[u].p))]]), -90) }, "⟲"),
      h("button", { class: "tool", type: "button", disabled: dis, "aria-label": "오른쪽으로 90도 돌리기", onclick: () => rotatePages(new Map([[bk.id, new Set(list.map((u) => bk.units[u].p))]]), 90) }, "⟳")),
    h("span", { class: "grow" }),
    h("button", { class: "btn secondary", type: "button", disabled: dis, onclick: () => saveExtract(bk, list) }, "PDF로 저장"),
    h("button", { class: "btn secondary", type: "button", disabled: dis, title: "이 책의 다른 쪽은 모든 시트에서 뺍니다(되돌리기 가능)", onclick: () => keepOnly(bk, list) }, "이 쪽만 남기기"),
    h("button", { class: "btn secondary", type: "button", disabled: dis || !cur, title: cur ? `「${cur.name}」 끝에 넣기` : "", onclick: () => addToSheet(bk, list) }, cur ? `지금 시트에 넣기` : "지금 시트에 넣기"),
    h("button", { class: "btn", type: "button", disabled: dis, onclick: () => newSheetFrom(bk, list) }, "새 시트로"));
}
function rangeText(bk, list) {
  const parts = [];
  for (let i = 0; i < list.length; i++) {
    let j = i;
    while (j + 1 < list.length && list[j + 1] === list[j] + 1) j++;
    parts.push(i === j ? label(bk, list[i]) : `${label(bk, list[i])}-${label(bk, list[j])}`);
    i = j;
  }
  const t = parts.join(", ");
  return t.length > 48 ? t.slice(0, 46) + "…" : t;
}
function closeBrowser() {
  B.open = false;
  if (bio) bio.disconnect();
  const d = $("browser");
  if (d.open) d.close();
}
function newSheetFrom(bk, list) {
  remember();
  const entry = (bk.toc || []).filter((t) => t.unit === list[0]).sort((x, y) => y.level - x.level)[0];
  const ns = { key: keySeq++, name: entry && entry.title ? entry.title : rangeName(bk, list), blocks: [{ source: bk.id, units: list.slice(), off: new Set(), scale: {} }] };
  const at = S.sel && sheetOf(S.sel) ? S.sheets.indexOf(sheetOf(S.sel)) + 1 : S.sheets.length;
  S.sheets.splice(at, 0, ns);
  S.sel = ns.key;
  B.picked.clear();
  changed(); paintBrowser();
  toast(`새 시트를 만들었습니다: 「${ns.name}」 ${list.length}쪽`, { action: { label: "되돌리기", fn: undo } });
}
function addToSheet(bk, list) {
  const s = sheetOf(S.sel);
  if (!s) return;
  remember();
  pushBlock(s.blocks, { source: bk.id, units: list.slice(), off: new Set(), scale: {} });
  B.picked.clear();
  changed(); paintBrowser();
  toast(`「${s.name}」 끝에 ${list.length}쪽을 넣었습니다.`, { action: { label: "되돌리기", fn: undo } });
}
function keepOnly(bk, list) {
  const keep = new Set(list);
  remember();
  let n = 0;
  for (const s of S.sheets) for (const b of s.blocks) if (b.source === bk.id) for (const u of b.units) {
    if (keep.has(u)) { if (b.off.delete(u)) n++; } else if (!b.off.has(u)) { b.off.add(u); n++; }
  }
  const missing = list.filter((u) => !S.sheets.some((s) => s.blocks.some((b) => b.source === bk.id && b.units.includes(u))));
  changed(); renderBrowser();
  toast(`고른 ${list.length}쪽만 남기고 나머지는 뺐습니다.${missing.length ? ` 시트에 없던 ${missing.length}쪽은 「새 시트로」로 넣으세요.` : ""}`, { action: { label: "되돌리기", fn: () => { undo(); if (B.open) renderBrowser(); } } });
}
async function saveExtract(bk, list) {
  try {
    const d = await api("/api/extract", { items: list.map((u) => ({ source: bk.id, unit: u })), name: `${bk.name} ${rangeText(bk, list).replace(/…$/, "")}쪽` });
    if (d.cancelled) return;
    toast(`PDF로 저장했습니다: ${baseName(d.path)} (${d.pages}쪽)`, { action: { label: "Finder에서 보기", fn: () => api("/api/reveal", { path: d.path }).catch(fail) } });
  } catch (e) { fail(e); }
}

// ── 크게 보기 ─────────────────────────────────────────
const V = { open: false, id: null, units: [], i: 0 };
function openViewer(id, units, i) {
  V.id = id; V.units = units.slice(); V.i = Math.max(0, Math.min(units.length - 1, i));
  V.open = true;
  drawViewer();
  const d = $("viewer");
  if (!d.open) d.showModal();
}
function drawViewer() {
  const bk = book(V.id);
  if (!bk || !V.units.length) return closeViewer();
  const u = V.units[V.i];
  const un = bk.units[u];
  const box = $("vw-stage");
  const maxH = Math.max(200, box.clientHeight || window.innerHeight - 180);
  const want = Math.min(1800, Math.ceil(maxH * Math.max(1, un.w / Math.max(1, un.h)) * (window.devicePixelRatio || 1) / 100) * 100);
  box.replaceChildren(h("img", { alt: `${label(bk, u)}쪽`, src: thumbURL(bk, u, want) }));
  $("vw-cap").replaceChildren(
    h("b", { text: bk.name }), h("span", { class: "mono", text: `${label(bk, u)}쪽 · ${V.i + 1}/${V.units.length}${un.rot ? ` · ${un.rot}° 돌림` : ""}` }));
  $("vw-prev").disabled = V.i <= 0;
  $("vw-next").disabled = V.i >= V.units.length - 1;
}
function stepViewer(d) { const j = V.i + d; if (j >= 0 && j < V.units.length) { V.i = j; drawViewer(); } }
function closeViewer() { V.open = false; const d = $("viewer"); if (d.open) d.close(); }
function rotateViewer(by) {
  const bk = book(V.id);
  rotatePages(new Map([[bk.id, new Set([bk.units[V.units[V.i]].p])]]), by);
}

// ── 시트 이름 한꺼번에 ─────────────────────────────────
function renameAll(pattern) {
  if (!pattern.trim()) return toast("이름 모양을 써 주세요. 예: {n}차시", { err: true });
  remember();
  S.sheets.forEach((s, i) => { s.name = sheetNameFrom(pattern, s, i); });
  changed();
  toast(`시트 ${S.sheets.length}장의 이름을 바꿨습니다.`, { action: { label: "되돌리기", fn: undo } });
}
function sheetNameFrom(pattern, s, i) {
  const b = s.blocks[0];
  const bk = b && book(b.source);
  const pages = bk ? rangeName(bk, keptUnits(b).length ? keptUnits(b) : b.units) : "";
  return pattern
    .replaceAll("{nn}", String(i + 1).padStart(2, "0"))
    .replaceAll("{n}", String(i + 1))
    .replaceAll("{이름}", s.name)
    .replaceAll("{쪽}", pages)
    .slice(0, 60);
}
function renderRename() {
  const v = $("rename-in").value;
  const sample = S.sheets.slice(0, 3).map((s, i) => sheetNameFrom(v || "{이름}", s, i));
  $("rename-prev").textContent = S.sheets.length ? `→ ${sample.join(" · ")}${S.sheets.length > 3 ? " …" : ""}` : "";
}

// ── 예상 크기 ─────────────────────────────────────────
let estTimer = 0, estSeq = 0;
function refreshEstimate() {
  clearTimeout(estTimer);
  estTimer = setTimeout(async () => {
    const seq = ++estSeq;
    const jb = job();
    if (!jb.sheets.length) { $("s-mb").textContent = "–"; return; }
    try {
      const e = await api("/api/estimate", jb);
      if (seq === estSeq) $("s-mb").textContent = e.mb < 10 ? e.mb.toFixed(1) : String(Math.round(e.mb));
    } catch { if (seq === estSeq) $("s-mb").textContent = "?"; }
  }, 500);
}

// ── 만들기 ────────────────────────────────────────────
async function makeIt() {
  const jb = job();
  if (!jb.sheets.length) return toast("넣을 쪽이 없습니다.", { err: true });
  try {
    await api("/api/make", jb);
    S.job = { state: "running", phase: "render", done: 0, total: 0, message: "준비하는 중", elapsed: 0 };
    renderMake(); renderTop();
    $("job").scrollIntoView({ block: "center" });
    pollJob();
  } catch (e) { fail(e); }
}
async function pollJob() {
  try { S.job = await api("/api/status"); } catch (e) { fail(e); return; }
  renderMake(); renderTop();
  if (S.job.state === "running") setTimeout(pollJob, 400);
  else if (S.job.state === "done") toast("Numbers 교과서를 만들었습니다.");
  else if (S.job.state === "error") toast(S.job.message, { err: true });
}
async function cancelJob() {
  try { await api("/api/cancel"); toast("멈추는 중입니다…"); } catch (e) { fail(e); }
}

// ── 바뀜 처리 ─────────────────────────────────────────
function changed(what = {}) {
  if (what.sheets !== false) renderSheets();
  renderPlan();
  renderTop();
  renderMake();
  refreshPreview();
  refreshEstimate();
}
let saveTimer = 0;
function saveSettings() {
  clearTimeout(saveTimer);
  saveTimer = setTimeout(() => {
    const { mode, every } = S.plan;
    const { dir, mode: om, quality, app, verify } = S.output;
    api("/api/settings/save", { settings: { layout: S.layout, deco: S.deco, output: { dir, mode: om, quality, app, verify }, plan: { mode, every }, view: S.view } }).catch(() => {});
  }, 600);
}
function loadSettings(o) {
  if (!o || typeof o !== "object") return;
  const take = (dst, src) => { for (const k of Object.keys(dst)) if (src && k in src && typeof src[k] === typeof dst[k]) dst[k] = src[k]; };
  take(S.layout, o.layout);
  take(S.deco, o.deco);
  take(S.view, o.view);
  if (![90, 118, 180].includes(S.view.thumb)) S.view.thumb = 118;
  if (o.output) {
    for (const k of ["mode", "quality", "app"]) if (typeof o.output[k] === "string") S.output[k] = o.output[k];
    if (typeof o.output.verify === "boolean") S.output.verify = o.output.verify;
    if (typeof o.output.dir === "string") S.output.dir = o.output.dir;
  }
  if (o.plan) { if (typeof o.plan.mode === "string" && o.plan.mode !== "ranges") S.plan.mode = o.plan.mode; if (typeof o.plan.every === "number") S.plan.every = o.plan.every; }
}

// ── 연결 ──────────────────────────────────────────────
function wire() {
  $("pick-hero").addEventListener("click", pickBooks);
  $("pick").addEventListener("click", pickBooks);
  $("make").addEventListener("click", makeIt);
  $("make-top").addEventListener("click", makeIt);
  for (const a of document.querySelectorAll(".steps a")) a.addEventListener("click", (e) => {
    const t = document.querySelector(a.getAttribute("href"));
    if (t) { e.preventDefault(); t.scrollIntoView({ block: "start" }); }
  });

  $("plan-mode").addEventListener("click", (e) => {
    const b = e.target.closest("button");
    if (!b || b.disabled) return;
    S.plan.mode = b.dataset.v;
    renderPlan();
    if (S.plan.mode === "ranges") { $("ranges").focus(); return; }
    autoPlan(true);
  });
  $("every").addEventListener("change", () => {
    const v = Math.min(200, Math.max(1, parseInt($("every").value, 10) || 8));
    S.plan.every = v;
    autoPlan(true);
  });
  $("ranges").addEventListener("input", () => { S.plan.ranges = $("ranges").value; });
  $("ranges").addEventListener("keydown", (e) => { if (e.key === "Enter") autoPlan(true); });
  $("ranges-go").addEventListener("click", () => autoPlan(true));

  for (const g of document.querySelectorAll(".seg[data-key]")) g.addEventListener("click", (e) => {
    const b = e.target.closest("button");
    if (!b) return;
    const cur = getKey(g.dataset.key);
    setKey(g.dataset.key, typeof cur === "number" ? Number(b.dataset.v) : b.dataset.v);
    settingsChanged(g.dataset.key);
  });
  for (const c of document.querySelectorAll('input[type="checkbox"][data-key]')) c.addEventListener("change", () => {
    setKey(c.dataset.key, c.checked);
    settingsChanged(c.dataset.key);
  });
  $("row-minus").addEventListener("click", () => { S.layout.perRow = Math.max(1, S.layout.perRow - 1); settingsChanged("layout.perRow"); });
  $("row-plus").addEventListener("click", () => { S.layout.perRow = Math.min(12, S.layout.perRow + 1); settingsChanged("layout.perRow"); });
  $("goal-text").addEventListener("input", () => { S.deco.goalText = $("goal-text").value; refreshPreview(); saveSettings(); });
  $("base-name").addEventListener("input", () => { S.output.baseName = $("base-name").value.trim() || null; });
  $("pick-dir").addEventListener("click", async () => {
    try {
      const d = await api("/api/folder/pick");
      if (d.path) { S.output.dir = d.path; renderSettings(); saveSettings(); }
    } catch (e) { fail(e); }
  });

  // 시트 도구: 쪽 둘러보기, 이름 한꺼번에, 쪽 그림 크기
  $("browse-all").addEventListener("click", () => openBrowser(S.books[0] && S.books[0].id));
  $("rename-open").addEventListener("click", () => {
    const w = $("rename-wrap");
    w.hidden = !w.hidden;
    $("rename-open").setAttribute("aria-expanded", w.hidden ? "false" : "true");
    if (!w.hidden) { renderRename(); $("rename-in").focus(); }
  });
  $("rename-in").addEventListener("input", renderRename);
  $("rename-in").addEventListener("keydown", (e) => { if (e.key === "Enter") renameAll($("rename-in").value); });
  $("rename-go").addEventListener("click", () => renameAll($("rename-in").value));
  for (const c of document.querySelectorAll("#rename-wrap [data-pat]")) c.addEventListener("click", () => { $("rename-in").value = c.dataset.pat; renderRename(); $("rename-in").focus(); });
  $("thumb-size").addEventListener("click", (e) => {
    const b = e.target.closest("button");
    if (!b) return;
    S.view.thumb = +b.dataset.v;
    for (const x of $("thumb-size").querySelectorAll("button")) x.setAttribute("aria-pressed", x === b ? "true" : "false");
    renderSheets();
    saveSettings();
  });
  // 크게 보기
  $("vw-prev").addEventListener("click", () => stepViewer(-1));
  $("vw-next").addEventListener("click", () => stepViewer(1));
  $("vw-left").addEventListener("click", () => rotateViewer(-90));
  $("vw-right").addEventListener("click", () => rotateViewer(90));
  $("vw-close").addEventListener("click", closeViewer);
  $("viewer").addEventListener("close", () => { V.open = false; });
  $("viewer").addEventListener("keydown", (e) => {
    if (e.key === "ArrowLeft") { e.preventDefault(); stepViewer(-1); }
    if (e.key === "ArrowRight") { e.preventDefault(); stepViewer(1); }
  });
  $("viewer").addEventListener("click", (e) => { if (e.target === $("viewer")) closeViewer(); });
  $("browser").addEventListener("close", () => { B.open = false; if (bio) bio.disconnect(); });

  // 끌어다 놓기: 앱 창이 경로를 ntbDrop으로 넘겨 줍니다. 여기서는 모양만 바꿉니다.
  let dragT = 0;
  const off = () => document.body.classList.remove("dragging");
  window.addEventListener("dragover", (e) => { e.preventDefault(); document.body.classList.add("dragging"); clearTimeout(dragT); dragT = setTimeout(off, 250); });
  window.addEventListener("drop", (e) => { e.preventDefault(); off(); });
  window.ntbDrop = (paths) => { off(); addPaths(paths); };
  window.ntbPick = pickBooks;

  document.addEventListener("keydown", (e) => {
    const typing = e.target.closest && e.target.closest("input, textarea, select");
    if (e.metaKey && !e.shiftKey && e.key.toLowerCase() === "z" && !typing) { e.preventDefault(); undo(); if (B.open) renderBrowser(); }
    if (e.key === "Escape" && !B.open && !V.open && S.pick && !typing) clearPick();
  });
  window.addEventListener("resize", refreshPreview);
}

function settingsChanged(key) {
  renderSettings();
  if (key.startsWith("layout.") || key === "deco.title") renderSheets();  // 펼침면 짝 표시가 바뀝니다.
  renderMake(); renderTop();
  refreshPreview();
  if (key.startsWith("output.") || key.startsWith("layout.")) refreshEstimate();
  saveSettings();
}

async function boot() {
  wire();
  try {
    S.info = await api("/api/info");
    loadSettings(S.info.settings);
    fitNumbersApp();
    S.books = S.info.sources || [];
    if (S.books.length) await autoPlan(false); else renderAll();
    const st = await api("/api/status");
    if (st.state === "running") { S.job = st; pollJob(); }
    renderAll();
  } catch (e) {
    renderAll();
    fail(e);
  }
}
boot();
