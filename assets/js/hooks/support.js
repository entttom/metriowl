// LiveView hooks of the support area. Each area owns exactly one file; app.js merges them.
//
// SupportThread     – keeps the newest message of a conversation in view
// SupportListMemory – remembers the inbox view (tab, filters, search) per browser tab; a bare /support reopens it

// Keeps the newest message of a conversation in view: scrolls the thread's last message into view when the page opens
// and whenever a message is added (`data-count` changes). Users who prefer reduced motion get no smooth scrolling.
const SupportThread = {
  mounted() {
    this.count = this.el.dataset.count
    this.scrollToEnd(false)
  },
  updated() {
    if (this.el.dataset.count !== this.count) {
      this.count = this.el.dataset.count
      this.scrollToEnd(true)
    }
  },
  scrollToEnd(animate) {
    const last = this.el.lastElementChild
    if (!last) return
    const reduce = window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches
    last.scrollIntoView({block: "nearest", behavior: animate && !reduce ? "smooth" : "auto"})
  },
}

const LIST_VIEW_KEY = "metriowl.support.listView"

// The inbox reports its current query in `data-query`. On a bare /support (`data-restorable="1"`) the remembered
// query is sent back to the server, which patches the URL to it; otherwise the current query is remembered.
const SupportListMemory = {
  mounted() {
    const saved = this.read()
    if (this.el.dataset.restorable === "1" && saved) {
      this.pushEvent("restore_view", {query: saved})
      return
    }
    this.save()
  },
  updated() {
    this.save()
  },
  read() {
    try {
      const saved = window.sessionStorage.getItem(LIST_VIEW_KEY)
      return typeof saved === "string" && saved !== "" ? saved : null
    } catch {
      return null
    }
  },
  save() {
    try {
      window.sessionStorage.setItem(LIST_VIEW_KEY, this.el.dataset.query || "")
    } catch {
      // storage unavailable (private mode): the inbox simply opens with its defaults
    }
  },
}

export default {SupportThread, SupportListMemory}
