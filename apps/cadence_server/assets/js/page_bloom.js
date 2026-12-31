// Page navigation bloom: reuses the theme-wave View Transition defined in
// assets/css/app.css. A View Transition starts when a navigation begins and is
// held open until LiveView patches the destination, so the outgoing page stays
// up until the bloom overtakes it. Ordinary LiveView updates (forms, node
// selection, toggles) never get wrapped as page changes.

const STORAGE_KEY = "cadence:page-bloom-origin"
const POINTER_INTENT_MS = 1600
const COMPLETE_TIMEOUT_MS = 4000

const reducedMotion = () =>
  window.matchMedia &&
  window.matchMedia("(prefers-reduced-motion: reduce)").matches

const normalizeHref = (value) => {
  try {
    return new URL(value, window.location.href).href
  } catch (_error) {
    return value
  }
}

const setWaveOrigin = (origin) => {
  const radius = Math.hypot(
    Math.max(origin.x, window.innerWidth - origin.x),
    Math.max(origin.y, window.innerHeight - origin.y)
  )

  document.documentElement.style.setProperty("--theme-wave-x", `${origin.x}px`)
  document.documentElement.style.setProperty("--theme-wave-y", `${origin.y}px`)
  document.documentElement.style.setProperty(
    "--theme-wave-radius",
    `${Math.ceil(radius)}px`
  )
}

