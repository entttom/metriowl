// LiveView hooks of the settings area. Each area owns exactly one file; app.js merges them.

// navigator.clipboard only exists in secure contexts (HTTPS/localhost); self-hosted instances on plain HTTP fall back
// to a temporary off-screen textarea + execCommand("copy") (CopyButton.tsx).
function legacyCopy(text) {
  const area = document.createElement("textarea")
  area.value = text
  area.setAttribute("readonly", "")
  area.style.position = "fixed"
  area.style.opacity = "0"
  area.style.inset = "0 auto auto 0"
  const previous = document.activeElement
  document.body.appendChild(area)
  area.select()
  let ok = false
  try { ok = document.execCommand("copy") } catch (_e) { ok = false }
  area.remove()
  previous?.focus?.({preventScroll: true})
  return ok
}

const reducedMotion = () => window.matchMedia("(prefers-reduced-motion: reduce)").matches

// Copies data-text; the result is announced through the polite live region next to the button.
const CopyButton = {
  mounted() {
    this.status = document.getElementById(`${this.el.id}-status`)
    this.label = this.el.querySelector("[data-copy-label]")
    this.el.addEventListener("click", async () => {
      const text = this.el.dataset.text || ""
      let ok = false
      try { await navigator.clipboard.writeText(text); ok = true } catch (_e) { ok = legacyCopy(text) }
      this.setState(ok ? "copied" : "failed")
      clearTimeout(this.timer)
      this.timer = setTimeout(() => this.setState("idle"), 2400)
    })
  },
  setState(state) {
    const {label, copied, failed} = this.el.dataset
    this.el.dataset.state = state
    if (this.label) this.label.textContent = state === "copied" ? copied : label
    if (this.status) this.status.textContent = state === "copied" ? copied : state === "failed" ? failed : ""
  },
  destroyed() { clearTimeout(this.timer) }
}

// In-page link that also moves keyboard focus to a control inside the target (FocusTargetLink.tsx).
const FocusTargetLink = {
  mounted() {
    this.el.addEventListener("click", (event) => {
      const target = document.querySelector(this.el.dataset.focusSelector)
      if (!target) return
      event.preventDefault()
      target.scrollIntoView({behavior: reducedMotion() ? "auto" : "smooth", block: "center"})
      target.focus({preventScroll: true})
      window.history.replaceState(window.history.state, "", this.el.getAttribute("href"))
    })
  }
}

// ifNeeded: only scroll when the target is (partly) off-screen, and then smoothly – for focus changes on the same page.
function focusElement(selector, {ifNeeded = false} = {}) {
  let target = document.querySelector(selector)
  if (!target) return false
  // Inside a folded <details> (e.g. a step that just moved into "done and skipped"): its summary takes the focus.
  const folded = target.closest("details:not([open])")
  if (folded && folded.querySelector(":scope > summary") !== target) target = folded.querySelector(":scope > summary") || target
  if (!target.hasAttribute("tabindex") && !/^(A|BUTTON|INPUT|SELECT|TEXTAREA|SUMMARY)$/.test(target.tagName)) target.tabIndex = -1
  target.focus({preventScroll: true})
  if (!ifNeeded) {
    target.scrollIntoView({block: "start", behavior: "auto"})
    return true
  }
  const rect = target.getBoundingClientRect()
  if (rect.top < 72 || rect.bottom > window.innerHeight - 16) {
    const smooth = !window.matchMedia("(prefers-reduced-motion: reduce)").matches
    target.scrollIntoView({block: "center", behavior: smooth ? "smooth" : "auto"})
  }
  return true
}

// Step a link inside data-return-scope left from (sessionStorage, per tab): coming back – via the setup return bar,
// the browser's back button or the navigation – lands on that step again instead of the top of the page.
const RETURN_KEY = "rr:setupReturn"
const RETURN_TTL_MS = 60 * 60 * 1000

function takeReturnStep() {
  try {
    const saved = JSON.parse(window.sessionStorage.getItem(RETURN_KEY) || "null")
    window.sessionStorage.removeItem(RETURN_KEY)
    return saved && Date.now() - saved.at < RETURN_TTL_MS ? saved.id : null
  } catch (_e) {
    return null
  }
}

