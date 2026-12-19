// The chat page: sign in with a code from the host, talk to the agent, answer its questions, get its words as
// notifications. No build step: the components come from the ui.zyx.tw kit (kit.js), the colors from theme.css.
"use strict";

const { html, mount, ui, React } = Zyx;
const $ = (id) => document.getElementById(id);
const state = {
  screen: "loading", name: "", rows: [], pending: [], card: null, working: false, problem: "",
  events: null, loading: false, again: false, heard: 0,
  code: "", signingIn: false, signInError: "", notify: false, picked: {}, busy: false, draft: "", stick: true,
};
const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

// ---- Words, in the browser's language: Traditional Chinese or English.

const zh = /^zh/i.test(navigator.language || "");
document.documentElement.lang = zh ? "zh-Hant" : "en";
const words = zh ? {
  signIn: "登入", signingIn: "登入中…", codeLabel: "登入碼",
  wrongCode: "登入碼錯了，或已經過期。", noConnection: "連不上網路。檢查網路後再試一次。", signInFailed: "登入失敗，再試一次。",
  offline: "沒有網路連線。", retry: "再試一次", message: "訊息", send: "傳送", answer: "送出", signOut: "登出",
  hello: (n) => `跟 ${n} 打聲招呼。`, thinking: "思考中", notSent: "沒送出，點一下再送。", waiting: "等網路恢復再送",
  notify: (n) => `${n} 回覆時通知你？`, turnOn: "開啟", notNow: "先不要",
  onHost: (n, t) => `${n} 在主機上等你處理「${t}」。`, waitsOnHost: (n) => `${n} 在主機上等你。`,
  notRunning: (n) => `${n} 沒有在執行。`, problem: "出了點問題，再試一次。",
} : {
  signIn: "Login", signingIn: "Logging in…", codeLabel: "Login code",
  wrongCode: "That code is wrong or has expired.", noConnection: "No connection. Check the network and try again.",
  signInFailed: "Login failed. Try again.",
  offline: "No connection.", retry: "Try again", message: "Message", send: "Send", answer: "Send", signOut: "Logout",
  hello: (n) => `Say hello to ${n}.`, thinking: "Thinking", notSent: "Not sent. Tap to send again.", waiting: "Sends when the network is back",
  notify: (n) => `Get a notification when ${n} answers?`, turnOn: "Turn on", notNow: "Not now",
  onHost: (n, t) => `${n} asks for “${t}” on the host.`, waitsOnHost: (n) => `${n} waits for you on the host.`,
  notRunning: (n) => `${n} is not running.`, problem: "Something went wrong. Try again.",
};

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

// ---- Drawing: the whole screen is drawn from `state`; paint() draws it again.

function paint() {
  const list = $("messages");
  state.stick = !list || list.scrollHeight - list.scrollTop - list.clientHeight < 80;
  document.title = state.name || words.signIn;
  mount(html`<${App} />`, $("app"));
}

function App() {
  // After every draw: keep the end of the conversation in view when it was in view.
  React.useLayoutEffect(() => { if (state.stick) scrollToEnd(); });
  if (state.screen === "login") return signInScreen();
  if (state.screen === "offline") return offlineScreen();
  if (state.screen === "chat") return chatScreen();
  return html`<main id="loading" className="center"><${ui.Spinner} /></main>`;
}

function signInScreen() {
  return html`
    <main id="login" className="center">
      <form className="flex w-full flex-col gap-4" onSubmit=${signIn} autoComplete="off">
        <h1 className="text-title font-medium text-center">${state.name || words.signIn}</h1>
        <${ui.CodeInput} id="code" aria-label=${words.codeLabel} required maxLength=${64} autoFocus
          match=${/[A-Z0-9]{4}-?[A-Z0-9]{4}/} value=${state.code}
          onValueChange=${(value) => { state.code = value; paint(); }} />
        <${ui.Button} type="submit" disabled=${state.signingIn}>
          ${state.signingIn ? html`<${ui.Spinner} />${words.signingIn}` : words.signIn}
        </${ui.Button}>
        <p id="login-error" role="alert" className="text-center text-destructive">${state.signInError}</p>
      </form>
    </main>`;
}

function offlineScreen() {
  return html`<main id="offline" className="center">${failure(words.noConnection, () => start())}</main>`;
}

// ---- The registry's states: what failed and one way out, and what an empty list says.

/** The kit's error state: the outcome in a few words and Retry. With no network it says so instead of blaming the host. */
function failure(text, retry, key) {
  return html`
    <${ui.ErrorState} key=${key} text=${text} offline=${!navigator.onLine} offlineText=${words.offline}
      onRetry=${retry} retryLabel=${words.retry} />`;
}