export function createPageBloom() {
  let lastPointer = null
  let lastHref = window.location.href
  let active = null

  const rememberPointer = (event) => {
    lastPointer = {x: event.clientX, y: event.clientY, at: Date.now()}
    try {
      sessionStorage.setItem(
        STORAGE_KEY,
        JSON.stringify({x: lastPointer.x, y: lastPointer.y})
      )
    } catch (_error) {
      // Private modes can refuse storage; live navigation still uses memory.
    }
  }

  const navigationOrigin = () => {
    if (lastPointer && Date.now() - lastPointer.at <= POINTER_INTENT_MS) {
      return {x: lastPointer.x, y: lastPointer.y}
    }
    return {x: window.innerWidth / 2, y: window.innerHeight / 2}
  }

  const cleanup = (state) => {
    if (!state || active !== state) return
    active = null
    document.documentElement.classList.remove("page-bloom-vt")
    if (state.timeout) window.clearTimeout(state.timeout)
  }

  const reveal = (state) => {
    if (!state || state.resolved) return
    state.resolved = true
    lastHref = window.location.href

    if (state.resolveUpdate) {
      const resolve = state.resolveUpdate
      state.resolveUpdate = null
      resolve()
    }
  }

  const supersede = () => {
    if (!active) return true
    if (!active.resolved) return false

    const previous = active
    active = null
    if (previous.timeout) window.clearTimeout(previous.timeout)
    if (
      previous.transition &&
      typeof previous.transition.skipTransition === "function"
    ) {
      try {
        previous.transition.skipTransition()
      } catch (_error) {
        // Already finished; nothing to skip.
      }
    }
    return true
  }

  const begin = () => {
    if (
      reducedMotion() ||
      typeof document.startViewTransition !== "function" ||
      !supersede()
    ) {
      return
    }

    setWaveOrigin(navigationOrigin())
    document.documentElement.classList.add("page-bloom-vt")

    const state = {
      resolved: false,
      resolveUpdate: null,
      timeout: null,
      transition: null
    }

    try {
      const transition = document.startViewTransition(() => {
        return new Promise((resolve) => {
          if (state.resolved) {
            resolve()
          } else {
            state.resolveUpdate = resolve
          }
        })
      })

      state.transition = transition
      active = state

      if (transition && transition.finished) {
        transition.finished.then(
          () => cleanup(state),
          () => cleanup(state)
        )
      } else {
        cleanup(state)
      }

      state.timeout = window.setTimeout(
        () => reveal(state),
        COMPLETE_TIMEOUT_MS
      )
    } catch (_error) {
      document.documentElement.classList.remove("page-bloom-vt")
      if (active === state) cleanup(state)
    }
  }

  const install = () => {
    document.addEventListener("pointerdown", rememberPointer, {
      capture: true,
      passive: true
    })

    // View Transition snapshots swallow hit-testing while a page or theme wave
    // plays. Route taps on the fixed header and bottom tabs through their
    // controls so navigation never feels frozen during the bloom.
    const chromeTargetAt = (x, y) => {
      const selector = [
        "header a[href]",
        "header button",
        "header summary",
        "nav.bottom-nav a[href]"
      ].join(", ")

      let match = null
      for (const el of document.querySelectorAll(selector)) {
        if (el.disabled || el.getAttribute("aria-disabled") === "true") continue
        if (el.closest("[inert], dialog:not([open])")) continue
        const rect = el.getBoundingClientRect()
        if (rect.width === 0 || rect.height === 0) continue
        if (x < rect.left || x > rect.right || y < rect.top || y > rect.bottom)
          continue
        match = el
      }
      return match
    }

    document.addEventListener(
      "click",
      (event) => {
        if (
          event.target !== document.documentElement &&
          event.target !== document.body
        )
          return

        const target = chromeTargetAt(event.clientX, event.clientY)
        if (!target) return

        event.preventDefault()
        event.stopImmediatePropagation()
        target.click()
      },
      true
    )

    const accelerated = new WeakMap()

    const accelerateOnInput = () => {
      if (typeof window.cadenceAccelerateThemeWave === "function") {
        window.cadenceAccelerateThemeWave()
        return
      }

      const root = document.documentElement
      const bloomActive =
        (active && active.resolved) ||
        root.classList.contains("page-bloom-vt")
      if (!bloomActive) return
      if (typeof document.getAnimations !== "function") return

      const now = performance.now()
      for (const animation of document.getAnimations()) {
        if (animation.playState !== "running") continue
        if (animation.animationName !== "theme-wave") continue

        const timing =
          animation.effect && animation.effect.getComputedTiming
            ? animation.effect.getComputedTiming()
            : null
        const duration =
          timing && Number.isFinite(timing.duration) ? timing.duration : 700
        const current = Number(animation.currentTime) || 0
        const remaining = Math.max(0, duration - current)
        if (remaining <= 150) continue

        const deadline = accelerated.get(animation) || now + 150
        accelerated.set(animation, deadline)
        const wallRemaining = Math.max(1, deadline - now)
        animation.playbackRate = Math.max(1, remaining / wallRemaining)
      }
    }

    for (const eventName of [
      "wheel",
      "touchmove",
      "pointerdown",
      "keydown",
      "input",
      "click"
    ]) {
      window.addEventListener(eventName, accelerateOnInput, {
        capture: true,
        passive: true
      })
    }

    window.addEventListener("phx:before-navigate", (event) => {
      const detail = event.detail || {}
      if (!detail.href) return

      // Same-page LiveView patches get a local region bloom in
      // local_region.js; only real page navigations bloom the full page.
      if (detail.patch) return

      const target = normalizeHref(detail.href)
      if (!detail.pop && target === normalizeHref(lastHref)) return

      begin()
    })

    window.addEventListener("phx:server-navigate", (event) => {
      const detail = event.detail || {}
      if (!detail.to) return
      if (normalizeHref(detail.to) === normalizeHref(lastHref)) return

      begin()
    })

    window.addEventListener("phx:page-loading-start", (event) => {
      const detail = event.detail || {}
      // Only redirects/other-view navigations get the full-page bloom;
      // patches are handled locally in local_region.js.
      if (detail.kind !== "redirect") return
      if (detail.to && normalizeHref(detail.to) === normalizeHref(lastHref))
        return

      begin()
    })

    window.addEventListener("phx:page-loading-stop", () => {
      if (active) reveal(active)
      lastHref = window.location.href
    })

    // Safety net if a navigation is interrupted without page-loading-stop.
    window.addEventListener("pagehide", () => {
      if (active) cleanup(active)
    })
  }

  return {install}
}
