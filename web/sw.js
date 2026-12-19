// Shows the agent's words as a notification, and opens the chat when it is tapped.
"use strict";

// The page shell, kept so the Home Screen app opens without a network and shows its own retry screen.
const SHELL = "shell-v3";
const FILES = [
  "/", "/kit.css", "/kit.js", "/theme.css", "/app.css", "/app.js", "/manifest.webmanifest", "/icon.svg", "/icon-192.png",
];

self.addEventListener("install", (event) => {
  event.waitUntil(caches.open(SHELL).then((cache) => cache.addAll(FILES)).then(() => self.skipWaiting()));
});

self.addEventListener("activate", (event) => {
  event.waitUntil((async () => {
    for (const key of await caches.keys()) if (key !== SHELL) await caches.delete(key);
    await self.clients.claim();
  })());
});

// Network first, so a new version shows at once; the kept copy only when the network fails.
self.addEventListener("fetch", (event) => {
  const url = new URL(event.request.url);
  if (event.request.method !== "GET" || url.origin !== self.location.origin || url.pathname.startsWith("/api/")) return;
  const key = event.request.mode === "navigate" ? "/" : url.pathname;
  if (event.request.mode !== "navigate" && !FILES.includes(key)) return;
  event.respondWith((async () => {
    try {
      const response = await fetch(event.request);
      if (response.ok) (await caches.open(SHELL)).put(key, response.clone());
      return response;
    } catch (error) {
      const kept = await caches.match(key);
      if (kept) return kept;
      throw error;
    }
  })());
});

self.addEventListener("push", (event) => {
  let data = {};
  try { data = event.data ? event.data.json() : {}; } catch { data = { body: event.data && event.data.text() }; }
  // Every push shows a notification: Safari stops pushes to a page that skips them.
  // Each message is its own notification, and the app icon counts the ones not yet seen.
  event.waitUntil((async () => {
    await self.registration.showNotification(data.title || "Chat", {
      body: data.body || "",
      icon: "/icon-192.png",
      badge: "/icon-192.png",
    });
    const count = (await self.registration.getNotifications()).length;
    await self.navigator.setAppBadge?.(count).catch(() => {});
  })());
});

self.addEventListener("notificationclick", (event) => {
  event.notification.close();
  event.waitUntil((async () => {
    await self.navigator.setAppBadge?.((await self.registration.getNotifications()).length).catch(() => {});
    const windows = await self.clients.matchAll({ type: "window", includeUncontrolled: true });
    for (const client of windows) {
      if ("focus" in client) return client.focus();
    }
    return self.clients.openWindow("/");
  })());
});
