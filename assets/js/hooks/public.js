// LiveView hooks of the public area. Each area owns exactly one file; app.js merges them.

// Polling fallback of src/components/LiveActions.tsx: checks GET /api/live every 10 s while the tab is visible and
// online. When the revision changes, the LiveView receives "live_revision_changed" (handle_event/3) and can reload
// its data. LiveViews that subscribe to ReviewRelay.Public.LiveRevision (PubSub) do not need this hook.
//
//   <div id="live-revision" phx-hook="LiveRevision" hidden></div>
const LiveRevision = {
  mounted() {
    this.revision = null
    this.check = async () => {
      if (!navigator.onLine || document.visibilityState !== "visible") return
      try {
        const response = await fetch("/api/live", {cache: "no-store", credentials: "same-origin", headers: {Accept: "application/json"}})
        if (!response.ok) return
        const payload = await response.json()
        if (!payload.revision) return
        if (this.revision === null) { this.revision = payload.revision; return }
        if (payload.revision !== this.revision) {
          this.revision = payload.revision
          this.pushEvent("live_revision_changed", {})
        }
      } catch (_error) {
        // Best effort only; normal navigation remains the fallback.
      }
    }
    // A page that rendered its own mutation result accepts the next revision as the new baseline.
    this.rebase = () => { this.revision = null }
    this.onVisible = () => { if (document.visibilityState === "visible") this.check() }
    this.timer = window.setInterval(this.check, 10000)
    window.addEventListener("reviewrelay:rebase-live", this.rebase)
    window.addEventListener("online", this.check)
    document.addEventListener("visibilitychange", this.onVisible)
    this.check()
  },
  destroyed() {
    window.clearInterval(this.timer)
    window.removeEventListener("reviewrelay:rebase-live", this.rebase)
    window.removeEventListener("online", this.check)
    document.removeEventListener("visibilitychange", this.onVisible)
  }
}

export default {LiveRevision}
