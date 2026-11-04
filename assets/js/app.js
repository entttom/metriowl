// ReviewRelay / ReviewRelay – LiveView client.
import "phoenix_html"
import {Socket} from "phoenix"
import {LiveSocket} from "phoenix_live_view"
import {hooks as colocatedHooks} from "phoenix-colocated/reviewrelay"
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
import {installScrollMemory} from "./scroll_memory"
import {installPageTransitions} from "./page_transitions"

const csrfToken = document.querySelector("meta[name='csrf-token']").getAttribute("content")
const liveSocket = new LiveSocket("/live", Socket, {
  longPollFallbackMs: 2500,
  params: {_csrf_token: csrfToken},
  hooks: {...colocatedHooks, ...core, ...auth, ...reviews, ...notifications, ...ai, ...intelligence, ...insights, ...sales, ...settings, ...publicHooks, ...demo},
})

topbar.config({barColors: {0: "#4361ee"}, shadowColor: "rgba(0, 0, 0, .3)"})
window.addEventListener("phx:page-loading-start", _info => topbar.show(300))
window.addEventListener("phx:page-loading-stop", _info => topbar.hide())

installScrollMemory()
installPageTransitions()
liveSocket.connect()
window.liveSocket = liveSocket
registerServiceWorker()
