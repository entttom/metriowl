// LiveView hooks of the insights area. Each area owns exactly one file; app.js merges them.

// Keeps old section anchors working after pages were split into `?tab=` views (LegacyHashRedirect.tsx): when the URL
// hash names a section that is not rendered in the current tab, the URL is replaced with the mapped target (hash kept
// unless the target has its own). The map comes from `data-map` (JSON).
const InsightsLegacyHashRedirect = {
  mounted() {
    let map = {}
    try { map = JSON.parse(this.el.dataset.map || "{}") } catch (_) { map = {} }
    this.sync = () => {
      const hash = decodeURIComponent(window.location.hash.slice(1))
      if (!hash || document.getElementById(hash)) return
      const target = map[hash]
      if (!target) return
      window.location.replace(target.includes("#") ? target : `${target}#${encodeURIComponent(hash)}`)
    }
    this.sync()
    window.addEventListener("hashchange", this.sync)
  },
  destroyed() { window.removeEventListener("hashchange", this.sync) }
}

export default {InsightsLegacyHashRedirect}
