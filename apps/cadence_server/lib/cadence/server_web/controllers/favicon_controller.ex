defmodule Cadence.ServerWeb.FaviconController do
  @moduledoc """
  Serves the SVG mark for `/favicon.svg` and `/favicon.ico`.

  The mark's fill follows the saved Portfolio Studio palette/custom accent
  (spec §7.8). Colors come only from validated palette constants or a
  server-validated `#rrggbb` value; the site title is escaped by HEEx.
  """

  use Cadence.ServerWeb, :controller

  alias Cadence.Server.PortfolioSettings

  def index(conn, _params), do: serve_svg(conn)

  def svg(conn, _params), do: serve_svg(conn)

  defp serve_svg(conn) do
    settings = PortfolioSettings.current()
    color = PortfolioSettings.palette_color(settings)

    conn
    |> put_resp_content_type("image/svg+xml")
    |> put_resp_header("cache-control", "public, max-age=60")
    |> put_view(Cadence.ServerWeb.FaviconHTML)
    |> render("mark.html", color: color, title: settings.site_title)
  end
end
