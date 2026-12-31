defmodule Cadence.ServerWeb.FaviconHTML do
  @moduledoc """
  Template for the dynamic palette-driven favicon SVG (spec §7.8).
  """

  use Cadence.ServerWeb, :html

  embed_templates "favicon_html/*"
end
