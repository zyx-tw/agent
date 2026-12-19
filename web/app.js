// The chat page: sign in with a code from the host, talk to the agent, answer its questions, get its words as
// notifications. Plain DOM, no build step.
"use strict";

const $ = (id) => document.getElementById(id);
const state = { name: "", rows: [], pending: [], card: null, working: false, events: null, loading: false, again: false, heard: 0 };
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

async function api(path, options = {}) {
  const init = { method: options.method || "GET", headers: {}, credentials: "same-origin" };
  if (options.body !== undefined) {
    init.headers["Content-Type"] = "application/json";
    init.body = JSON.stringify(options.body);
  }
  let response;
  try {
    response = await fetch(path, init);
  } catch (error) {
    // iPhone drops connections while the app is in the background, and the first request after it fails.
    // Reads and sign-in are safe to send again; a message is not.
    if (init.method !== "GET" && !options.retry) throw error;
    await new Promise((resolve) => setTimeout(resolve, 400));
    response = await fetch(path, init);
  }
  let data = {};
  try { data = await response.json(); } catch { /* an empty answer */ }
  return { status: response.status, data };
}

// ---- Sign-in

function showSignIn() {
  if (state.events) { state.events.close(); state.events = null; }
  $("offline").hidden = true;
  $("chat").hidden = true;
  $("sign-in").hidden = false;
  $("code").focus();
}

$("sign-in-form").addEventListener("submit", async (event) => {
  event.preventDefault();
  const button = event.submitter || $("sign-in-form").querySelector("button");
  button.disabled = true;
  $("sign-in-error").textContent = "";
  let { status } = await api("/api/sign-in", { method: "POST", body: { code: code($("code").value) }, retry: true }).catch(() => ({ status: 0 }));
  // A sign-in that arrived but whose answer was lost has used the code: the session cookie tells.
  if (status !== 200) status = (await api("/api/chat").catch(() => ({ status: 0 }))).status === 200 ? 200 : status;
  button.disabled = false;
  if (status === 200) {
    $("code").value = "";
    start();
  } else if (status === 401) {
    $("sign-in-error").textContent = "That code is wrong or has expired.";
  } else if (status === 0) {
    $("sign-in-error").textContent = "No connection. Check the network and try again.";
  } else {
    $("sign-in-error").textContent = "Sign-in failed. Try again.";
  }
});

/** The code in what was typed or pasted: "abcd-2345", "ABCD2345" or a whole line that holds it. */
function code(typed) {
  const found = typed.toUpperCase().match(/[A-Z0-9]{4}-?[A-Z0-9]{4}/g);
  return found ? found[found.length - 1] : typed;
}

$("code").addEventListener("paste", (event) => {
  const text = event.clipboardData?.getData("text");
  if (!text) return;
  event.preventDefault();
  $("code").value = code(text);
});

// ---- Chat

function showOffline() {
  $("sign-in").hidden = true;
  $("chat").hidden = true;
  $("offline").hidden = false;
}

$("retry").addEventListener("click", () => start());
window.addEventListener("online", () => { if (!$("offline").hidden) start(); });

async function start() {
  const ok = await load();
  if (!ok) return;
  $("offline").hidden = true;
  $("sign-in").hidden = true;
  $("chat").hidden = false;
  listen();
  offerNotifications();
  clearBadge();
  scrollToEnd();
}

/** Reads the conversation; one read at a time, and one more if something changed meanwhile. */
async function load() {
  if (state.loading) { state.again = true; return true; }
  state.loading = true;
  try {
    const { status, data } = await api("/api/chat");
    if (status === 401) { showSignIn(); return false; }
    if (status !== 200) { showProblem(data.error || "Something went wrong. Try again."); return true; }
    state.name = data.name;
    state.rows = data.messages || [];
    state.working = !!data.working;
    state.card = data.card || null;
    // A message the agent has received leaves the pending list, by the id it was sent with.
    const ids = new Set(state.rows.filter((r) => r.role === "owner").map((r) => r.sent));
    state.pending = state.pending.filter((p) => !ids.has(p.id));
    keepPending();
    draw();
    resend();
    return true;
  } catch {
    // Nothing shown yet: the whole screen says so, and tries again when the network is back.
    if (!state.name) { showOffline(); return false; }
    showProblem("No connection. Check the network and try again.");
    return true;
  } finally {
    state.loading = false;
    if (state.again) { state.again = false; setTimeout(load, 50); }
  }
}

/** A problem goes under the conversation; what was already there stays. */
function showProblem(text) {
  draw();
  $("messages").append(item("problem", text));
}