/** The registry's empty state, written out here because the kit does not carry it yet. */
function empty(text) {
  return html`
    <div data-slot="empty-state" className="flex flex-col items-center gap-5 py-10 text-center">
      <p className="text-muted-foreground">${text}</p>
    </div>`;
}

function chatScreen() {
  const ask = state.card && (state.card.kind === "question" || state.card.kind === "choice");
  return html`
    <main id="chat">
      <header className="flex items-center justify-between gap-2">
        <h1 id="name" className="text-body font-medium truncate">${state.name}</h1>
        <${ui.Button} variant="ghost" className="text-muted-foreground" onClick=${signOut}>${words.signOut}</${ui.Button}>
      </header>
      <div id="messages" aria-live="polite">
        <div className="column">${transcript()}</div>
      </div>
      <div id="dock" className="column flex flex-col gap-2">
        ${state.notify && html`
          <${ui.Banner} id="notify">
            <${ui.BannerText}>${words.notify(state.name)}</${ui.BannerText}>
            <${ui.BannerActions}>
              <${ui.Button} onClick=${notifyOn}>${words.turnOn}</${ui.Button}>
              <${ui.Button} variant="ghost" onClick=${notifyLater}>${words.notNow}</${ui.Button}>
            </${ui.BannerActions}>
          </${ui.Banner}>`}
        ${state.card && !ask && html`
          <p id="card" className="text-muted-foreground">
            ${state.card.text ? words.onHost(state.name, state.card.text) : words.waitsOnHost(state.name)}
          </p>`}
        ${ask ? card() : composer()}
      </div>
    </main>`;
}

function transcript() {
  const items = state.rows.map((row, i) => message(row.role === "owner", row.text, `r${i}`));
  for (const p of state.pending) {
    items.push(html`
      <${ui.Message} key=${p.id} align="end" className=${p.failed ? "failed" : "pending"}
        onClick=${p.failed ? () => send(p.text, p) : undefined}>
        <${ui.MessageContent}><${ui.Bubble}>${p.text}</${ui.Bubble}></${ui.MessageContent}>
        <${ui.MessageFooter} className=${p.failed ? "text-destructive" : ""}>
          ${p.failed ? words.notSent : !p.sending && !p.accepted ? words.waiting : ""}
        </${ui.MessageFooter}>
      </${ui.Message}>`);
  }
  if (state.working) {
    items.push(html`
      <${ui.Message} key="working" className="working">
        <${ui.MessageContent}>
          <${ui.Bubble} variant="ghost" className="flex items-center gap-2 text-muted-foreground">
            <${ui.Spinner} />${words.thinking}
          </${ui.Bubble}>
        </${ui.MessageContent}>
      </${ui.Message}>`);
  }
  if (state.problem) items.push(failure(state.problem, () => load(), "problem"));
  if (!items.length) return empty(words.hello(state.name));
  return html`<${ui.MessageGroup}>${items}</${ui.MessageGroup}>`;
}

function message(mine, text, key) {
  return html`
    <${ui.Message} key=${key} align=${mine ? "end" : "start"} className=${mine ? "owner" : "agent"}>
      <${ui.MessageContent}>
        <${ui.Bubble} variant=${mine ? "muted" : "ghost"} className="prose">${markdown(text)}</${ui.Bubble}>
      </${ui.MessageContent}>
    </${ui.Message}>`;
}

function composer() {
  return html`
    <${ui.Composer} id="compose" onSubmit=${submit}>
      <${ui.ComposerInput} id="text" aria-label=${words.message} placeholder=${words.message}
        defaultValue=${state.draft} onInput=${(event) => { state.draft = event.target.value; }} />
      <${ui.ComposerSend} id="send" aria-label=${words.send} />
    </${ui.Composer}>`;
}

function scrollToEnd() {
  const list = $("messages");
  if (list) list.scrollTop = list.scrollHeight;
}

// ---- Markdown: paragraphs, code, bold, links. Built as elements, never as HTML.

function markdown(text) {
  const nodes = [];
  const parts = text.split(/```[^\n]*\n?([\s\S]*?)```/g);
  parts.forEach((part, i) => {
    if (i % 2 === 1) {
      nodes.push(html`<pre key=${`c${i}`}><code>${part.replace(/\n$/, "")}</code></pre>`);
      return;
    }
    part.split(/\n{2,}/).forEach((raw, j) => {
      const block = raw.replace(/^\n+|\n+$/g, "");
      if (!block.trim()) return;
      const lines = [];
      block.split("\n").forEach((line, n) => {
        if (n) lines.push(html`<br key=${`b${n}`} />`);
        lines.push(...inline(line, n));
      });
      nodes.push(html`<p key=${`p${i}-${j}`}>${lines}</p>`);
    });
  });
  return nodes;
}

