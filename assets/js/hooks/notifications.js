// LiveView hooks of the notifications area. Each area owns exactly one file; app.js merges them.
//
// PushControls (port of src/components/PushControls.tsx): enables/disables browser push on this device. Requires a
// secure context, registers /sw.js, compares the subscription's VAPID key with the workspace key (re-subscribe after
// a key rotation) and talks to /api/push/*. The test button asks the LiveView ("test_push") to send a test push.
//
// NotificationMatrix (port of src/components/NotificationMatrix.tsx): "disable all" per channel column; the button is
// disabled while no box of its column is checked.

const TEXTS = {
  de: {
    secureTitle: "Sichere Verbindung erforderlich",
    secureText: "Browser-Benachrichtigungen funktionieren nur, wenn ReviewRelay über eine HTTPS-Adresse geöffnet wird.",
    unsupported: "Dieser Browser unterstützt Browser-Benachrichtigungen nicht.",
    notConfigured: "Browser-Benachrichtigungen wurden von der Administration noch nicht eingerichtet.",
    rotated: "Browser-Push wurde neu eingerichtet. Bitte aktiviere Benachrichtigungen auf diesem Gerät erneut.",
    loadFailed: "Der Status der Browser-Benachrichtigungen konnte nicht geladen werden.",
    permission: "Die Browserberechtigung wurde nicht erteilt.",
    enableFailed: "Browser-Push konnte nicht aktiviert werden.",
    enabled: "Browser-Benachrichtigungen sind auf diesem Gerät aktiviert.",
    disabled: "Browser-Benachrichtigungen sind auf diesem Gerät deaktiviert.",
    disableFailed: "Browser-Push konnte nicht deaktiviert werden.",
    on: "Auf diesem Gerät aktiv",
    off: "Auf diesem Gerät nicht aktiv",
    scope: "Gilt nur für diesen Browser bzw. dieses Gerät.",
    wait: "Bitte warten …",
    disable: "Auf diesem Gerät deaktivieren",
    enable: "Auf diesem Gerät aktivieren",
    test: "Test-Benachrichtigung senden",
  },
  en: {
    secureTitle: "Secure connection required",
    secureText: "Browser notifications only work when ReviewRelay is opened over an HTTPS address.",
    unsupported: "This browser does not support browser notifications.",
    notConfigured: "Browser notifications have not been configured by an administrator yet.",
    rotated: "Browser push was reconfigured. Please enable notifications on this device again.",
    loadFailed: "The browser notification status could not be loaded.",
    permission: "Browser permission was not granted.",
    enableFailed: "Browser push could not be enabled.",
    enabled: "Browser notifications are enabled on this device.",
    disabled: "Browser notifications are disabled on this device.",
    disableFailed: "Browser push could not be disabled.",
    on: "Enabled on this device",
    off: "Not enabled on this device",
    scope: "Applies only to this browser/device.",
    wait: "Please wait …",
    disable: "Disable on this device",
    enable: "Enable on this device",
    test: "Send test notification",
  },
}

function base64UrlToUint8Array(value) {
  const padding = "=".repeat((4 - (value.length % 4)) % 4)
  const raw = atob((value + padding).replace(/-/g, "+").replace(/_/g, "/"))
  return Uint8Array.from([...raw].map((char) => char.charCodeAt(0)))
}

function sameBytes(left, right) {
  if (!left) return false
  const a = new Uint8Array(left)
  return a.length === right.length && a.every((value, index) => value === right[index])
}

function csrfToken() {
  const meta = document.querySelector("meta[name='csrf-token']")
  return meta ? meta.getAttribute("content") : ""
}

function postJson(url, body) {
  return fetch(url, {
    method: "POST",
    credentials: "same-origin",
    headers: {"Content-Type": "application/json", "x-csrf-token": csrfToken()},
    body: JSON.stringify(body),
  })
}

function el(tag, attrs = {}, children = []) {
  const node = document.createElement(tag)
  for (const [key, value] of Object.entries(attrs)) {
    if (key === "text") node.textContent = value
    else if (value !== undefined && value !== null && value !== false) node.setAttribute(key, value === true ? "" : value)
  }
  for (const child of children) if (child) node.appendChild(child)
  return node
}

