defmodule Cadence.ServerWeb.Markdown do
  @moduledoc """
  Sanitized server-side Markdown rendering for portfolio Note blocks.

  Mirrors the public README/Markdown file pipeline: raw HTML is disabled,
  MDEx's default sanitizer runs, fenced code blocks highlight with Lumis
  light/dark themes, and headings are demoted so the page keeps one `h1`.
  """

  @spec to_html(String.t() | nil) :: String.t()
  def to_html(nil), do: ""

  def to_html(markdown) when is_binary(markdown) do
    case MDEx.to_html(markdown,
           extension: [autolink: true, strikethrough: true, table: true, tasklist: true],
           render: [unsafe: false],
           syntax_highlight: [
             engine: :lumis,
             opts: [
               formatter:
                 {:html_multi_themes,
                  themes: [light: "github_light", dark: "github_dark"],
                  default_theme: "light-dark()"}
             ]
           ],
           sanitize: MDEx.Document.default_sanitize_options()
         ) do
      {:ok, html} -> demote_headings(html)
      {:error, _reason} -> "<p>Markdown could not be rendered.</p>"
    end
  end

  def to_html(_other), do: ""

  @doc "Demote Markdown `h1` headings to `h2` without touching other content."
  @spec demote_headings(String.t()) :: String.t()
  def demote_headings(html) when is_binary(html) do
    html
    |> String.replace("<h1", "<h2")
    |> String.replace("</h1>", "</h2>")
  end

  def demote_headings(_html), do: ""
end
