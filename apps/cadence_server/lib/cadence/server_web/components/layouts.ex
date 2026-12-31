defmodule Cadence.ServerWeb.Layouts do
  @moduledoc """
  Server-rendered layouts for the web UI.
  """

  use Cadence.ServerWeb, :html

  alias Cadence.ServerWeb.Components.{Core, Shell}

  embed_templates "layouts/*"
end
