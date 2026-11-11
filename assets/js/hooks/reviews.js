// LiveView hooks of the reviews area. Each area owns exactly one file; app.js merges them.
//
// RowLink          – whole work-queue row opens the review (ReviewClickableRow.tsx); cmd/ctrl/shift/middle click → new tab
// BulkPageToggle   – "select all on this page" checkbox of the work queue (ReviewBulkSelection.tsx)
// BulkBar          – live selection count / clear button of the bulk bar
// ComposerText     – response composer textarea: counter, "composer:load" (draft → editor), clear after save
// OfflineComposer  – offline queue for manual drafts and notes (IndexedDB "reviewrelay-offline", POST /api/offline/sync)
// MentionTextarea  – @mention suggestions in internal notes (MentionTextarea.tsx)
// InboxZeroKeys    – single-key shortcuts of the focus mode (InboxZeroKeys.tsx)
// ReviewListMemory – remembers the work-queue view (scope, app, filters, page) per tab; a bare /reviews reopens it
// ReviewListBack   – "back to the list" in the review workspace opens the remembered view and names it

const DB_NAME = "reviewrelay-offline"
const DB_VERSION = 1
const STORE = "operations"

function isInteractive(target) {
  return target instanceof Element && Boolean(target.closest("a,button,input,select,textarea,label,form,details,summary"))
}

function hasSelectedText() {
  return Boolean(window.getSelection()?.toString().trim())
}

let menuCloserUsers = 0
function closeOpenRowMenus(event) {
  const target = event.target instanceof Node ? event.target : null
  if (event instanceof KeyboardEvent && event.key !== "Escape") return
  document.querySelectorAll("details.rqMenu[open]").forEach((menu) => {
    if (event instanceof KeyboardEvent || !target || !menu.contains(target)) {
      menu.open = false
      if (event instanceof KeyboardEvent && menu.contains(document.activeElement)) menu.querySelector("summary")?.focus()
    }
  })
}

const RowLink = {
  mounted() {
    if (menuCloserUsers++ === 0) {
      document.addEventListener("click", closeOpenRowMenus)
      document.addEventListener("keydown", closeOpenRowMenus)
    }
    this.onClick = (event) => {
      if (event.defaultPrevented || event.button !== 0 || isInteractive(event.target) || hasSelectedText() || event.altKey) return
      const href = this.el.dataset.href
      if (event.metaKey || event.ctrlKey || event.shiftKey) {
        window.open(href, "_blank", "noopener,noreferrer")
        return
      }
      this.liveSocket.js().navigate(href)
    }
    this.onAux = (event) => {
      if (event.button !== 1 || isInteractive(event.target) || hasSelectedText()) return
      event.preventDefault()
      window.open(this.el.dataset.href, "_blank", "noopener,noreferrer")
    }
    this.el.addEventListener("click", this.onClick)
    this.el.addEventListener("auxclick", this.onAux)
  },
  destroyed() {
    if (--menuCloserUsers === 0) {
      document.removeEventListener("click", closeOpenRowMenus)
      document.removeEventListener("keydown", closeOpenRowMenus)
    }
  },
}

function rowBoxes(formId) {
  return Array.from(document.querySelectorAll(`input[type="checkbox"][form="${formId}"]`))
}

function syncBulk(formId) {
  document.dispatchEvent(new CustomEvent("reviewrelay:bulk-selection", {detail: {formId}}))
}

const BulkPageToggle = {
  mounted() {
    const formId = this.el.dataset.form
    this.update = () => {
      const boxes = rowBoxes(formId)
      const checked = boxes.filter((box) => box.checked).length
      this.el.checked = boxes.length > 0 && checked === boxes.length
      this.el.indeterminate = checked > 0 && checked < boxes.length
    }
    this.el.addEventListener("change", () => {
      rowBoxes(formId).forEach((box) => { box.checked = this.el.checked })
      syncBulk(formId)
    })
    this.onSelection = () => this.update()
    this.onChange = (event) => { if (event.target?.getAttribute?.("form") === formId) syncBulk(formId) }
    document.addEventListener("reviewrelay:bulk-selection", this.onSelection)
    document.addEventListener("change", this.onChange)
    this.update()
  },
  updated() { this.update() },
  destroyed() {
    document.removeEventListener("reviewrelay:bulk-selection", this.onSelection)
    document.removeEventListener("change", this.onChange)
  },
}

