defmodule Cadence.Shared.LLM.CommitMessage do
  @moduledoc """
  Prompt building and response guardrails for AI-generated commit messages
  (spec §5.5).

  Pure functions with no I/O except `build_prompt/1`, which reads the prompt
  template from `cadence_shared/priv/prompts/commit_message.txt`. The parser
  clamps the suggested flag so the AI can never auto-promote a node to
  `functioning` (spec §3.1).
  """

  alias Cadence.Shared.UTF8

  @flag_atoms %{
    "functioning" => :functioning,
    "in-progress" => :"in-progress",
    "broken" => :broken
  }

  @default_flag :"in-progress"
  @truncated_marker "\n... (truncated)"

  @doc """
  Builds the full prompt by injecting `diff_text` into the prompt template.
  """
  @spec build_prompt(String.t()) :: String.t()
  def build_prompt(diff_text) when is_binary(diff_text) do
    template_path = Application.app_dir(:cadence_shared, "priv/prompts/commit_message.txt")

    template_path
    |> File.read!()
    |> String.replace("{{diff}}", diff_text)
  end

  @doc """
  Parses an LLM response into `{:ok, %{summary, flag, details}}` or
  `{:error, reason}`. A missing/blank summary is a hard failure; an absent or
  unrecognized flag yields `flag: nil` (callers apply the default).
  """
  @spec parse(String.t()) ::
          {:ok, %{summary: String.t(), flag: atom() | nil, details: [String.t()]}}
          | {:error, atom()}
  def parse(text) when is_binary(text) do
    lines =
      text
      |> String.split(~r/\r?\n/)
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))

    case extract_field(lines, "SUMMARY:") do
      nil ->
        {:error, :missing_summary}

      "" ->
        {:error, :missing_summary}

      summary ->
        {:ok,
         %{
           summary: summary,
           flag: parse_flag(extract_field(lines, "FLAG:")),
           details: extract_details(lines)
         }}
    end
  end

  @doc """
  Clamps a suggested flag so the AI can never promote a node to `functioning`
  (spec §3.1). `functioning` collapses to `in-progress`; anything unrecognized
  falls back to `in-progress`.
  """
  @spec clamp_flag(atom() | nil) :: :"in-progress" | :broken
  def clamp_flag(:functioning), do: @default_flag
  def clamp_flag(flag) when flag in [:"in-progress", :broken], do: flag
  def clamp_flag(_), do: @default_flag

  @doc """
  Renders the final human-facing message from a parsed result: the summary on
  its own line, followed by detail bullets when present.
  """
  @spec render(map()) :: String.t()
  def render(%{summary: summary, details: details}) do
    case details do
      [] -> summary
      details -> Enum.join([summary, "" | Enum.map(details, &"- #{&1}")], "\n")
    end
  end

  @doc """
  Renders a list of `GitStore.diff_trees/3` change maps into prompt text:
  a `A`/`M`/`D` path list, with new content inlined for added/modified files.

  When `max_bytes` is an integer, the **total** rendered diff is capped to at
  most that many bytes (valid UTF-8, with a trailing truncation marker when
  cut), and each individual file content is bounded by the same budget before
  the total cap. Non-UTF-8 or NUL-containing content and non-UTF-8 paths are
  replaced with placeholders so the prompt is always encodable as JSON.
  """
  @spec diff_to_text([map()], non_neg_integer() | nil) :: String.t()
  def diff_to_text(changes, max_bytes \\ nil)

  def diff_to_text(changes, max_bytes)
      when is_list(changes) and is_integer(max_bytes) and max_bytes >= 0 do
    text =
      changes
      |> Enum.map(&render_change(&1, max_bytes))
      |> Enum.join("\n\n")

    truncate_with_marker(text, max_bytes)
  end

  def diff_to_text(changes, _max_bytes) when is_list(changes) do
    changes
    |> Enum.map(&render_change(&1, nil))
    |> Enum.join("\n\n")
  end

  defp render_change(%{path: path, status: :added, new_content: content}, max_bytes) do
    ["A #{render_path(path)}", render_content(content, max_bytes)] |> Enum.join("\n")
  end

  defp render_change(%{path: path, status: :modified, new_content: content}, max_bytes) do
    ["M #{render_path(path)}", render_content(content, max_bytes)] |> Enum.join("\n")
  end

  defp render_change(%{path: path, status: :deleted}, _max_bytes) do
    "D #{render_path(path)}"
  end

  defp render_path(path) when is_binary(path) do
    if String.valid?(path), do: path, else: "(binary path, #{byte_size(path)} bytes)"
  end

  defp render_path(path), do: inspect(path)

  # The prompt is JSON-encoded for the LLM API, so raw non-UTF-8 bytes (a PNG,
  # a compiled artifact, ...) would crash the request encoder. NUL bytes are
  # also treated as binary even when the bytes happen to be valid UTF-8.
  defp render_content(content, max_bytes) when is_binary(content) do
    if UTF8.binary?(content) do
      "(binary file, #{byte_size(content)} bytes)"
    else
      truncate(content, max_bytes)
    end
  end

  defp render_content(content, _max_bytes), do: content

  defp truncate(content, max_bytes) when is_binary(content) and is_integer(max_bytes) do
    if byte_size(content) > max_bytes do
      UTF8.truncate(content, max_bytes) <> @truncated_marker
    else
      content
    end
  end

  defp truncate(content, _max_bytes), do: content

  defp truncate_with_marker(content, max_bytes) when byte_size(content) <= max_bytes, do: content

  defp truncate_with_marker(content, max_bytes) do
    marker = @truncated_marker

    if byte_size(marker) >= max_bytes do
      UTF8.truncate(marker, max_bytes)
    else
      UTF8.truncate(content, max_bytes - byte_size(marker)) <> marker
    end
  end

  defp extract_field(lines, prefix) do
    case Enum.find(lines, &String.starts_with?(&1, prefix)) do
      nil -> nil
      line -> line |> String.replace_prefix(prefix, "") |> String.trim()
    end
  end

  defp parse_flag(nil), do: nil
  defp parse_flag(""), do: nil
  defp parse_flag(flag), do: Map.get(@flag_atoms, flag)

  defp extract_details(lines) do
    lines
    |> Enum.drop_while(&(not String.starts_with?(&1, "DETAIL:")))
    |> Enum.drop(1)
    |> Enum.filter(&String.starts_with?(&1, "-"))
    |> Enum.map(&(&1 |> String.replace_prefix("-", "") |> String.trim()))
  end
end
