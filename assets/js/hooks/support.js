// LiveView hooks of the support area. Each area owns exactly one file; app.js merges them.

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

export default {SupportThread}