const PushControls = {
  mounted() {
    this.t = TEXTS[this.el.dataset.locale === "en" ? "en" : "de"]
    this.state = {supported: null, secure: null, configured: false, subscribed: false, busy: false, message: "", publicKey: null}
    this.init()
  },

  async init() {
    const state = this.state
    state.secure = window.isSecureContext
    state.supported = "serviceWorker" in navigator && "PushManager" in window && "Notification" in window
    if (!state.supported || !state.secure) return this.render()
    try {
      const response = await fetch("/api/push/public-key", {cache: "no-store", credentials: "same-origin"})
      const data = await response.json()
      const key = typeof data.publicKey === "string" ? data.publicKey : null
      state.configured = Boolean(data.enabled && key)
      state.publicKey = key
      const registration = await navigator.serviceWorker.register("/sw.js")
      let subscription = await registration.pushManager.getSubscription()
      if (subscription && key && !sameBytes(subscription.options.applicationServerKey, base64UrlToUint8Array(key))) {
        await postJson("/api/push/unsubscribe", {endpoint: subscription.endpoint}).catch(() => undefined)
        await subscription.unsubscribe().catch(() => undefined)
        subscription = null
        state.message = this.t.rotated
      }
      state.subscribed = Boolean(subscription)
    } catch (_error) {
      state.message = this.t.loadFailed
    }
    this.render()
  },

  async enable() {
    const state = this.state
    if (!state.publicKey) return
    state.busy = true
    state.message = ""
    this.render()
    try {
      const permission = await Notification.requestPermission()
      if (permission !== "granted") throw new Error(this.t.permission)
      const registration = await navigator.serviceWorker.register("/sw.js")
      let subscription = await registration.pushManager.getSubscription()
      const expectedKey = base64UrlToUint8Array(state.publicKey)
      if (subscription && !sameBytes(subscription.options.applicationServerKey, expectedKey)) {
        await subscription.unsubscribe()
        subscription = null
      }
      if (!subscription) subscription = await registration.pushManager.subscribe({userVisibleOnly: true, applicationServerKey: expectedKey})
      const response = await postJson("/api/push/subscribe", subscription.toJSON())
      if (!response.ok) throw new Error(this.t.enableFailed)
      state.subscribed = true
      state.message = this.t.enabled
    } catch (error) {
      state.message = error instanceof Error && error.message ? error.message : this.t.enableFailed
    } finally {
      state.busy = false
      this.render()
    }
  },

  async disable() {
    const state = this.state
    state.busy = true
    state.message = ""
    this.render()
    try {
      const registration = await navigator.serviceWorker.getRegistration("/sw.js")
      const subscription = registration ? await registration.pushManager.getSubscription() : null
      await postJson("/api/push/unsubscribe", {endpoint: subscription ? subscription.endpoint : null})
      if (subscription) await subscription.unsubscribe()
      state.subscribed = false
      state.message = this.t.disabled
    } catch (_error) {
      state.message = this.t.disableFailed
    } finally {
      state.busy = false
      this.render()
    }
  },

  render() {
    const {t, state} = this
    let content
    if (state.secure === false) {
      content = el("div", {class: "notice warn"}, [el("strong", {text: t.secureTitle}), el("p", {text: t.secureText})])
    } else if (state.supported === false) {
      content = el("div", {class: "notice warn", text: t.unsupported})
    } else if (!state.configured) {
      content = el("div", {class: "notice", text: t.notConfigured})
    } else {
      const toggle = el("button", {
        type: "button",
        class: state.subscribed ? "button secondary" : "button",
        disabled: state.busy,
        text: state.busy ? t.wait : state.subscribed ? t.disable : t.enable,
      })
      toggle.addEventListener("click", () => (state.subscribed ? this.disable() : this.enable()))
      let test = null
      if (state.subscribed) {
        test = el("button", {type: "button", class: "button secondary", text: t.test})
        test.addEventListener("click", () => this.pushEvent("test_push", {}))
      }
      content = el("div", {class: "stack"}, [
        el("div", {class: "inline"}, [
          el("span", {class: `badge dot ${state.subscribed ? "success" : "neutral"}`, text: state.subscribed ? t.on : t.off}),
          el("small", {text: t.scope}),
        ]),
        el("div", {class: "inline"}, [toggle, test]),
        state.message ? el("small", {role: "status", "aria-live": "polite", text: state.message}) : null,
      ])
    }
    this.el.replaceChildren(content)
  },
}

const NotificationMatrix = {
  mounted() {
    this.update = () => {
      for (const button of this.el.querySelectorAll("[data-matrix-clear]")) {
        const channel = button.dataset.matrixClear
        const boxes = this.el.querySelectorAll(`input[data-matrix-channel="${channel}"]`)
        button.disabled = ![...boxes].some((box) => box.checked)
      }
    }
    this.el.addEventListener("click", (event) => {
      const button = event.target.closest("[data-matrix-clear]")
      if (!button) return
      const channel = button.dataset.matrixClear
      for (const box of this.el.querySelectorAll(`input[data-matrix-channel="${channel}"]`)) box.checked = false
      this.update()
    })
    this.el.addEventListener("change", this.update)
    this.update()
  },
}

export default {PushControls, NotificationMatrix}
