// Shell hooks shared by every page (owned by the foundation).

function setCookie(name, value) {
  const secure = window.location.protocol === "https:" ? "; Secure" : ""
  document.cookie = `${name}=${encodeURIComponent(value)}; Path=/; Max-Age=31536000; SameSite=Lax${secure}`
}

// Language + appearance preferences (PreferencesControls.tsx): language reloads, theme applies at once.
const Preferences = {
  mounted() {
    this.el.addEventListener("click", (event) => {
      const button = event.target.closest("[data-pref]")
      if (!button) return
      const {pref, value} = button.dataset
      if (pref === "locale") {
        setCookie("reviewrelay_locale", value)
        window.location.reload()
      } else if (pref === "theme") {
        setCookie("reviewrelay_theme", value)
        document.documentElement.dataset.theme = value
        this.el.querySelectorAll("[data-pref=theme]").forEach((b) => b.setAttribute("aria-pressed", String(b === button)))
      }
    })
    this.el.addEventListener("change", (event) => {
      const select = event.target.closest("select[data-pref]")
      if (!select) return
      if (select.dataset.pref === "locale") { setCookie("reviewrelay_locale", select.value); window.location.reload() }
      if (select.dataset.pref === "theme") { setCookie("reviewrelay_theme", select.value); document.documentElement.dataset.theme = select.value }
    })
  }
}

// Success flashes dismiss themselves after 6 s; errors stay until closed (FlashMessage.tsx).
const Flash = {
  mounted() {
    if (this.el.dataset.kind === "info") this.timer = setTimeout(() => this.el.querySelector("[data-close]")?.click(), 6000)
    this.onKey = (e) => { if (e.key === "Escape") this.el.querySelector("[data-close]")?.click() }
    window.addEventListener("keydown", this.onKey)
  },
  destroyed() { clearTimeout(this.timer); window.removeEventListener("keydown", this.onKey) }
}

// Closes the account menu (<details>) on outside click and Escape.
const AccountMenu = {
  mounted() {
    this.onDown = (e) => { if (this.el.open && !this.el.contains(e.target)) this.el.open = false }
    this.onKey = (e) => { if (e.key === "Escape" && this.el.open) { this.el.open = false; this.el.querySelector("summary")?.focus() } }
    document.addEventListener("pointerdown", this.onDown)
    this.el.addEventListener("keydown", this.onKey)
  },
  destroyed() { document.removeEventListener("pointerdown", this.onDown) }
}

// Offline banner with a short "back online" confirmation (NetworkStatus.tsx).
const NetworkStatus = {
  mounted() {
    const update = (online, changed) => {
      this.el.hidden = online && !changed
      this.el.classList.toggle("online", online)
      this.el.querySelector("[data-offline]").hidden = online
      this.el.querySelector("[data-online]").hidden = !online
      if (online && changed) { clearTimeout(this.t); this.t = setTimeout(() => { this.el.hidden = true }, 4000) }
    }
    this.on = () => update(true, true)
    this.off = () => update(false, true)
    window.addEventListener("online", this.on)
    window.addEventListener("offline", this.off)
    update(navigator.onLine, false)
  },
  destroyed() { window.removeEventListener("online", this.on); window.removeEventListener("offline", this.off) }
}

// Subpage back bar (page_header with a back link): shown once the page's own back link has scrolled above the top.
const StickyBack = {
  mounted() {
    const target = this.el.nextElementSibling?.querySelector(".pageBack")
    if (!target || !("IntersectionObserver" in window)) return
    const top = parseFloat(window.getComputedStyle(this.el).top) || 0
    this.observer = new IntersectionObserver(([entry]) => {
      this.el.toggleAttribute("data-shown", !entry.isIntersecting && entry.boundingClientRect.top < top)
    }, {rootMargin: `-${Math.round(top)}px 0px 0px 0px`})
    this.observer.observe(target)
  },
  destroyed() { this.observer?.disconnect() }
}

export function registerServiceWorker() {
  if (!window.isSecureContext || !("serviceWorker" in navigator)) return
  window.addEventListener("load", () => navigator.serviceWorker.register("/sw.js").catch(() => {}))
}

export default {Preferences, Flash, AccountMenu, NetworkStatus, StickyBack}