const BulkBar = {
  mounted() {
    const formId = this.el.id
    const de = this.el.dataset.locale !== "en"
    const all = () => this.el.querySelector('input[name="selectAll"]')
    this.update = () => {
      const boxes = rowBoxes(formId)
      const checked = boxes.filter((box) => box.checked).length
      const matched = Number(this.el.dataset.matched || 0)
      // BulkBarStatus (ReviewBulkSelection.tsx): "select all N matching" appears once the whole page is selected and
      // the filter matches more reviews than the page shows (CSS hides .rqBulkAll unless data-page-full="1").
      const pageFull = boxes.length > 0 && checked === boxes.length
      this.el.dataset.pageFull = pageFull && matched > boxes.length ? "1" : "0"
      if (!pageFull && all()?.checked) all().checked = false
      const capped = Math.min(matched, Number(this.el.dataset.max || 500))
      const allMatching = Boolean(all()?.checked)
      const count = this.el.querySelector("[data-bulk-count]")
      if (count) count.textContent = allMatching ? (de ? `Alle ${capped} Treffer ausgewählt` : `All ${capped} matching selected`) : (de ? `${checked} ausgewählt` : `${checked} selected`)
      this.el.dataset.enhanced = "1"
      this.el.dataset.selected = String(allMatching ? capped : checked)
    }
    this.el.querySelector("[data-bulk-clear]")?.addEventListener("click", () => {
      rowBoxes(formId).forEach((box) => { box.checked = false })
      if (all()) all().checked = false
      syncBulk(formId)
      document.querySelector(`[data-bulk-table="${formId}"] input[type="checkbox"]`)?.focus()
    })
    this.el.addEventListener("change", () => this.update())
    this.el.addEventListener("submit", () => this.el.querySelectorAll("details[open]").forEach((menu) => { menu.open = false }))
    this.onSelection = () => this.update()
    document.addEventListener("reviewrelay:bulk-selection", this.onSelection)
    this.update()
  },
  updated() { this.update() },
  destroyed() { document.removeEventListener("reviewrelay:bulk-selection", this.onSelection) },
}

const ComposerText = {
  mounted() {
    const max = Number(this.el.dataset.max || 5970)
    const counter = this.el.closest("form")?.querySelector("[data-composer-count]")
    const format = (n) => n.toLocaleString(document.documentElement.lang === "en" ? "en-US" : "de-AT")
    this.count = () => {
      if (!counter) return
      counter.textContent = `${format(this.el.value.length)} / ${format(max)}`
      counter.classList.toggle("rcOver", this.el.value.length > max)
    }
    this.el.addEventListener("input", this.count)
    this.el.addEventListener("composer:load", (event) => {
      const text = event.detail?.body
      if (typeof text !== "string") return
      this.el.value = text.slice(0, max)
      this.count()
      this.el.scrollIntoView({block: "center", behavior: "smooth"})
      this.el.focus({preventScroll: true})
    })
    this.handleEvent("composer:clear", () => { this.el.value = ""; this.count() })
    // After an AI draft (ReviewComposer.tsx): clear the AI instruction and "include notes"; the composer text stays.
    this.handleEvent("composer:ai-done", () => {
      const form = this.el.closest("form")
      const instruction = form?.querySelector('textarea[name="instruction"]')
      if (instruction) instruction.value = ""
      const notes = form?.querySelector('input[name="includeNotes"]')
      if (notes) notes.checked = false
    })
    const template = this.el.closest("form")?.querySelector("[data-confirm-unsaved]")
    template?.addEventListener("click", (event) => {
      if (this.el.value.trim() && !window.confirm(template.dataset.confirmUnsaved)) event.preventDefault()
    })
    this.count()
  },
}

// ------------------------------------------------------------------------------------------------- offline queue

