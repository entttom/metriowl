// Page transitions: a link with data-nav-transition="forward" (a settings list row opening its entry) lets the next
// page's content slide in from the right, "back" (the subpage's back link) from the left. The direction is set on
// <html> only once LiveView has put the new page in place, so the old content never moves; CSS does the motion
// (admin.css) and drops it for reduced motion. The browser's own back/forward stays without it – iOS animates
// swipe-back itself.

const ATTR = "data-nav-transition"
const PENDING_MS = 5000
const CLEAR_MS = 600

export function installPageTransitions() {
  const root = document.documentElement
  let pending = null
  let clearTimer = null

  document.addEventListener(
    "click",
    (event) => {
      if (event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return
      const link = event.target.closest && event.target.closest(`a[${ATTR}]`)
      if (!link || link.target === "_blank") return
      pending = {direction: link.getAttribute(ATTR), at: Date.now()}
    },
    true
  )

  window.addEventListener("popstate", () => {
    pending = null
  })

  window.addEventListener("phx:page-loading-stop", () => {
    const next = pending
    pending = null
    if (!next || Date.now() - next.at > PENDING_MS) return
    clearTimeout(clearTimer)
    root.removeAttribute(ATTR)
    void root.offsetWidth // restart the animation when two transitions follow each other quickly
    root.setAttribute(ATTR, next.direction)
    clearTimer = setTimeout(() => root.removeAttribute(ATTR), CLEAR_MS)
  })
}
