// Hooks of the sales and aso areas (owner: ui agent). Default export: an object of LiveView hooks.
//
// SalesChart – hover/focus tooltip and crosshair of the server-rendered SVG/HTML charts (no inline script, CSP-safe).
//   The chart markup carries the data as JSON in `data-chart`; the tooltip is filled with textContent only.
// AsoCounter – live character/byte counter of a listing field (the server renders the same numbers; this only
//   keeps them current while typing).
// AdminKeyFile – reads a chosen .p8 file in the browser into the form's private_key field (the file input has no name,
//   so the file itself is never sent or stored) and takes the Key ID from a file name like AuthKey_ABCDE12345.p8.

const SalesChart = {
  mounted() {
    this.plot = this.el.querySelector("[data-sx-plot]")
    this.tip = this.el.querySelector("[data-sx-tip]")
    this.cross = this.el.querySelector("[data-sx-cross]")
    this.index = null
    this.read()
    if (!this.plot || !this.tip) return

    this.onMove = (event) => {
      const rect = this.plot.getBoundingClientRect()
      if (rect.width <= 0) return
      const rel = Math.min(1, Math.max(0, (event.clientX - rect.left) / rect.width))
      this.show(this.indexAt(rel))
    }
    this.onLeave = () => this.hide()
    this.onKey = (event) => {
      const n = this.count()
      if (n === 0) return
      if (event.key === "ArrowRight" || event.key === "ArrowLeft") {
        event.preventDefault()
        const step = event.key === "ArrowRight" ? 1 : -1
        const next = this.index === null ? (step > 0 ? 0 : n - 1) : Math.min(n - 1, Math.max(0, this.index + step))
        this.show(next)
      } else if (event.key === "Escape") {
        this.hide()
      }
    }
    this.onFocus = () => { if (this.index === null && this.count() > 0) this.show(this.count() - 1) }

    this.plot.addEventListener("pointermove", this.onMove)
    this.plot.addEventListener("pointerdown", this.onMove)
    this.plot.addEventListener("pointerleave", this.onLeave)
    this.plot.addEventListener("keydown", this.onKey)
    this.plot.addEventListener("focus", this.onFocus)
    this.plot.addEventListener("blur", this.onLeave)
  },

  updated() {
    this.read()
    this.hide()
  },

  destroyed() {
    if (!this.plot) return
    this.plot.removeEventListener("pointermove", this.onMove)
    this.plot.removeEventListener("pointerdown", this.onMove)
    this.plot.removeEventListener("pointerleave", this.onLeave)
    this.plot.removeEventListener("keydown", this.onKey)
    this.plot.removeEventListener("focus", this.onFocus)
    this.plot.removeEventListener("blur", this.onLeave)
  },

  read() {
    try {
      this.data = JSON.parse(this.el.dataset.chart || "{}")
    } catch (_) {
      this.data = {}
    }
  },

  count() {
    return Array.isArray(this.data.labels) ? this.data.labels.length : 0
  },

  indexAt(rel) {
    const n = this.count()
    if (n <= 1) return 0
    if (this.data.kind === "bars") return Math.min(n - 1, Math.floor(rel * n))
    return Math.round(rel * (n - 1))
  },

  xPercent(i) {
    const n = this.count()
    if (n <= 1) return 50
    return this.data.kind === "bars" ? ((i + 0.5) / n) * 100 : (i / (n - 1)) * 100
  },

  show(i) {
    const n = this.count()
    if (n === 0 || i === null || i < 0 || i >= n) return this.hide()
    this.index = i
    const x = this.xPercent(i)

    if (this.cross) {
      this.cross.style.left = `${x}%`
      this.cross.hidden = false
    }

    const tip = this.tip
    tip.replaceChildren()
    const head = document.createElement("div")
    head.className = "sxTipHead"
    head.textContent = this.data.labels[i]
    tip.appendChild(head)

    for (const series of this.data.series || []) {
      tip.appendChild(this.row(series.color, false, series.values ? series.values[i] : null, series.label))
      if (series.previous) {
        tip.appendChild(this.row(series.color, true, series.previous[i], series.previousLabel || series.label))
      }
    }
    const marks = this.data.markers && this.data.markers[String(i)]
    if (marks) for (const text of marks) {
      const row = document.createElement("div")
      row.className = "sxTipMarker"
      row.textContent = text
      tip.appendChild(row)
    }

    tip.hidden = false
    tip.style.left = `${x}%`
    tip.classList.toggle("sxTipLeft", x > 60)
  },

  row(color, dashed, value, label) {
    const row = document.createElement("div")
    row.className = "sxTipRow"
    const key = document.createElement("i")
    key.className = dashed ? "sxTipKey sxTipKeyDashed" : "sxTipKey"
    key.style.setProperty("--sx-c", color)
    key.setAttribute("aria-hidden", "true")
    const val = document.createElement("strong")
    val.textContent = value === null || value === undefined ? "—" : value
    const text = document.createElement("span")
    text.textContent = label
    row.append(key, val, text)
    return row
  },

  hide() {
    this.index = null
    if (this.tip) this.tip.hidden = true
    if (this.cross) this.cross.hidden = true
  }
}

