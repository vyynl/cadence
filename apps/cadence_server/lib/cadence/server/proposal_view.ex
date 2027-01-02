defmodule Cadence.Server.ProposalView do
  @moduledoc """
  Read-only projections for the public proposal page (spec §6.6, §7.6).

  This module never mutates, never looks up identities, and never logs
  proposal content or tokens. Result content is bounded by the same scan caps
  as the public repository browser. Paths are filtered individually (with a
  generic count) and a secret value in a visible result file quarantines the
  whole result — see spec §7.6, "Proposal results (4a-2)".

  `result/3` is the file-level projection for the public page, relative to the
  **first** parent. `review_diffs/3` is the member-review counterpart: bounded
  line-level diffs (redacted-path filtered, never cached) for the authenticated
  review page; it returns no content for quarantined results.

  `verify_resolution/1` is the incident-resolution counterpart: it re-scans a
  proposal's stored result, so a proposal incident cannot be clicked away while
  the result is still risky (spec §6.7). It mutates nothing.

  `result/3` memoizes its rendered payload in `Cadence.Server.ProposalCache`
  under a content key (commits + caps) when caching is enabled and the result
  can be keyed; isolation stays uncached and is checked by callers first. A
  promotion, a missing parent, or a non-positive cache bound computes every
  time. The incident-resolution and integrity paths never use the cache.
  """

  import Ecto.Query

  alias Cadence.Server.{
    Incident,
    Incidents,
    Portfolio,
    ProjectGit,
    Proposal,
    ProposalCache,
    Proposals,
    PublicContent,
    Repo
  }

  alias Cadence.Shared.{Diff, GitStore, Node, Project}

  # Result of the meld, as produced by `result/3`.
  #
  # `:none` is a promotion (no result tree); isolation is reported by
  # `isolated?/1`, which the caller checks first.
  @type result ::
          :none
          | {:error, :missing_objects | :too_large}
          | {:ok,
             %{
               quarantined?: boolean(),
               truncated?: boolean(),
               hidden_count: non_neg_integer(),
               summary: %{
                 added: non_neg_integer(),
                 modified: non_neg_integer(),
                 deleted: non_neg_integer()
               },
               files: [%{path: String.t(), status: :added | :modified | :deleted}]
             }}

  @type review_line :: %{
          kind: :ctx | :add | :del | :skip,
          text: String.t(),
          old_line: pos_integer() | nil,
          new_line: pos_integer() | nil
        }

  @type review_file :: %{
          path: String.t(),
          status: :added | :modified | :deleted,
          binary: boolean(),
          truncated: boolean(),
          redacted?: boolean(),
          lines: [review_line()]
        }

  @type review_result ::
          :none
          | {:error, :missing_objects | :too_large | :quarantined | :isolated}
          | {:ok,
             %{
               files: [review_file()],
               truncated?: boolean(),
               hidden_count: non_neg_integer(),
               summary: %{
                 added: non_neg_integer(),
                 modified: non_neg_integer(),
                 deleted: non_neg_integer()
               }
             }}

  @doc """
  Parent nodes of a meld proposal, in `parent_ids` order.

  One query, scoped to the proposal's project. Missing parents are omitted, so
  a partially replicated proposal still renders.
  """
  @spec parents(Proposal.t()) :: [Node.t()]
  def parents(%Proposal{kind: :meld, project_id: project_id, parent_ids: parent_ids})
      when is_list(parent_ids) do
    ids = Enum.uniq(parent_ids)

    if ids == [] do
      []
    else
      nodes =
        Repo.all(
          from(n in Node,
            where: n.project_id == ^project_id and n.id in ^ids
          )
        )

      by_id = Map.new(nodes, &{&1.id, &1})
      Enum.flat_map(parent_ids, fn id -> List.wrap(Map.get(by_id, id)) end)
    end
  end

  def parents(%Proposal{}), do: []

  @doc "The promotion target node, scoped to the proposal's project, or `nil`."
  @spec target_node(Proposal.t()) :: Node.t() | nil
  def target_node(%Proposal{
        kind: :promotion,
        project_id: project_id,
        target_node_id: target_node_id
      })
      when is_binary(target_node_id) do
    Repo.get_by(Node, id: target_node_id, project_id: project_id)
  end

  def target_node(%Proposal{}), do: nil

  @doc "Whether an open critical incident isolates this proposal's result."
  @spec isolated?(Proposal.t()) :: boolean()
  def isolated?(%Proposal{id: id}), do: Incidents.blocking_proposal?(id)

  @doc """
  Re-scans the target of an incident before resolution (spec §6.7).

  This is an `Incidents.resolve/4` `:verify` callback. A proposal-linked
  incident only resolves after the stored result passes both checks:

  - the result scans clean under the §7.6 caps — a remaining secret pattern or
    sensitive path is `{:error, :still_risky}`;
  - the result commit's tree still equals `result_tree_sha` and the first
    parent is still reviewable, the same invariants approval enforces
    (`result_integrity/3`). An incident opened by approval integrity therefore
    cannot be acknowledged away while the mismatch holds
    (`{:error, :integrity_failed}`).

  A result that cannot be walked at all (missing objects, not a commit, over
  the caps, or a corrupt store) is `{:error, :unverifiable}`: an unscanned
  result is never "clean". Node, project, and other proposal-less incidents
  resolve by acknowledgment (§6.7, 4b-2) and are always `:ok`, as is a
  promotion, which has no result to scan. Never raises.
  """
  @spec verify_resolution(Incident.t()) ::
          :ok | {:error, :still_risky | :integrity_failed | :unverifiable}
  def verify_resolution(%Incident{proposal_id: nil}), do: :ok

  def verify_resolution(%Incident{} = incident) do
    case Repo.get_by(Proposal, id: incident.proposal_id, project_id: incident.project_id) do
      nil ->
        {:error, :unverifiable}

      %Proposal{kind: :promotion} ->
        :ok

      %Proposal{meld_commit_sha: commit_sha} = proposal ->
        verify_resolution_result(incident.project_id, proposal, commit_sha)
    end
  rescue
    _error -> {:error, :unverifiable}
  catch
    _kind, _value -> {:error, :unverifiable}
  end

  defp verify_resolution_result(project_id, proposal, commit_sha) do
    repo = ProjectGit.open(project_id)
    ignore_patterns = project_ignore_patterns(project_id)

    case walk(repo, commit_sha, Portfolio.scan_limits(), ignore_patterns) do
      {:ok, blobs} ->
        if PublicContent.quarantine?(blobs) do
          {:error, :still_risky}
        else
          resolution_integrity(project_id, proposal)
        end

      {:error, _reason} ->
        {:error, :unverifiable}
    end
  end

  # Resolving must re-assert everything approval enforces, or the incident can
  # be cleared while the result remains unapprovable (resolve → approve →
  # reopen loop). Unscannable/over-cap maps to `unverifiable`; a structural
  # mismatch maps to `integrity_failed`.
  defp resolution_integrity(project_id, proposal) do
    case Proposals.result_integrity(project_id, proposal) do
      :ok -> :ok
      {:error, reason} when reason in [:too_large, :missing_objects] -> {:error, :unverifiable}
      {:error, _reason} -> {:error, :integrity_failed}
    end
  end

  @doc """
  File-level result of the meld, filtered for anonymous visitors.

  Returns `:none` for promotions. The `{:error, :too_large}` case covers a cap
  overflow on either side: an unbounded comparison is never shown. A missing
  parent or result object is `{:error, :missing_objects}` — a partially
  replicated DAG must not be described as "too large".

  Options: `:max_files` overrides the visible-file cap (default from
  `:cadence_server, :proposal_max_files`).

  Payloads are cached by content (result commit, first parent, and the caps),
  so a repeated request skips the store walks while caching is enabled and the
  result can be keyed. A promotion, a missing parent, or a non-positive
  `CAD_PROPOSAL_CACHE_ENTRIES` computes every time. Errors are never cached.
  """
  @spec result(Project.t(), Proposal.t(), keyword()) :: result()
  def result(project, proposal, opts \\ [])

  def result(%Project{}, %Proposal{kind: :promotion}, _opts), do: :none

  def result(%Project{} = project, %Proposal{} = proposal, opts) do
    context = build_cache_key(project, proposal, opts)
    key = context.key

    result =
      with :miss <- cached(key) do
        compute_result(
          ProjectGit.open(project.id),
          proposal.meld_commit_sha,
          context.first_parent_sha,
          context.max_files,
          context.scan_limits,
          context.ignore_patterns,
          key
        )
      end

    release_false_positive_quarantine(result, project.id, proposal.id)
  end

  @doc """
  Line-level diff of the meld result for the member review page (spec §7.2,
  §7.6).

  Same visibility rules as `result/3`: ignored `CAD_IGNORE` paths are treated
  as absent, sensitive paths are omitted with a generic hidden count, and a
  secret in a visible result file returns `{:error, :quarantined}` without
  returning any content. Binary and oversized files are marked rather than
  diffed; per-file lines and bytes are bounded by `CAD_FILE_MAX_LINES` /
  `CAD_FILE_MAX_BYTES` and the visible-file cap by `CAD_PROPOSAL_MAX_FILES`.
  Promotions return `:none`. Diff content is redacted on both the parent and
  result sides so a removed credential in parent history is not revealed;
  payloads contain file content and are never cached or rendered on the public
  proposal page.
  """
  @spec review_diffs(Project.t(), Proposal.t(), keyword()) :: review_result()
  def review_diffs(project, proposal, opts \\ [])

  def review_diffs(%Project{}, %Proposal{kind: :promotion}, _opts), do: :none

  def review_diffs(%Project{} = project, %Proposal{} = proposal, opts) do
    if Incidents.blocking_proposal?(proposal.id) do
      {:error, :isolated}
    else
      limits = review_limits(opts)
      scan_limits = Portfolio.scan_limits()
      ignore_patterns = project.ignore_patterns || []
      repo = ProjectGit.open(project.id)
      first_parent_sha = first_parent_commit(proposal)

      with {:ok, result_blobs} <-
             walk(repo, proposal.meld_commit_sha, scan_limits, ignore_patterns) do
        if quarantined?(result_blobs) and
             not Incidents.proposal_false_positive_clearance?(project.id, proposal.id) do
          {:error, :quarantined}
        else
          case walk(repo, first_parent_sha, scan_limits, ignore_patterns) do
            {:ok, parent_blobs} -> {:ok, review_diff(result_blobs, parent_blobs, limits)}
            {:error, :too_large} -> {:error, :too_large}
            {:error, _reason} -> {:error, :missing_objects}
          end
        end
      end
    end
  end

  defp release_false_positive_quarantine(
         {:ok, %{quarantined?: true} = payload},
         project_id,
         proposal_id
       ) do
    if Incidents.proposal_false_positive_clearance?(project_id, proposal_id) do
      {:ok, %{payload | quarantined?: false}}
    else
      {:ok, payload}
    end
  end

  defp release_false_positive_quarantine(result, _project_id, _proposal_id), do: result

  @doc false
  @spec result_cache_key(Project.t(), Proposal.t(), keyword()) :: {:ok, tuple()} | :no_cache
  def result_cache_key(project, proposal, opts \\ [])

  def result_cache_key(%Project{} = project, %Proposal{kind: :meld} = proposal, opts) do
    case build_cache_key(project, proposal, opts).key do
      nil -> :no_cache
      key -> {:ok, key}
    end
  end

  def result_cache_key(%Project{}, %Proposal{}, _opts), do: :no_cache

  # Single source for the key inputs: the first parent and both caps are
  # resolved once and threaded into the key and the walks, so a config change
  # between key and compute cannot poison an entry.
  defp build_cache_key(project, proposal, opts) do
    first_parent_sha = first_parent_commit(proposal)
    max_files = max_visible_files(opts)
    scan_limits = Portfolio.scan_limits()
    ignore_patterns = project.ignore_patterns || []

    %{
      first_parent_sha: first_parent_sha,
      max_files: max_files,
      scan_limits: scan_limits,
      ignore_patterns: ignore_patterns,
      key:
        cache_key(
          project.id,
          proposal.meld_commit_sha,
          first_parent_sha,
          max_files,
          scan_limits,
          ignore_patterns
        )
    }
  end

  defp cached(nil), do: :miss
  defp cached(key), do: ProposalCache.get(key)

  defp compute_result(
         repo,
         result_sha,
         first_parent_sha,
         max_files,
         scan_limits,
         ignore_patterns,
         key
       ) do
    with {:ok, result_blobs} <- walk(repo, result_sha, scan_limits, ignore_patterns) do
      case walk(repo, first_parent_sha, scan_limits, ignore_patterns) do
        {:ok, parent_blobs} ->
          payload = diff(result_blobs, parent_blobs, max_files)
          if key, do: ProposalCache.put(key, payload)
          {:ok, payload}

        {:error, :too_large} ->
          {:error, :too_large}

        {:error, _reason} ->
          {:error, :missing_objects}
      end
    end
  end

  # A promotion has no result, and an unresolved commit or parent cannot be
  # keyed on content; those paths compute and return without caching.
  defp cache_key(_project_id, nil, _first_parent_sha, _max_files, _scan_limits, _ignore), do: nil

  defp cache_key(_project_id, _result_sha, nil, _max_files, _scan_limits, _ignore), do: nil

  defp cache_key(
         project_id,
         result_sha,
         first_parent_sha,
         max_files,
         %{max_files: scan_max_files, max_bytes: scan_max_bytes},
         ignore_patterns
       ) do
    {project_id, result_sha, first_parent_sha, max_files, scan_max_files, scan_max_bytes,
     ignore_patterns}
  end

  defp first_parent_commit(%Proposal{project_id: project_id, parent_ids: [first | _rest]}) do
    case Repo.get_by(Node, id: first, project_id: project_id) do
      %Node{git_commit_sha: sha} -> sha
      nil -> nil
    end
  end

  defp first_parent_commit(%Proposal{}), do: nil

  defp walk(_repo, nil, _scan_limits, _ignore_patterns), do: {:error, :missing_objects}

  defp walk(repo, commit_sha, %{max_files: max_files, max_bytes: max_bytes}, ignore_patterns) do
    case GitStore.walk_blobs(repo, commit_sha,
           max_files: max_files,
           max_bytes: max_bytes,
           ignore: ignore_patterns
         ) do
      {:ok, blobs} -> {:ok, blobs}
      {:error, :too_many_files} -> {:error, :too_large}
      {:error, :too_many_bytes} -> {:error, :too_large}
      {:error, _reason} -> {:error, :missing_objects}
    end
  end

  defp project_ignore_patterns(project_id) do
    case Portfolio.get_project(project_id) do
      {:ok, %Project{ignore_patterns: patterns}} -> patterns || []
      _other -> []
    end
  end

  defp review_diff(result_blobs, parent_blobs, limits) do
    old = Map.new(parent_blobs, &{&1.path, &1})
    new = Map.new(result_blobs, &{&1.path, &1})

    changes =
      (Map.keys(old) ++ Map.keys(new))
      |> Enum.uniq()
      |> Enum.reduce([], fn path, acc ->
        case change_status(Map.get(old, path), Map.get(new, path)) do
          nil -> acc
          status -> [%{path: path, status: status} | acc]
        end
      end)
      |> Enum.sort_by(& &1.path)

    {visible, hidden_count} = PublicContent.filter_entries(changes)

    # A secret removed by this proposal lives in the parent blob, which the
    # result-tree quarantine scan never sees. Redact both sides before diffing
    # so deleted lines cannot reveal an old credential, and flag the file.
    {content_changes, redacted_paths} =
      Enum.map_reduce(visible, MapSet.new(), fn %{path: path, status: status}, redacted ->
        {old_content, old_redacted?} =
          redact_content(blob_content(Map.get(old, path)))

        {new_content, new_redacted?} =
          redact_content(blob_content(Map.get(new, path)))

        change = %{
          path: path,
          status: status,
          old_content: old_content,
          new_content: new_content
        }

        if old_redacted? or new_redacted? do
          {change, MapSet.put(redacted, path)}
        else
          {change, redacted}
        end
      end)

    diff =
      Diff.files(content_changes,
        max_files: limits.max_files,
        max_lines_per_file: limits.max_lines_per_file,
        max_bytes: limits.max_bytes,
        context: 3
      )

    files =
      Enum.map(diff.files, fn file ->
        Map.put(file, :redacted?, MapSet.member?(redacted_paths, file.path))
      end)

    %{
      files: files,
      truncated?: diff.truncated,
      hidden_count: hidden_count,
      summary: summarize(visible)
    }
  end

  defp redact_content(nil), do: {nil, false}

  defp redact_content(content) when is_binary(content) do
    {redacted, findings} = PublicContent.redact(content)
    {redacted, findings != []}
  end

  defp change_status(nil, nil), do: nil
  defp change_status(nil, _new), do: :added
  defp change_status(_old, nil), do: :deleted

  defp change_status(%{ref: ref}, %{ref: ref}), do: nil
  defp change_status(_old, _new), do: :modified

  defp blob_content(nil), do: nil
  defp blob_content(%{content: content}), do: content

  defp review_limits(opts) do
    %{
      max_files: max_visible_files(opts),
      max_lines_per_file: review_limit(opts, :max_lines_per_file, :file_max_lines, 2_000),
      max_bytes: review_limit(opts, :max_bytes, :file_max_bytes, 524_288)
    }
  end

  defp review_limit(opts, opt_key, config_key, default) do
    value =
      case Keyword.get(opts, opt_key) do
        value when is_integer(value) and value >= 0 -> value
        _other -> Application.get_env(:cadence_server, config_key, default)
      end

    if is_integer(value) and value >= 0, do: value, else: default
  end

  defp diff(result_blobs, parent_blobs, max_files) do
    old = Map.new(parent_blobs, &{&1.path, &1.ref})
    new = Map.new(result_blobs, &{&1.path, &1.ref})

    changes =
      (Map.keys(old) ++ Map.keys(new))
      |> Enum.uniq()
      |> Enum.reduce([], fn path, acc ->
        change(path, Map.get(old, path), Map.get(new, path), acc)
      end)
      |> Enum.sort_by(& &1.path)

    {visible, hidden_count} = PublicContent.filter_entries(changes)

    %{
      quarantined?: quarantined?(result_blobs),
      truncated?: length(visible) > max_files,
      hidden_count: hidden_count,
      summary: summarize(visible),
      files: Enum.take(visible, max_files)
    }
  end

  defp change(path, nil, _new_ref, acc), do: [%{path: path, status: :added} | acc]
  defp change(path, _old_ref, nil, acc), do: [%{path: path, status: :deleted} | acc]
  defp change(_path, ref, ref, acc), do: acc
  defp change(path, _old_ref, _new_ref, acc), do: [%{path: path, status: :modified} | acc]

  # Paths are filtered individually (with a count); a secret *value* anywhere in
  # the visible result hides the whole result. Blobs behind filtered paths are
  # excluded from the scan because their names are never rendered.
  defp quarantined?(result_blobs) do
    result_blobs
    |> Enum.reject(fn %{path: path} -> hidden_path?(path) end)
    |> PublicContent.quarantine?()
  end

  defp hidden_path?(path) do
    PublicContent.sensitive_path?(path) and not PublicContent.allowed_sensitive_path?(path)
  end

  defp summarize(files) do
    Enum.reduce(files, %{added: 0, modified: 0, deleted: 0}, fn %{status: status}, acc ->
      Map.update!(acc, status, &(&1 + 1))
    end)
  end

  defp max_visible_files(opts) do
    case Keyword.get(opts, :max_files) ||
           Application.get_env(:cadence_server, :proposal_max_files, 200) do
      value when is_integer(value) and value >= 0 -> value
      _other -> 200
    end
  end
end
