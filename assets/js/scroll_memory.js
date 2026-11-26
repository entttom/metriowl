// Scroll memory: coming back to a page lands at the height it was left at instead of the top – for "back" links
// ("Back to list", every `.pageBack` link, `[data-scroll-back]`) and for any link to the page visited just before.
// Positions are kept per URL in this browser tab (sessionStorage, an hour). The browser's own back/forward is
// LiveView's scroll restore and stays untouched; links with a #hash keep their explicit target.
//
// The restore waits for the final URL: a bare /reviews, for example, first opens and then patches itself to the
// remembered list view, and it retries until the page is tall enough (lists that render a moment later).

const KEY = "mo:scrollMemory"
const MAX_ENTRIES = 40
const TTL_MS = 60 * 60 * 1000
const PENDING_MS = 5000
const BACK_LINKS = "a.pageBack, a[data-scroll-back]"

function normalize(href) {
  let url
  try {
    url = new URL(href, window.location.href)
  } catch (_e) {
    return null
  }
  if (url.origin !== window.location.origin) return null
  const params = [...url.searchParams.entries()].sort((a, b) => (a[0] + "=" + a[1]).localeCompare(b[0] + "=" + b[1]))
  const query = new URLSearchParams(params).toString()
  return url.pathname + (query ? "?" + query : "")
}

const pathOf = (url) => url.split("?")[0]
const hasQuery = (url) => url.includes("?")

function load() {
  try {
    const state = JSON.parse(window.sessionStorage.getItem(KEY) || "null")
    if (state && typeof state === "object" && state.positions) return state
  } catch (_e) {
    // storage unavailable (private mode): no memory, pages simply open at the top
  }
  return {positions: {}, trail: [], current: null, pending: null}
}

export function installScrollMemory() {
  const state = load()
  const now = () => Date.now()
  let saveTimer = null
  let restoreRun = 0

  const persist = () => {
    clearTimeout(saveTimer)
    saveTimer = setTimeout(() => {
      const entries = Object.entries(state.positions)
        .filter(([, value]) => now() - value.at < TTL_MS)
        .sort((a, b) => b[1].at - a[1].at)
        .slice(0, MAX_ENTRIES)
      state.positions = Object.fromEntries(entries)
      state.trail = state.trail.slice(-10)
      try {
        window.sessionStorage.setItem(KEY, JSON.stringify(state))
      } catch (_e) {
        // see load()
      }
    }, 150)
  }

  const remember = () => {
    if (!state.current) return
    state.positions[state.current] = {y: Math.round(window.scrollY), at: now()}
    persist()
  }

  // A new location: a page change extends the trail (the page before is what "back" links lead to); a patch of the
  // same page (filters, paging) only replaces the current URL.
  const arrive = (kind) => {
    const url = normalize(window.location.href)
    if (!url || url === state.current) return
    if (state.current && kind !== "patch" && pathOf(state.current) !== pathOf(url)) state.trail.push(state.current)
    state.current = url
    persist()
  }

  const restore = (y) => {
    const run = ++restoreRun
    let tries = 0
    const attempt = () => {
      if (run !== restoreRun) return
      const max = document.documentElement.scrollHeight - window.innerHeight
      if (max >= y - 2 || tries >= 30) {
        window.scrollTo(0, Math.max(0, Math.min(y, max)))
        return
      }
      tries += 1
      setTimeout(attempt, 100)
    }
    requestAnimationFrame(() => setTimeout(attempt, 0))
  }

  const settle = () => {
    const pending = state.pending
    if (!pending) return
    if (now() - pending.at > PENDING_MS) {
      state.pending = null
      persist()
      return
    }
    const url = state.current
    const matches = url === pending.target || (!hasQuery(pending.target) && pathOf(url) === pending.target)
    if (!matches) return
    let saved = state.positions[url]
    // Same page under another URL (a list whose remembered view equals its defaults): the position of the page
    // left from counts – after a short wait, so that a patch to the remembered view comes first.
    if (!saved && pending.source && pathOf(pending.source) === pathOf(url)) {
      if (!pending.fallbackAt) {
        pending.fallbackAt = now() + 400
        setTimeout(settle, 450)
        return
      }
      if (now() < pending.fallbackAt) return
      saved = state.positions[pending.source]
    }
    if (!saved) return
    state.pending = null
    persist()
    if (saved.y > 0) restore(saved.y)
  }

  // The user scrolling, typing or tapping ends a restore that is still waiting for content.
  const cancelRestore = () => {
    restoreRun += 1
  }
  for (const type of ["wheel", "touchstart", "keydown"]) window.addEventListener(type, cancelRestore, {passive: true})

  let ticking = false
  window.addEventListener(
    "scroll",
    () => {
      if (ticking) return
      ticking = true
      requestAnimationFrame(() => {
        ticking = false
        remember()
      })
    },
    {passive: true}
  )

  document.addEventListener(
    "click",
    (event) => {
      if (event.defaultPrevented || event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return
      const link = event.target.closest && event.target.closest("a[href]")
      if (!link || link.target === "_blank" || link.hasAttribute("download") || link.hash) return
      const target = normalize(link.href)
      if (!target) return
      const before = state.trail[state.trail.length - 1]
      const toPrevious = before && (target === before || (!hasQuery(target) && pathOf(before) === target))
      if (!link.matches(BACK_LINKS) && !toPrevious) return
      remember()
      // The page of the same path visited last (e.g. the list a review was opened from).
      const source = [...state.trail].reverse().find((url) => pathOf(url) === pathOf(target))
      state.pending = {target, source, at: now()}
      persist()
    },
    true
  )

  window.addEventListener("phx:page-loading-start", (event) => {
    if (event.detail && event.detail.kind !== "patch") remember()
  })
  window.addEventListener("phx:page-loading-stop", (event) => {
    arrive(event.detail && event.detail.kind)
    settle()
  })
  window.addEventListener("pagehide", () => {
    remember()
    clearTimeout(saveTimer)
    try {
      window.sessionStorage.setItem(KEY, JSON.stringify(state))
    } catch (_e) {
      // see load()
    }
  })

  arrive("initial")
  settle()
}
