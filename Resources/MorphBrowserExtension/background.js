const BRIDGE_URL = "http://127.0.0.1:48291";
const POLL_INTERVAL_MS = 800;
const KEEPALIVE_ALARM = "morph-bridge-keepalive";

let isPolling = false;
let pollTimer = null;
let bridgeState = {
  connected: false,
  browser: detectBrowserName(),
  lastHeartbeat: null,
  lastError: null,
  lastCommand: null
};

function detectBrowserName() {
  const ua = navigator.userAgent || "";
  if (ua.includes("Polar")) return "Polar";
  if (ua.includes("Arc")) return "Arc";
  if (ua.includes("Brave")) return "Brave";
  if (ua.includes("Edg/")) return "Edge";
  if (ua.includes("Vivaldi")) return "Vivaldi";
  if (ua.includes("OPR/") || ua.includes("Opera")) return "Opera";
  if (ua.includes("Chrome/")) return "Chrome";
  return "Chromium";
}

function buildHeaders(extra = {}) {
  return {
    "X-Morph-Browser": bridgeState.browser,
    ...extra
  };
}

function scheduleNextPoll(delayMs = POLL_INTERVAL_MS) {
  if (pollTimer !== null) {
    clearTimeout(pollTimer);
  }
  pollTimer = setTimeout(() => {
    pollTimer = null;
    pollOnce();
  }, delayMs);
}

async function pollOnce() {
  if (isPolling) return;
  isPolling = true;
  let nextDelay = POLL_INTERVAL_MS;

  try {
    const response = await fetch(`${BRIDGE_URL}/poll`, {
      method: "GET",
      headers: buildHeaders()
    });

    if (response.status === 204) {
      bridgeState.connected = true;
      bridgeState.lastHeartbeat = new Date().toISOString();
      bridgeState.lastError = null;
    } else if (response.ok) {
      bridgeState.connected = true;
      bridgeState.lastHeartbeat = new Date().toISOString();
      bridgeState.lastError = null;

      const text = await response.text();
      if (text && text.trim().length > 0) {
        const payload = JSON.parse(text);
        if (payload && payload.id && payload.command) {
          bridgeState.lastCommand = payload.command;
          await handleCommand(payload);
          // Immediately poll again in case more commands are queued.
          nextDelay = 50;
        }
      }
    } else {
      bridgeState.connected = false;
      bridgeState.lastError = `HTTP ${response.status}`;
      nextDelay = 2000;
    }
  } catch (err) {
    bridgeState.connected = false;
    bridgeState.lastError = err && err.message ? err.message : String(err);
    nextDelay = 2000;
  } finally {
    isPolling = false;
    scheduleNextPoll(nextDelay);
  }
}

async function postResult(id, ok, result, error) {
  try {
    await fetch(`${BRIDGE_URL}/result`, {
      method: "POST",
      headers: buildHeaders({
        "Content-Type": "application/json"
      }),
      body: JSON.stringify({
        id,
        ok,
        result: ok ? result : null,
        error: ok ? null : (error || "Unknown extension error")
      })
    });
  } catch (err) {
    bridgeState.lastError = err && err.message ? err.message : String(err);
  }
}

async function handleCommand(payload) {
  const { id, command, args = {} } = payload;
  try {
    let result;
    switch (command) {
      case "list_tabs":
        result = await cmdListTabs();
        break;
      case "open_background_tab":
        result = await cmdOpenBackgroundTab(args);
        break;
      case "read_tab":
        result = await cmdReadTab(args);
        break;
      case "click_in_tab":
        result = await cmdClickInTab(args);
        break;
      case "type_in_tab":
        result = await cmdTypeInTab(args);
        break;
      case "close_tab":
        result = await cmdCloseTab(args);
        break;
      default:
        throw new Error(`Unsupported command: ${command}`);
    }
    await postResult(id, true, result, null);
  } catch (err) {
    await postResult(id, false, null, err && err.message ? err.message : String(err));
  }
}