// After a round trip (e.g. /onboarding#next or a freshly created tenant), moves focus to the element that continues
// the flow (HashFocus.tsx). data-always focuses on mount regardless of the hash; "onb:focus" events ({target}) move
// focus within the page and scroll only when needed. data-return-scope enables the return to the step left from.
const HashFocus = {
  mounted() {
    const {hash, selector, always, returnScope} = this.el.dataset
    const returnStep = returnScope ? takeReturnStep() : null
    const step = returnStep && document.getElementById(returnStep)
    if (step) {
      // An open step gets focus again; a step finished meanwhile hands over to the next one.
      const target = step.dataset.status === "done" ? selector : `#${returnStep}-title`
      requestAnimationFrame(() => focusElement(target))
    } else if (always || (hash && window.location.hash === hash)) {
      requestAnimationFrame(() => focusElement(selector || `#${this.el.id}`))
    }
    if (hash && window.location.hash === hash) {
      window.history.replaceState(window.history.state, "", `${window.location.pathname}${window.location.search}`)
    }
    this.handleEvent("onb:focus", ({target}) => {
      if (target) requestAnimationFrame(() => focusElement(target, {ifNeeded: true}))
    })
    if (returnScope) {
      this.onLinkClick = (event) => {
        const link = event.target.closest && event.target.closest(`${returnScope} a[href^="/"]`)
        const scope = link && link.closest(returnScope)
        if (!scope || !scope.id) return
        try {
          window.sessionStorage.setItem(RETURN_KEY, JSON.stringify({id: scope.id, at: Date.now()}))
        } catch (_e) {
          // Storage unavailable (private mode): the return bar still leads to the next step.
        }
      }
      document.addEventListener("click", this.onLinkClick, true)
    }
  },
  destroyed() {
    if (this.onLinkClick) document.removeEventListener("click", this.onLinkClick, true)
  }
}

// /platform redirects to /settings; the browser keeps the #anchor. Old deep links are forwarded (LegacyPlatformHash.tsx).
const LEGACY_ANCHORS = {
  "google-play": "/settings/google-play",
  "ai-privacy": "/openai#ai-privacy",
  "ai-cost": "/openai#ai-cost",
  style: "/openai#style",
  "approval-rules": "/intelligence/automation#approval-rules",
  sso: "/settings/sso",
  api: "/settings/api#api",
  webhooks: "/settings/api#webhooks",
  support: "/settings/support",
  backup: "/settings/backups#restore-check",
  backups: "/settings/backups#external",
}

const LegacyPlatformHash = {
  mounted() {
    let key = ""
    try { key = decodeURIComponent(window.location.hash.slice(1)) } catch (_e) { key = "" }
    const target = LEGACY_ANCHORS[key]
    if (target) window.location.replace(target)
  }
}

// Encrypted backup download (BackupButton.tsx). The server asks for a step-up with 403 {stepUpRequired: true}; the
// confirmation fields are revealed and the download is retried with them.
const BackupButton = {
  mounted() {
    const form = this.el
    const button = form.querySelector("button[type=submit]")
    const errorBox = form.querySelector("[data-error-box]")
    const stepUp = form.querySelector("[data-step-up]")
    const csrf = document.querySelector("meta[name='csrf-token']")?.getAttribute("content")

    form.addEventListener("submit", async (event) => {
      event.preventDefault()
      button.disabled = true
      button.textContent = form.dataset.busy
      errorBox.hidden = true
      try {
        const body = new FormData(form)
        const response = await fetch(form.action, {method: "POST", body, cache: "no-store", headers: csrf ? {"x-csrf-token": csrf} : {}})
        if (!response.ok) {
          const payload = await response.json().catch(() => null)
          if (payload?.stepUpRequired) {
            stepUp.hidden = false
            stepUp.querySelectorAll("input").forEach((input) => { input.value = "" })
            throw new Error([payload.error, payload.detail].filter(Boolean).join(" "))
          }
          throw new Error(payload?.error || form.dataset.error)
        }
        stepUp.hidden = true
        stepUp.querySelectorAll("input").forEach((input) => { input.value = "" })
        const blob = await response.blob()
        const disposition = response.headers.get("content-disposition") || ""
        const filename = disposition.match(/filename="([^"]+)"/)?.[1] || "reviewrelay-backup.rvbk"
        const url = URL.createObjectURL(blob)
        const anchor = document.createElement("a")
        anchor.href = url
        anchor.download = filename
        document.body.appendChild(anchor)
        anchor.click()
        anchor.remove()
        URL.revokeObjectURL(url)
      } catch (cause) {
        errorBox.textContent = cause instanceof Error && cause.message ? cause.message : form.dataset.downloadError
        errorBox.hidden = false
      } finally {
        button.disabled = false
        button.textContent = button.dataset.label
      }
    })
  }
}

export default {CopyButton, FocusTargetLink, HashFocus, LegacyPlatformHash, BackupButton}
