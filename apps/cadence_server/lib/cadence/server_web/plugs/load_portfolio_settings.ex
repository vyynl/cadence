defmodule Cadence.ServerWeb.Plugs.LoadPortfolioSettings do
  @moduledoc """
  Assigns the saved Portfolio Studio settings (safe fallback to defaults) for
  every browser-pipeline request, so layouts, controller pages, error pages,
  and LiveView dead renders share one theme/branding source.
  """

  import Plug.Conn

  alias Cadence.Server.PortfolioSettings

  def init(opts), do: opts

  def call(conn, _opts) do
    settings = PortfolioSettings.current()

    conn
    |> assign(:portfolio_settings, settings)
    |> assign(:portfolio_palette_css, PortfolioSettings.theme_css(settings))
  end
end