function inline(line, row) {
  const out = [];
  const pattern = /(`[^`]+`)|(\*\*[^*]+\*\*)|(\[[^\]]+\]\(https?:\/\/[^\s)]+\))|(https?:\/\/[^\s<]+[^\s<.,;:!?)\]])/g;
  let last = 0;
  for (const m of line.matchAll(pattern)) {
    const key = `${row}-${m.index}`;
    if (m.index > last) out.push(line.slice(last, m.index));
    const token = m[0];
    if (m[1]) out.push(html`<code key=${key}>${token.slice(1, -1)}</code>`);
    else if (m[2]) out.push(html`<strong key=${key}>${token.slice(2, -2)}</strong>`);
    else {
      const label = m[3] ? token.slice(1, token.indexOf("](")) : token;
      const href = m[3] ? token.slice(token.indexOf("](") + 2, -1) : token;
      out.push(html`<a key=${key} href=${href} target="_blank" rel="noopener noreferrer">${label}</a>`);
    }
    last = m.index + token.length;
  }
  if (last < line.length) out.push(line.slice(last));
  return out;
}

// ---- Cards: a question with options, or a choice such as a permission. Either takes the composer's place.

function card() {
  const c = state.card;
  if (c.kind === "choice") {
    return html`
      <${ui.ChoiceCard} id="card">
        <${ui.ChoiceCardDetail}>${c.text}</${ui.ChoiceCardDetail}>
        <${ui.ChoiceList}>
          ${c.choices.map((choice) => html`
            <${ui.ChoiceOption} key=${choice.key} label=${choice.label} disabled=${state.busy}
              onClick=${() => press(choice.key, c.seen)} />`)}
        </${ui.ChoiceList}>
      </${ui.ChoiceCard}>`;
  }
  const single = c.questions.length === 1 && !c.questions[0].multi;
  const picked = state.picked[c.seen] || (state.picked[c.seen] = c.questions.map(() => []));
  const pick = (i, q, label) => {
    const list = picked[i];
    if (!q.multi) picked[i] = list[0] === label ? [] : [label];
    else picked[i] = list.includes(label) ? list.filter((x) => x !== label) : [...list, label];
    paint();
  };
  return html`
    <${ui.ChoiceCard} id="card">
      ${c.questions.map((q, i) => html`
        <${ui.ChoiceQuestion} key=${i}>
          <${ui.ChoiceCardTitle}>${q.question}</${ui.ChoiceCardTitle}>
          <${ui.ChoiceList} single=${!single && !q.multi}>
            ${q.options.map((option) => html`
              <${ui.ChoiceOption} key=${option.label} disabled=${state.busy}
                label=${option.label.replace(/\s*\(Recommended\)$/, "")} description=${option.description}
                multiple=${!!q.multi} pressed=${single ? undefined : picked[i].includes(option.label)}
                onClick=${() => (single ? answer([option.label], c.seen) : pick(i, q, option.label))} />`)}
          </${ui.ChoiceList}>
        </${ui.ChoiceQuestion}>`)}
      ${!single && html`
        <${ui.ChoiceCardActions}>
          <${ui.Button} disabled=${state.busy || picked.some((list) => !list.length)}
            onClick=${() => answer(picked.map((list) => list.join(", ")), c.seen)}>${words.answer}</${ui.Button}>
        </${ui.ChoiceCardActions}>`}
    </${ui.ChoiceCard}>`;
}

async function answer(answers, seen) {
  state.busy = true;
  paint();
  await api("/api/answer", { method: "POST", body: { seen, answers } }).catch(() => ({ status: 0 }));
  state.busy = false;
  load();
}

async function press(key, seen) {
  state.busy = true;
  paint();
  await api("/api/press", { method: "POST", body: { seen, key } }).catch(() => ({ status: 0 }));
  state.busy = false;
  load();
}

// ---- Sign-in

function showSignIn() {
  if (state.events) { state.events.close(); state.events = null; }
  state.screen = "login";
  paint();
  // The Home Screen icon's name, for the title.
  if (!state.name) {
    fetch("/manifest.webmanifest").then((r) => r.json()).then((m) => { state.name = m.name || ""; paint(); }).catch(() => {});
  }
}

async function signIn(event) {
  event.preventDefault();
  state.signingIn = true;
  state.signInError = "";
  paint();
  let { status } = await api("/api/sign-in", { method: "POST", body: { code: code(state.code) }, retry: true }).catch(() => ({ status: 0 }));
  // A sign-in that arrived but whose answer was lost has used the code: the session cookie tells.
  if (status !== 200) status = (await api("/api/chat").catch(() => ({ status: 0 }))).status === 200 ? 200 : status;
  state.signingIn = false;
  if (status === 200) {
    state.code = "";
    start();
    return;
  }
  state.signInError = status === 401 ? words.wrongCode : status === 0 ? words.noConnection : words.signInFailed;
  paint();
}

/** The code in what was typed or pasted: "abcd-2345", "ABCD2345" or a whole line that holds it. */
function code(typed) {
  const found = typed.toUpperCase().match(/[A-Z0-9]{4}-?[A-Z0-9]{4}/g);
  return found ? found[found.length - 1] : typed;
}

async function signOut() {
  const registration = await navigator.serviceWorker?.getRegistration();
  const subscription = await registration?.pushManager?.getSubscription();
  if (subscription) {
    await api("/api/push", { method: "DELETE", body: { endpoint: subscription.endpoint } }).catch(() => {});
    await subscription.unsubscribe().catch(() => {});
  }
  await api("/api/sign-out", { method: "POST" }).catch(() => {});
  state.notify = false;
  showSignIn();
}

// ---- Chat

window.addEventListener("online", () => { if (state.screen === "offline") start(); });

async function start() {
  const ok = await load();
  if (!ok) return;
  state.screen = "chat";
  paint();
  listen();
  offerNotifications();
  clearBadge();
}

/** Reads the conversation; one read at a time, and one more if something changed meanwhile. */
async function load() {
  if (state.loading) { state.again = true; return true; }
  state.loading = true;
  try {
    const { status, data } = await api("/api/chat");
    if (status === 401) { showSignIn(); return false; }
    if (status !== 200) {
      state.problem = status === 503 ? words.notRunning(state.name) : words.problem;
      paint();
      return true;
    }
    state.problem = "";
    state.name = data.name;
    state.rows = data.messages || [];
    state.working = !!data.working;
    state.card = data.card || null;
    // A message the agent has received leaves the pending list, by the id it was sent with.
    const ids = new Set(state.rows.filter((r) => r.role === "owner").map((r) => r.sent));
    state.pending = state.pending.filter((p) => !ids.has(p.id));
    keepPending();
    if (state.screen === "chat") paint();
    resend();
    return true;
  } catch {
    // Nothing shown yet: the whole screen says so, and tries again when the network is back.
    if (state.screen !== "chat") { state.screen = "offline"; paint(); return false; }
    // A problem goes under the conversation; what was already there stays.
    state.problem = words.noConnection;
    paint();
    return true;
  } finally {
    state.loading = false;
    if (state.again) { state.again = false; setTimeout(load, 50); }
  }
}

// ---- The screen: the page is as tall as what is visible, so the field stays above the iPhone keyboard.

function fit() {
  const view = window.visualViewport;
  if (!view) return;
  const list = $("messages");
  const atEnd = !list || list.scrollHeight - list.scrollTop - list.clientHeight < 80;
  document.documentElement.style.setProperty("--height", `${Math.round(view.height)}px`);
  document.documentElement.classList.toggle("keyboard", window.innerHeight - view.height > 120);
  if (window.scrollY || document.documentElement.scrollTop) window.scrollTo(0, 0);
  if (atEnd) scrollToEnd();
}

window.visualViewport?.addEventListener("resize", fit);
window.visualViewport?.addEventListener("scroll", fit);
fit();

// The status bar takes the theme's page color.
const tint = document.querySelector('meta[name="theme-color"]');
const paper = () => { tint.content = getComputedStyle(document.body).backgroundColor; };
matchMedia("(prefers-color-scheme: dark)").addEventListener?.("change", paper);
window.addEventListener("load", paper);

// ---- Sending

function submit(event) {
  event.preventDefault();
  const field = $("text");
  const text = field.value.trim();
  if (!text) return;
  field.value = "";
  state.draft = "";
  send(text);
}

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
  state.stick = true;
  paint();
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
  paint();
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
    if (events.readyState === EventSource.CLOSED) setTimeout(() => { if (state.screen === "chat") listen(); }, 5000);
  };
  state.events = events;
}

function wake() {
  if (state.screen !== "chat") return;
  load();
  listen();
  clearBadge();
}

document.addEventListener("visibilitychange", () => { if (document.visibilityState === "visible") wake(); });
window.addEventListener("pageshow", (event) => { if (event.persisted) wake(); });
window.addEventListener("online", wake);
setInterval(() => {
  if (document.visibilityState !== "visible" || state.screen !== "chat") return;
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

// ---- Notifications. iPhone offers them only once the page is on the Home Screen.

function offerNotifications() {
  if (!("serviceWorker" in navigator) || !("PushManager" in window) || !("Notification" in window)) return;
  if (Notification.permission === "denied" || localStorage.getItem("notify") === "later") return;
  if (Notification.permission === "granted") { subscribe().catch(() => {}); return; }
  state.notify = true;
  paint();
}

async function notifyOn() {
  state.notify = false;
  paint();
  // Asked inside the tap: iPhone asks only then.
  const permission = await Notification.requestPermission();
  if (permission === "granted") await subscribe().catch(() => {});
}

function notifyLater() {
  state.notify = false;
  localStorage.setItem("notify", "later");
  paint();
}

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