const AsoCounter = {
  mounted() {
    this.field = this.el.querySelector("textarea, input[type=text]")
    this.out = this.el.querySelector("[data-aso-count]")
    this.limit = parseInt(this.el.dataset.limit || "0", 10)
    this.unit = this.el.dataset.unit || "chars"
    if (!this.field || !this.out) return
    this.segmenter = typeof Intl !== "undefined" && Intl.Segmenter ? new Intl.Segmenter(undefined, {granularity: "grapheme"}) : null
    this.onInput = () => this.update()
    this.field.addEventListener("input", this.onInput)
  },

  updated() { this.update() },

  destroyed() { if (this.field) this.field.removeEventListener("input", this.onInput) },

  size(text) {
    if (this.unit === "bytes") return new TextEncoder().encode(text).length
    if (this.segmenter) { let n = 0; for (const _ of this.segmenter.segment(text)) n += 1; return n }
    return Array.from(text).length
  },

  update() {
    if (!this.field || !this.out) return
    const n = this.size(this.field.value)
    this.out.textContent = String(n)
    const over = this.limit > 0 && n > this.limit
    this.el.classList.toggle("aoOver", over)
    const status = this.el.querySelector("[data-aso-status]")
    if (status) status.hidden = !over
  }
}

const AdminKeyFile = {
  mounted() {
    const de = this.el.dataset.locale !== "en"
    this.el.addEventListener("change", async () => {
      const file = this.el.files?.[0]
      const form = this.el.form
      if (!file || !form) return
      const fail = (message) => {
        this.el.value = ""
        this.el.setCustomValidity(message)
        this.el.reportValidity()
        form.addEventListener("pointerdown", () => this.el.setCustomValidity(""), {once: true, capture: true})
      }
      this.el.setCustomValidity("")
      if (file.size > 64 * 1024) return fail(de ? "Die Datei ist zu groß für einen .p8-Schlüssel." : "The file is too large for a .p8 key.")
      if (file.name && !file.name.toLowerCase().endsWith(".p8")) return fail(de ? "Bitte eine Apple-.p8-Schlüsseldatei auswählen." : "Please select an Apple .p8 key file.")
      const text = (await file.text()).trim()
      if (!text.includes("PRIVATE KEY")) return fail(de ? "Die Datei enthält keinen privaten Schlüssel." : "The file does not contain a private key.")
      const key = form.querySelector('textarea[name="private_key"]')
      if (key) {
        key.value = text
        key.dispatchEvent(new Event("input", {bubbles: true}))
      }
      const match = /AuthKey_([A-Z0-9]{10})\.p8$/i.exec(file.name || "")
      const keyId = form.querySelector('input[name="key_id"]')
      if (match && keyId && !keyId.value) {
        keyId.value = match[1].toUpperCase()
        keyId.dispatchEvent(new Event("input", {bubbles: true}))
      }
    })
  },
}

export default {SalesChart, AsoCounter, AdminKeyFile}
