// Cadence browser application bundle. The production build bundles Phoenix,
// Phoenix LiveView, and the local interaction modules from umbrella deps with
// esbuild; there is no Node/npm toolchain in the app itself.
import "phoenix_html"
import {Socket} from "phoenix"
import {LiveSocket} from "phoenix_live_view"
import {installUiPolish} from "./ui_polish"
import {installPortfolio} from "./portfolio"
import {createPageBloom} from "./page_bloom"
import {createLocalRegionBloom} from "./local_region"

const csrfToken = document
  .querySelector("meta[name='csrf-token']")
  ?.getAttribute("content")

const liveSocket = new LiveSocket("/live", Socket, {
  params: {_csrf_token: csrfToken}
})

installUiPolish()
installPortfolio()
createPageBloom().install()
createLocalRegionBloom().install()
liveSocket.connect()

window.liveSocket = liveSocket
