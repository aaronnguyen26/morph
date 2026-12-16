function formatTime(isoString) {
  if (!isoString) return "Never";
  try {
    const date = new Date(isoString);
    return date.toLocaleTimeString([], { hour: "2-digit", minute: "2-digit", second: "2-digit" });
  } catch {
    return isoString;
  }
}

function renderStatus(state) {
  const dot = document.getElementById("status-dot");
  const statusText = document.getElementById("status-text");
  const bridgeUrl = document.getElementById("bridge-url");
  const browserName = document.getElementById("browser-name");
  const lastHeartbeat = document.getElementById("last-heartbeat");
  const errorBox = document.getElementById("error-box");

  if (!state) return;

  if (state.connected) {
    dot.classList.add("connected");
    statusText.textContent = "Connected";
  } else {
    dot.classList.remove("connected");
    statusText.textContent = "Disconnected";
  }

  bridgeUrl.textContent = state.bridgeUrl || "http://127.0.0.1:48291";
  browserName.textContent = state.browser || "Unknown";
  lastHeartbeat.textContent = formatTime(state.lastHeartbeat);

  if (state.lastError && !state.connected) {
    errorBox.style.display = "block";
    errorBox.textContent = `Bridge offline (${state.lastError})`;
  } else {
    errorBox.style.display = "none";
    errorBox.textContent = "";
  }
}

function refreshStatus() {
  chrome.runtime.sendMessage({ type: "get_status" }, (response) => {
    if (chrome.runtime.lastError) return;
    renderStatus(response);
  });
}

document.getElementById("reconnect-btn").addEventListener("click", () => {
  const btn = document.getElementById("reconnect-btn");
  btn.disabled = true;
  btn.textContent = "Connecting...";
  chrome.runtime.sendMessage({ type: "poll_now" }, (response) => {
    btn.disabled = false;
    btn.textContent = "Reconnect Now";
    if (!chrome.runtime.lastError) {
      renderStatus(response);
    }
  });
});

refreshStatus();
setInterval(refreshStatus, 1500);
