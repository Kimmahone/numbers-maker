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
  sheets: [],          // {key, name, blocks: [{source, units: [..], off: Set}]}
  sel: null,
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
  toastTimer = setTimeout(() => { t.hidden = true; }, opts.err ? 9000 : 5000);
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
function sheetCount(s) { return s.blocks.reduce((n, b) => n + keptUnits(b).length, 0); }
function jobSheets(list) {
  return list
    .map((s) => ({ name: s.name.trim() || "시트", blocks: s.blocks.map((b) => ({ source: b.source, units: keptUnits(b) })).filter((b) => b.units.length && book(b.source)) }))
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
/** 책 설정(나누기 등)이 바뀌어 단위 번호가 달라지면, 같은 PDF 쪽을 가리키도록 옮깁니다. */
function remap(oldBk, newBk) {
  for (const s of S.sheets) for (const b of s.blocks) {
    if (b.source !== newBk.id) continue;
    const pages = new Set(b.units.map((u) => oldBk.units[u] && oldBk.units[u].p));
    const offPages = new Set([...pages].filter((p) => b.units.filter((u) => oldBk.units[u].p === p).every((u) => b.off.has(u))));
    b.units = []; b.off = new Set();
    newBk.units.forEach((u, i) => { if (pages.has(u.p)) { b.units.push(i); if (offPages.has(u.p)) b.off.add(i); } });
  }
}
/** 펼침면에서 왼쪽 쪽인지(배치 계산과 같은 규칙) */
function isLeft(bk, u) {
  const n = u + 1 + (bk.opts.offset || 0);
  return S.layout.firstLeft ? Math.abs(n % 2) === 1 : n % 2 === 0;
}

// ── 책 ────────────────────────────────────────────────
async function addPaths(paths) {
  if (!paths || !paths.length) return;
  try { gotBooks(await api("/api/sources/add", { paths })); } catch (e) { fail(e); }
}
async function pickBooks() {
  try { gotBooks(await api("/api/sources/pick")); } catch (e) { fail(e); }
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
    const sp = d.sources.find((s) => s.spreadLikely);
    msg = sp ? `두 쪽이 한 장에 든 PDF 같아서 반으로 나눴습니다: ${names}` : `넣었습니다: ${names}`;
  } else {
    msg = `넣었습니다: ${names} · 시트의 「+ 다른 책」으로 함께 놓을 수 있습니다.`;
  }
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
function toggleOff(key, bi, u, fig) {
  const b = sheetOf(key).blocks[bi];
  if (b.off.has(u)) b.off.delete(u); else b.off.add(u);
  fig.classList.toggle("out", b.off.has(u));
  fig.querySelector("button").setAttribute("aria-pressed", b.off.has(u) ? "true" : "false");
  changed({ sheets: false });
  const head = document.querySelector(`[data-sheet="${key}"] .sheet-count`);
  if (head) head.textContent = `${sheetCount(sheetOf(key))}쪽`;
}
function select(key) {
  if (S.sel === key) return;
  S.sel = key;
  for (const el of document.querySelectorAll(".sheet")) el.classList.toggle("sel", +el.dataset.sheet === key);
  refreshPreview();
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

const anchors = {};  // 책마다 "PDF n쪽이 책 m쪽"에서 사용자가 쓴 n
function renderBooks() {
  const box = $("books");
  box.replaceChildren(...S.books.map((bk, i) => {
    const o = bk.opts;
    const tocN = (bk.toc || []).length;
    const anchor = Math.min(bk.units.length, anchors[bk.id] || (o.offset < 0 ? 1 - o.offset : 1));  // 기본: 책 1쪽이 되는 PDF 쪽
    const pdfIn = h("input", { class: "input small mono", type: "number", min: 1, max: bk.units.length, value: anchor, "aria-label": o.split ? "나눈 쪽 순서" : "PDF 쪽" });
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
    return h("article", { class: `book${i === 0 ? " main" : ""}`, title: bk.path },
      h("div", { class: "book-head" },
        h("span", { class: "tag", text: i === 0 ? "주 교재" : "함께 쓰는 책" }),
        h("div", { class: "book-name", text: bk.name }),
        h("div", { class: "book-meta", text: `${bk.pageCount}쪽 · 목차 ${tocN}개${bk.units.length !== bk.pageCount ? ` · 그림 ${bk.units.length}장` : ""}` })),
      h("div", { class: "book-body" },
        check("두 쪽 한 장 나누기", bk.spreadLikely ? "펼침면으로 스캔한 PDF 같습니다" : "가로로 넓은 쪽을 반으로", o.split, (v) => setBookOpt(bk.id, { split: v })),
        bk.hasTrim ? check("재단선 빼기", "인쇄용 여백과 재단 표시를 뺍니다", o.trim, (v) => setBookOpt(bk.id, { trim: v })) : null,
        h("div", { class: "row" }, "가장자리 자르기",
          h("div", { class: "stepper" },
            h("button", { type: "button", "aria-label": "덜 자르기", disabled: crop <= 0, onclick: () => setBookOpt(bk.id, { crop: Math.max(0, crop - 1) / 100 }) }, "−"),
            h("output", { text: `${crop}%` }),
            h("button", { type: "button", "aria-label": "더 자르기", disabled: crop >= 20, onclick: () => setBookOpt(bk.id, { crop: Math.min(20, crop + 1) / 100 }) }, "+"))),
        h("div", { class: "row" }, "쪽 번호 맞추기"),
        h("div", { class: "row pair" }, o.split ? "나눈" : "PDF", pdfIn, h("span", { class: "nw", text: "쪽 = 책" }), bookIn, "쪽")),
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
    b.title = noToc ? "이 PDF에는 목차(책갈피)가 없습니다" : "";
  }
  const how = $("how");
  how.replaceChildren();
  if (S.plan.how) how.append(h("b", { text: S.plan.how }), " — 쪽을 눌러 빼고, 쪽 사이 ✂로 시트를 나눕니다. 이름은 눌러서 고칩니다.");
  const js = jobSheets(S.sheets);
  $("sheet-sum").textContent = js.length ? `시트 ${js.length}장 · 쪽 ${js.reduce((n, s) => n + s.blocks.reduce((m, b) => m + b.units.length, 0), 0)}개` : "";
}

const io = "IntersectionObserver" in window ? new IntersectionObserver((ents) => {
  for (const e of ents) if (e.isIntersecting) { const img = e.target; img.src = img.dataset.src; io.unobserve(img); }
}, { root: null, rootMargin: "400px" }) : null;
function lazyImg(src, alt, cls) {
  const img = h("img", { alt, class: cls, decoding: "async" });
  if (io) { img.dataset.src = src; io.observe(img); } else img.src = src;
  return img;
}

function renderSheets() {
  const box = $("sheets");
  if (io) io.disconnect();
  const sc = $("col-sheets").scrollTop;
  if (!S.sheets.length) {
    box.replaceChildren(h("p", { class: "muted", text: "시트가 없습니다. 위에서 나누는 방법을 고르세요." }));
    return;
  }
  box.replaceChildren(...S.sheets.map((s, si) => {
    const nameIn = h("input", { class: "sheet-name", value: s.name, "aria-label": `시트 ${si + 1} 이름`, maxlength: 60 });
    nameIn.addEventListener("input", () => { s.name = nameIn.value; changed({ sheets: false }); });
    nameIn.addEventListener("focus", () => select(s.key));
    const el = h("article", { class: `sheet${s.key === S.sel ? " sel" : ""}`, "data-sheet": s.key },
      h("div", { class: "sheet-head" },
        h("button", { class: "sheet-no", type: "button", "aria-label": `시트 ${si + 1} 보기`, onclick: () => select(s.key) }, `S${String(si + 1).padStart(2, "0")}`),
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
}

function renderBlock(s, b, bi) {
  const bk = book(b.source);
  if (!bk) return null;
  const many = s.blocks.length > 1 || b.source !== (S.books[0] && S.books[0].id);
  const row = h("div", { class: "thumbs" });
  b.units.forEach((u, pos) => {
    if (pos > 0) {
      const tight = S.layout.mode === "spread" && b.units[pos - 1] === u - 1 && isLeft(bk, u - 1) && !isLeft(bk, u);
      row.append(h("button", { class: `cut${tight ? " tight" : ""}`, type: "button", title: "여기서 시트 나누기", "aria-label": `${label(bk, u)}쪽 앞에서 시트 나누기`, onclick: () => splitAt(s.key, bi, pos) }, "✂"));
    }
    const out = b.off.has(u);
    const fig = h("figure", { class: `thumb${out ? " out" : ""}` });
    fig.append(
      h("button", { type: "button", "aria-pressed": out ? "true" : "false", "aria-label": `${label(bk, u)}쪽 ${out ? "다시 넣기" : "빼기"}`, title: out ? "눌러서 다시 넣기" : "눌러서 이 쪽 빼기", onclick: () => toggleOff(s.key, bi, u, fig) },
        lazyImg(thumbURL(bk, u, 240), `${label(bk, u)}쪽`)),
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
    S.books.length < 2 ? h("span", { class: "muted", text: "다른 PDF를 01 책에 넣으면 여기서 고를 수 있습니다." }) : null);
}

function getKey(path) { const [a, b] = path.split("."); return S[a][b]; }
function setKey(path, v) { const [a, b] = path.split("."); S[a][b] = v; }

function renderSettings() {
  for (const g of document.querySelectorAll(".seg[data-key]")) {
    const cur = String(getKey(g.dataset.key));
    for (const b of g.querySelectorAll("button")) b.setAttribute("aria-pressed", b.dataset.v === cur ? "true" : "false");
  }
  for (const c of document.querySelectorAll('input[type="checkbox"][data-key]')) c.checked = !!getKey(c.dataset.key);
  $("row-n").textContent = S.layout.perRow;
  $("row-unit").textContent = S.layout.mode === "spread" ? "펼침면" : "쪽";
  $("first-left-wrap").hidden = S.layout.mode !== "spread";
  $("goal-wrap").hidden = !S.deco.goal;
  if (document.activeElement !== $("goal-text")) $("goal-text").value = S.deco.goalText;
  const main = S.books[0];
  $("base-name").placeholder = main ? main.name : "";
  if (document.activeElement !== $("base-name")) $("base-name").value = S.output.baseName || "";
  $("dir").textContent = S.output.dir || (main ? `PDF와 같은 폴더 · ${main.folder}` : "PDF와 같은 폴더");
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
  $("prev-name").textContent = `S${String(S.sheets.indexOf(s) + 1).padStart(2, "0")}`;
  $("prev-size").textContent = `${Math.round(L.width).toLocaleString()} × ${Math.round(L.height).toLocaleString()} pt`;
  $("prev-count").textContent = `그림 ${imgs} · 글상자 ${texts}`;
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
    api("/api/settings/save", { settings: { layout: S.layout, deco: S.deco, output: { dir, mode: om, quality, app, verify }, plan: { mode, every } } }).catch(() => {});
  }, 600);
}
function loadSettings(o) {
  if (!o || typeof o !== "object") return;
  const take = (dst, src) => { for (const k of Object.keys(dst)) if (src && k in src && typeof src[k] === typeof dst[k]) dst[k] = src[k]; };
  take(S.layout, o.layout);
  take(S.deco, o.deco);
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

  // 끌어다 놓기: 앱 창이 경로를 ntbDrop으로 넘겨 줍니다. 여기서는 모양만 바꿉니다.
  let dragT = 0;
  const off = () => document.body.classList.remove("dragging");
  window.addEventListener("dragover", (e) => { e.preventDefault(); document.body.classList.add("dragging"); clearTimeout(dragT); dragT = setTimeout(off, 250); });
  window.addEventListener("drop", (e) => { e.preventDefault(); off(); });
  window.ntbDrop = (paths) => { off(); addPaths(paths); };
  window.ntbPick = pickBooks;

  document.addEventListener("keydown", (e) => {
    if (e.metaKey && !e.shiftKey && e.key.toLowerCase() === "z" && !(e.target.closest && e.target.closest("input, textarea, select"))) { e.preventDefault(); undo(); }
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
