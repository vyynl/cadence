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

const INSTALLED = Symbol.for("cadence.portfolio.installed")

const clampChannel = (value) => Math.min(255, Math.max(0, Number(value) || 0))

const rgbToHex = (r, g, b) =>
  `#${[r, g, b]
    .map((channel) => clampChannel(channel).toString(16).padStart(2, "0"))
    .join("")}`

const hexToRgb = (hex) => {
  const match = /^#([0-9a-f]{6})$/i.exec(String(hex || "").trim())
  if (!match) return null
  const value = parseInt(match[1], 16)
  return {
    r: (value >> 16) & 255,
    g: (value >> 8) & 255,
    b: value & 255
  }
}

const syncRgbPicker = (picker, source) => {
  const color = picker.querySelector("[data-rgb-color]")
  const hexLabel = picker.querySelector("[data-rgb-hex]")
  const sliders = {
    r: picker.querySelector('[data-rgb-channel="r"]'),
    g: picker.querySelector('[data-rgb-channel="g"]'),
    b: picker.querySelector('[data-rgb-channel="b"]')
  }
  if (!color) return

  if (source === color) {
    const rgb = hexToRgb(color.value)
    if (!rgb) return
    for (const channel of ["r", "g", "b"]) {
      const slider = sliders[channel]
      if (slider) slider.value = rgb[channel]
      const output = slider?.parentElement?.querySelector("output")
      if (output) output.textContent = String(rgb[channel])
    }
    if (hexLabel) hexLabel.textContent = color.value.toLowerCase()
    return
  }

  const r = clampChannel(sliders.r?.value ?? 0)
  const g = clampChannel(sliders.g?.value ?? 0)
  const b = clampChannel(sliders.b?.value ?? 0)
  const hex = rgbToHex(r, g, b)
  color.value = hex
  if (hexLabel) hexLabel.textContent = hex
  for (const [channel, value] of Object.entries({r, g, b})) {
    const output = sliders[channel]?.parentElement?.querySelector("output")
    if (output) output.textContent = String(value)
  }
}

const installRgbPickers = () => {
  if (window[INSTALLED]) return
  window[INSTALLED] = true

  // Capture phase so the color input is updated before LiveView's form-level
  // phx-change serializes the fields when an RGB slider moves.
  document.addEventListener(
    "input",
    (event) => {
      const target = event.target
      if (!(target instanceof Element)) return
      const picker = target.closest("[data-rgb-picker]")
      if (!picker) return
      if (target.matches("[data-rgb-color]")) syncRgbPicker(picker, target)
      else if (target.matches("[data-rgb-channel]")) syncRgbPicker(picker, target)
    },
    true
  )
}

const studioReducedMotion = () =>
  window.matchMedia &&
  window.matchMedia("(prefers-reduced-motion: reduce)").matches

const refreshStudioRows = (root) => {
  root.querySelectorAll("[data-studio-row]").forEach((row) => {
    const blocks = row.querySelectorAll("[data-studio-block]")
    const rowBlocks = row.querySelector("[data-studio-row-blocks]")
    if (rowBlocks) rowBlocks.dataset.rowCount = String(blocks.length)
    const label = row.querySelector(".studio-row-label")
    if (label) {
      const index = Number(row.dataset.studioRow || 0) + 1
      const count = blocks.length
      label.textContent = `Row ${index} · ${count} ${count === 1 ? "block" : "linked blocks"}`
    }
  })
}

