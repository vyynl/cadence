defmodule Cadence.Server.Search do
  @moduledoc """
  Public global search for the header finder.

  Searches four public result families: projects, session nodes, preview
  snapshot files (paths, languages, and redacted contents), and languages.
  Ranking is a deterministic fuzzy subsequence/substring score in Elixir; the
  workspace is bounded so a keystroke cannot walk an unbounded history.

  Content results are built only from each project's preview node. Before any
  content index is exposed, the full snapshot is scanned with
  `PublicContent.quarantine?/1` and `Portfolio.scan_limits/0`; quarantined or
  unverifiable snapshots contribute no paths or snippets. Sensitive paths are
  filtered, binary files skipped, and matching text is redacted before it can
  be returned in a snippet. Mutable incident isolation is checked on every
  request outside the immutable snapshot cache.
  """

  import Ecto.Query

  alias Cadence.Server.{
    Incidents,
    Portfolio,
    ProjectGit,
    PublicContent,
    Repo,
    SearchCache
  }

  alias Cadence.Shared.{GitStore, Node, Project}

  @max_query_chars 120
  @max_terms 6
  @recent_node_window 300
  @matching_node_limit 60
  @content_project_limit 12
  @max_index_docs 600
  @max_doc_chars 40_000
  @max_index_bytes 1_000_000

  @language_defs [
    %{name: "Elixir", slug: "elixir", exts: ~w(.ex .exs .eex .heex .leex)},
    %{name: "JavaScript", slug: "javascript", exts: ~w(.js .jsx .mjs .cjs)},
    %{name: "TypeScript", slug: "typescript", exts: ~w(.ts .tsx)},
    %{name: "Markdown", slug: "markdown", exts: ~w(.md .markdown .mdown .mkd .mdx)},
    %{name: "JSON", slug: "json", exts: ~w(.json)},
    %{name: "CSS", slug: "css", exts: ~w(.css .scss .sass)},
    %{name: "HTML", slug: "html", exts: ~w(.html .htm)},
    %{name: "YAML", slug: "yaml", exts: ~w(.yml .yaml)},
    %{name: "TOML", slug: "toml", exts: ~w(.toml)},
    %{name: "SQL", slug: "sql", exts: ~w(.sql)},
    %{name: "Shell", slug: "shell", exts: ~w(.sh .bash .zsh .fish)},
    %{name: "Python", slug: "python", exts: ~w(.py)},
    %{name: "Rust", slug: "rust", exts: ~w(.rs)},
    %{name: "Go", slug: "go", exts: ~w(.go)},
    %{name: "Ruby", slug: "ruby", exts: ~w(.rb)},
    %{name: "Java", slug: "java", exts: ~w(.java)},
    %{name: "C", slug: "c", exts: ~w(.c .h)},
    %{name: "C++", slug: "cpp", exts: ~w(.cc .cpp .cxx .hpp .hh)},
    %{name: "Lua", slug: "lua", exts: ~w(.lua)},
    %{name: "Nix", slug: "nix", exts: ~w(.nix)},
    %{name: "Dockerfile", slug: "dockerfile", exts: []},
    %{name: "Makefile", slug: "makefile", exts: []}
  ]

  @language_by_ext @language_defs
                   |> Enum.flat_map(fn spec ->
                     Enum.map(spec.exts, &{&1, spec})
                   end)
                   |> Map.new()

  @language_by_basename %{
    "dockerfile" => Enum.find(@language_defs, &(&1.slug == "dockerfile")),
    "makefile" => Enum.find(@language_defs, &(&1.slug == "makefile"))
  }

  @flag_priority [:broken, :"in-progress", :sandbox, :functioning, :imported]

  @doc """
  Return grouped autocomplete results for `query`.

  Empty queries return the most recently active projects and sessions so the
  finder is useful immediately on focus. Supports `lang:<slug>` / `language:<slug>`
  to filter file results by language. The result is plain data safe to encode
  as JSON; the controller adds presentation formatting and URLs.
  """
  @spec suggest(term(), keyword()) :: %{
          query: String.t(),
          terms: [String.t()],
          lang_filter: String.t() | nil,
          groups: [%{kind: String.t(), label: String.t(), items: [map()]}]
        }
  def suggest(query, opts \\ []) do
    raw = normalize_query(query)
    {terms, lang_filter} = parse_query(raw)
    limit = normalize_limit(opts[:limit])
    entries = Portfolio.list_projects(viewer: opts[:viewer])

    # A language filter may stand alone; otherwise every term must be at least
    # two characters so single-letter queries cannot flood every field via a
    # substring match.
    terms = if lang_filter, do: Enum.reject(terms, &(String.length(&1) < 2)), else: terms

    cond do
      raw == "" ->
        recent_groups(entries, limit)

      is_nil(lang_filter) and (terms == [] or Enum.any?(terms, &(String.length(&1) < 2))) ->
        %{query: raw, terms: terms, lang_filter: nil, groups: []}

      true ->
        groups =
          [
            project_group(entries, terms, limit),
            node_group(entries, raw, terms, limit),
            content_group(entries, terms, lang_filter, limit),
            language_group(entries, terms, lang_filter, limit)
          ]
          |> Enum.reject(&is_nil/1)

        %{query: raw, terms: terms, lang_filter: lang_filter, groups: groups}
    end
  end

  @doc "Detect the display language name for a repository path, or `nil`."
  @spec language_for(String.t()) :: String.t() | nil
  def language_for(path) when is_binary(path) do
    basename = path |> Path.basename() |> String.downcase()

    case Map.get(@language_by_basename, basename) do
      nil ->
        case Map.get(@language_by_ext, path |> Path.extname() |> String.downcase()) do
          nil -> nil
          spec -> spec.name
        end

      spec ->
        spec.name
    end
  end

  def language_for(_path), do: nil

  @doc "The normalized slug for a language name, or `nil` when unknown."
  @spec language_slug(String.t() | nil) :: String.t() | nil
  def language_slug(nil), do: nil

  def language_slug(name) when is_binary(name) do
    name = String.downcase(String.trim(name))

    Enum.find_value(@language_defs, fn spec ->
      if String.downcase(spec.name) == name or spec.slug == name, do: spec.slug
    end)
  end

  @doc false
  def fuzzy_score(term, text) when is_binary(term) and is_binary(text) do
    match_score(term, text)
  end

  # A precise, case-insensitive matcher. Substring matches score high; otherwise
  # a typo-tolerant match is allowed only within a single word (so "greet" can
  # match "greeter" but never "guard the session watcher").
  defp match_score(term, text) do
    term = term |> String.trim() |> String.downcase()
    text = String.downcase(to_string(text || ""))

    cond do
      term == "" ->
        nil

      true ->
        case :binary.match(text, term) do
          {index, length} ->
            1000 - min(index, 200) * 2 + prefix_bonus(index) + boundary_bonus(text, index) +
              min(length, 24) * 4

          :nomatch ->
            word_subsequence_score(term, text)
        end
    end
  end

  defp prefix_bonus(0), do: 140
  defp prefix_bonus(_index), do: 0

  defp word_subsequence_score(term, text) do
    if String.length(term) < 3 do
      nil
    else
      term_chars = String.graphemes(term)

      text
      |> String.split(~r/[^a-z0-9]+/)
      |> Enum.reject(&(&1 == ""))
      |> Enum.map(fn word ->
        cond do
          String.length(word) < String.length(term) ->
            nil

          String.length(word) - String.length(term) > 4 ->
            nil

          true ->
            case subsequence_score(term_chars, String.graphemes(word)) do
              nil ->
                nil

              _score ->
                gap = String.length(word) - String.length(term)
                400 - gap * 30 + if(String.starts_with?(word, term), do: 80, else: 0)
            end
        end
      end)
      |> Enum.reject(&is_nil/1)
      |> case do
        [] -> nil
        scores -> Enum.max(scores)
      end
    end
  end

  defp boundary_bonus(_text, 0), do: 180

  defp boundary_bonus(text, index) do
    char = binary_part(text, index - 1, 1)

    if char in [" ", "/", "_", "-", ".", "@", ":"], do: 90, else: 0
  end

  defp subsequence_score(needle_chars, text_chars) do
    result =
      Enum.reduce_while(needle_chars, {0, -1}, fn char, {score, last} ->
        start = max(last + 1, 0)

        case find_char(text_chars, char, start) do
          nil ->
            {:halt, :nomatch}

          index ->
            consecutive? = index == last + 1
            boundary? = index == 0 or boundary_char?(Enum.at(text_chars, index - 1))

            gain =
              18 + if(consecutive?, do: 26, else: 0) + if(boundary?, do: 30, else: 0) -
                min(index, 80)

            {:cont, {score + gain, index}}
        end
      end)

    case result do
      :nomatch -> nil
      {score, _last} -> score
    end
  end

  defp find_char(chars, char, start) do
    chars
    |> Enum.drop(start)
    |> Enum.find_index(&(&1 == char))
    |> case do
      nil -> nil
      offset -> start + offset
    end
  end

  defp boundary_char?(char), do: char in [" ", "/", "_", "-", ".", "@", ":"]

  defp normalize_query(query) when is_binary(query) do
    query
    |> String.replace(~r/[\x00-\x1f\x7f]/, " ")
    |> String.slice(0, @max_query_chars)
    |> String.trim()
  end

  defp normalize_query(_query), do: ""

  defp normalize_limit(value) when is_integer(value) and value > 0, do: min(value, 12)
  defp normalize_limit(_value), do: 6

  defp parse_query(""), do: {[], nil}

  defp parse_query(raw) do
    tokens = raw |> String.split(~r/\s+/, trim: true) |> Enum.map(&String.downcase/1)

    {lang, remaining} =
      Enum.reduce(tokens, {nil, []}, fn token, {lang, terms} ->
        cond do
          String.starts_with?(token, "lang:") ->
            value = String.trim_leading(token, "lang:")
            {if(value == "", do: lang, else: language_slug(value) || sanitize_lang(value)), terms}

          String.starts_with?(token, "language:") ->
            value = String.trim_leading(token, "language:")
            {if(value == "", do: lang, else: language_slug(value) || sanitize_lang(value)), terms}

          true ->
            {lang, [token | terms]}
        end
      end)

    {remaining |> Enum.reverse() |> Enum.take(@max_terms), lang}
  end

  defp sanitize_lang(value) do
    value
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9+#_-]/, "")
  end

  defp recent_groups(entries, limit) do
    projects =
      entries
      |> Enum.take(limit)
      |> Enum.map(&project_item(&1.project, &1.node_count))

    nodes =
      entries
      |> Enum.flat_map(fn entry ->
        Enum.map(entry.recent_nodes || [], fn node ->
          node_item(node, entry.project)
        end)
      end)
      |> Enum.sort_by(& &1.created_at, {:desc, DateTime})
      |> Enum.take(limit)

    groups =
      [
        group("projects", "Recent projects", projects),
        group("nodes", "Recent sessions", nodes)
      ]
      |> Enum.reject(&is_nil/1)

    %{query: "", terms: [], lang_filter: nil, groups: groups}
  end

  defp project_group(entries, terms, limit) do
    items =
      entries
      |> Enum.map(fn entry ->
        score = rank_terms(terms, [{entry.project.name, 3.0}, {entry.project.slug, 2.0}])
        if score, do: {score, project_item(entry.project, entry.node_count)}
      end)
      |> Enum.reject(&is_nil/1)
      |> Enum.sort_by(fn {score, item} -> {-score, item.slug} end)
      |> Enum.take(limit)
      |> Enum.map(&elem(&1, 1))

    group("projects", "Projects", items)
  end

  defp node_group(entries, raw_query, terms, limit) do
    project_by_id = Map.new(entries, fn entry -> {entry.project.id, entry.project} end)

    nodes =
      entries
      |> Enum.map(& &1.project.id)
      |> candidate_nodes(raw_query)
      |> Enum.map(fn node ->
        project = Map.fetch!(project_by_id, node.project_id)
        message = PublicContent.redact_message(node.message) || ""
        flags = node.flags || []
        pin = if node.pinned, do: "pinned", else: ""
        flag_text = Enum.map_join(flags, " ", &Atom.to_string/1)

        score =
          rank_terms(terms, [
            {message, 3.0},
            {project.name, 1.0},
            {project.slug, 1.0},
            {flag_text, 0.5},
            {pin, 0.3}
          ])

        if score do
          {score, node_item(node, project, message)}
        end
      end)
      |> Enum.reject(&is_nil/1)
      |> Enum.sort_by(fn {score, item} -> {-score, item.created_at, item.id} end)
      |> Enum.take(limit)
      |> Enum.map(&elem(&1, 1))

    group("nodes", "Sessions", nodes)
  end

  defp candidate_nodes([], _raw_query), do: []

  defp candidate_nodes(project_ids, raw_query) do
    recent =
      Repo.all(
        from(n in Node,
          where: n.project_id in ^project_ids,
          order_by: [desc: n.created_at, desc: n.id],
          limit: ^@recent_node_window
        )
      )

    extra =
      if String.length(raw_query) >= 2 do
        pattern = "%" <> escape_like(raw_query) <> "%"

        Repo.all(
          from(n in Node,
            where: n.project_id in ^project_ids,
            where: fragment("? ILIKE ?", n.message, ^pattern),
            order_by: [desc: n.created_at, desc: n.id],
            limit: ^@matching_node_limit
          )
        )
      else
        []
      end

    Enum.uniq_by(extra ++ recent, & &1.id)
  end

  defp content_group(entries, terms, lang_filter, limit) do
    if terms == [] and is_nil(lang_filter) do
      nil
    else
      docs_by_project = load_docs(entries)

      items =
        Enum.flat_map(docs_by_project, fn {project, docs} ->
          Enum.flat_map(docs, fn doc ->
            case content_match(doc, terms, lang_filter) do
              nil ->
                []

              {score, snippet} ->
                [
                  %{
                    type: "content",
                    project_name: project.name,
                    project_slug: project.slug,
                    node_id: doc.node_id,
                    path: doc.path,
                    language: doc.language || "Text",
                    snippet: snippet,
                    score: score
                  }
                ]
            end
          end)
        end)
        |> Enum.sort_by(&{-&1.score, &1.path, &1.project_slug})
        |> Enum.take(limit)
        |> Enum.map(&Map.delete(&1, :score))

      group("contents", "Files & content", items)
    end
  end

  defp content_match(doc, terms, lang_filter) do
    base_ok? = is_nil(lang_filter) or doc.language_slug == lang_filter

    path_score =
      if terms == [] do
        nil
      else
        rank_terms(terms, [{doc.path, 1.0}])
      end

    content_match? =
      terms != [] and is_binary(doc.lower) and
        Enum.all?(terms, fn term -> :binary.match(doc.lower, term) != :nomatch end)

    language_match? =
      doc.language_slug != nil and
        Enum.any?(terms, fn term ->
          term == doc.language_slug or match_score(term, doc.language || "") != nil
        end)

    term_match? =
      terms == [] or path_score != nil or content_match? or language_match?

    if base_ok? and term_match? do
      score =
        (path_score || 0) +
          if(content_match?, do: 220, else: 0) +
          if(language_match?, do: 150, else: 0) +
          if(lang_filter != nil and terms == [], do: 500, else: 0)

      snippet = if content_match?, do: content_snippet(doc.text, terms), else: nil
      {score, snippet}
    end
  end

  defp content_snippet(nil, _terms), do: nil
  defp content_snippet("", _terms), do: nil

  defp content_snippet(text, terms) do
    lower_terms = Enum.map(terms, &String.downcase/1)

    line =
      text
      |> String.split(~r/\r?\n/)
      |> Enum.find(fn line ->
        down = String.downcase(line)
        Enum.any?(lower_terms, &(:binary.match(down, &1) != :nomatch))
      end)

    case line do
      nil ->
        text |> String.replace(~r/\s+/, " ") |> String.slice(0, 140)

      line ->
        line |> String.replace(~r/\s+/, " ") |> String.trim() |> String.slice(0, 140)
    end
  end

  defp language_group(entries, terms, lang_filter, limit) do
    if terms == [] and is_nil(lang_filter) do
      nil
    else
      items =
        load_docs(entries)
        |> Enum.reduce(%{}, fn {project, docs}, acc ->
          Enum.reduce(docs, acc, fn doc, acc ->
            case doc.language_slug do
              nil ->
                acc

              slug ->
                current =
                  Map.get(acc, slug, %{
                    type: "language",
                    name: doc.language,
                    slug: slug,
                    file_count: 0,
                    projects: MapSet.new(),
                    query: "lang:#{slug}"
                  })

                next =
                  current
                  |> Map.update!(:file_count, &(&1 + 1))
                  |> Map.update!(:projects, &MapSet.put(&1, project.id))

                Map.put(acc, slug, next)
            end
          end)
        end)
        |> Map.values()
        |> Enum.map(fn item ->
          score =
            cond do
              lang_filter == item.slug -> 1000
              terms == [] -> nil
              true -> rank_terms(terms, [{item.name, 1.0}, {item.slug, 1.0}])
            end

          if score do
            item =
              item
              |> Map.put(:project_count, MapSet.size(item.projects))
              |> Map.delete(:projects)

            {score, item}
          end
        end)
        |> Enum.reject(&is_nil/1)
        |> Enum.sort_by(fn {score, item} -> {-score, -item.file_count, item.name} end)
        |> Enum.take(min(limit, 4))
        |> Enum.map(&elem(&1, 1))

      group("languages", "Languages", items)
    end
  end

  defp load_docs(entries) do
    entries
    |> Enum.take(@content_project_limit)
    |> Enum.map(fn entry -> {entry.project, snapshot_docs(entry.project)} end)
  end

  defp snapshot_docs(project) do
    case Portfolio.preview_node(project.id) do
      nil ->
        []

      %Node{} = node ->
        if Incidents.blocking_node?(project.id, node.id) do
          []
        else
          limits = Portfolio.scan_limits()
          clearance? = Incidents.node_false_positive_clearance?(project.id, node.id)

          key = {
            project.id,
            node.git_commit_sha,
            limits.max_files,
            limits.max_bytes,
            project.ignore_patterns || [],
            clearance?
          }

          case SearchCache.get(key) do
            {:ok, docs} ->
              docs

            :miss ->
              docs = build_docs(project, node, limits, clearance?)
              SearchCache.put(key, docs)
              docs
          end
        end
    end
  end

  defp build_docs(project, node, limits, clearance?) do
    case GitStore.walk_blobs(ProjectGit.open(project.id), node.git_commit_sha,
           max_files: limits.max_files,
           max_bytes: limits.max_bytes,
           ignore: project.ignore_patterns
         ) do
      {:ok, blobs} ->
        if PublicContent.quarantine?(blobs) and not clearance? do
          []
        else
          file_max_bytes = config_int(:file_max_bytes, 524_288)
          blobs |> build_doc_entries(node.id, file_max_bytes)
        end

      {:error, _reason} ->
        []
    end
  end

  defp build_doc_entries(blobs, node_id, file_max_bytes) do
    blobs
    |> Enum.reject(&sensitive_path?/1)
    |> Enum.reject(&PublicContent.binary?(&1.content))
    |> Enum.sort_by(& &1.path)
    |> Enum.take(@max_index_docs)
    |> Enum.map_reduce(0, fn blob, used ->
      language = language_for(blob.path)
      language_slug = language_slug(language)

      base = %{
        path: blob.path,
        language: language,
        language_slug: language_slug,
        text: nil,
        lower: nil,
        node_id: node_id
      }

      if byte_size(blob.content) <= file_max_bytes and used < @max_index_bytes do
        {redacted, _findings} = PublicContent.redact(blob.content)
        text = String.slice(redacted, 0, @max_doc_chars)

        doc =
          base
          |> Map.put(:text, text)
          |> Map.put(:lower, String.downcase(text))

        {doc, used + byte_size(text)}
      else
        {base, used}
      end
    end)
    |> elem(0)
  end

  defp sensitive_path?(%{path: path}) do
    PublicContent.sensitive_path?(path) and not PublicContent.allowed_sensitive_path?(path)
  end

  defp project_item(%Project{} = project, node_count) do
    %{
      type: "project",
      id: project.id,
      title: project.name,
      slug: project.slug,
      node_count: node_count || 0
    }
  end

  defp node_item(node, project, message \\ nil) do
    %{
      type: "node",
      id: node.id,
      project_name: project.name,
      project_slug: project.slug,
      message: message || PublicContent.redact_message(node.message) || "",
      flags: node.flags || [],
      pinned: node.pinned == true,
      created_at: node.created_at,
      flag: primary_flag(node.flags || [])
    }
  end

  defp primary_flag(flags), do: Enum.find(@flag_priority, &(&1 in flags))

  defp rank_terms([], _fields), do: nil

  defp rank_terms(terms, fields) do
    terms
    |> Enum.map(fn term ->
      fields
      |> Enum.map(fn {text, weight} ->
        case fuzzy_score(term, to_string(text || "")) do
          nil -> nil
          score -> score * weight
        end
      end)
      |> Enum.reject(&is_nil/1)
      |> case do
        [] -> nil
        scores -> Enum.max(scores)
      end
    end)
    |> case do
      scores -> if Enum.any?(scores, &is_nil/1), do: nil, else: Enum.sum(scores)
    end
  end

  defp group(_kind, _label, []), do: nil
  defp group(kind, label, items), do: %{kind: kind, label: label, items: items}

  defp escape_like(value) do
    value
    |> String.replace("\\", "\\\\")
    |> String.replace("%", "\\%")
    |> String.replace("_", "\\_")
  end

  defp config_int(key, default) do
    case Application.get_env(:cadence_server, key, default) do
      value when is_integer(value) -> value
      _other -> default
    end
  end
end
