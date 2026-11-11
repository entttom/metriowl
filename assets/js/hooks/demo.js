// LiveView hooks of the public demo (ReviewRelay.DemoMode). app.js merges them like the area hook files.

// Start form: passes the page that linked to the demo (host only is stored, see ReviewRelay.DemoMode.Stats).
//
//   <form id="demo-start" phx-hook="DemoStart"><input type="hidden" name="ref" data-demo-ref></form>
const DemoStart = {
  mounted() {
    const input = this.el.querySelector("[data-demo-ref]")
    if (input && document.referrer) input.value = document.referrer.slice(0, 500)
  }
}

// Demo banner: reports every 30 s that the tab is open and visible, so the statistics count the time a visitor
// actually looked at the demo (the server counts at most 90 s per beat).
const DemoHeartbeat = {
  mounted() {
    // While the socket is down (server restart, offline) a beat is simply skipped instead of raising in the console.
    this.beat = () => {
      if (document.visibilityState !== "visible" || !this.liveSocket?.isConnected()) return
      Promise.resolve(this.pushEvent("demo:heartbeat", {})).catch(() => {})
    }
    this.onVisible = () => { if (document.visibilityState === "visible") this.beat() }
    this.timer = window.setInterval(this.beat, 30000)
    document.addEventListener("visibilitychange", this.onVisible)
  },
  destroyed() {
    window.clearInterval(this.timer)
    document.removeEventListener("visibilitychange", this.onVisible)
  }
}

export default {DemoStart, DemoHeartbeat}
