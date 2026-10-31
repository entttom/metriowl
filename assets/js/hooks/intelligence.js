// LiveView hooks of the intelligence area. Each area owns exactly one file; app.js merges them.

// Old links to /intelligence/automation#features or #feature-<id> now point to the feature-request tab on /feedback
// (LegacyHashRedirect.tsx of the automation page).
const LegacyHashRedirect = {
  mounted() {
    if (this.el.dataset.map) return this.mountMap(JSON.parse(this.el.dataset.map))
    const hash = window.location.hash
    if (hash === "#features") window.location.replace("/feedback?tab=features")
    else if (hash.startsWith("#feature-")) window.location.replace(`/feedback?tab=features&state=all&all=1${hash}`)
  },
  // Section anchors of merged pages (components/insights/LegacyHashRedirect.tsx): unknown anchors of the current
  // page are sent to the tab or page that now holds them.
  mountMap(map) {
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
  destroyed() {
    if (this.sync) window.removeEventListener("hashchange", this.sync)
  }
}

export default {LegacyHashRedirect}
