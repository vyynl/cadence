// Shared interaction polish: pointer-origin highlight expansion, result swap
// transitions, flash auto-dismiss, drawer/dialog focus stability, and menu
// closing. The highlight is painted by CSS (assets/css/app.css); this module
// supplies the origin and a set-speed duration.
//
// Speed is fixed in pixels per millisecond, so small controls settle quickly
// and large cards expand calmly without exceeding a comfortable cap.

const HIGHLIGHT_SELECTOR = [
  ".hl",
  ".btn",
  ".nav-link",
  ".tab-link",
  ".chip",
  ".row-highlight",
  ".project-card",
  ".ledger-row",
  ".history-row",
  ".review-row",
  ".run-row",
  ".proposal-row",
  ".public-link",
  ".action-card"
].join(",")

const SELECTED_SELECTOR = [
  '[aria-pressed="true"]',
  '[aria-selected="true"]',
  '[aria-current="page"]',
  ".btn-active",
  ".is-selected"
].join(",")

const SPEED_PX_PER_MS = 0.65
const MIN_DURATION_MS = 220
const MAX_DURATION_MS = 640
const POINTER_INTENT_MS = 1600

const reducedMotion = () =>
  window.matchMedia &&
  window.matchMedia("(prefers-reduced-motion: reduce)").matches

const applyOrigin = (el, x, y) => {
  if (!el || !el.getBoundingClientRect) return
  if (reducedMotion()) return

  const rect = el.getBoundingClientRect()
  if (rect.width === 0 || rect.height === 0) return

  const originX = Math.min(Math.max(x, 0), rect.width)
  const originY = Math.min(Math.max(y, 0), rect.height)
  const farX = Math.max(originX, rect.width - originX)
  const farY = Math.max(originY, rect.height - originY)
  const radius = Math.ceil(Math.hypot(farX, farY))
  const duration = Math.min(
    MAX_DURATION_MS,
    Math.max(MIN_DURATION_MS, Math.round(radius / SPEED_PX_PER_MS))
  )

  el.style.setProperty("--hl-origin-x", `${Math.round(originX)}px`)
  el.style.setProperty("--hl-origin-y", `${Math.round(originY)}px`)
  el.style.setProperty("--hl-radius", `${radius}px`)
  el.style.setProperty("--hl-duration", `${duration}ms`)
}

const setOriginFromPoint = (el, clientX, clientY) => {
  if (!el || !el.getBoundingClientRect) return
  const rect = el.getBoundingClientRect()
  applyOrigin(el, clientX - rect.left, clientY - rect.top)
}

const setCenterOrigin = (el) => {
  if (!el || !el.getBoundingClientRect) return
  const rect = el.getBoundingClientRect()
  applyOrigin(el, rect.width / 2, rect.height / 2)
}

const highlightTarget = (target) => {
  if (!target || !target.closest) return null
  return target.closest(HIGHLIGHT_SELECTOR)
}

const isSelected = (el) => el.matches && el.matches(SELECTED_SELECTOR)

const interactiveNodeLink = (target) =>
  target && target.closest
    ? target.closest(
        ".dag-node-hit[data-node-id], .node-chart-node[data-node-id]"
      )
    : null

const setInteractiveNodeHovered = (link, hovered) => {
  if (!link) return
  const svg = link.closest("svg")
  const id = link.dataset.nodeId
  if (!svg || !id || typeof CSS === "undefined" || !CSS.escape) return

  if (link.classList.contains("dag-node-hit")) {
    const node = svg.querySelector(
      `.dag-node[data-node-id="${CSS.escape(id)}"]`
    )
    if (node) node.classList.toggle("is-hovered", hovered)
  }

  svg
    .querySelectorAll(".dag-edge[data-from], .node-chart-edge[data-from]")
    .forEach((edge) => {
      const connected =
        edge.dataset.from === id || edge.dataset.to === id
      edge.classList.toggle("is-active", hovered && connected)
    })
}

