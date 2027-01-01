defmodule Cadence.ServerWeb.SearchController do
  @moduledoc """
  JSON autocomplete endpoint for the global header search.

  All filtering, redaction, quarantine, and ranking live in
  `Cadence.Server.Search`; this controller only adds presentation strings and
  URL-safe paths. Responses are `no-store` and the route suppresses request
  logging because queries can contain user-entered text.
  """

  use Cadence.ServerWeb, :controller

  alias Cadence.Server.Search
  alias Cadence.ServerWeb.Presentation

  def suggest(conn, params) do
    result = Search.suggest(params["q"], viewer: conn.assigns[:current_user])

    conn
    |> put_resp_header("cache-control", "no-store")
    |> json(%{
      query: result.query,
      terms: result.terms,
      lang_filter: result.lang_filter,
      groups: Enum.map(result.groups, &format_group/1)
    })
  end

  defp format_group(group) do
    %{
      kind: group.kind,
      label: group.label,
      items: group.items |> Enum.map(&format_item/1) |> Enum.reject(&is_nil/1)
    }
  end

  defp format_item(%{type: "project"} = item) do
    count = item.node_count || 0

    %{
      type: "project",
      title: item.title,
      subtitle: "/#{item.slug}",
      meta: "#{count} #{if count == 1, do: "node", else: "nodes"}",
      url: "/p/#{item.slug}"
    }
  end

  defp format_item(%{type: "node"} = item) do
    age =
      case item.created_at do
        %DateTime{} = created_at -> Presentation.age(created_at)
        _other -> nil
      end

    meta =
      [Presentation.format_flags(item.flags, item.pinned), age]
      |> Enum.reject(&(&1 in [nil, ""]))
      |> Enum.join(" · ")

    %{
      type: "node",
      title: blank_message(item.message),
      subtitle: "#{item.project_name} · /#{item.project_slug}",
      meta: meta,
      flag: item.flag && Atom.to_string(item.flag),
      url: "/p/#{item.project_slug}/n/#{item.id}"
    }
  end

  defp format_item(%{type: "content"} = item) do
    %{
      type: "content",
      title: item.path,
      subtitle: "#{item.project_name} · /#{item.project_slug}",
      meta: item.language,
      language: item.language,
      snippet: item.snippet,
      url:
        "/p/#{item.project_slug}/n/#{item.node_id}/blob/" <>
          encode_path(item.path)
    }
  end

  defp format_item(%{type: "language"} = item) do
    %{
      type: "language",
      title: item.name,
      subtitle:
        "#{item.file_count} #{if item.file_count == 1, do: "file", else: "files"} · " <>
          "#{item.project_count} #{if item.project_count == 1, do: "project", else: "projects"}",
      meta: "Filter files",
      query: item.query
    }
  end

  defp format_item(_other), do: nil

  defp blank_message(message) do
    case String.trim(message || "") do
      "" -> "(no message)"
      trimmed -> trimmed
    end
  end

  defp encode_path(path) do
    path
    |> String.split("/", trim: true)
    |> Enum.map_join("/", &URI.encode/1)
  end
end