function openDb() {
  return new Promise((resolve, reject) => {
    const request = indexedDB.open(DB_NAME, DB_VERSION)
    request.onupgradeneeded = () => {
      const db = request.result
      if (!db.objectStoreNames.contains(STORE)) {
        const store = db.createObjectStore(STORE, {keyPath: "id"})
        store.createIndex("userId", "userId", {unique: false})
        store.createIndex("reviewId", "reviewId", {unique: false})
        store.createIndex("createdAt", "createdAt", {unique: false})
      }
    }
    request.onsuccess = () => resolve(request.result)
    request.onerror = () => reject(request.error || new Error("IndexedDB could not be opened"))
  })
}

function tx(mode, run) {
  return openDb().then((db) => new Promise((resolve, reject) => {
    const transaction = db.transaction(STORE, mode)
    const store = transaction.objectStore(STORE)
    transaction.onabort = () => reject(transaction.error || new Error("IndexedDB transaction aborted"))
    transaction.onerror = () => reject(transaction.error || new Error("IndexedDB transaction failed"))
    transaction.oncomplete = () => db.close()
    run(store, resolve, reject)
  }))
}

function listOps(userId, reviewId) {
  return tx("readonly", (store, resolve, reject) => {
    const request = store.getAll()
    request.onsuccess = () => resolve(request.result
      .filter((row) => row.userId === userId && (!reviewId || row.reviewId === reviewId))
      .sort((a, b) => a.createdAt.localeCompare(b.createdAt)))
    request.onerror = () => reject(request.error)
  })
}

function putOp(op) {
  return tx("readwrite", (store, resolve, reject) => {
    const request = store.put(op)
    request.onsuccess = () => resolve()
    request.onerror = () => reject(request.error)
  })
}

function deleteOp(id) {
  return tx("readwrite", (store, resolve, reject) => {
    const request = store.delete(id)
    request.onsuccess = () => resolve()
    request.onerror = () => reject(request.error)
  })
}

function uuid() {
  if (typeof crypto.randomUUID === "function") return crypto.randomUUID()
  const bytes = crypto.getRandomValues(new Uint8Array(16))
  bytes[6] = (bytes[6] & 0x0f) | 0x40
  bytes[8] = (bytes[8] & 0x3f) | 0x80
  const hex = [...bytes].map((value) => value.toString(16).padStart(2, "0"))
  return `${hex.slice(0, 4).join("")}-${hex.slice(4, 6).join("")}-${hex.slice(6, 8).join("")}-${hex.slice(8, 10).join("")}-${hex.slice(10).join("")}`
}

const syncs = new Map()

async function doSync(userId, reviewId) {
  const rows = await listOps(userId, reviewId)
  const blocked = new Set()
  let synced = 0, conflicts = 0, failed = 0
  for (const row of rows) {
    if (blocked.has(row.reviewId)) continue
    try {
      const response = await fetch("/api/offline/sync", {
        method: "POST",
        credentials: "same-origin",
        headers: {"Content-Type": "application/json", "Accept": "application/json"},
        body: JSON.stringify(row),
      })
      const payload = await response.json().catch(() => ({ok: false, error: `HTTP ${response.status}`}))
      if (response.ok && payload.ok) { await deleteOp(row.id); synced++; continue }
      const conflict = response.status === 409 || Boolean(payload.conflict)
      await putOp({...row, status: conflict ? "conflict" : "error", lastError: payload.error || `HTTP ${response.status}`, currentEditVersion: payload.currentEditVersion ?? null})
      blocked.add(row.reviewId)
      if (conflict) conflicts++; else failed++
    } catch (error) {
      await putOp({...row, status: "error", lastError: error instanceof Error ? error.message : String(error), currentEditVersion: null})
      failed++
      break
    }
  }
  return {synced, conflicts, failed, remaining: (await listOps(userId, reviewId)).length}
}

function syncOps(userId, reviewId) {
  const key = `${userId}:${reviewId || "*"}`
  if (syncs.has(key)) return syncs.get(key)
  const promise = doSync(userId, reviewId).finally(() => syncs.delete(key))
  syncs.set(key, promise)
  return promise
}