const observeSwapTargets = (root = document) => {
  root.querySelectorAll("[data-motion-swap]").forEach((el) => {
    if (el._cadenceSwapObserver) return

    const trigger = () => {
      if (reducedMotion()) return
      el.classList.remove("motion-swap")
      void el.offsetWidth
      el.classList.add("motion-swap")
    }

    el.addEventListener("animationend", (event) => {
      if (event.target === el) el.classList.remove("motion-swap")
    })

    const observer = new MutationObserver(trigger)
    observer.observe(el, {attributes: true, attributeFilter: ["data-view"]})
    el._cadenceSwapObserver = observer
  })
}

// Flash countdowns: auto-dismiss after the bar drains, pause while hovered or
// focused, and clear the server flash so a re-render cannot bring it back.
const flashStates = new WeakMap()

const flashDuration = (el) => {
  const value = Number.parseInt(el.dataset.flashDuration || "6000", 10)
  return Number.isFinite(value) ? Math.max(value, 1000) : 6000
}

const createFlashState = (el) => {
  let remaining = flashDuration(el)
  let startedAt = 0
  let timer = null
  const bar = el.querySelector(".flash-progress")

  const clear = () => {
    if (timer) clearTimeout(timer)
    timer = null
  }

  const dismiss = () => {
    clear()
    flashStates.delete(el)
    const close = el.querySelector("button[aria-label]")
    if (el.closest("[data-phx-main]") && close) {
      close.click()
    } else {
      el.hidden = true
    }
  }

  const schedule = () => {
    startedAt = Date.now()
    timer = setTimeout(dismiss, remaining)
  }

  const pause = () => {
    if (!timer) return
    clear()
    remaining = Math.max(remaining - (Date.now() - startedAt), 0)
    if (bar) bar.style.animationPlayState = "paused"
  }

  const resume = () => {
    if (timer || remaining <= 0) return
    if (bar) bar.style.animationPlayState = "running"
    schedule()
  }

  const reset = () => {
    clear()
    remaining = flashDuration(el)
    if (bar) {
      bar.style.animation = "none"
      void bar.offsetWidth
      bar.style.animation = ""
      bar.style.animationPlayState = "running"
    }
    schedule()
  }

  return {start: resume, pause, resume, reset, stop: clear}
}

const bindFlash = (el) => {
  if (flashStates.has(el) || el.dataset.flashAutoHide !== "true") return

  const state = createFlashState(el)
  flashStates.set(el, state)
  el.addEventListener("mouseenter", state.pause)
  el.addEventListener("mouseleave", state.resume)
  el.addEventListener("focusin", state.pause)
  el.addEventListener("focusout", (event) => {
    if (!el.contains(event.relatedTarget)) state.resume()
  })
  el.addEventListener("click", (event) => {
    state.stop()
    if (event.target.closest && event.target.closest("[data-flash-dismiss]")) {
      el.hidden = true
      flashStates.delete(el)
    }
  })
  state.start()
}

const scanFlashes = () => {
  document.querySelectorAll('[data-flash-auto-hide="true"]').forEach(bindFlash)
}

// Menus: native <details> dropdowns close on outside click and Escape.
const closeMenus = () => {
  document.querySelectorAll("details.dropdown[open]").forEach((details) => {
    details.open = false
  })
}

// Mobile More drawer: a native checkbox keeps paint instant (no server
// round-trip); this layer keeps aria state, focus return, Escape, and
// backdrop close coherent without relying on LiveView.
const moreDrawer = () => document.getElementById("more-drawer")

let drawerOpener = null

const syncMoreDrawer = () => {
  const input = moreDrawer()
  const panel = document.getElementById("more-drawer-panel")
  const open = Boolean(input && input.checked)

  if (panel) {
    panel.setAttribute("aria-hidden", open ? "false" : "true")
    if (open) {
      panel.removeAttribute("inert")
    } else {
      panel.setAttribute("inert", "")
    }
  }
  document
    .querySelectorAll("[data-more-toggle], [data-more-toggle-header]")
    .forEach((opener) =>
      opener.setAttribute("aria-expanded", open ? "true" : "false")
    )
}

