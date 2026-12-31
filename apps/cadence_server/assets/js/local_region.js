// Same-page LiveView patch bloom: node/file selection, breadcrumbs, pagers and
// other patches refresh only their declared region instead of the whole
// document. The region's height eases between the old and new layout (so the
// page below moves continuously instead of jumping), while a soft radial wash
// blooms from the click point. No cloned snapshot is overlaid, so old and new
// content can never stack or pop in and out.
//
// While a patch is in flight the target's height/overflow are pinned through a
// class + custom property on <html>, which LiveView never patches. Putting the
// pin inline on the region itself does not survive the DOM patch: LiveView
// rewrites that style attribute, the layout collapses early, and the browser
// clamps window.scrollY before the reveal runs. A subtree MutationObserver
// watches for the actual content update, including async_result patches that
// land after phx:page-loading-stop, and retargets the height animation when
// more content arrives mid-flight.
const reducedMotion = () =>
  window.matchMedia &&
  window.matchMedia("(prefers-reduced-motion: reduce)").matches

const POINTER_INTENT_MS = 1600
const COMPLETE_TIMEOUT_MS = 4000
const NO_MUTATION_TIMEOUT_MS = 600
const DURATION_MS = 480
const PIN_CLASS = "local-region-pinning"
const PIN_VAR = "--local-pin-height"
const BLOOM_CLASS = "local-region-blooming"

const easeInOutCubic = (progress) =>
  progress < 0.5
    ? 4 * progress * progress * progress
    : 1 - Math.pow(-2 * progress + 2, 3) / 2