async function cmdListTabs() {
  const tabs = await chrome.tabs.query({});
  return {
    tabs: tabs.map((t) => ({
      id: t.id,
      windowId: t.windowId,
      index: t.index,
      title: t.title || "",
      url: t.url || "",
      active: Boolean(t.active),
      pinned: Boolean(t.pinned),
      incognito: Boolean(t.incognito),
      status: t.status || "unknown"
    }))
  };
}

function normalizeTargetUrl(rawUrl) {
  const trimmed = String(rawUrl || "").trim();
  if (!trimmed) {
    throw new Error("Missing url");
  }
  const lower = trimmed.toLowerCase();
  if (lower.startsWith("javascript:") || lower.startsWith("data:")) {
    throw new Error("Unsupported URL scheme");
  }
  if (/^[a-zA-Z][a-zA-Z0-9+.-]*:/.test(trimmed)) {
    return trimmed;
  }
  return `https://${trimmed}`;
}

function waitForTabComplete(tabId, timeoutMs = 4000) {
  return new Promise((resolve) => {
    let settled = false;
    const finish = async () => {
      if (settled) return;
      settled = true;
      chrome.tabs.onUpdated.removeListener(onUpdated);
      clearTimeout(timer);
      try {
        const updated = await chrome.tabs.get(tabId);
        resolve(updated);
      } catch {
        resolve(null);
      }
    };

    const onUpdated = (updatedTabId, changeInfo) => {
      if (updatedTabId === tabId && changeInfo.status === "complete") {
        finish();
      }
    };

    const timer = setTimeout(finish, timeoutMs);
    chrome.tabs.onUpdated.addListener(onUpdated);
  });
}

async function cmdOpenBackgroundTab(args) {
  const url = normalizeTargetUrl(args.url);
  const created = await chrome.tabs.create({ url, active: false });
  const finalTab = (created && created.id != null)
    ? (await waitForTabComplete(created.id, 4000)) || created
    : created;

  return {
    id: finalTab.id,
    windowId: finalTab.windowId,
    title: finalTab.title || "",
    url: finalTab.url || url,
    active: Boolean(finalTab.active),
    status: finalTab.status || "loading"
  };
}

async function resolveTabId(tabId) {
  if (typeof tabId === "number" && Number.isFinite(tabId)) {
    return tabId;
  }
  const [activeTab] = await chrome.tabs.query({ active: true, lastFocusedWindow: true });
  if (!activeTab || activeTab.id == null) {
    throw new Error("No target tabId provided and no active tab found");
  }
  return activeTab.id;
}

