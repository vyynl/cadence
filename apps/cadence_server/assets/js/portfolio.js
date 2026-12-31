// Public portfolio tools: spotlight switching and the clickable card surface.
// The global header search owns project/node/content lookup now; without
// JavaScript every project remains visible in the server's activity order.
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

  const SPOTLIGHT_DURATION_MS = 560
  const SPOTLIGHT_EASE = "cubic-bezier(0.25, 0.8, 0.25, 1)"
  let activeTransition = null
  let activeHeightAnimation = null
  let queuedSwitch = null

  const clearHeightAnimation = () => {
    if (activeHeightAnimation) {
      activeHeightAnimation.cancel()
      activeHeightAnimation = null
    }
    spotlight.style.removeProperty("height")
  }

  const animateHeight = (fromHeight, toHeight) => {
    clearHeightAnimation()

    if (
      reducedMotion() ||
      !Number.isFinite(fromHeight) ||
      !Number.isFinite(toHeight) ||
      Math.abs(toHeight - fromHeight) < 0.5
    ) {
      return
    }

    spotlight.style.height = `${fromHeight}px`
    const animation = spotlight.animate(
      [{height: `${fromHeight}px`}, {height: `${toHeight}px`}],
      {
        duration: SPOTLIGHT_DURATION_MS,
        easing: SPOTLIGHT_EASE,
        fill: "both"
      }
    )
    activeHeightAnimation = animation

    const finish = () => {
      if (activeHeightAnimation !== animation) return
      activeHeightAnimation = null
      spotlight.style.height = `${toHeight}px`
      animation.cancel()
      spotlight.style.removeProperty("height")
    }

    if (animation.finished && animation.finished.then) {
      animation.finished.then(finish, finish)
    } else {
      window.setTimeout(finish, SPOTLIGHT_DURATION_MS + 40)
    }
  }

  const switchTo = (slug, origin) => {
    if (!hasPanel(slug)) return
    const current = panels.find((panel) => !panel.hidden)
    if (current && current.dataset.projectSlug === slug) return

    if (activeTransition) {
      queuedSwitch = {slug, origin}
      return
    }

    const url = urlFor(slug)
    window.history.pushState({project: slug}, "", url)

    if (reducedMotion() || typeof document.startViewTransition !== "function") {
      activate(slug)
      return
    }

    const fromHeight = spotlight.getBoundingClientRect().height
    clearHeightAnimation()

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

    let toHeight = null
    let transition
    try {
      transition = document.startViewTransition(() => {
        activate(slug)
        toHeight = spotlight.getBoundingClientRect().height
      })
    } catch (_error) {
      document.documentElement.classList.remove("spotlight-local-vt")
      activate(slug)
      return
    }

    activeTransition = transition || {finished: Promise.resolve()}

    // The View Transition snapshots capture old/new content for the circular
    // bloom; animate the live element's box height alongside that same timing
    // so the page below moves continuously instead of jumping when the new
    // panel is shorter or taller.
    if (transition && transition.ready && transition.ready.then) {
      transition.ready
        .then(() => {
          if (activeTransition !== transition || toHeight === null) return
          animateHeight(fromHeight, toHeight)
        })
        .catch(() => {})
    }

    const cleanup = () => {
      if (activeTransition === transition) activeTransition = null
      document.documentElement.classList.remove("spotlight-local-vt")

      if (queuedSwitch) {
        const next = queuedSwitch
        queuedSwitch = null
        switchTo(next.slug, next.origin)
      }
    }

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
const PHOTO_CROP_INSTALLED = Symbol.for("cadence.portfolio.photoCrop.installed")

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
  let scrollTimer = null

  // Auto-scroll the page while a block is dragged near the viewport edges so
  // long studio layouts stay reachable without dropping the block first.
  // Upward scrolling begins as soon as the pointer enters the sticky header
  // bar (Account / Dashboard Config / Security keys tabs); the bottom edge
  // keeps a matching viewport-edge zone. An interval loop (not dragover
  // callbacks) keeps scrolling while the pointer is held still.
  const AUTO_SCROLL_EDGE = 110
  const AUTO_SCROLL_MAX_SPEED = 18
  const AUTO_SCROLL_INTERVAL_MS = 16

  const stickyHeaderBottom = () => {
    const header = document.querySelector(".site-header")
    if (!header) return AUTO_SCROLL_EDGE * 0.5
    return Math.max(0, header.getBoundingClientRect().bottom)
  }

  const autoScrollStep = () => {
    if (!dragged || pointerY === null) return

    const viewport = window.innerHeight || document.documentElement.clientHeight
    const topEdge = stickyHeaderBottom() + 8
    let delta = 0

    if (pointerY <= topEdge) {
      const ratio = Math.min(1, Math.max(0, (topEdge - pointerY) / Math.max(topEdge, 1)))
      const speed = Math.ceil((0.35 + 0.65 * ratio) * AUTO_SCROLL_MAX_SPEED)
      delta = -Math.max(4, speed)
    } else if (pointerY > viewport - AUTO_SCROLL_EDGE) {
      const ratio = Math.min(1, (pointerY - (viewport - AUTO_SCROLL_EDGE)) / AUTO_SCROLL_EDGE)
      delta = Math.max(1, Math.ceil(Math.pow(ratio, 1.6) * AUTO_SCROLL_MAX_SPEED))
    }

    if (delta !== 0) window.scrollBy(0, delta)
  }

  const startAutoScroll = () => {
    if (scrollTimer === null) {
      scrollTimer = window.setInterval(autoScrollStep, AUTO_SCROLL_INTERVAL_MS)
    }
  }

  const stopAutoScroll = () => {
    if (scrollTimer !== null) window.clearInterval(scrollTimer)
    scrollTimer = null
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

      const newRow = createRowFor(dragged)
      flip(() => {
        const anchor = dropZone.nextElementSibling
        if (anchor && anchor.matches("[data-studio-row]") && anchor.parentNode === root) {
          root.insertBefore(newRow, anchor)
        } else {
          root.appendChild(newRow)
        }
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

  // While a studio block is being dragged, accept dragover/drop across the
  // whole document (including the sticky header) so the browser never treats
  // dropping over the top chrome as a default drop/navigation error.
  const onDocumentDragOver = (event) => {
    if (!dragged) return
    if (typeof event.clientY === "number") pointerY = event.clientY
    event.preventDefault()
    if (event.dataTransfer) event.dataTransfer.dropEffect = "move"
  }

  const onDocumentDrop = (event) => {
    if (!dragged) return
    event.preventDefault()
    if (!root.contains(event.target)) finishDrag()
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
      if (rows.length > 0) pushEvent(rows)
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
  document.addEventListener("dragover", onDocumentDragOver)
  document.addEventListener("drop", onDocumentDrop)

  return () => {
    stopAutoScroll()
    root.removeEventListener("dragstart", onDragStart)
    root.removeEventListener("dragover", onDragOver)
    root.removeEventListener("drag", onDrag)
    root.removeEventListener("drop", onDrop)
    root.removeEventListener("dragend", onDragEnd)
    document.removeEventListener("dragover", onDocumentDragOver)
    document.removeEventListener("drop", onDocumentDrop)
  }
}

const installPhotoCrop = () => {
  if (window[PHOTO_CROP_INSTALLED]) return
  window[PHOTO_CROP_INSTALLED] = true

  const clamp = (value, min, max) => Math.min(max, Math.max(min, value))
  const parse = (value, fallback) => {
    const parsed = Number.parseFloat(value)
    return Number.isFinite(parsed) ? parsed : fallback
  }

  const dialogState = (dialog) => ({
    x: parse(dialog.querySelector('[data-photo-crop-input="x"]')?.value, 50),
    y: parse(dialog.querySelector('[data-photo-crop-input="y"]')?.value, 50),
    zoom: parse(dialog.querySelector('[data-photo-crop-input="zoom"]')?.value, 1)
  })

  const applyCropState = (dialog, state) => {
    if (!dialog) return null
    const x = clamp(state.x, 0, 100)
    const y = clamp(state.y, 0, 100)
    const zoom = clamp(state.zoom, 1, 3)
    const img = dialog.querySelector("[data-photo-crop-preview]")
    const zoomInput = dialog.querySelector("[data-photo-crop-zoom]")
    const xInput = dialog.querySelector('[data-photo-crop-input="x"]')
    const yInput = dialog.querySelector('[data-photo-crop-input="y"]')
    const zoomField = dialog.querySelector('[data-photo-crop-input="zoom"]')
    const tx = (x - 50) * (zoom - 1)
    const ty = (y - 50) * (zoom - 1)

    if (img) {
      img.style.objectPosition = `${x}% ${y}%`
      img.style.transform = `translate(${tx}%, ${ty}%) scale(${zoom})`
    }
    if (xInput) xInput.value = x.toFixed(2)
    if (yInput) yInput.value = y.toFixed(2)
    if (zoomField) zoomField.value = zoom.toFixed(2)
    if (zoomInput && document.activeElement !== zoomInput) {
      zoomInput.value = String(zoom)
    }
    return {x, y, zoom}
  }

  const openCropDialog = (button) => {
    const scope = button.closest("#profile-picture") || document
    const dialog = scope.querySelector("[data-photo-crop-dialog]")
    if (!dialog) return
    const stage = dialog.querySelector("[data-photo-crop-stage]")
    if (!stage) return
    applyCropState(dialog, {
      x: parse(stage.dataset.cropX, 50),
      y: parse(stage.dataset.cropY, 50),
      zoom: parse(stage.dataset.cropZoom, 1)
    })
    if (typeof dialog.showModal === "function") {
      if (!dialog.open) dialog.showModal()
    } else {
      dialog.setAttribute("open", "")
    }
  }

  const closeCropDialog = (dialog) => {
    if (!dialog) return
    if (typeof dialog.close === "function") {
      if (dialog.open) dialog.close()
    } else {
      dialog.removeAttribute("open")
    }
  }

  document.addEventListener("click", (event) => {
    const target = event.target instanceof Element ? event.target : null
    if (!target) return

    const openButton = target.closest("[data-photo-crop-open]")
    if (openButton) {
      event.preventDefault()
      openCropDialog(openButton)
      return
    }

    const closeButton = target.closest("[data-photo-crop-close]")
    if (closeButton) {
      event.preventDefault()
      closeCropDialog(closeButton.closest("[data-photo-crop-dialog]"))
      return
    }

    const resetButton = target.closest("[data-photo-crop-reset]")
    if (resetButton) {
      event.preventDefault()
      applyCropState(resetButton.closest("[data-photo-crop-dialog]"), {x: 50, y: 50, zoom: 1})
    }
  })

  document.addEventListener(
    "input",
    (event) => {
      const target = event.target
      if (!(target instanceof Element)) return
      if (!target.matches("[data-photo-crop-zoom]")) return
      const dialog = target.closest("[data-photo-crop-dialog]")
      const state = dialogState(dialog)
      applyCropState(dialog, {x: state.x, y: state.y, zoom: parse(target.value, 1)})
    },
    true
  )

  document.addEventListener("keydown", (event) => {
    const stage =
      event.target instanceof Element ? event.target.closest("[data-photo-crop-stage]") : null
    if (!stage) return
    const deltas = {
      ArrowLeft: [-2, 0],
      ArrowRight: [2, 0],
      ArrowUp: [0, -2],
      ArrowDown: [0, 2]
    }
    const delta = deltas[event.key]
    if (!delta) return
    event.preventDefault()
    const dialog = stage.closest("[data-photo-crop-dialog]")
    const state = dialogState(dialog)
    applyCropState(dialog, {
      x: state.x + delta[0],
      y: state.y + delta[1],
      zoom: state.zoom
    })
  })

  let cropDrag = null

  document.addEventListener("pointerdown", (event) => {
    const stage =
      event.target instanceof Element ? event.target.closest("[data-photo-crop-stage]") : null
    if (!stage) return
    const dialog = stage.closest("[data-photo-crop-dialog]")
    if (!dialog) return
    event.preventDefault()
    const rect = stage.getBoundingClientRect()
    const state = dialogState(dialog)
    cropDrag = {
      pointerId: event.pointerId,
      stage,
      dialog,
      rect,
      startX: state.x,
      startY: state.y,
      zoom: state.zoom,
      clientX: event.clientX,
      clientY: event.clientY
    }
    stage.classList.add("is-dragging-crop")
    try {
      stage.setPointerCapture(event.pointerId)
    } catch (_error) {
      // Pointer capture is best-effort; document listeners still track it.
    }
  })

  document.addEventListener("pointermove", (event) => {
    if (!cropDrag || event.pointerId !== cropDrag.pointerId) return
    event.preventDefault()
    const factor = 100 / Math.max(1, cropDrag.zoom)
    const x =
      cropDrag.startX - ((event.clientX - cropDrag.clientX) / cropDrag.rect.width) * factor
    const y =
      cropDrag.startY - ((event.clientY - cropDrag.clientY) / cropDrag.rect.height) * factor
    applyCropState(cropDrag.dialog, {x, y, zoom: cropDrag.zoom})
  })

  const endCropDrag = (event) => {
    if (!cropDrag) return
    if (event.pointerId !== undefined && event.pointerId !== cropDrag.pointerId) return
    cropDrag.stage.classList.remove("is-dragging-crop")
    try {
      if (cropDrag.stage.hasPointerCapture(cropDrag.pointerId)) {
        cropDrag.stage.releasePointerCapture(cropDrag.pointerId)
      }
    } catch (_error) {
      // Ignore capture cleanup failures.
    }
    cropDrag = null
  }

  document.addEventListener("pointerup", endCropDrag)
  document.addEventListener("pointercancel", endCropDrag)
}

export function installPortfolio() {
  installRgbPickers()
  installPhotoCrop()
  installSpotlight()

  const grid = document.querySelector("[data-portfolio-grid]")
  if (!grid) return

  const cards = [...grid.querySelectorAll("[data-project-card]")]
  if (cards.length === 0) return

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