export function createLocalRegionBloom() {
  let lastClick = null
  let active = null

  const rememberClick = (event) => {
    if (!(event.target instanceof Element)) return
    lastClick = {
      target: event.target,
      x: event.clientX,
      y: event.clientY,
      at: Date.now(),
      keyboard: event.detail === 0
    }
  }

  const targetFor = (click) => {
    if (click && click.target) {
      const closest = click.target.closest("[data-local-vt-target]")
      if (closest) return closest
    }

    return document.querySelector("[data-local-vt-target]")
  }

  const pinHeight = (height) => {
    document.documentElement.style.setProperty(PIN_VAR, `${height}px`)
    document.documentElement.classList.add(PIN_CLASS)
  }

  const unpin = () => {
    document.documentElement.classList.remove(PIN_CLASS)
    document.documentElement.style.removeProperty(PIN_VAR)
  }

  const clearBloom = () => {
    const root = document.documentElement
    root.classList.remove(BLOOM_CLASS)
    root.style.removeProperty("--local-bloom-x")
    root.style.removeProperty("--local-bloom-y")
  }

  const cleanup = (state) => {
    if (!state) return
    if (active === state) active = null
    if (state.observer) {
      state.observer.disconnect()
      state.observer = null
    }
    if (state.timeout) window.clearTimeout(state.timeout)
    if (state.graceTimeout) window.clearTimeout(state.graceTimeout)
    if (state.revealFrame) window.cancelAnimationFrame(state.revealFrame)
    if (state.frame) window.cancelAnimationFrame(state.frame)
    unpin()
    clearBloom()
  }

  const bloom = (state) => {
    const root = document.documentElement
    const {point} = state
    root.style.setProperty("--local-bloom-x", `${point.x}px`)
    root.style.setProperty("--local-bloom-y", `${point.y}px`)
    root.classList.remove(BLOOM_CLASS)
    void root.offsetWidth
    root.classList.add(BLOOM_CLASS)
  }

  // Measure the region's natural height without the pin. Restore the reader's
  // scroll offset and the current pin in the same task so the temporary layout
  // can never paint or clamp the page.
  const measureNatural = (state) => {
    const {target} = state
    const scrollX = window.scrollX
    const scrollY = window.scrollY
    unpin()
    const natural = target.getBoundingClientRect().height
    pinHeight(state.currentHeight)
    if (window.scrollX !== scrollX || window.scrollY !== scrollY) {
      window.scrollTo(scrollX, scrollY)
    }
    return natural
  }

  const tick = (state, now) => {
    if (active !== state) return
    const progress = Math.min((now - state.start) / DURATION_MS, 1)
    const eased = easeInOutCubic(progress)
    const height =
      state.fromHeight + (state.toHeight - state.fromHeight) * eased
    state.currentHeight = height
    pinHeight(height)

    if (progress < 1) {
      state.frame = window.requestAnimationFrame((next) => tick(state, next))
    } else {
      state.frame = null
      state.currentHeight = state.toHeight
      pinHeight(state.toHeight)
      cleanup(state)
    }
  }

  const animateTo = (state, natural) => {
    if (state.timeout) {
      window.clearTimeout(state.timeout)
      state.timeout = null
    }
    if (state.graceTimeout) {
      window.clearTimeout(state.graceTimeout)
      state.graceTimeout = null
    }

    bloom(state)

    if (Math.abs(natural - state.currentHeight) < 0.5) {
      if (state.frame) {
        window.cancelAnimationFrame(state.frame)
        state.frame = null
      }
      state.fromHeight = state.currentHeight
      state.toHeight = state.currentHeight
      state.timeout = window.setTimeout(
        () => cleanup(state),
        DURATION_MS + 40
      )
      return
    }

    state.fromHeight = state.currentHeight
    state.toHeight = natural
    state.start = performance.now()
    if (!state.frame) {
      state.frame = window.requestAnimationFrame((now) => tick(state, now))
    }
  }

  const reveal = (state) => {
    if (!state || state.phase !== "pending") return
    if (!state.target || !state.target.isConnected) {
      cleanup(state)
      return
    }
    state.phase = "animating"
    if (state.graceTimeout) {
      window.clearTimeout(state.graceTimeout)
      state.graceTimeout = null
    }
    animateTo(state, measureNatural(state))
  }

  const scheduleUpdate = (state) => {
    if (active !== state || state.revealFrame) return
    state.revealFrame = window.requestAnimationFrame(() => {
      state.revealFrame = null
      if (active !== state) return
      if (state.phase === "pending") {
        reveal(state)
      } else {
        animateTo(state, measureNatural(state))
      }
    })
  }

  const begin = () => {
    if (reducedMotion()) return
    if (active) cleanup(active)

    const click =
      lastClick && Date.now() - lastClick.at <= POINTER_INTENT_MS
        ? lastClick
        : null
    const target = targetFor(click)
    if (!target || !target.isConnected) return

    const rect = target.getBoundingClientRect()
    if (rect.width === 0 || rect.height === 0) return

    const point =
      click && !click.keyboard
        ? {
            x: Math.min(Math.max(click.x - rect.left, 0), rect.width),
            y: Math.min(Math.max(click.y - rect.top, 0), rect.height)
          }
        : {x: rect.width / 2, y: rect.height / 2}

    const state = {
      phase: "pending",
      stopSeen: false,
      mutated: false,
      target,
      point,
      observer: null,
      timeout: null,
      graceTimeout: null,
      revealFrame: null,
      frame: null,
      start: 0,
      fromHeight: rect.height,
      toHeight: rect.height,
      currentHeight: rect.height
    }

    state.observer = new MutationObserver((records) => {
      if (active !== state || records.length === 0) return
      state.mutated = true
      if (state.stopSeen) scheduleUpdate(state)
    })
    state.observer.observe(target, {
      childList: true,
      subtree: true,
      characterData: true
    })

    pinHeight(rect.height)
    active = state

    state.timeout = window.setTimeout(() => {
      state.timeout = null
      if (active !== state) return
      if (state.phase === "pending") reveal(state)
      else cleanup(state)
    }, COMPLETE_TIMEOUT_MS)
  }

  const install = () => {
    document.addEventListener("click", rememberClick, {
      capture: true,
      passive: true
    })

    window.addEventListener("phx:before-navigate", (event) => {
      const detail = event.detail || {}
      if (!detail.patch) return
      begin()
    })

    window.addEventListener("phx:page-loading-start", (event) => {
      const detail = event.detail || {}
      if (detail.kind !== "patch") return
      if (!active) begin()
    })

    window.addEventListener("phx:page-loading-stop", () => {
      const state = active
      if (!state) return
      state.stopSeen = true
      if (state.observer) {
        if (state.observer.takeRecords().length > 0) state.mutated = true
      }
      if (state.phase !== "pending") return
      if (state.mutated) {
        scheduleUpdate(state)
      } else if (!state.graceTimeout) {
        // Async assigns can update after the patch response; keep the pin
        // until the content actually mutates, with a short fallback so a
        // no-op patch still settles and blooms.
        state.graceTimeout = window.setTimeout(() => {
          state.graceTimeout = null
          if (active === state && state.phase === "pending") {
            scheduleUpdate(state)
          }
        }, NO_MUTATION_TIMEOUT_MS)
      }
    })

    window.addEventListener("pagehide", () => {
      if (active) cleanup(active)
    })
  }

  return {install}
}
