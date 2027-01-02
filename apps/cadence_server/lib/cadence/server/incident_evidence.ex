defmodule Cadence.Server.IncidentEvidence do
  @moduledoc """
  Bounded, reviewer-only evidence excerpts for an incident (spec §6.7, §7.2).

  This module reads the incident's node snapshot or proposal result under the
  same scan caps and ignore patterns as public scanning, finds flagged paths
  and secret-pattern ranges, and returns line excerpts with highlight spans.
  Secret values are redacted by default; callers must pass `raw?: true` only
  after an explicit reviewer/owner raw-view action. Evidence is never cached,
  logged, or persisted in incident details.
  """

  alias Cadence.Server.{
    Incident,
    Portfolio,
    ProjectGit,
    Proposal,
    PublicContent,
    Repo
  }

  alias Cadence.Shared.{GitStore, Node, Project}

  @max_files 12
  @max_lines_per_file 60
  @max_total_lines 240
  @context_lines 3

  @type segment :: %{text: String.t(), highlight?: boolean()}

  @type line :: %{
          number: pos_integer(),
          highlighted?: boolean(),
          segments: [segment()]
        }

  @type file :: %{
          path: String.t(),
          patterns: [atom()],
          sensitive_path?: boolean(),
          redacted?: boolean(),
          binary?: boolean(),
          truncated?: boolean(),
          lines: [line()]
        }

  @type result :: %{
          status: :ok | :clean | :none | :incomplete | :unavailable,
          notice: String.t() | nil,
          files: [file()],
          truncated?: boolean()
        }

  @doc """
  Build evidence for `incident` scoped to `project`.

  Options:
    * `:raw?` — when true, return raw matched values (explicit reviewer reveal);
      default false redacts matched ranges and hides sensitive-path bodies even
      when they also contain pattern matches.
  """
  @spec build(Project.t(), Incident.t(), keyword()) :: result()
  def build(%Project{} = project, %Incident{} = incident, opts \\ []) do
    raw? = Keyword.get(opts, :raw?, false) == true

    cond do
      is_binary(incident.node_id) ->
        node_evidence(project, incident.node_id, raw?)

      is_binary(incident.proposal_id) ->
        proposal_evidence(project, incident.proposal_id, raw?)

      true ->
        %{
          status: :none,
          notice: "This incident is not attached to a node or proposal result.",
          files: [],
          truncated?: false
        }
    end
  end

  @doc """
  Return a stable SHA-256 fingerprint of the current scanner findings for
  `incident`, or `{:error, :unverifiable}` when the target cannot be scanned.

  The fingerprint covers all flagged files (not just the bounded page excerpt):
  paths, sensitive-path/binary flags, pattern names, and match offsets/lengths.
  Raw secret values are never included in the hashed payload, persisted, or
  logged. False-positive clearance compares this against the stored resolution
  fingerprint so new scanner rules, findings, ignores, or caps do not inherit an
  old override.
  """
  @spec fingerprint(Project.t(), Incident.t()) :: {:ok, String.t()} | {:error, :unverifiable}
  def fingerprint(%Project{} = project, %Incident{} = incident) do
    with {:ok, sha} <- fingerprint_target(project, incident),
         {:ok, payload} <- fingerprint_payload(project, sha) do
      {:ok, hash_term(payload)}
    end
  end

  @doc "Whether the incident's stored false-positive fingerprint matches current evidence."
  @spec current_evidence_matches?(Project.t(), Incident.t()) :: boolean()
  def current_evidence_matches?(%Project{} = project, %Incident{} = incident) do
    stored =
      case incident.resolution_meta do
        %{} = meta -> Map.get(meta, "scan_fingerprint") || Map.get(meta, :scan_fingerprint)
        _other -> nil
      end

    with fingerprint when is_binary(fingerprint) <- stored,
         {:ok, current} <- fingerprint(project, incident) do
      current == fingerprint
    else
      _other -> false
    end
  end

  defp fingerprint_target(project, %Incident{node_id: node_id}) when is_binary(node_id) do
    case Repo.get_by(Node, id: node_id, project_id: project.id) do
      %Node{git_commit_sha: sha} when is_binary(sha) -> {:ok, sha}
      _other -> {:error, :unverifiable}
    end
  end

  defp fingerprint_target(project, %Incident{proposal_id: proposal_id})
       when is_binary(proposal_id) do
    case Repo.get_by(Proposal, id: proposal_id, project_id: project.id) do
      %Proposal{kind: :promotion} -> {:error, :unverifiable}
      %Proposal{meld_commit_sha: sha} when is_binary(sha) -> {:ok, sha}
      _other -> {:error, :unverifiable}
    end
  end

  defp fingerprint_target(_project, _incident), do: {:error, :unverifiable}

  defp fingerprint_payload(project, sha) do
    case walk_target(project, sha) do
      {:ok, blobs} ->
        payload =
          blobs
          |> Enum.sort_by(& &1.path)
          |> Enum.flat_map(fn %{path: path, content: content} ->
            sensitive_path? =
              PublicContent.sensitive_path?(path) and
                not PublicContent.allowed_sensitive_path?(path)

            binary? = PublicContent.binary?(content)
            matches = if binary?, do: [], else: PublicContent.matches(content)

            if sensitive_path? or matches != [] do
              patterns = matches |> Enum.map(& &1.pattern) |> Enum.uniq() |> Enum.sort()

              spans =
                Enum.map(matches, fn match ->
                  {match.pattern, match.start, match.length}
                end)

              [{path, sensitive_path?, binary?, patterns, spans}]
            else
              []
            end
          end)

        {:ok, {:scanned, payload}}

      {:error, reason} when reason in [:too_many_files, :too_many_bytes] ->
        {:ok, {:incomplete, reason}}

      {:error, _reason} ->
        {:error, :unverifiable}
    end
  end

  defp hash_term(payload) do
    :crypto.hash(:sha256, :erlang.term_to_binary(payload))
    |> Base.encode16(case: :lower)
  end

  defp node_evidence(project, node_id, raw?) do
    case Repo.get_by(Node, id: node_id, project_id: project.id) do
      %Node{git_commit_sha: sha} -> walk_evidence(project, sha, raw?)
      _other -> unavailable("The referenced node is not available.")
    end
  end

  defp proposal_evidence(project, proposal_id, raw?) do
    case Repo.get_by(Proposal, id: proposal_id, project_id: project.id) do
      %Proposal{kind: :promotion} ->
        %{
          status: :none,
          notice: "Promotion proposals have no stored result content to scan.",
          files: [],
          truncated?: false
        }

      %Proposal{meld_commit_sha: sha} when is_binary(sha) ->
        walk_evidence(project, sha, raw?)

      _other ->
        unavailable("The proposal result is not available.")
    end
  end

  defp walk_target(project, sha) do
    limits = Portfolio.scan_limits()
    repo = ProjectGit.open(project.id)

    try do
      GitStore.walk_blobs(repo, sha,
        max_files: limits.max_files,
        max_bytes: limits.max_bytes,
        ignore: project.ignore_patterns || []
      )
    rescue
      _error -> {:error, :scan_failed}
    end
  end

  defp walk_evidence(project, sha, raw?) do
    case walk_target(project, sha) do
      {:ok, blobs} ->
        build_files(blobs, raw?)

      {:error, :too_many_files} ->
        %{
          status: :incomplete,
          notice:
            "The snapshot exceeds the file scan cap (CAD_SCAN_MAX_FILES); flagged content could not be fully inspected.",
          files: [],
          truncated?: true
        }

      {:error, :too_many_bytes} ->
        %{
          status: :incomplete,
          notice:
            "The snapshot exceeds the byte scan cap (CAD_SCAN_MAX_BYTES); flagged content could not be fully inspected.",
          files: [],
          truncated?: true
        }

      {:error, _reason} ->
        unavailable("The target snapshot could not be read; objects may be missing.")
    end
  end

  defp unavailable(notice) do
    %{status: :unavailable, notice: notice, files: [], truncated?: false}
  end

  defp build_files(blobs, raw?) do
    candidates =
      blobs
      |> Enum.sort_by(& &1.path)
      |> Enum.flat_map(fn %{path: path, content: content} ->
        file_evidence(path, content, raw?)
      end)

    {files, truncated?} = cap_files(candidates)

    if files == [] do
      %{
        status: :clean,
        notice: "No flagged content was found with the current scanner and ignore rules.",
        files: [],
        truncated?: false
      }
    else
      %{status: :ok, notice: nil, files: files, truncated?: truncated?}
    end
  end

  defp file_evidence(path, content, raw?) do
    sensitive_path? =
      PublicContent.sensitive_path?(path) and not PublicContent.allowed_sensitive_path?(path)

    binary? = PublicContent.binary?(content)
    matches = if binary?, do: [], else: PublicContent.matches(content)
    patterns = matches |> Enum.map(& &1.pattern) |> Enum.uniq() |> Enum.sort()

    if sensitive_path? or matches != [] do
      {lines, truncated?} = evidence_lines(content, matches, sensitive_path?, raw?, binary?)
      redacted? = not raw? and (patterns != [] or sensitive_path?)

      [
        %{
          path: path,
          patterns: patterns,
          sensitive_path?: sensitive_path?,
          redacted?: redacted?,
          binary?: binary?,
          truncated?: truncated?,
          lines: lines
        }
      ]
    else
      []
    end
  end

  defp evidence_lines(_content, _matches, _sensitive_path?, _raw?, true), do: {[], false}

  # Sensitive-path bodies stay completely hidden in the default view even when
  # they also contain pattern matches; reviewers must explicitly reveal.
  defp evidence_lines(_content, _matches, true, false, false), do: {[], false}

  defp evidence_lines(content, matches, sensitive_path?, raw?, false) do
    lines = lines_with_offsets(content)

    {selected, truncated?} =
      if matches != [] do
        all = select_lines_around_matches(lines, matches)
        {Enum.take(all, @max_lines_per_file), length(all) > @max_lines_per_file}
      else
        if raw? and sensitive_path? do
          {Enum.take(lines, @max_lines_per_file), length(lines) > @max_lines_per_file}
        else
          {[], false}
        end
      end

    rendered =
      Enum.map(selected, fn line ->
        {segments, highlighted?} =
          segments_for_line(line, matches, raw?)

        %{number: line.number, highlighted?: highlighted?, segments: segments}
      end)

    {rendered, truncated?}
  end

  defp lines_with_offsets(""), do: []

  defp lines_with_offsets(content) do
    parts = String.split(content, "\n", trim: false)
    parts = if String.ends_with?(content, "\n"), do: Enum.drop(parts, -1), else: parts

    {lines, _offset} =
      Enum.map_reduce(parts, 0, fn text, offset ->
        size = byte_size(text)

        line = %{
          number: 0,
          start: offset,
          finish: offset + size,
          text: text
        }

        {line, offset + size + 1}
      end)

    lines
    |> Enum.with_index(1)
    |> Enum.map(fn {line, number} -> %{line | number: number} end)
  end

  defp select_lines_around_matches(lines, matches) do
    by_number = Map.new(lines, &{&1.number, &1})

    selected_numbers =
      matches
      |> Enum.flat_map(fn match -> line_range(lines, match) end)
      |> Enum.reduce(MapSet.new(), fn {first, last}, set ->
        max(first - @context_lines, 1)..min(last + @context_lines, length(lines))
        |> Enum.reduce(set, &MapSet.put(&2, &1))
      end)
      |> Enum.filter(&Map.has_key?(by_number, &1))
      |> Enum.sort()

    Enum.map(selected_numbers, &Map.fetch!(by_number, &1))
  end

  defp line_range(lines, %{start: start, length: length}) do
    finish = start + length - 1

    covered =
      Enum.filter(lines, fn line ->
        line.start <= finish and max(line.finish, line.start + 1) > start
      end)

    case covered do
      [] ->
        []

      [first | rest] ->
        last = List.last(rest) || first
        [{first.number, last.number}]
    end
  end

  defp segments_for_line(%{start: line_start, finish: line_finish, text: text}, matches, raw?) do
    intervals =
      matches
      |> Enum.map(fn %{start: start, length: length} ->
        finish = start + length

        if start < line_finish and finish > line_start do
          {max(start, line_start) - line_start, min(finish, line_finish) - line_start}
        else
          nil
        end
      end)
      |> Enum.reject(&is_nil/1)
      |> merge_intervals()

    segments = build_segments(text, intervals, raw?)
    {segments, intervals != []}
  end

  defp merge_intervals(intervals) do
    intervals
    |> Enum.sort()
    |> Enum.reduce([], fn {start, finish}, acc ->
      case acc do
        [{prev_start, prev_finish} | rest] when start <= prev_finish ->
          [{prev_start, max(prev_finish, finish)} | rest]

        _other ->
          [{start, finish} | acc]
      end
    end)
    |> Enum.reverse()
  end

  defp build_segments(text, [], _raw?) do
    if text == "", do: [], else: [%{text: text, highlight?: false}]
  end

  defp build_segments(text, intervals, raw?) do
    {segments, pos} =
      Enum.reduce(intervals, {[], 0}, fn {start, finish}, {acc, pos} ->
        before =
          if start > pos do
            [%{text: binary_part(text, pos, start - pos), highlight?: false} | acc]
          else
            acc
          end

        value =
          if raw? do
            %{text: binary_part(text, start, finish - start), highlight?: true}
          else
            %{text: "[REDACTED]", highlight?: true}
          end

        {[value | before], finish}
      end)

    tail =
      if pos < byte_size(text) do
        [%{text: binary_part(text, pos, byte_size(text) - pos), highlight?: false} | segments]
      else
        segments
      end

    Enum.reverse(tail)
  end

  defp cap_files(files) do
    {kept, _remaining} =
      Enum.reduce_while(files, {[], @max_total_lines}, fn file, {acc, remaining_lines} ->
        if length(acc) >= @max_files or remaining_lines <= 0 do
          {:halt, {acc, remaining_lines}}
        else
          {lines, truncated?} = take_lines(file.lines, remaining_lines)

          file = %{file | lines: lines, truncated?: file.truncated? or truncated?}

          {:cont, {[file | acc], remaining_lines - length(lines)}}
        end
      end)

    kept = Enum.reverse(kept)
    {kept, length(kept) < length(files) or Enum.any?(kept, & &1.truncated?)}
  end

  defp take_lines(lines, remaining) do
    if length(lines) > remaining do
      {Enum.take(lines, remaining), true}
    else
      {lines, false}
    end
  end
end