async function cmdReadTab(args) {
  const tabId = await resolveTabId(args.tabId);
  const injections = await chrome.scripting.executeScript({
    target: { tabId },
    func: () => {
      const MAX_TEXT = 24000;
      const MAX_ELEMENTS = 120;

      function isVisible(el) {
        if (!el || !(el instanceof Element)) return false;
        const style = window.getComputedStyle(el);
        if (style.display === "none" || style.visibility === "hidden" || style.opacity === "0") {
          return false;
        }
        const rect = el.getBoundingClientRect();
        return rect.width > 0 && rect.height > 0;
      }

      function buildSelector(el) {
        if (el.id) {
          return `#${CSS.escape(el.id)}`;
        }
        const tag = el.tagName.toLowerCase();
        const name = el.getAttribute("name");
        if (name) {
          const candidate = `${tag}[name="${CSS.escape(name)}"]`;
          if (document.querySelectorAll(candidate).length === 1) return candidate;
        }
        const aria = el.getAttribute("aria-label");
        if (aria) {
          const candidate = `${tag}[aria-label="${CSS.escape(aria)}"]`;
          if (document.querySelectorAll(candidate).length === 1) return candidate;
        }
        const parts = [];
        let curr = el;
        while (curr && curr.nodeType === Node.ELEMENT_NODE && parts.length < 5) {
          let part = curr.tagName.toLowerCase();
          if (curr.id) {
            part = `#${CSS.escape(curr.id)}`;
            parts.unshift(part);
            break;
          }
          const parent = curr.parentElement;
          if (parent) {
            const siblings = Array.from(parent.children).filter((c) => c.tagName === curr.tagName);
            if (siblings.length > 1) {
              part += `:nth-of-type(${siblings.indexOf(curr) + 1})`;
            }
          }
          parts.unshift(part);
          curr = parent;
        }
        return parts.join(" > ");
      }

      const rawText = document.body ? (document.body.innerText || "") : "";
      const visibleText = rawText.length > MAX_TEXT
        ? rawText.slice(0, MAX_TEXT) + "\n...[truncated]"
        : rawText;

      const selectorQuery = [
        "a[href]",
        "button",
        "input",
        "textarea",
        "select",
        "[role='button']",
        "[role='link']",
        "[role='textbox']",
        "[contenteditable='true']"
      ].join(", ");

      const interactiveElements = [];
      const candidates = document.querySelectorAll(selectorQuery);
      for (const el of candidates) {
        if (interactiveElements.length >= MAX_ELEMENTS) break;
        if (!isVisible(el)) continue;

        const text = (el.innerText || el.textContent || "").trim().replace(/\s+/g, " ").slice(0, 120);
        const ariaLabel = (el.getAttribute("aria-label") || "").trim();
        const placeholder = (el.getAttribute("placeholder") || "").trim();
        const href = el.tagName.toLowerCase() === "a" ? (el.getAttribute("href") || "") : "";

        interactiveElements.push({
          index: interactiveElements.length,
          tag: el.tagName.toLowerCase(),
          type: el.getAttribute("type") || "",
          role: el.getAttribute("role") || "",
          text,
          ariaLabel,
          placeholder,
          name: el.getAttribute("name") || "",
          href,
          selector: buildSelector(el)
        });
      }

      return {
        url: window.location.href,
        title: document.title || "",
        visibleText,
        interactiveElements
      };
    }
  });

  const payload = injections && injections[0] ? injections[0].result : null;
  if (!payload) {
    throw new Error("Failed to read tab content");
  }
  return { tabId, ...payload };
}

async function cmdClickInTab(args) {
  const tabId = await resolveTabId(args.tabId);
  const target = String(args.target || "").trim();
  if (!target) {
    throw new Error("Missing target for click_in_tab");
  }

  const injections = await chrome.scripting.executeScript({
    target: { tabId },
    args: [target],
    func: (targetValue) => {
      function findElement(query) {
        try {
          const bySelector = document.querySelector(query);
          if (bySelector) return bySelector;
        } catch {
          // Not a valid CSS selector; fall back to text/attribute matching.
        }

        const lowered = query.toLowerCase();
        const candidates = document.querySelectorAll(
          "a, button, input, textarea, select, [role='button'], [role='link'], [onclick]"
        );

        for (const el of candidates) {
          const text = (el.innerText || el.textContent || "").trim().toLowerCase();
          const aria = (el.getAttribute("aria-label") || "").trim().toLowerCase();
          const title = (el.getAttribute("title") || "").trim().toLowerCase();
          if (text === lowered || aria === lowered || title === lowered) {
            return el;
          }
        }
        for (const el of candidates) {
          const text = (el.innerText || el.textContent || "").trim().toLowerCase();
          const aria = (el.getAttribute("aria-label") || "").trim().toLowerCase();
          if (text.includes(lowered) || aria.includes(lowered)) {
            return el;
          }
        }
        return null;
      }

      const el = findElement(targetValue);
      if (!el) {
        return { clicked: false, error: `Element not found: ${targetValue}` };
      }

      el.scrollIntoView({ behavior: "instant", block: "center", inline: "center" });
      if (typeof el.focus === "function") el.focus();
      el.click();

      return {
        clicked: true,
        tag: el.tagName.toLowerCase(),
        text: (el.innerText || el.textContent || el.getAttribute("aria-label") || "").trim().slice(0, 120),
        url: window.location.href
      };
    }
  });

  const res = injections && injections[0] ? injections[0].result : null;
  if (!res || !res.clicked) {
    throw new Error((res && res.error) || `Failed to click target: ${target}`);
  }
  return { tabId, ...res };
}

