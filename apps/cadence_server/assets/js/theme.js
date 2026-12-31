// Early theme initializer and light/dark toggle.
//
// Loaded synchronously in <head> only when the layout loads app scripts, so
// the stored preference (or the OS preference) is applied before first paint.
// Token pages deliberately load no scripts and follow the OS preference through
// DaisyUI's prefersdark theme.
(() => {
  "use strict"

  const STORAGE_KEY = "cadence:theme"
  const BLOOM_KEY = "cadence:page-bloom-origin"
  const POINTER_INTENT_MS = 1600
  const THEME_COLORS = {light: "#f4f5f7", dark: "#151618"}

  const reducedMotion = () =>
    window.matchMedia &&
    window.matchMedia("(prefers-reduced-motion: reduce)").matches

  // Remember that this document arrived through an in-app navigation so
  // hidden intro states (DAG draw, card/item reveals) stay in their final
  // state for the whole document lifetime. Removing a temporary suppression
  // when the View Transition ended used to restart those animations and read
  // as a flicker.
  const ARRIVAL_KEY = "cadence:vt-arrival"
  const arrive = () => document.documentElement.classList.add("vt-arrival")

  const markNavigation = () => {
    try {
      sessionStorage.setItem(ARRIVAL_KEY, "1")
    } catch (_error) {
      // Storage can be unavailable in private modes; referrer still helps.
    }
  }

  const sameOriginReferrer = () => {
    try {
      return (
        document.referrer !== "" &&
        new URL(document.referrer).origin === window.location.origin
      )
    } catch (_error) {
      return false
    }
  }

  try {
    const flagged = sessionStorage.getItem(ARRIVAL_KEY) === "1"
    sessionStorage.removeItem(ARRIVAL_KEY)
    if (flagged || sameOriginReferrer()) arrive()
  } catch (_error) {
    if (sameOriginReferrer()) arrive()
  }

  window.cadenceMarkNavigation = markNavigation

  document.addEventListener(
    "click",
    (event) => {
      if (event.defaultPrevented || event.button !== 0) return
      if (event.metaKey || event.ctrlKey || event.shiftKey || event.altKey)
        return
      const target =
        event.target instanceof Element
          ? event.target.closest(
              "a[href], area[href], [data-project-card]"
            )
          : null
      if (!target) return
      if (target.target === "_blank" || target.hasAttribute("download")) return
      const href = target.getAttribute("href")
      if (href && (href.startsWith("#") || href.startsWith("javascript:")))
        return
      markNavigation()
    },
    true
  )

  document.addEventListener(
    "submit",
    (event) => {
      if (event.target instanceof HTMLFormElement) markNavigation()
    },
    true
  )

  window.addEventListener("pageswap", (event) => {
    if (event.viewTransition) markNavigation()
  })

  const normalizeTheme = (theme) => (theme === "dark" ? "dark" : "light")

  const storedTheme = () => {
    try {
      const saved = localStorage.getItem(STORAGE_KEY)
      if (saved === "light" || saved === "dark") return saved
    } catch (_error) {
      // Private modes can refuse storage; fall back to the OS preference.
    }
    return null
  }

  const osTheme = () => {
    if (
      window.matchMedia &&
      window.matchMedia("(prefers-color-scheme: dark)").matches
    ) {
      return "dark"
    }
    return "light"
  }

  const syncMeta = (theme) => {
    const meta =
      document.getElementById("theme-color-meta") ||
      document.querySelector('meta[name="theme-color"]:not([media])')
    if (meta) meta.setAttribute("content", THEME_COLORS[normalizeTheme(theme)])
  }

  const syncButtons = () => {
    const current =
      document.documentElement.getAttribute("data-theme") === "dark"
        ? "dark"
        : "light"

    document.querySelectorAll("[data-theme-option]").forEach((button) => {
      const active = button.dataset.themeOption === current
      button.setAttribute("aria-pressed", active ? "true" : "false")
    })
  }

  const applyTheme = (theme, persist) => {
    const next = normalizeTheme(theme)

    if (persist) {
      try {
        localStorage.setItem(STORAGE_KEY, next)
      } catch (_error) {
        // Storage is best-effort; the applied theme is still immediate.
      }
    }

    document.documentElement.setAttribute("data-theme", next)
    syncMeta(next)
    syncButtons()
  }

  // Apply before the stylesheet paints. A stored choice beats the OS default.
  applyTheme(storedTheme() || osTheme(), false)

  let lastPointer = null
  let activeTransition = null
  let queuedRequest = null

  const rememberPointer = (event) => {
    lastPointer = {x: event.clientX, y: event.clientY, at: Date.now()}
    try {
      sessionStorage.setItem(
        BLOOM_KEY,
        JSON.stringify({x: lastPointer.x, y: lastPointer.y})
      )
    } catch (_error) {
      // The in-memory pointer still drives the live interaction.
    }
  }

  const originFor = (target) => {
    if (
      lastPointer &&
      Date.now() - lastPointer.at <= POINTER_INTENT_MS
    ) {
      return {x: lastPointer.x, y: lastPointer.y}
    }

    if (target && typeof target.getBoundingClientRect === "function") {
      const rect = target.getBoundingClientRect()
      return {x: rect.left + rect.width / 2, y: rect.top + rect.height / 2}
    }

    return {x: window.innerWidth / 2, y: window.innerHeight / 2}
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

  const setTheme = (theme, origin) => {
    if (activeTransition) {
      queuedRequest = {theme, origin}
      return
    }

    const next = normalizeTheme(theme)
    const current = document.documentElement.getAttribute("data-theme")
    const canWave =
      origin &&
      typeof document.startViewTransition === "function" &&
      !reducedMotion() &&
      current !== next

    const apply = () => applyTheme(next, true)

    if (!canWave) {
      apply()
      return
    }

    setWaveOrigin(origin)

    try {
      const transition = document.startViewTransition(apply)
      activeTransition = transition || {finished: Promise.resolve()}

      const finish = () => {
        activeTransition = null
        if (queuedRequest) {
          const request = queuedRequest
          queuedRequest = null
          setTheme(request.theme, request.origin)
        }
      }

      if (activeTransition.finished && activeTransition.finished.finally) {
        activeTransition.finished.finally(finish)
      } else {
        finish()
      }
    } catch (_error) {
      activeTransition = null
      apply()
    }
  }

  document.addEventListener(
    "pointerdown",
    (event) => {
      rememberPointer(event)
    },
    {capture: true, passive: true}
  )

  document.addEventListener("click", (event) => {
    const target =
      event.target && event.target.closest
        ? event.target.closest("[data-theme-option]")
        : null
    if (!target) return

    const theme = target.dataset.themeOption
    if (theme !== "light" && theme !== "dark") return

    event.preventDefault()
    setTheme(theme, originFor(target))
  })

  window.addEventListener("storage", (event) => {
    if (event.key !== STORAGE_KEY) return
    if (event.newValue !== "light" && event.newValue !== "dark") return
    applyTheme(event.newValue, false)
  })

  if (window.matchMedia) {
    const media = window.matchMedia("(prefers-color-scheme: dark)")
    if (media.addEventListener) {
      media.addEventListener("change", () => {
        if (!storedTheme()) applyTheme(osTheme(), false)
      })
    }
  }

  const syncButtonsOnReady = () => syncButtons()
  document.addEventListener("DOMContentLoaded", syncButtonsOnReady)
  window.addEventListener("phx:page-loading-stop", syncButtonsOnReady)
  window.addEventListener("phx:set-theme", () => window.setTimeout(syncButtons, 0))

  new MutationObserver(syncButtons).observe(document.documentElement, {
    attributes: true,
    attributeFilter: ["data-theme"]
  })

  // Full document navigations use the browser's cross-document View
  // Transition when available. Set the wave origin before first paint; the
  // pagereveal handler marks the transition active for the acceleration
  // helper. Never clip the new document's content as a fallback: without a
  // View Transition the destination should simply render normally instead of
  // flashing a blank content area while the old page is already gone.
  try {
    const storedOrigin = sessionStorage.getItem(BLOOM_KEY)
    sessionStorage.removeItem(BLOOM_KEY)
    const saved = storedOrigin ? JSON.parse(storedOrigin) : null
    const valid = saved && Number.isFinite(saved.x) && Number.isFinite(saved.y)
    const origin = valid
      ? saved
      : {x: window.innerWidth / 2, y: window.innerHeight / 2}

    if (!reducedMotion()) {
      setWaveOrigin(origin)

      const clearBloom = () =>
        document.documentElement.classList.remove("page-bloom-vt")

      window.addEventListener("pagereveal", (event) => {
        if (!event.viewTransition) return
        arrive()
        document.documentElement.classList.add("page-bloom-vt")
        if (event.viewTransition.finished) {
          event.viewTransition.finished.then(clearBloom, clearBloom)
        } else {
          window.setTimeout(clearBloom, 4000)
        }
      })
    }
  } catch (_error) {
    document.documentElement.classList.remove("page-bloom-vt")
  }

  // Accelerate any running theme-wave animation to finish within ~150ms when
  // the user provides input while it is playing. This covers the theme toggle,
  // LiveView page bloom, and cross-document navigations (page_bloom.js reuses
  // this helper when present).
  const accelerated = new WeakMap()

  const accelerateThemeWave = () => {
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

  window.cadenceAccelerateThemeWave = accelerateThemeWave

  for (const eventName of [
    "wheel",
    "touchmove",
    "pointerdown",
    "keydown",
    "input",
    "click"
  ]) {
    window.addEventListener(eventName, accelerateThemeWave, {
      capture: true,
      passive: true
    })
  }
})()
