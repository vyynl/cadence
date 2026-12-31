// Public portfolio tools: progressive fuzzy search over the server-rendered
// project cards. The top search and the index search stay in sync; without
// JavaScript every project remains visible in the server's activity order.
const normalize = (value) => String(value || "").trim().toLowerCase()

const fuzzyScore = (query, value) => {
  const q = normalize(query)
  const text = normalize(value)
  if (q === "") return 1
  if (text.includes(q)) return 100 - Math.min(text.indexOf(q), 50)

  let qi = 0
  let score = 0
  let streak = 0
  for (let i = 0; i < text.length && qi < q.length; i += 1) {
    if (text[i] === q[qi]) {
      score += 1 + streak
      if (i === 0 || /[\s/_\-.]/.test(text[i - 1])) score += 2
      streak += 1
      qi += 1
    } else {
      streak = 0
    }
  }

  return qi === q.length ? score : 0
}

const reducedMotion = () =>
  window.matchMedia &&
  window.matchMedia("(prefers-reduced-motion: reduce)").matches

const installSpotlight = () => {
  const spotlight = document.querySelector("[data-portfolio-spotlight]")
  if (!spotlight) return

  const tabs = [...spotlight.querySelectorAll("[data-spotlight-tab]")]
  const panels = [...spotlight.querySelectorAll("[data-spotlight-panel]")]
  if (tabs.length === 0 || panels.length === 0) return

  const slugFromLocation = () =>
    new URLSearchParams(window.location.search).get("project")

  const hasPanel = (slug) =>
    slug && panels.some((panel) => panel.dataset.projectSlug === slug)

  const activate = (slug) => {
    tabs.forEach((tab) => {
      const active = tab.dataset.spotlightTab === slug
      tab.classList.toggle("is-selected", active)
      if (active) tab.setAttribute("aria-current", "page")
      else tab.removeAttribute("aria-current")
    })
    panels.forEach((panel) => {
      panel.hidden = panel.dataset.projectSlug !== slug
    })
  }

  const urlFor = (slug) => {
    const url = new URL(window.location.href)
    url.searchParams.set("project", slug)
    return url
  }

  const switchTo = (slug, origin) => {
    if (!hasPanel(slug)) return
    const current = panels.find((panel) => !panel.hidden)
    if (current && current.dataset.projectSlug === slug) return

    const url = urlFor(slug)
    window.history.pushState({project: slug}, "", url)

    if (reducedMotion() || typeof document.startViewTransition !== "function") {
      activate(slug)
      return
    }

    const rect = spotlight.getBoundingClientRect()
    const point = origin || {
      x: rect.left + rect.width / 2,
      y: rect.top + rect.height / 2
    }
    const x = Math.min(Math.max(point.x - rect.left, 0), rect.width)
    const y = Math.min(Math.max(point.y - rect.top, 0), rect.height)
    const radius = Math.ceil(
      Math.hypot(
        Math.max(x, rect.width - x),
        Math.max(y, rect.height - y)
      )
    )

    document.documentElement.style.setProperty("--spotlight-wave-x", `${x}px`)
    document.documentElement.style.setProperty("--spotlight-wave-y", `${y}px`)
    document.documentElement.style.setProperty(
      "--spotlight-wave-radius",
      `${radius}px`
    )
    document.documentElement.classList.add("spotlight-local-vt")

    let transition
    try {
      transition = document.startViewTransition(() => activate(slug))
    } catch (_error) {
      document.documentElement.classList.remove("spotlight-local-vt")
      activate(slug)
      return
    }

    const cleanup = () =>
      document.documentElement.classList.remove("spotlight-local-vt")
    if (transition && transition.finished) {
      transition.finished.then(cleanup, cleanup)
    } else {
      cleanup()
    }
  }

  tabs.forEach((tab) => {
    tab.addEventListener("click", (event) => {
      if (event.defaultPrevented || event.button !== 0) return
      if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey)
        return
      const slug = tab.dataset.spotlightTab
      if (!hasPanel(slug)) return
      event.preventDefault()
      switchTo(slug, {x: event.clientX, y: event.clientY})
    })
  })

  window.addEventListener("popstate", () => {
    const slug = slugFromLocation()
    if (hasPanel(slug)) activate(slug)
    else if (panels[0]) activate(panels[0].dataset.projectSlug)
  })
}

export function installPortfolio() {
  installSpotlight()

  const grid = document.querySelector("[data-portfolio-grid]")
  if (!grid) return

  const cards = [...grid.querySelectorAll("[data-project-card]")]
  if (cards.length === 0) return

  const searchInputs = [...document.querySelectorAll("[data-portfolio-search]")]
  const empty = document.querySelector("[data-portfolio-empty]")
  const count = document.querySelector("[data-portfolio-count]")

  const filterCards = (query, source) => {
    const q = normalize(query)
    let visible = 0

    cards.forEach((card) => {
      const score = Math.max(
        fuzzyScore(q, card.dataset.name),
        fuzzyScore(q, card.dataset.slug)
      )
      const matches = q === "" || score > 0
      card.hidden = !matches
      if (matches) visible += 1
    })

    searchInputs.forEach((input) => {
      if (input !== source && input.value !== query) input.value = query
    })

    if (empty) empty.hidden = visible !== 0
    if (count) {
      count.textContent =
        q === ""
          ? `${cards.length} ${cards.length === 1 ? "project" : "projects"} · newest activity first`
          : `${visible} of ${cards.length} ${cards.length === 1 ? "project" : "projects"}`
    }
  }

  searchInputs.forEach((input) => {
    input.addEventListener("input", () => filterCards(input.value, input))
  })

  // The whole card surface (the same area the highlight animation covers) is
  // clickable. Real links (title, history chart nodes, footer) keep their own
  // targets; a bare click anywhere else opens the project page.
  cards.forEach((card) => {
    card.addEventListener("click", (event) => {
      if (event.defaultPrevented || event.button !== 0) return
      if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey)
        return
      if (
        event.target.closest(
          "a, button, input, select, textarea, label, summary, [role='button']"
        )
      )
        return
      const selection = window.getSelection && window.getSelection().toString()
      if (selection) return
      const link = card.querySelector(".project-card-main")
      if (link) window.location.assign(link.href)
    })
  })
}