const restoreDrawerFocus = () => {
  const fallback = document.querySelector("[data-more-toggle]")
  const opener =
    drawerOpener && drawerOpener.isConnected ? drawerOpener : fallback
  if (opener) opener.focus({preventScroll: true})
}

const openMoreDrawer = () => {
  const input = moreDrawer()
  if (!input) return
  input.checked = true
  syncMoreDrawer()
  const panel = document.getElementById("more-drawer-panel")
  const first = panel && panel.querySelector("a[href], button")
  if (first) first.focus({preventScroll: true})
}

const closeMoreDrawer = ({restoreFocus = true} = {}) => {
  const input = moreDrawer()
  if (!input || !input.checked) return
  const panel = document.getElementById("more-drawer-panel")
  const wasInside = panel && panel.contains(document.activeElement)
  input.checked = false
  syncMoreDrawer()
  if (restoreFocus && wasInside) restoreDrawerFocus()
}

// Native <dialog> drawers: JS.show does not call showModal, so bridge the
// open/close commands explicitly. The browser keeps the focus trap and Escape.
const closeDialog = (dialog) => {
  if (dialog.open) {
    dialog.close()
  } else if (dialog.matches(":modal")) {
    // A LiveView patch removed `open` while the dialog was still in the top
    // layer, so close() alone would no-op and leave the page inert.
    dialog.showModal()
    dialog.close()
  }
}

const watchDialog = (dialog) => {
  if (dialog._dialogBindings) return

  dialog._dialogBindings = true

  // LiveView patches leave `open` alone via JS.ignore_attributes/1, so a
  // native close (backdrop click or Escape) is final. Treat any click outside
  // the modal box as a backdrop click and close once, explicitly.
  dialog.addEventListener("click", (event) => {
    if (!dialog.open) return

    const box = dialog.querySelector(":scope > .modal-box")
    if (box && box.contains(event.target)) return

    event.preventDefault()
    closeDialog(dialog)
  })
}

const centerSelectedDagNode = () => {
  const scroll = document.querySelector(
    '[data-dag-scroll][data-dag-orientation="horizontal"]'
  )
  if (!scroll) return

  const selected = scroll.querySelector('.dag-node-hit[aria-current="true"]')
  if (!selected) return

  const nodeRect = selected.getBoundingClientRect()
  const scrollRect = scroll.getBoundingClientRect()
  const delta =
    nodeRect.left + nodeRect.width / 2 - (scrollRect.left + scrollRect.width / 2)

  if (Math.abs(delta) > 8) scroll.scrollLeft += delta
}

const measureSiteHeader = () => {
  const header = document.querySelector(".site-header")
  if (!header) return

  const apply = () => {
    const height = Math.ceil(header.getBoundingClientRect().height)
    if (height > 0) {
      document.documentElement.style.setProperty(
        "--site-header-height",
        `${height}px`
      )
    }
  }

  apply()

  if (typeof ResizeObserver !== "undefined" && !header._cadenceHeaderObserver) {
    const observer = new ResizeObserver(apply)
    observer.observe(header)
    header._cadenceHeaderObserver = observer
  }
}

