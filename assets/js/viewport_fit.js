// Popovers stay inside the screen.
//
// Tooltips and menu panels are positioned absolutely next to their trigger (`left: 0` or `right: 0`). Near the edge of
// a narrow screen they reached past it, and on iOS the whole page could then be dragged sideways. When one opens it is
// moved back by the overlap with margins – `margin-left` moves a box anchored with `left`, `margin-right` one anchored
// with `right` (a transform would move it on screen, but browsers still count the untransformed box as page width):
//
// * the panels of an opened `<details>` (direct children other than the summary that are absolutely positioned),
// * a `role="tooltip"` element named by `aria-describedby` of the hovered or focused element.
const MARGIN = 8

export function fitIntoViewport(el) {
  if (!el) return
  el.style.marginLeft = ""
  el.style.marginRight = ""
  const rect = el.getBoundingClientRect()
  if (rect.width === 0) return
  const width = document.documentElement.clientWidth
  let dx = 0
  if (rect.right > width - MARGIN) dx = width - MARGIN - rect.right
  if (rect.left + dx < MARGIN) dx = MARGIN - rect.left
  if (dx === 0) return
  el.style.marginLeft = `${Math.round(dx)}px`
  el.style.marginRight = `${Math.round(-dx)}px`
}

function fitDetails(event) {
  const details = event.target
  if (!(details instanceof HTMLDetailsElement) || !details.open) return
  for (const child of details.children) {
    if (child.tagName === "SUMMARY") continue
    if (getComputedStyle(child).position === "absolute") fitIntoViewport(child)
  }
}

function fitTooltip(event) {
  const owner = event.target instanceof Element && event.target.closest("[aria-describedby]")
  if (!owner) return
  for (const id of owner.getAttribute("aria-describedby").split(/\s+/)) {
    const tip = id && document.getElementById(id)
    if (tip && tip.getAttribute("role") === "tooltip") window.requestAnimationFrame(() => fitIntoViewport(tip))
  }
}

export function installViewportFit() {
  // `toggle` does not bubble: listen in the capture phase.
  document.addEventListener("toggle", fitDetails, true)
  document.addEventListener("pointerover", fitTooltip)
  document.addEventListener("focusin", fitTooltip)
}