function draw() {
  document.title = state.name;
  $("name").textContent = state.name;
  $("notify-name").textContent = state.name;
  const list = $("messages");
  const atEnd = list.scrollHeight - list.scrollTop - list.clientHeight < 80;
  const items = state.rows.map((row) => item(row.role, null, row.text));
  for (const p of state.pending) {
    const li = item("owner", null, p.text);
    li.classList.add(p.failed ? "failed" : "pending");
    if (p.failed) {
      li.title = "Not sent. Tap to send again.";
      li.addEventListener("click", () => send(p.text, p));
    }
    items.push(li);
  }
  if (state.working) items.push(item("typing", "…"));
  if (!items.length) items.push(item("empty", `Say hello to ${state.name}.`));
  list.replaceChildren(...items);
  drawCard();
  if (atEnd) scrollToEnd();
}

function item(kind, text, markdown) {
  const li = document.createElement("li");
  li.className = kind;
  if (markdown !== undefined && markdown !== null) li.append(...render(markdown));
  else li.textContent = text;
  return li;
}

function scrollToEnd() {
  const list = $("messages");
  list.scrollTop = list.scrollHeight;
}

// ---- Markdown: paragraphs, code, bold, italics, links. Built as DOM nodes, never as HTML.

function render(text) {
  const nodes = [];
  const parts = text.split(/```[^\n]*\n?([\s\S]*?)```/g);
  parts.forEach((part, i) => {
    if (i % 2 === 1) {
      const pre = document.createElement("pre");
      const code = document.createElement("code");
      code.textContent = part.replace(/\n$/, "");
      pre.append(code);
      nodes.push(pre);
      return;
    }
    for (const raw of part.split(/\n{2,}/)) {
      const block = raw.replace(/^\n+|\n+$/g, "");
      if (!block.trim()) continue;
      const p = document.createElement("p");
      block.split("\n").forEach((line, n) => {
        if (n) p.append(document.createElement("br"));
        p.append(...inline(line));
      });
      nodes.push(p);
    }
  });
  return nodes;
}

