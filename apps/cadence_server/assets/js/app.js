// Cadence browser application bundle. The production build bundles Phoenix,
// Phoenix LiveView, and the local interaction modules from umbrella deps with
// esbuild; there is no Node/npm toolchain in the app itself.
import "phoenix_html"
import {Socket} from "phoenix"
import {LiveSocket} from "phoenix_live_view"
import {installUiPolish} from "./ui_polish"
import {installPortfolio, installStudioBlocks} from "./portfolio"
import {installSiteSearch} from "./search"
import {createPageBloom} from "./page_bloom"
import {createLocalRegionBloom} from "./local_region"

const csrfToken = document
  .querySelector("meta[name='csrf-token']")
  ?.getAttribute("content")

const Hooks = {
  PortfolioStudioBlocks: {
    mounted() {
      this.cleanup = installStudioBlocks(this.el, (rows) =>
        this.pushEvent("reorder_blocks", {rows})
      )
    },
    destroyed() {
      if (this.cleanup) this.cleanup()
    }
  },
  ReviewDiff: {
    mounted() {
      this.scrollToTarget()
    },
    updated() {
      this.scrollToTarget()
    },
    scrollToTarget() {
      const file = this.el.dataset.reviewFile || ""
      const line = this.el.dataset.scrollLine || "first-change"
      const key = `${file}:${line}`
      if (this.lastScrollKey === key) return

      const target =
        this.el.querySelector('[data-target-line="true"]') ||
        this.el.querySelector(".diff-line-add, .diff-line-del")

      if (!target) return
      this.lastScrollKey = key

      const top =
        target.getBoundingClientRect().top -
        this.el.getBoundingClientRect().top +
        this.el.scrollTop
      const reduced =
        window.matchMedia &&
        window.matchMedia("(prefers-reduced-motion: reduce)").matches

      this.el.scrollTo({
        top: Math.max(top - Math.max(this.el.clientHeight * 0.3, 24), 0),
        behavior: reduced ? "auto" : "smooth"
      })
    }
  }
}

const liveSocket = new LiveSocket("/live", Socket, {
  params: {_csrf_token: csrfToken},
  hooks: Hooks
})

installUiPolish()
installPortfolio()
installSiteSearch()
createPageBloom().install()
createLocalRegionBloom().install()
liveSocket.connect()

window.liveSocket = liveSocket
