defmodule Cadence.Shared.Ignore do
  @moduledoc """
  Shared `CAD_IGNORE` basename/glob matching semantics.

  The daemon's snapshot builder and the server's retroactive snapshot filters
  use the same rules: literal names and `*`/`?` globs match a path segment at
  any depth, and `.git` is always ignored.
  """

  @always_ignored [".git"]
  @max_patterns 500
  @max_pattern_length 200

  @type matcher :: {:literal, String.t()} | {:pattern, Regex.t()}

  @doc "Maximum number of stored ignore patterns."
  @spec max_patterns() :: pos_integer()
  def max_patterns, do: @max_patterns

  @doc "Maximum length of one ignore pattern."
  @spec max_pattern_length() :: pos_integer()
  def max_pattern_length, do: @max_pattern_length

  @doc """
  Normalize ignore patterns for storage and comparison.

  Keeps binary entries, trims surrounding whitespace, drops blanks, deduplicates,
  and sorts so the result is deterministic.
  """
  @spec normalize(list()) :: [String.t()]
  def normalize(patterns) when is_list(patterns) do
    patterns
    |> Enum.filter(&is_binary/1)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
    |> Enum.sort()
  end

  def normalize(_patterns), do: []

  @doc """
  Normalize and bound patterns for daemon/server sync.

  Drops entries longer than #{@max_pattern_length} characters and caps the
  sorted set at #{@max_patterns} entries so a local config or a union across
  daemons cannot fail project provisioning.
  """
  @spec normalize_bounded(list()) :: [String.t()]
  def normalize_bounded(patterns) when is_list(patterns) do
    patterns
    |> normalize()
    |> Enum.filter(&(String.length(&1) <= @max_pattern_length))
    |> Enum.take(@max_patterns)
  end

  def normalize_bounded(_patterns), do: []

  @doc "Compile patterns once for repeated name checks."
  @spec compile([String.t()] | term()) :: [matcher()]
  def compile(patterns) when is_list(patterns), do: Enum.map(patterns, &matcher/1)
  def compile(_patterns), do: []

  @doc "Whether a single path segment is ignored (including `.git`)."
  @spec ignored_name?(String.t(), [matcher()]) :: boolean()
  def ignored_name?(name, matchers) when is_binary(name) and is_list(matchers) do
    name in @always_ignored or Enum.any?(matchers, &matches?(&1, name))
  end

  @doc "Whether any segment of a slash-separated path is ignored."
  @spec ignored_path?(String.t() | nil, [matcher()]) :: boolean()
  def ignored_path?(path, matchers) when is_binary(path) and is_list(matchers) do
    path
    |> String.split("/", trim: true)
    |> Enum.any?(&ignored_name?(&1, matchers))
  end

  def ignored_path?(_path, _matchers), do: false

  defp matcher(pattern) when is_binary(pattern) do
    if String.contains?(pattern, ["*", "?"]) do
      source =
        pattern
        |> Regex.escape()
        |> String.replace("\\*", ".*")
        |> String.replace("\\?", ".")

      {:pattern, Regex.compile!("^" <> source <> "$")}
    else
      {:literal, pattern}
    end
  end

  defp matcher(pattern), do: {:literal, pattern}

  defp matches?({:literal, name}, target), do: name == target
  defp matches?({:pattern, regex}, target), do: Regex.match?(regex, target)
end
