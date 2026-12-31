// Global header search: a keyboard-friendly combobox backed by
// /search/suggest. The server owns ranking, redaction, and quarantine; this
// module only renders grouped results and manages focus/active state.

const INSTALLED = Symbol.for("cadence.siteSearch.installed")
const DEBOUNCE_MS = 120

const escapeRegExp = (value) =>
  String(value).replace(/[.*+?^${}()|[\]\\]/g, "\\$&")

const appendHighlighted = (el, text, terms) => {
  const value = String(text || "")
  const words = [
    ...new Set(
      (terms || [])
        .map((term) => String(term || "").trim())
        .filter((term) => term.length > 0)
    )
  ]

  if (words.length === 0) {
    el.textContent = value
    return
  }

  const pattern = new RegExp(`(${words.map(escapeRegExp).join("|")})`, "ig")
  let last = 0

  for (const match of value.matchAll(pattern)) {
    const index = match.index ?? 0
    if (index > last) el.appendChild(document.createTextNode(value.slice(last, index)))
    const mark = document.createElement("mark")
    mark.textContent = match[0]
    el.appendChild(mark)
    last = index + match[0].length
  }

  if (last < value.length) el.appendChild(document.createTextNode(value.slice(last)))
}

const KIND_LABELS = {
  project: "Project",
  node: "Session",
  content: "File",
  language: "Language"
}