export function installUiPolish() {
  let hoverTarget = null
  let lastPointer = null

  const rememberPointer = (event) => {
    lastPointer = {x: event.clientX, y: event.clientY, at: Date.now()}
  }

  const applySelectedOrigin = (el) => {
    if (!el || !el.getBoundingClientRect) return
    if (
      lastPointer &&
      Date.now() - lastPointer.at <= POINTER_INTENT_MS &&
      !reducedMotion()
    ) {
      setOriginFromPoint(el, lastPointer.x, lastPointer.y)
    } else {
      setCenterOrigin(el)
    }
  }

  document.addEventListener(
    "pointerover",
    (event) => {
      if (event.pointerType === "touch") return
      const el = highlightTarget(event.target)
      if (!el) return
      if (el === hoverTarget && el.style.getPropertyValue("--hl-origin-x"))
        return
      hoverTarget = el
      rememberPointer(event)
      setOriginFromPoint(el, event.clientX, event.clientY)
    },
    {passive: true}
  )

  document.addEventListener(
    "pointerout",
    (event) => {
      const el = highlightTarget(event.target)
      if (el && !el.contains(event.relatedTarget)) hoverTarget = null
    },
    {passive: true}
  )

  document.addEventListener(
    "pointerdown",
    (event) => {
      const el = highlightTarget(event.target)
      if (!el) return
      rememberPointer(event)
      setOriginFromPoint(el, event.clientX, event.clientY)
    },
    {capture: true, passive: true}
  )

  document.addEventListener("pointerover", (event) => {
    const link = interactiveNodeLink(event.target)
    if (link) setInteractiveNodeHovered(link, true)
  })

  document.addEventListener("pointerout", (event) => {
    const link = interactiveNodeLink(event.target)
    if (link && !link.contains(event.relatedTarget)) {
      setInteractiveNodeHovered(link, false)
    }
  })

  document.addEventListener("focusin", (event) => {
    const link = interactiveNodeLink(event.target)
    if (link) setInteractiveNodeHovered(link, true)
  })

  document.addEventListener("focusout", (event) => {
    const link = interactiveNodeLink(event.target)
    if (link && !link.contains(event.relatedTarget)) {
      setInteractiveNodeHovered(link, false)
    }
  })

  document.addEventListener("focusin", (event) => {
    const el = highlightTarget(event.target)
    if (el) {
      lastPointer = null
      setCenterOrigin(el)
    }
  })

  document.addEventListener("keydown", (event) => {
    if (
      event.key !== "Enter" &&
      event.key !== " " &&
      event.key !== "Spacebar"
    )
      return
    const el = highlightTarget(event.target)
    if (el) {
      lastPointer = null
      setCenterOrigin(el)
    }
  })

  const bindSwaps = () => observeSwapTargets(document)

  document.addEventListener("DOMContentLoaded", bindSwaps)
  window.addEventListener("phx:page-loading-stop", bindSwaps)
  bindSwaps()

  // LiveView patches can replace a toggled/selected element or change its
  // pressed attribute. Re-apply the pointer origin so selected highlights do
  // not snap back to a center-origin animation.
  new MutationObserver((mutations) => {
    for (const mutation of mutations) {
      if (mutation.type === "attributes") {
        const el = mutation.target
        if (
          el.nodeType === 1 &&
          el.matches &&
          el.matches(HIGHLIGHT_SELECTOR) &&
          isSelected(el)
        ) {
          applySelectedOrigin(el)
        }
        continue
      }

      mutation.addedNodes.forEach((node) => {
        if (node.nodeType !== 1) return
        if (node.matches && node.matches("[data-motion-swap]")) {
          observeSwapTargets(node.parentElement || document)
        } else if (node.querySelector && node.querySelector("[data-motion-swap]")) {
          observeSwapTargets(node)
        }
        const selected =
          node.matches && node.matches(SELECTED_SELECTOR)
            ? [node]
            : node.querySelectorAll
              ? [...node.querySelectorAll(SELECTED_SELECTOR)]
              : []
        selected.forEach((el) => {
          const target = highlightTarget(el)
          if (target) applySelectedOrigin(target)
        })
      })
    }
  }).observe(document.body, {
    childList: true,
    subtree: true,
    attributes: true,
    attributeFilter: ["aria-pressed", "aria-selected", "aria-current", "class"]
  })

  // Flash auto-dismiss and drawer/dialog/menu controls.
  document.addEventListener("DOMContentLoaded", () => {
    measureSiteHeader()
    centerSelectedDagNode()
    scanFlashes()
    syncMoreDrawer()
  })
  window.addEventListener("phx:page-loading-stop", () => {
    measureSiteHeader()
    centerSelectedDagNode()
    scanFlashes()
    syncMoreDrawer()
  })
  window.addEventListener("resize", measureSiteHeader)
  measureSiteHeader()
  centerSelectedDagNode()

  document.addEventListener(
    "wheel",
    (event) => {
      if (event.defaultPrevented || event.ctrlKey) return
      const scroll =
        event.target instanceof Element
          ? event.target.closest(
              '[data-dag-scroll][data-dag-orientation="horizontal"]'
            )
          : null
      if (!scroll || scroll.scrollWidth <= scroll.clientWidth) return
      if (Math.abs(event.deltaY) <= Math.abs(event.deltaX)) return

      const before = scroll.scrollLeft
      scroll.scrollLeft += event.deltaY
      if (scroll.scrollLeft !== before) event.preventDefault()
    },
    {passive: false}
  )

  new MutationObserver((mutations) => {
    const changed = new Set()
    for (const mutation of mutations) {
      const node =
        mutation.target.nodeType === 1
          ? mutation.target
          : mutation.target.parentElement
      const flash =
        node && node.closest
          ? node.closest('[data-flash-auto-hide="true"]')
          : null
      if (flash) changed.add(flash)
    }
    changed.forEach((el) => flashStates.get(el)?.reset())
    scanFlashes()
  }).observe(document.body, {
    childList: true,
    subtree: true,
    characterData: true
  })

  // More drawer events. The trigger is a native label for the hidden checkbox,
  // so clicks work without any server round-trip (and on script-free token
  // pages); this layer syncs aria state, focus, Escape, and focus return.
  window.addEventListener("phx:open-more", openMoreDrawer)
  window.addEventListener("phx:close-more", () => closeMoreDrawer())
  document.addEventListener("change", (event) => {
    if (!event.target || event.target.id !== "more-drawer") return
    syncMoreDrawer()
    const panel = document.getElementById("more-drawer-panel")
    if (event.target.checked) {
      const first = panel && panel.querySelector("a[href], button")
      if (first) window.setTimeout(() => first.focus({preventScroll: true}), 0)
    } else if (
      panel &&
      (panel.contains(document.activeElement) ||
        document.activeElement === document.body ||
        document.activeElement === null)
    ) {
      restoreDrawerFocus()
    }
  })
  document.addEventListener(
    "click",
    (event) => {
      if (!(event.target instanceof Element)) return
      const opener = event.target.closest(
        "[data-more-toggle], [data-more-toggle-header]"
      )
      if (opener) drawerOpener = opener
    },
    true
  )
  document.addEventListener("keydown", (event) => {
    if (event.key !== "Enter" && event.key !== " " && event.key !== "Spacebar")
      return
    const toggle = event.target.closest && event.target.closest("[data-more-toggle]")
    if (!toggle) return
    const input = moreDrawer()
    if (!input) return
    event.preventDefault()
    input.click()
  })

  window.addEventListener("phx:close-menus", closeMenus)

  document.addEventListener("click", (event) => {
    if (!(event.target instanceof Element)) return
    document
      .querySelectorAll("details.dropdown[open]")
      .forEach((details) => {
        if (!details.contains(event.target)) details.open = false
      })
  })

  document.addEventListener("keydown", (event) => {
    if (event.key !== "Escape") return
    closeMenus()
    closeMoreDrawer()
  })

  window.addEventListener("phx:open-dialog", (event) => {
    const dialog = document.getElementById(event.detail.id)
    if (!dialog) return
    watchDialog(dialog)
    if (!dialog.open) dialog.showModal()
  })

  window.addEventListener("phx:close-dialog", (event) => {
    const dialog = document.getElementById(event.detail.id)
    if (!dialog) return
    closeDialog(dialog)
  })

  // A navigation starts with a clean overlay state; an editor, menu or drawer
  // left open on the previous page must not linger on the next one.
  window.addEventListener("phx:page-loading-start", () => {
    document.querySelectorAll("dialog").forEach((dialog) => closeDialog(dialog))
    closeMoreDrawer({restoreFocus: false})
    closeMenus()
  })
}