// The form is handled by LiveView while online (same validation and audit as the Node.js routes). Offline, the
// submit is queued in IndexedDB and synchronized through /api/offline/sync as soon as the browser is online again.
const OfflineComposer = {
  mounted() {
    const de = this.el.dataset.locale !== "en"
    const type = this.el.dataset.offlineType
    const userId = this.el.dataset.userId
    const reviewId = this.el.dataset.reviewId
    const notice = this.el.parentElement?.querySelector("[data-offline-notice]")
    const t = (deText, enText) => (de ? deText : enText)
    const el = (tag, attrs = {}, children = []) => {
      const node = document.createElement(tag)
      for (const [key, value] of Object.entries(attrs)) {
        if (key === "text") node.textContent = value
        else if (key === "onClick") node.addEventListener("click", value)
        else node.setAttribute(key, value)
      }
      for (const child of children) if (child) node.appendChild(child)
      return node
    }
    const show = (text) => { if (notice) { notice.className = "notice good"; notice.hidden = !text; notice.textContent = text || "" } }

    // "Restore to editor" (TS QueueNotice onRestore): puts the local copy back into the textarea of this form.
    const restore = (row) => {
      const field = this.el.querySelector('textarea[name="body"]')
      if (!field) return
      field.value = row.body
      field.dispatchEvent(new Event("input", {bubbles: true}))
      field.focus()
    }
    const discard = async (row) => { await deleteOp(row.id); await this.refresh() }

    // Port of QueueNotice (OfflineReviewComposer.tsx): waiting count, every conflicted/failed operation with its local
    // copy and the actions "Restore to editor" / "Discard local copy", and the device-storage hint. User text is only
    // ever set as textContent.
    const render = (rows) => {
      if (!notice) return
      const problems = [...rows.filter((row) => row.status === "conflict"), ...rows.filter((row) => row.status === "error")]
      notice.replaceChildren()
      notice.className = problems.length ? "notice" : "notice good"
      notice.hidden = false
      notice.appendChild(el("strong", {text: t("Offline-Synchronisation", "Offline synchronization")}))
      notice.appendChild(el("p", {text: t(
        `${rows.length} lokale Änderung${rows.length === 1 ? "" : "en"} wartet auf Synchronisation.`,
        `${rows.length} local change${rows.length === 1 ? "" : "s"} waiting for synchronization.`,
      )}))
      for (const row of problems) {
        const conflict = row.status === "conflict"
        notice.appendChild(el("div", {class: "offlineQueueItem", "data-offline-op": row.id}, [
          el("div", {style: "min-width:0;flex:1"}, [
            el("strong", {text: conflict ? t("Konflikt", "Conflict") : t("Synchronisationsfehler", "Synchronization error")}),
            el("p", {text: conflict
              ? t("Der Review wurde inzwischen geändert. ReviewRelay überschreibt den neueren Serverstand nicht.", "The review changed in the meantime. ReviewRelay will not overwrite the newer server state.")
              : (row.lastError || t("Synchronisation fehlgeschlagen.", "Synchronization failed."))}),
            el("div", {class: "offlineLocalCopy"}, [el("small", {text: t("Lokale Kopie", "Local copy")}), el("pre", {text: row.body})]),
          ]),
          el("div", {class: "inline"}, [
            el("button", {type: "button", class: "button secondary", text: t("Ins Eingabefeld übernehmen", "Restore to editor"), onClick: () => restore(row)}),
            el("button", {type: "button", class: "button secondary", text: t("Lokale Kopie verwerfen", "Discard local copy"), onClick: () => discard(row)}),
          ]),
        ]))
      }
      notice.appendChild(el("small", {text: t(
        "Offline-Inhalte liegen bis zur Synchronisation nur im Browser dieses Geräts (IndexedDB). Auf gemeinsam genutzten Geräten lokale Kopien nach Konflikten bewusst verwerfen.",
        "Until synchronized, offline content is stored only in this device's browser (IndexedDB). On shared devices, explicitly discard local copies after conflicts.",
      )}))
    }

    this.refresh = async () => {
      try {
        const rows = (await listOps(userId, reviewId)).filter((row) => row.type === type)
        if (!rows.length) return show("")
        render(rows)
      } catch {
        show("")
      }
    }

    this.sync = async () => {
      if (!navigator.onLine) return
      try {
        const result = await syncOps(userId, reviewId)
        await this.refresh()
        if (result.synced > 0) this.pushEvent("offline_synced", {synced: result.synced})
      } catch {
        /* keep queued */
      }
    }

    this.onSubmit = async (event) => {
      if (navigator.onLine) return
      const submitter = event.submitter
      if (submitter && submitter.value && submitter.value !== "save") return
      event.preventDefault()
      event.stopImmediatePropagation()
      const field = this.el.querySelector('textarea[name="body"]')
      const body = (field?.value || "").trim()
      if (!body) return
      const existing = await listOps(userId, reviewId)
      const base = Number(this.el.dataset.editVersion || 0)
      await putOp({
        id: uuid(), userId, type, reviewId, body,
        expectedVersion: type === "manual_draft" ? base + existing.length : null,
        createdAt: new Date().toISOString(), status: "pending", lastError: null, currentEditVersion: null,
      })
      if (field) field.value = ""
      await this.refresh()
      show(type === "note"
        ? (de ? "Notiz offline gespeichert. Sie wird bei der nächsten Verbindung synchronisiert; @Mentions werden erst dann versendet." : "Note saved offline. It will sync when connectivity returns; @mentions are sent only after synchronization.")
        : (de ? "Offline gespeichert. ReviewRelay synchronisiert den Entwurf automatisch, sobald wieder eine Verbindung besteht." : "Saved offline. ReviewRelay will synchronize the draft automatically when connectivity returns."))
    }

    this.el.addEventListener("submit", this.onSubmit, true)
    this.onOnline = () => this.sync()
    window.addEventListener("online", this.onOnline)
    this.handleEvent("note:clear", () => { if (type === "note") this.el.querySelector('textarea[name="body"]').value = "" })
    this.refresh().then(() => this.sync())
  },
  updated() { this.refresh() },
  destroyed() { window.removeEventListener("online", this.onOnline) },
}

