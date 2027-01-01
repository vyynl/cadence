defmodule Cadence.ServerWeb.PortfolioController do
  @moduledoc """
  Public portfolio index.
  """

  use Cadence.ServerWeb, :controller

  alias Cadence.Server.{Portfolio, PortfolioSettings, ProfilePhotos}
  alias Cadence.ServerWeb.Metadata

  def index(conn, params) do
    settings = PortfolioSettings.current()
    projects = Portfolio.list_projects(viewer: conn.assigns[:current_user])
    starred = Enum.filter(projects, & &1.project.starred)
    spotlight = select_spotlight(starred, params["project"])
    avatar = ProfilePhotos.summary(settings.profile_user_id)

    render(conn, :index,
      page_title: settings.site_title,
      page_description: "A portfolio of local-first project histories.",
      canonical_url: Metadata.canonical("/"),
      active_nav: :portfolio,
      projects: projects,
      spotlight: spotlight,
      settings: settings,
      avatar: avatar
    )
  end

  defp select_spotlight([], _slug), do: nil

  defp select_spotlight(projects, slug) when is_binary(slug) do
    Enum.find(projects, &(&1.project.slug == slug)) || hd(projects)
  end

  defp select_spotlight(projects, _slug), do: hd(projects)
end