function inline(line) {
  const out = [];
  const pattern = /(`[^`]+`)|(\*\*[^*]+\*\*)|(\[[^\]]+\]\(https?:\/\/[^\s)]+\))|(https?:\/\/[^\s<]+[^\s<.,;:!?)\]])/g;
  let last = 0;
  for (const m of line.matchAll(pattern)) {
    if (m.index > last) out.push(document.createTextNode(line.slice(last, m.index)));
    const token = m[0];
    if (m[1]) {
      const code = document.createElement("code");
      code.textContent = token.slice(1, -1);
      out.push(code);
    } else if (m[2]) {
      const b = document.createElement("strong");
      b.textContent = token.slice(2, -2);
      out.push(b);
    } else {
      const label = m[3] ? token.slice(1, token.indexOf("](")) : token;
      const href = m[3] ? token.slice(token.indexOf("](") + 2, -1) : token;
      const a = document.createElement("a");
      a.textContent = label;
      a.href = href;
      a.target = "_blank";
      a.rel = "noopener noreferrer";
      out.push(a);
    }
    last = m.index + token.length;
  }
  if (last < line.length) out.push(document.createTextNode(line.slice(last)));
  return out;
}

// ---- Cards: a question with options, a choice such as a permission, or a pointer to the terminal.

function drawCard() {
  const box = $("card");
  const card = state.card;
  if (!card) { box.hidden = true; box.replaceChildren(); box.dataset.seen = ""; return; }
  // The same card stays as it is, with what the owner has picked so far.
  if (box.dataset.seen === (card.seen || card.kind) && !box.hidden) return;
  box.dataset.seen = card.seen || card.kind;
  box.hidden = false;
  if (card.kind === "question") box.replaceChildren(...questionCard(card));
  else if (card.kind === "choice") box.replaceChildren(...choiceCard(card));
  else {
    const p = document.createElement("p");
    p.textContent = card.text ? `${state.name} asks for “${card.text}” on the host.` : `${state.name} waits for you on the host.`;
    box.replaceChildren(p);
  }
}

function questionCard(card) {
  const picked = card.questions.map(() => new Set());
  const nodes = [];
  const done = document.createElement("button");
  done.className = "done";
  done.textContent = "Send";
  const single = card.questions.length === 1 && !card.questions[0].multi;
  card.questions.forEach((q, i) => {
    const wrap = document.createElement("div");
    wrap.className = "question";
    if (q.header) { const h = document.createElement("h2"); h.textContent = q.header; wrap.append(h); }
    const p = document.createElement("p");
    p.textContent = q.question;
    const choices = document.createElement("div");
    choices.className = "choices";
    for (const option of q.options) {
      const b = document.createElement("button");
      b.setAttribute("aria-pressed", "false");
      b.append(option.label.replace(/\s*\(Recommended\)$/, ""));
      if (option.description) { const s = document.createElement("small"); s.textContent = option.description; b.append(s); }
      b.addEventListener("click", () => {
        if (single) return answer([option.label], card.seen, b);
        if (!q.multi) { picked[i].clear(); choices.querySelectorAll("button").forEach((x) => x.setAttribute("aria-pressed", "false")); }
        if (picked[i].has(option.label)) picked[i].delete(option.label); else picked[i].add(option.label);
        b.setAttribute("aria-pressed", String(picked[i].has(option.label)));
        done.disabled = picked.some((set) => set.size === 0);
      });
      choices.append(b);
    }
    wrap.append(p, choices);
    nodes.push(wrap);
  });
  if (!single) {
    done.disabled = true;
    done.addEventListener("click", () => answer(picked.map((set) => [...set].join(", ")), card.seen, done));
    nodes.push(done);
  }
  return nodes;
}

function choiceCard(card) {
  const pre = document.createElement("pre");
  pre.textContent = card.text;
  const choices = document.createElement("div");
  choices.className = "choices";
  for (const choice of card.choices) {
    const b = document.createElement("button");
    b.textContent = choice.label;
    b.addEventListener("click", () => press(choice.key, card.seen, b));
    choices.append(b);
  }
  return [pre, choices];
}

async function answer(answers, seen, button) {
  button.disabled = true;
  const { status } = await api("/api/answer", { method: "POST", body: { seen, answers } }).catch(() => ({ status: 0 }));
  if (status !== 200) button.disabled = false;
  $("card").dataset.seen = "";
  load();
}

async function press(key, seen, button) {
  button.disabled = true;
  const { status } = await api("/api/press", { method: "POST", body: { seen, key } }).catch(() => ({ status: 0 }));
  if (status !== 200) button.disabled = false;
  $("card").dataset.seen = "";
  load();
}

// ---- The screen: the page is as tall as what is visible, so the field stays above the iPhone keyboard.

function fit() {
  const view = window.visualViewport;
  if (!view) return;
  const list = $("messages");
  const atEnd = list.scrollHeight - list.scrollTop - list.clientHeight < 80;
  document.documentElement.style.setProperty("--height", `${Math.round(view.height)}px`);
  document.documentElement.classList.toggle("keyboard", window.innerHeight - view.height > 120);
  if (window.scrollY || document.documentElement.scrollTop) window.scrollTo(0, 0);
  if (atEnd) scrollToEnd();
}

window.visualViewport?.addEventListener("resize", fit);
window.visualViewport?.addEventListener("scroll", fit);
fit();

// ---- Sending

$("compose").addEventListener("submit", (event) => {
  event.preventDefault();
  const text = $("text").value.trim();
  if (!text) return;
  $("text").value = "";
  grow();
  send(text);
});

// Tapping send keeps the keyboard up, as a phone's own chat does.
$("send").addEventListener("mousedown", (event) => event.preventDefault());
$("send").addEventListener("pointerdown", (event) => { if (document.activeElement === $("text")) event.preventDefault(); });

$("text").addEventListener("keydown", (event) => {
  // Enter sends on a computer; on a phone the return key makes a new line.
  if (event.key === "Enter" && !event.shiftKey && !event.isComposing && matchMedia("(hover: hover)").matches) {
    event.preventDefault();
    $("compose").requestSubmit();
  }
});

function grow() {
  const t = $("text");
  t.style.height = "auto";
  t.style.height = `${t.scrollHeight + 2}px`;
}
$("text").addEventListener("input", grow);

/**
 * Sends a message under its own id. The host takes an id once, so a message whose answer was lost is sent again
 * without showing twice; one the phone dropped is kept on the phone until it goes.
 */
async function send(text, earlier) {
  const pending = earlier || { id: crypto.randomUUID(), text, at: Date.now() };
  pending.failed = false;
  pending.sending = true;
  if (!earlier) state.pending.push(pending);
  keepPending();
  draw();
  scrollToEnd();
  let status = 0;
  for (let i = 0; i < 3 && status === 0; i++) {
    if (i) await sleep(1000 * i);
    ({ status } = await api("/api/messages", { method: "POST", body: { text, id: pending.id }, retry: true }).catch(() => ({ status: 0 })));
  }
  pending.sending = false;
  if (status === 401) return showSignIn();
  // No network: it waits on the phone and goes when the network is back. Refused by the host: the owner decides.
  if (status !== 200 && status !== 0) pending.failed = true;
  if (status === 200) pending.accepted = true;
  keepPending();
  load();
}

/** Messages still on the phone after it was closed or lost the network go again. */
function resend() {
  for (const p of state.pending) {
    // One kept from before this page opened is not on its way; one sent here gets a moment first.
    if (!p.failed && !p.sending && !p.accepted && (p.kept || Date.now() - p.at > 3000)) send(p.text, p);
  }
}

function keepPending() {
  localStorage.setItem("pending", JSON.stringify(state.pending.map(({ id, text, at, failed }) => ({ id, text, at, failed }))));
}

try {
  const day = Date.now() - 86_400_000;
  state.pending = JSON.parse(localStorage.getItem("pending") || "[]").filter((p) => p.id && p.text && p.at > day).map((p) => ({ ...p, kept: true }));
} catch { /* nothing kept */ }

// ---- Live updates

function listen() {
  if (state.events) state.events.close();
  const events = new EventSource("/api/events");
  state.heard = Date.now();
  // The host says "ping" every 25 seconds; a stream that went quiet, as after the phone slept, is opened again.
  events.onmessage = (event) => { state.heard = Date.now(); if (event.data !== "ping") load(); };
  events.onerror = () => {
    // The browser tries again by itself; a closed stream after sign-out does not.
    if (events.readyState === EventSource.CLOSED) setTimeout(() => { if (!$("chat").hidden) listen(); }, 5000);
  };
  state.events = events;
}

function wake() {
  if ($("chat").hidden) return;
  load();
  listen();
  clearBadge();
}

document.addEventListener("visibilitychange", () => { if (document.visibilityState === "visible") wake(); });
window.addEventListener("pageshow", (event) => { if (event.persisted) wake(); });
window.addEventListener("online", wake);
setInterval(() => {
  if (document.visibilityState !== "visible" || $("chat").hidden) return;
  if (Date.now() - state.heard > 70_000) wake();
  else resend();
}, 15_000);

/** Read on screen means read: the app icon's count and the notifications go. */
async function clearBadge() {
  if (document.visibilityState !== "visible") return;
  navigator.clearAppBadge?.().catch(() => {});
  const registration = await navigator.serviceWorker?.getRegistration().catch(() => null);
  for (const n of (await registration?.getNotifications().catch(() => [])) || []) n.close();
}

// ---- Menu

$("menu").addEventListener("click", () => {
  const open = $("menu-list").hidden;
  $("menu-list").hidden = !open;
  $("menu").setAttribute("aria-expanded", String(open));
});

$("sign-out").addEventListener("click", async () => {
  $("menu-list").hidden = true;
  const registration = await navigator.serviceWorker?.getRegistration();
  const subscription = await registration?.pushManager?.getSubscription();
  if (subscription) {
    await api("/api/push", { method: "DELETE", body: { endpoint: subscription.endpoint } }).catch(() => {});
    await subscription.unsubscribe().catch(() => {});
  }
  await api("/api/sign-out", { method: "POST" }).catch(() => {});
  showSignIn();
});

// ---- Notifications. iPhone offers them only once the page is on the Home Screen.

function offerNotifications() {
  if (!("serviceWorker" in navigator) || !("PushManager" in window) || !("Notification" in window)) return;
  if (Notification.permission === "denied" || localStorage.getItem("notify") === "later") return;
  if (Notification.permission === "granted") { subscribe().catch(() => {}); return; }
  $("notify").hidden = false;
}

$("notify-on").addEventListener("click", async () => {
  $("notify").hidden = true;
  // Asked inside the tap: iPhone asks only then.
  const permission = await Notification.requestPermission();
  if (permission === "granted") await subscribe().catch(() => {});
});

$("notify-later").addEventListener("click", () => {
  $("notify").hidden = true;
  localStorage.setItem("notify", "later");
});

async function subscribe() {
  const registration = await navigator.serviceWorker.ready;
  let subscription = await registration.pushManager.getSubscription();
  if (!subscription) {
    const { data } = await api("/api/push");
    const key = Uint8Array.from(atob(data.key.replace(/-/g, "+").replace(/_/g, "/")), (c) => c.charCodeAt(0));
    subscription = await registration.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: key });
  }
  await api("/api/push", { method: "POST", body: subscription.toJSON() });
}

if ("serviceWorker" in navigator) navigator.serviceWorker.register("/sw.js").catch(() => {});

start();
