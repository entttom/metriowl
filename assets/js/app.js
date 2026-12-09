// MetriOwl / MetriOwl – LiveView client.
import "phoenix_html"
import {Socket} from "phoenix"
import {LiveSocket} from "phoenix_live_view"
import {hooks as colocatedHooks} from "phoenix-colocated/metriowl"
import topbar from "../vendor/topbar"
import core, {registerServiceWorker} from "./hooks/core"
import auth from "./hooks/auth"
import reviews from "./hooks/reviews"
import notifications from "./hooks/notifications"
import ai from "./hooks/ai"
import intelligence from "./hooks/intelligence"
import insights from "./hooks/insights"
import sales from "./hooks/sales"
import settings from "./hooks/settings"
import publicHooks from "./hooks/public"
import demo from "./hooks/demo"
import support from "./hooks/support"
import {installScrollMemory} from "./scroll_memory"
import {installPageTransitions} from "./page_transitions"
import {installFormReset} from "./form_reset"
import {installViewportFit} from "./viewport_fit"

const csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content")
const liveSocket = new LiveSocket("/live", Socket, {
  longPollFallbackMs: 2500,
  params: {_csrf_token: csrfToken},
  hooks: {...colocatedHooks, ...core, ...auth, ...reviews, ...notifications, ...ai, ...intelligence, ...insights, ...sales, ...settings, ...publicHooks, ...demo, ...support},
})

topbar.config({barColors: {0: "#4361ee"}, shadowColor: "rgba(0, 0, 0, .3)"})
window.addEventListener("phx:page-loading-start", _info => topbar.show(300))
window.addEventListener("phx:page-loading-stop", _info => topbar.hide())

// A sign-in page starts a new session in this tab: views remembered for the previous user (review list filters,
// scroll positions, setup step) must not be restored for the next one.
if (/^\/(login|server\/login|demo)(\/|$)/.test(window.location.pathname)) {
  try {
    Object.keys(window.sessionStorage).filter((key) => key.startsWith("metriowl.") || key.startsWith("mo:")).forEach((key) => window.sessionStorage.removeItem(key))
  } catch {
    // storage unavailable: nothing was remembered
  }
}

installScrollMemory()
installPageTransitions()
installFormReset()
installViewportFit()
liveSocket.connect()
window.liveSocket = liveSocket
registerServiceWorker()
