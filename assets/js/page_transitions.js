// Page transitions: a link with data-nav-transition="forward" (a settings list row opening its entry) lets the next
// page's content slide in from the right, "back" (the subpage's back link) from the left. The direction is set on
// <html> only once LiveView has put the new page in place, so the old content never moves; CSS does the motion
// (admin.css) and drops it for reduced motion. The browser's own back/forward stays without it – iOS animates
// swipe-back itself.
//
// Esc on such a subpage follows its back link – not while typing, with a menu, dropdown or message open, or with
// unsaved changes in a form.

const ATTR = "data-nav-transition"
const PENDING_MS = 5000
const CLEAR_MS = 600
const BACK_LINK = `a.pageBack[${ATTR}="back"]`

const isVisible = (el) => el.offsetParent !== null || el.getClientRects().length > 0

function defaultSelectValue(select) {
  const option = [...select.options].find((o) => o.defaultSelected) || select.options[0]
  return option ? option.value : ""
}

function hasUnsavedChanges(root) {
  return [...root.querySelectorAll("input, textarea, select")].some((el) => {
    if (el.disabled || el.type === "hidden" || el.type === "submit" || el.type === "button") return false
    if (el.type === "checkbox" || el.type === "radio") return el.checked !== el.defaultChecked
    if (el.tagName === "SELECT") {
      return el.multiple ? [...el.options].some((o) => o.selected !== o.defaultSelected) : el.value !== defaultSelectValue(el)
    }
    return el.value !== el.defaultValue
  })
}

function backOnEscape(event) {
  if (event.key !== "Escape" || event.defaultPrevented || event.metaKey || event.ctrlKey || event.altKey || event.shiftKey) return
  const active = document.activeElement
  if (active && active.closest("input, textarea, select, [contenteditable]:not([contenteditable=false])")) return
  if (document.querySelector("dialog[open], details[open].menu, details[open].userMenu, [aria-expanded=true]")) return
  if ([...document.querySelectorAll(".flashClose")].some(isVisible)) return
  const back = document.querySelector(BACK_LINK)
  if (!back || hasUnsavedChanges(back.closest(".admContent") || document.body)) return
  event.preventDefault()
  back.click()
}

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

  document.addEventListener("keydown", backOnEscape)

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