// Smooth drag-reorder for Portfolio Studio dashboard blocks. Dragging a block
// box over another block inserts it before/after in that block's row (linking
// them); dragging into a gap drop zone gives it its own row. The resulting
// ordered row groups are pushed to the LiveView when the drag finishes.
export function installStudioBlocks(root, pushEvent) {
  if (!root) return () => {}

  let dragged = null
  let moved = false
  let pointerY = null
  let scrollFrame = null

  // Auto-scroll the page while a block is dragged near the viewport edges so
  // long studio layouts stay reachable without dropping the block first.
  const AUTO_SCROLL_EDGE = 110
  const AUTO_SCROLL_MAX_SPEED = 18

  const autoScrollStep = () => {
    if (!dragged || pointerY === null) {
      scrollFrame = null
      return
    }

    const viewport = window.innerHeight || document.documentElement.clientHeight
    let delta = 0

    if (pointerY < AUTO_SCROLL_EDGE) {
      const ratio = (AUTO_SCROLL_EDGE - pointerY) / AUTO_SCROLL_EDGE
      delta = -Math.max(1, Math.ceil(Math.pow(Math.min(ratio, 1), 1.6) * AUTO_SCROLL_MAX_SPEED))
    } else if (pointerY > viewport - AUTO_SCROLL_EDGE) {
      const ratio = (pointerY - (viewport - AUTO_SCROLL_EDGE)) / AUTO_SCROLL_EDGE
      delta = Math.max(1, Math.ceil(Math.pow(Math.min(ratio, 1), 1.6) * AUTO_SCROLL_MAX_SPEED))
    }

    if (delta !== 0) window.scrollBy(0, delta)
    scrollFrame = window.requestAnimationFrame(autoScrollStep)
  }

  const startAutoScroll = () => {
    if (scrollFrame === null) scrollFrame = window.requestAnimationFrame(autoScrollStep)
  }

  const stopAutoScroll = () => {
    if (scrollFrame !== null) window.cancelAnimationFrame(scrollFrame)
    scrollFrame = null
    pointerY = null
  }

  const rowsFromDom = () =>
    [...root.querySelectorAll("[data-studio-row]")]
      .map((row) =>
        [...row.querySelectorAll("[data-studio-block]")].map(
          (block) => block.dataset.studioBlock || block.dataset.blockId
        )
      )
      .filter((row) => row.length > 0)

  const flip = (mutate) => {
    if (studioReducedMotion()) {
      mutate()
      return
    }

    const blocks = [...root.querySelectorAll("[data-studio-block]")]
    const before = new Map(blocks.map((block) => [block, block.getBoundingClientRect()]))
    mutate()

    blocks.forEach((block) => {
      const first = before.get(block)
      const last = block.getBoundingClientRect()
      const dx = first.left - last.left
      const dy = first.top - last.top
      if (dx === 0 && dy === 0) return

      block.style.transition = "none"
      block.style.transform = `translate(${dx}px, ${dy}px)`
      requestAnimationFrame(() => {
        block.style.transition = "transform 180ms cubic-bezier(0.16, 1, 0.3, 1)"
        block.style.transform = ""
        const clear = () => {
          block.style.transition = ""
          block.style.transform = ""
        }
        block.addEventListener("transitionend", clear, {once: true})
        window.setTimeout(clear, 260)
      })
    })
  }

  const clearDragClasses = () => {
    root.classList.remove("is-dragging")
    root
      .querySelectorAll(".studio-block.is-dragging")
      .forEach((block) => block.classList.remove("is-dragging"))
    root
      .querySelectorAll(".studio-block-row.is-dragover")
      .forEach((row) => row.classList.remove("is-dragover"))
    root
      .querySelectorAll(".studio-row-drop.is-dragover")
      .forEach((zone) => zone.classList.remove("is-dragover"))
  }

  const removeEmptyRows = () => {
    root.querySelectorAll("[data-studio-row]").forEach((row) => {
      if (row.querySelectorAll("[data-studio-block]").length === 0) row.remove()
    })
  }

  const createRowFor = (block) => {
    const row = document.createElement("div")
    row.className = "studio-block-row"
    row.dataset.studioRow = ""
    const label = document.createElement("p")
    label.className = "studio-row-label"
    label.textContent = "Row · 1 block"
    const rowBlocks = document.createElement("div")
    rowBlocks.className = "studio-row-blocks"
    rowBlocks.dataset.studioRowBlocks = ""
    rowBlocks.dataset.rowCount = "1"
    rowBlocks.appendChild(block)
    row.appendChild(label)
    row.appendChild(rowBlocks)
    return row
  }

  const standaloneAtDropZone = (block, dropZone) => {
    const currentRow = block.closest("[data-studio-row]")
    if (!currentRow) return false
    if (currentRow.querySelectorAll("[data-studio-block]").length !== 1) return false
    const previous = dropZone.previousElementSibling
    const next = dropZone.nextElementSibling
    return previous === currentRow || next === currentRow
  }

  const onDragStart = (event) => {
    const block = event.target instanceof Element
      ? event.target.closest("[data-studio-block]")
      : null
    if (!block || !root.contains(block)) return
    if (
      event.target.closest(
        "input, select, textarea, button, a, label, option"
      )
    ) {
      event.preventDefault()
      return
    }
    dragged = block
    moved = false
    pointerY = typeof event.clientY === "number" ? event.clientY : null
    root.classList.add("is-dragging")
    block.classList.add("is-dragging")
    startAutoScroll()
    if (event.dataTransfer) {
      event.dataTransfer.effectAllowed = "move"
      try {
        event.dataTransfer.setData("text/plain", block.dataset.studioBlock || "")
      } catch (_error) {
        // Some browsers reject custom data during dragstart; the closure still
        // tracks the dragged element.
      }
    }
  }

  const onDragOver = (event) => {
    if (!dragged || !(event.target instanceof Element)) return
    if (typeof event.clientY === "number") pointerY = event.clientY
    const dropZone = event.target.closest("[data-studio-row-drop]")
    if (dropZone && root.contains(dropZone)) {
      event.preventDefault()
      if (event.dataTransfer) event.dataTransfer.dropEffect = "move"
      root
        .querySelectorAll(".studio-block-row.is-dragover")
        .forEach((row) => row.classList.remove("is-dragover"))
      root
        .querySelectorAll(".studio-row-drop.is-dragover")
        .forEach((zone) => {
          if (zone !== dropZone) zone.classList.remove("is-dragover")
        })
      dropZone.classList.add("is-dragover")

      if (standaloneAtDropZone(dragged, dropZone)) return

      const next = dropZone.nextElementSibling
      const nextIsRow = next && next.matches("[data-studio-row]")
      const newRow = createRowFor(dragged)
      flip(() => {
        if (nextIsRow) root.insertBefore(newRow, next)
        else root.insertBefore(newRow, dropZone.nextSibling || null)
        removeEmptyRows()
        refreshStudioRows(root)
      })
      moved = true
      return
    }

    const row = event.target.closest("[data-studio-row]")
    if (!row || !root.contains(row)) return
    event.preventDefault()
    if (event.dataTransfer) event.dataTransfer.dropEffect = "move"

    root
      .querySelectorAll(".studio-row-drop.is-dragover")
      .forEach((zone) => zone.classList.remove("is-dragover"))
    root
      .querySelectorAll(".studio-block-row.is-dragover")
      .forEach((other) => {
        if (other !== row) other.classList.remove("is-dragover")
      })
    row.classList.add("is-dragover")

    const targetBlock = event.target.closest("[data-studio-block]")
    let parent
    let reference

    if (targetBlock && targetBlock !== dragged && root.contains(targetBlock)) {
      const sameRow = targetBlock.closest("[data-studio-row]") === row
      const rect = targetBlock.getBoundingClientRect()
      const before = sameRow
        ? event.clientX < rect.left + rect.width / 2
        : event.clientY < rect.top + rect.height / 2
      parent = targetBlock.parentNode
      reference = before ? targetBlock : targetBlock.nextSibling
    } else if (!targetBlock) {
      parent = row.querySelector("[data-studio-row-blocks]") || row
      reference = null
    } else {
      return
    }

    if (reference === dragged) reference = dragged.nextSibling
    if (dragged.parentNode === parent && dragged.nextSibling === reference) return

    flip(() => {
      parent.insertBefore(dragged, reference)
      removeEmptyRows()
      refreshStudioRows(root)
    })
    moved = true
  }

  const onDrop = (event) => {
    if (!dragged) return
    event.preventDefault()
    finishDrag()
  }

  const onDrag = (event) => {
    if (!dragged) return
    if (typeof event.clientY === "number" && event.clientY > 0) pointerY = event.clientY
  }

  const onDragEnd = () => {
    if (!dragged) {
      stopAutoScroll()
      return
    }
    finishDrag()
  }

  let finishing = false
  const finishDrag = () => {
    if (!dragged || finishing) return
    finishing = true
    const block = dragged
    dragged = null
    stopAutoScroll()
    block.classList.remove("is-dragging")
    clearDragClasses()
    removeEmptyRows()
    refreshStudioRows(root)

    if (moved) {
      moved = false
      const rows = rowsFromDom()
      if (rows.length > 0) pushEvent("reorder_blocks", {rows})
    }
    window.setTimeout(() => {
      finishing = false
    }, 0)
  }

  root.addEventListener("dragstart", onDragStart)
  root.addEventListener("dragover", onDragOver)
  root.addEventListener("drag", onDrag)
  root.addEventListener("drop", onDrop)
  root.addEventListener("dragend", onDragEnd)

  return () => {
    stopAutoScroll()
    root.removeEventListener("dragstart", onDragStart)
    root.removeEventListener("dragover", onDragOver)
    root.removeEventListener("drag", onDrag)
    root.removeEventListener("drop", onDrop)
    root.removeEventListener("dragend", onDragEnd)
  }
}

export function installPortfolio() {
  installRgbPickers()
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