const MentionTextarea = {
  mounted() {
    let candidates = []
    try { candidates = JSON.parse(this.el.dataset.candidates || "[]") } catch { candidates = [] }
    // The suggestion box is a sibling of the textarea; it is re-inserted when a LiveView patch removed it.
    const box = document.createElement("div")
    box.className = "mentionSuggestions"
    box.hidden = true
    const ensureBox = () => {
      if (box.isConnected) return
      this.el.parentNode.style.position = "relative"
      this.el.insertAdjacentElement("afterend", box)
    }

    const tokenBefore = () => /(?:^|\s)@([a-z0-9._-]*)$/i.exec(this.el.value.slice(0, this.el.selectionStart))
    const choose = (candidate) => {
      const position = this.el.selectionStart
      const found = tokenBefore()
      if (!found) return
      const tokenStart = position - found[1].length - 1
      const prefix = this.el.value.slice(0, tokenStart)
      const replacement = `@${candidate.username} `
      this.el.value = `${prefix}${replacement}${this.el.value.slice(position)}`
      const cursor = prefix.length + replacement.length
      box.hidden = true
      requestAnimationFrame(() => { this.el.focus(); this.el.setSelectionRange(cursor, cursor) })
    }
    const render = () => {
      ensureBox()
      const found = tokenBefore()
      const match = found ? found[1].toLowerCase() : null
      const list = match === null ? [] : candidates.filter((c) => c.username.toLowerCase().startsWith(match) || String(c.display_name || "").toLowerCase().includes(match)).slice(0, 8)
      box.replaceChildren(...list.map((candidate) => {
        const button = document.createElement("button")
        button.type = "button"
        button.className = "mentionSuggestion"
        const strong = document.createElement("strong")
        strong.textContent = `@${candidate.username}`
        const span = document.createElement("span")
        span.textContent = candidate.display_name || ""
        button.append(strong, span)
        button.addEventListener("mousedown", (event) => event.preventDefault())
        button.addEventListener("click", () => choose(candidate))
        return button
      }))
      box.hidden = list.length === 0
    }
    this.el.setAttribute("autocomplete", "off")
    this.el.addEventListener("input", render)
    this.el.addEventListener("click", render)
    this.el.addEventListener("keyup", render)
  },
}