async function cmdTypeInTab(args) {
  const tabId = await resolveTabId(args.tabId);
  const selector = String(args.selector || "").trim();
  const text = args.text != null ? String(args.text) : "";
  const submit = Boolean(args.submit);
  if (!selector) {
    throw new Error("Missing selector for type_in_tab");
  }

  const injections = await chrome.scripting.executeScript({
    target: { tabId },
    args: [selector, text, submit],
    func: (sel, value, shouldSubmit) => {
      function findInput(query) {
        try {
          const el = document.querySelector(query);
          if (el) return el;
        } catch {
          // Fall back to attribute matching.
        }
        const lowered = query.toLowerCase();
        const inputs = document.querySelectorAll("input, textarea, [contenteditable='true'], [role='textbox']");
        for (const el of inputs) {
          const aria = (el.getAttribute("aria-label") || "").toLowerCase();
          const placeholder = (el.getAttribute("placeholder") || "").toLowerCase();
          const name = (el.getAttribute("name") || "").toLowerCase();
          if (aria.includes(lowered) || placeholder.includes(lowered) || name === lowered) {
            return el;
          }
        }
        return null;
      }

      const el = findInput(sel);
      if (!el) {
        return { typed: false, error: `Input element not found: ${sel}` };
      }

      el.scrollIntoView({ behavior: "instant", block: "center", inline: "center" });
      el.focus();

      if (el.isContentEditable) {
        el.textContent = value;
        el.dispatchEvent(new InputEvent("input", { bubbles: true, data: value, inputType: "insertText" }));
      } else {
        const proto = el.tagName.toLowerCase() === "textarea"
          ? HTMLTextAreaElement.prototype
          : HTMLInputElement.prototype;
        const descriptor = Object.getOwnPropertyDescriptor(proto, "value");
        if (descriptor && typeof descriptor.set === "function") {
          descriptor.set.call(el, value);
        } else {
          el.value = value;
        }
        el.dispatchEvent(new Event("input", { bubbles: true }));
        el.dispatchEvent(new Event("change", { bubbles: true }));
      }

      if (shouldSubmit) {
        el.dispatchEvent(new KeyboardEvent("keydown", { key: "Enter", code: "Enter", keyCode: 13, which: 13, bubbles: true }));
        el.dispatchEvent(new KeyboardEvent("keypress", { key: "Enter", code: "Enter", keyCode: 13, which: 13, bubbles: true }));
        el.dispatchEvent(new KeyboardEvent("keyup", { key: "Enter", code: "Enter", keyCode: 13, which: 13, bubbles: true }));
        if (el.form && typeof el.form.requestSubmit === "function") {
          el.form.requestSubmit();
        } else if (el.form && typeof el.form.submit === "function") {
          el.form.submit();
        }
      }

      return {
        typed: true,
        selector: sel,
        submitted: shouldSubmit,
        url: window.location.href
      };
    }
  });

  const res = injections && injections[0] ? injections[0].result : null;
  if (!res || !res.typed) {
    throw new Error((res && res.error) || `Failed to type into selector: ${selector}`);
  }
  return { tabId, ...res };
}

async function cmdCloseTab(args) {
  const tabId = await resolveTabId(args.tabId);
  await chrome.tabs.remove(tabId);
  return { closed: true, tabId };
}

chrome.runtime.onMessage.addListener((message, _sender, sendResponse) => {
  if (!message || !message.type) return false;

  if (message.type === "get_status") {
    sendResponse({ ...bridgeState, bridgeUrl: BRIDGE_URL });
    return false;
  }

  if (message.type === "poll_now") {
    pollOnce().then(() => {
      sendResponse({ ...bridgeState, bridgeUrl: BRIDGE_URL });
    });
    return true;
  }

  return false;
});

function ensureKeepaliveAlarm() {
  chrome.alarms.create(KEEPALIVE_ALARM, { periodInMinutes: 0.5 });
}

chrome.alarms.onAlarm.addListener((alarm) => {
  if (alarm && alarm.name === KEEPALIVE_ALARM) {
    pollOnce();
  }
});

chrome.runtime.onInstalled.addListener(() => {
  ensureKeepaliveAlarm();
  pollOnce();
});

chrome.runtime.onStartup.addListener(() => {
  ensureKeepaliveAlarm();
  pollOnce();
});

ensureKeepaliveAlarm();
pollOnce();
