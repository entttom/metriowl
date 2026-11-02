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

// Repository combobox (`repo_picker/1`): typing filters the GitHub App's repositories (substring, case-insensitive,
// the match highlighted), ↑/↓ move, Enter picks, Escape closes; free input stays possible. Events are delegated
// to the hook element so LiveView patches of the input or the options do not lose them.
function renderOptionLabel(option, query) {
  const full = option.dataset.value
  const slash = full.indexOf("/") + 1
  const at = query ? full.toLowerCase().indexOf(query) : -1
  const name = option.querySelector(".repoPickerName")
  if (!name) return
  const part = (text, start, className) => {
    const span = document.createElement("span")
    span.className = className
    const from = Math.max(at - start, 0)
    const to = Math.min(at + query.length - start, text.length)
    if (at < 0 || to <= 0 || from >= text.length) {
      span.textContent = text
    } else {
      const mark = document.createElement("mark")
      mark.textContent = text.slice(from, to)
      span.append(text.slice(0, from), mark, text.slice(to))
    }
    return span
  }
  name.replaceChildren(part(full.slice(0, slash), 0, "repoPickerOwner"), part(full.slice(slash), slash, "repoPickerRepo"))
}

const RepoPicker = {
  mounted() {
    this.active = null
    this.el.addEventListener("input", (event) => {
      if (event.target.matches("[role=combobox]") && !this.choosing) this.open()
    })
    this.el.addEventListener("focusin", (event) => {
      if (event.target.matches("[role=combobox]")) this.open()
    })
    this.el.addEventListener("keydown", (event) => {
      if (event.target.matches("[role=combobox]")) this.onKey(event)
    })
    this.el.addEventListener("pointerdown", (event) => {
      const option = event.target.closest("[role=option]")
      if (!option) return
      event.preventDefault()
      this.choose(option)
    })
    this.onOutside = (event) => {
      if (!this.el.contains(event.target)) this.close()
    }
    document.addEventListener("pointerdown", this.onOutside, true)
    this.el.addEventListener("focusout", (event) => {
      if (!this.el.contains(event.relatedTarget)) this.close()
    })
  },
  updated() {
    // A patch re-renders the list closed; keep the attributes consistent with that.
    if (this.list() && this.list().hidden) this.close()
  },
  destroyed() {
    document.removeEventListener("pointerdown", this.onOutside, true)
  },
  input() { return this.el.querySelector("[role=combobox]") },
  list() { return this.el.querySelector("[role=listbox]") },
  options() { return [...this.el.querySelectorAll("[role=option]")] },
  visible() { return this.options().filter((option) => !option.hidden) },
  open() {
    const input = this.input()
    const list = this.list()
    const options = this.options()
    if (!input || !list || options.length === 0) return
    const query = input.value.trim().toLowerCase()
    let shown = 0
    for (const option of options) {
      const match = !query || option.dataset.value.toLowerCase().includes(query)
      option.hidden = !match
      if (match) {
        shown += 1
        renderOptionLabel(option, query)
      }
    }
    const empty = list.querySelector("[data-repo-empty]")
    if (empty) empty.hidden = shown > 0
    list.hidden = false
    input.setAttribute("aria-expanded", "true")
    if (!this.active || this.active.hidden) this.setActive(null)
  },
  close() {
    const input = this.input()
    const list = this.list()
    if (list) list.hidden = true
    if (input) input.setAttribute("aria-expanded", "false")
    this.setActive(null)
  },
  isOpen() {
    const list = this.list()
    return Boolean(list && !list.hidden)
  },
  setActive(option) {
    for (const item of this.options()) {
      const on = item === option
      item.setAttribute("aria-selected", on ? "true" : "false")
      item.classList.toggle("isActive", on)
    }
    this.active = option
    const input = this.input()
    if (!input) return
    if (option) {
      input.setAttribute("aria-activedescendant", option.id)
      option.scrollIntoView({block: "nearest"})
    } else {
      input.removeAttribute("aria-activedescendant")
    }
  },
  move(step) {
    if (!this.isOpen()) this.open()
    const visible = this.visible()
    if (visible.length === 0) return
    const index = visible.indexOf(this.active)
    const next = index < 0 ? (step > 0 ? 0 : visible.length - 1) : (index + step + visible.length) % visible.length
    this.setActive(visible[next])
  },
  choose(option) {
    const input = this.input()
    if (!input) return
    input.value = option.dataset.value
    this.choosing = true
    input.dispatchEvent(new Event("input", {bubbles: true}))
    input.dispatchEvent(new Event("change", {bubbles: true}))
    this.choosing = false
    this.close()
    input.focus()
  },
  onKey(event) {
    switch (event.key) {
      case "ArrowDown":
        event.preventDefault()
        this.move(1)
        break
      case "ArrowUp":
        event.preventDefault()
        this.move(-1)
        break
      case "Enter":
        if (this.isOpen() && this.active) {
          event.preventDefault()
          this.choose(this.active)
        }
        break
      case "Escape":
        if (this.isOpen()) {
          event.preventDefault()
          this.close()
        }
        break
      case "Tab":
        this.close()
        break
      default:
    }
  }
}

export default {CopyButton, FocusTargetLink, HashFocus, LegacyPlatformHash, BackupButton, RepoPicker}