function isTypingTarget(target) {
  if (!(target instanceof HTMLElement)) return false
  return ["INPUT", "TEXTAREA", "SELECT"].includes(target.tagName) || target.isContentEditable || Boolean(target.closest("[contenteditable='true'],[role='textbox'],[role='combobox']"))
}

const InboxZeroKeys = {
  mounted() {
    this.handler = (event) => {
      if (event.defaultPrevented || event.repeat || event.metaKey || event.ctrlKey || event.altKey) return
      if (isTypingTarget(event.target) || isTypingTarget(document.activeElement)) return
      const key = event.key.toLowerCase()
      if (key.length !== 1) return
      const element = document.querySelector(`[data-inbox-key="${CSS.escape(key)}"]`)
      if (!element || (element instanceof HTMLButtonElement && element.disabled)) return
      event.preventDefault()
      element.click()
    }
    window.addEventListener("keydown", this.handler)
  },
  destroyed() { window.removeEventListener("keydown", this.handler) },
}

// App Store Connect .p8 key: read the selected file in the browser (≤ 64 KB, .p8) into the form's privateKey field.
// The file input itself has no name, so only the key text is submitted and validated on the server.
const P8File = {
  mounted() {
    const de = this.el.dataset.locale !== "en"
    this.el.addEventListener("change", async () => {
      const file = this.el.files?.[0]
      if (!file) return
      const target = this.el.form?.querySelector('textarea[name="privateKey"]')
      // The message is shown once; the next action in the form (pasting the key, clicking submit) clears it, so a
      // rejected file never blocks a submit with a pasted key.
      const clear = () => this.el.setCustomValidity("")
      const fail = (message) => {
        this.el.value = ""
        this.el.setCustomValidity(message)
        this.el.reportValidity()
        const form = this.el.form
        form?.addEventListener("pointerdown", clear, {once: true, capture: true})
        form?.addEventListener("keydown", clear, {once: true, capture: true})
      }
      this.el.setCustomValidity("")
      if (file.size > 64 * 1024) return fail(de ? "Die hochgeladene .p8-Datei ist unerwartet groß. Apple-.p8-Schlüssel sind nur wenige KB groß." : "The uploaded .p8 file is unexpectedly large. Apple .p8 keys are only a few KB in size.")
      if (file.name && !file.name.toLowerCase().endsWith(".p8")) return fail(de ? "Bitte eine Apple-.p8-Schlüsseldatei auswählen." : "Please select an Apple .p8 key file.")
      if (!target) return
      target.closest("details")?.setAttribute("open", "")
      target.value = (await file.text()).trim()
    })
  },
}

const LIST_VIEW_KEY = "reviewrelay.reviews.listView"

function readListView() {
  try {
    const saved = JSON.parse(window.sessionStorage.getItem(LIST_VIEW_KEY) || "null")
    return saved && typeof saved.query === "string" ? saved : null
  } catch {
    return null
  }
}

const ReviewListMemory = {
  mounted() {
    const saved = readListView()
    if (this.el.dataset.restorable === "1" && saved?.query) {
      this.pushEvent("restore_view", {query: saved.query})
      return
    }
    this.save()
  },
  updated() {
    this.save()
  },
  save() {
    try {
      const {query = "", label = ""} = this.el.dataset
      window.sessionStorage.setItem(LIST_VIEW_KEY, JSON.stringify({query, label}))
    } catch {
      // storage unavailable (private mode): the list simply opens with its defaults
    }
  },
}

const ReviewListBack = {
  mounted() {
    const saved = readListView()
    if (!saved) return
    this.el.querySelector("a")?.setAttribute("href", saved.query ? `/reviews?${saved.query}` : "/reviews")
    const detail = this.el.querySelector("[data-list-label]")
    if (detail && saved.label) {
      detail.textContent = saved.label
      detail.hidden = false
    }
  },
}

export default {RowLink, BulkPageToggle, BulkBar, ComposerText, OfflineComposer, MentionTextarea, InboxZeroKeys, P8File, ReviewListMemory, ReviewListBack}