export function installSiteSearch() {
  if (window[INSTALLED]) return
  window[INSTALLED] = true

  const root = document.querySelector("[data-site-search]")
  if (!root) return

  const form = root.querySelector("[data-site-search-form]")
  const input = root.querySelector("[data-site-search-input]")
  const panel = root.querySelector("[data-site-search-panel]")
  if (!form || !input || !panel) return

  const cache = new Map()
  let items = []
  let activeIndex = -1
  let debounceTimer = null
  let controller = null
  let requestKey = null

  const openPanel = () => {
    panel.hidden = false
    input.setAttribute("aria-expanded", "true")
  }

  const closePanel = () => {
    panel.hidden = true
    input.setAttribute("aria-expanded", "false")
    input.removeAttribute("aria-activedescendant")
    activeIndex = -1
  }

  const setActive = (index) => {
    if (items.length === 0) {
      activeIndex = -1
      input.removeAttribute("aria-activedescendant")
      return
    }

    activeIndex = ((index % items.length) + items.length) % items.length

    items.forEach((item, itemIndex) => {
      const active = itemIndex === activeIndex
      item.element.classList.toggle("is-active", active)
      item.element.setAttribute("aria-selected", active ? "true" : "false")
    })

    const active = items[activeIndex].element
    input.setAttribute("aria-activedescendant", active.id)
    active.scrollIntoView({block: "nearest"})
  }

  const showMessage = (message) => {
    items = []
    panel.replaceChildren()
    const empty = document.createElement("p")
    empty.className = "site-search-empty"
    empty.textContent = message
    panel.appendChild(empty)
    openPanel()
  }

  const buildResult = (entry, data) => {
    const element =
      entry.type === "language" ? document.createElement("button") : document.createElement("a")

    if (element.tagName === "A") {
      element.href = entry.url
    } else {
      element.type = "button"
    }

    element.className = "site-search-result"
    element.setAttribute("role", "option")
    element.setAttribute("aria-selected", "false")
    element.id = `site-search-option-${items.length}`
    element.dataset.searchType = entry.type || "result"

    const kind = document.createElement("span")
    kind.className = `site-search-kind site-search-kind-${entry.type || "result"}`
    kind.textContent = KIND_LABELS[entry.type] || "Result"
    element.appendChild(kind)

    const main = document.createElement("span")
    main.className = "site-search-result-main"

    const title = document.createElement("span")
    title.className = "site-search-result-title"
    appendHighlighted(title, entry.title, data.terms)
    main.appendChild(title)

    if (entry.subtitle) {
      const subtitle = document.createElement("span")
      subtitle.className = "site-search-result-subtitle"
      appendHighlighted(subtitle, entry.subtitle, data.terms)
      main.appendChild(subtitle)
    }

    if (entry.snippet) {
      const snippet = document.createElement("span")
      snippet.className = "site-search-snippet"
      appendHighlighted(snippet, entry.snippet, data.terms)
      main.appendChild(snippet)
    }

    if (entry.meta) {
      const meta = document.createElement("span")
      meta.className = "site-search-result-meta"
      meta.textContent = entry.meta
      main.appendChild(meta)
    }

    element.appendChild(main)

    if (entry.type === "language") {
      element.addEventListener("click", (event) => {
        event.preventDefault()
        input.value = entry.query || entry.title || ""
        input.focus()
        fetchResults(input.value, true)
      })
    }

    element.addEventListener("mouseenter", () => {
      setActive(Number(element.id.replace("site-search-option-", "")) || 0)
    })

    return element
  }

  const render = (data) => {
    panel.replaceChildren()
    items = []

    const groups = data.groups || []

    if (groups.length === 0) {
      showMessage(
        data.query
          ? `No matches for “${data.query}”. Try a project, session, file path, or lang:elixir.`
          : "No projects or sessions yet."
      )
      return
    }

    for (const group of groups) {
      const section = document.createElement("div")
      section.className = "site-search-group"

      const label = document.createElement("p")
      label.className = "site-search-group-label"
      label.textContent = group.label
      section.appendChild(label)

      for (const entry of group.items || []) {
        const element = buildResult(entry, data)
        section.appendChild(element)
        items.push({...entry, element})
      }

      panel.appendChild(section)
    }

    const hint = document.createElement("p")
    hint.className = "site-search-hint"
    hint.textContent = data.query
      ? "↑↓ navigate · ↵ open · esc close"
      : "Type to search files and content · lang:elixir filters by language"
    panel.appendChild(hint)

    openPanel()
    setActive(items.length > 0 ? 0 : -1)
  }

  const fetchResults = (query, immediate = false) => {
    const key = String(query || "").trim()

    if (cache.has(key)) {
      render(cache.get(key))
      return
    }

    if (controller) controller.abort()

    const current = new AbortController()
    controller = current
    requestKey = key
    showMessage("Searching…")

    fetch(`/search/suggest?q=${encodeURIComponent(key)}`, {
      signal: current.signal,
      headers: {Accept: "application/json"}
    })
      .then((response) => {
        if (!response.ok) throw new Error("search request failed")
        return response.json()
      })
      .then((data) => {
        if (current.signal.aborted || requestKey !== key) return
        cache.set(key, data)
        if (input.value.trim() === key) render(data)
      })
      .catch((error) => {
        if (error && error.name === "AbortError") return
        if (input.value.trim() === key) {
          showMessage("Search is unavailable right now. Try again in a moment.")
        }
      })
  }

  const scheduleSearch = () => {
    window.clearTimeout(debounceTimer)
    debounceTimer = window.setTimeout(() => fetchResults(input.value), DEBOUNCE_MS)
  }

  const focusSearch = () => {
    const alreadyFocused = document.activeElement === input
    input.focus()
    input.select()
    if (alreadyFocused && panel.hidden) fetchResults(input.value, true)
  }

  input.addEventListener("focus", () => {
    fetchResults(input.value)
  })

  input.addEventListener("input", () => {
    scheduleSearch()
  })

  input.addEventListener("keydown", (event) => {
    if (event.key === "ArrowDown") {
      event.preventDefault()
      if (panel.hidden) fetchResults(input.value)
      else setActive(activeIndex + 1)
      return
    }

    if (event.key === "ArrowUp") {
      event.preventDefault()
      if (panel.hidden) fetchResults(input.value)
      else setActive(activeIndex <= 0 ? items.length - 1 : activeIndex - 1)
      return
    }

    if (event.key === "Enter") {
      if (!panel.hidden && activeIndex >= 0 && items[activeIndex]) {
        event.preventDefault()
        items[activeIndex].element.click()
      }
      return
    }

    if (event.key === "Escape") {
      if (!panel.hidden) {
        event.preventDefault()
        closePanel()
      } else {
        input.blur()
      }
    }

    if (event.key === "Tab") closePanel()
  })

  form.addEventListener("submit", (event) => {
    event.preventDefault()
    if (!panel.hidden && activeIndex >= 0 && items[activeIndex]) {
      items[activeIndex].element.click()
    } else if (input.value.trim() !== "") {
      fetchResults(input.value, true)
    }
  })

  document.addEventListener(
    "pointerdown",
    (event) => {
      if (!root.contains(event.target)) closePanel()
    },
    true
  )

  document.addEventListener("keydown", (event) => {
    if (event.defaultPrevented) return
    const target = event.target
    const editing =
      target instanceof Element &&
      (target.matches("input, textarea, select") || target.isContentEditable)
    const modifier = event.metaKey || event.ctrlKey

    if (modifier && event.key.toLowerCase() === "k") {
      event.preventDefault()
      focusSearch()
      return
    }

    if (event.key === "/" && !editing && !modifier && !event.altKey) {
      event.preventDefault()
      focusSearch()
    }
  })

  window.addEventListener("phx:page-loading-start", () => {
    closePanel()
    if (controller) controller.abort()
    requestKey = null
  })
}
