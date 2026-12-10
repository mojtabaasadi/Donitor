const extension = globalThis.browser ?? globalThis.chrome;
const heartbeat = "donitor-heartbeat";
let revision = 0;
let request;

async function report(currentRevision) {
  const { port, token } = await extension.storage.local.get(["port", "token"]);
  if (!Number.isInteger(port) || port < 1 || port > 65535 ||
      typeof token !== "string" || !/^[a-f0-9]{32}$/.test(token)) return;

  const window = await extension.windows.getLastFocused();
  if (!window.focused || window.incognito || window.type !== "normal") return;
  const [tab] = await extension.tabs.query({ windowId: window.id, active: true });
  if (!tab?.url || tab.incognito || !/^https?:\/\//.test(tab.url)) return;
  if (new TextEncoder().encode(tab.url).length > 8192) return;

  // A blur, tab switch, or newer navigation invalidates the asynchronous lookup.
  const currentWindow = await extension.windows.get(window.id);
  if (!currentWindow.focused || currentRevision !== revision) return;
  const controller = new AbortController();
  request = controller;
  const timeout = setTimeout(() => controller.abort(), 3500);
  try {
    await fetch("http://127.0.0.1:" + port + "/browser-events", {
      method: "POST",
      body: tab.url,
      headers: { "X-Donitor-Token": token },
      credentials: "omit",
      redirect: "error",
      cache: "no-store",
      signal: controller.signal,
    });
  } finally {
    clearTimeout(timeout);
    if (request === controller) request = undefined;
  }
}

function schedule(windowId) {
  const currentRevision = ++revision;
  request?.abort();
  if (windowId === extension.windows.WINDOW_ID_NONE) return;
  // Let Windows and the browser settle on the new foreground window.
  setTimeout(() => {
    if (currentRevision === revision) void report(currentRevision).catch(() => {});
  }, 200);
}

extension.windows.onFocusChanged.addListener(schedule);
extension.tabs.onActivated.addListener(() => schedule());
extension.tabs.onUpdated.addListener((_, change, tab) => {
  if (tab.active && change.url) schedule();
});
extension.storage.onChanged.addListener(() => schedule());
extension.alarms.onAlarm.addListener(({ name }) => {
  if (name === heartbeat) schedule();
});

async function start() {
  if (!(await extension.alarms.get(heartbeat))) {
    await extension.alarms.create(heartbeat, { periodInMinutes: 0.5 });
  }
  schedule();
}

void start().catch(() => {});
