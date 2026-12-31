defmodule Cadence.ServerWeb.PortfolioHTML do
  @moduledoc """
  Templates for the public portfolio. The dashboard markup itself lives in
  `Cadence.ServerWeb.Components.Portfolio` so the Studio preview shares it.
  """

  use Cadence.ServerWeb, :html

  alias Cadence.ServerWeb.Components.Portfolio

  embed_templates "portfolio_html/*"
end
