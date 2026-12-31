defmodule Cadence.ServerWeb.PortfolioHTML do
  @moduledoc """
  Templates and view helpers for the public portfolio.
  """

  use Cadence.ServerWeb, :html

  alias Cadence.ServerWeb.Components.{Core, NodeChart}
  alias Cadence.ServerWeb.Presentation

  embed_templates "portfolio_html/*"

  @flag_priority [:broken, :"in-progress", :sandbox, :functioning, :imported]

  defp latest_flag_class(nil), do: "flag-unknown"

  defp latest_flag_class(node) do
    flag = Enum.find(@flag_priority, &(&1 in (node.flags || [])))
    "flag-#{flag || "unknown"}"
  end

  defp activity_timestamp(%{created_at: %DateTime{} = datetime}, _project) do
    DateTime.to_unix(datetime)
  end

  defp activity_timestamp(_latest, %{created_at: %DateTime{} = datetime}) do
    DateTime.to_unix(datetime)
  end

  defp activity_timestamp(_latest, _project), do: 0

  defp project_month(%DateTime{} = datetime), do: Calendar.strftime(datetime, "%b %Y")
  defp project_month(_other), do: "—"
end
