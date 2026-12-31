defmodule Cadence.ServerWeb.Layouts do
  @moduledoc """
  Server-rendered layouts for the web UI.

  Portfolio settings are normally assigned by the browser-pipeline plug or the
  LiveView auth mount. Error pages rendered outside the pipeline fall back here
  through the same safe loader, so a database problem never breaks an error
  page.
  """

  use Cadence.ServerWeb, :html

  alias Cadence.Server.PortfolioSettings
  alias Cadence.ServerWeb.Components.{Core, Shell}

  embed_templates "layouts/*"

  @doc "The current Portfolio Studio settings, safe for controller/error layouts."
  def portfolio_settings(assigns) do
    assigns[:portfolio_settings] || PortfolioSettings.current()
  end

  @doc "Inline palette CSS for the active settings (nil for the default cobalt)."
  def portfolio_palette_css(assigns) do
    assigns[:portfolio_palette_css] || PortfolioSettings.theme_css(portfolio_settings(assigns))
  end

  @doc "The configured site title, falling back to Cadence."
  def site_title(assigns), do: portfolio_settings(assigns).site_title
end
