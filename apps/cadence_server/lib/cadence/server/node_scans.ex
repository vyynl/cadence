defmodule Cadence.Server.NodeScans do
  @moduledoc """
  Scans pushed node snapshots and records isolation incidents (spec §6.7).

  The scan runs **after** the push transaction commits, so a failed scan can
  never roll back a successful push. Only nodes inserted by the current push are
  scanned: existing nodes are immutable and were scanned when first inserted.

  Every scan is bounded by `Cadence.Server.Portfolio.scan_limits/0` (the same
  caps the public read path uses). A snapshot that cannot be fully walked is
  reported as `scan_incomplete` (critical), never treated as safe. `details`
  carries pattern names and counts only — never secret values or file content.

  Scanning is best-effort alerting, not part of transport success: every
  function returns `:ok`, even when the incident insert itself fails.
  """

  import Ecto.Query

  alias Cadence.Server.{Incident, Incidents, Portfolio, ProjectGit, PublicContent, Repo}
  alias Cadence.Shared.{GitStore, Node}

  @doc """
  Scans every node in `nodes` for `project_id`, recording incidents per node.

  Nodes are scanned independently: one failing scan never halts the batch.
  Always returns `:ok`.
  """
  @spec scan_nodes(Ecto.UUID.t(), [Node.t()]) :: :ok
  def scan_nodes(project_id, nodes) when is_list(nodes) do
    ignore_patterns = scan_ignore_patterns(project_id)
    Enum.each(nodes, &do_scan_node(project_id, &1, ignore_patterns))
    :ok
  end

  @doc """
  Scans one pushed snapshot and opens the matching incident, if any.

  Secret findings and cap overflows are critical; unreadable snapshots are high.
  A clean snapshot opens nothing. Always returns `:ok`.
  """
  @spec scan_node(Ecto.UUID.t(), Node.t()) :: :ok
  def scan_node(project_id, %Node{} = node) do
    do_scan_node(project_id, node, scan_ignore_patterns(project_id))
  end

  @doc """
  Re-checks open critical push-scan incidents against the current scanner rules
  and project ignore patterns.

  An incident is automatically resolved when its snapshot now scans clean (for
  example, after placeholder/source-path false positives were corrected or the
  offending path was added to the project's ignore patterns). Real findings and
  unverifiable snapshots stay open.
  """
  @spec recheck_open_incidents() :: %{
          checked: non_neg_integer(),
          resolved: non_neg_integer(),
          kept: non_neg_integer()
        }
  def recheck_open_incidents do
    Incident
    |> where(
      [i],
      i.status == :open and i.severity == :critical and not is_nil(i.node_id) and
        i.kind in [:secret_detected, :scan_incomplete]
    )
    |> order_by([i], asc: i.id)
    |> Repo.all()
    |> Enum.filter(&push_scan_incident?/1)
    |> Enum.reduce(%{checked: 0, resolved: 0, kept: 0}, fn incident, acc ->
      acc = %{acc | checked: acc.checked + 1}

      if fresh_scan_clean?(incident) do
        case Incidents.resolve_automatically(incident) do
          {:ok, _resolved} -> %{acc | resolved: acc.resolved + 1}
          {:error, _reason} -> %{acc | kept: acc.kept + 1}
        end
      else
        %{acc | kept: acc.kept + 1}
      end
    end)
  end

  defp push_scan_incident?(%Incident{details: %{"stage" => "push_scan"}}), do: true
  defp push_scan_incident?(_incident), do: false

  defp fresh_scan_clean?(%Incident{project_id: project_id, node_id: node_id}) do
    with {:ok, project} <- Portfolio.get_project(project_id),
         %Node{} = node <- Repo.get_by(Node, id: node_id, project_id: project_id) do
      %{max_files: max_files, max_bytes: max_bytes} = Portfolio.scan_limits()

      result =
        try do
          GitStore.walk_blobs(ProjectGit.open(project_id), node.git_commit_sha,
            max_files: max_files,
            max_bytes: max_bytes,
            ignore: project.ignore_patterns
          )
        rescue
          _error -> {:error, :scan_failed}
        end

      case result do
        {:ok, blobs} -> not PublicContent.quarantine?(blobs)
        {:error, _reason} -> false
      end
    else
      _other -> false
    end
  end

  defp do_scan_node(project_id, %Node{} = node, ignore_patterns) do
    %{max_files: max_files, max_bytes: max_bytes} = Portfolio.scan_limits()

    result =
      try do
        GitStore.walk_blobs(ProjectGit.open(project_id), node.git_commit_sha,
          max_files: max_files,
          max_bytes: max_bytes,
          ignore: ignore_patterns
        )
      rescue
        # A corrupt store must not fail the push; report it as unreadable.
        _error -> {:error, :scan_failed}
      end

    case result do
      {:ok, blobs} -> record_findings(project_id, node, blobs)
      {:error, reason} -> record_failure(project_id, node, reason)
    end

    :ok
  end

  defp scan_ignore_patterns(project_id) do
    case Portfolio.get_project(project_id) do
      {:ok, project} -> project.ignore_patterns || []
      _other -> []
    end
  end

  defp record_findings(project_id, node, blobs) do
    if PublicContent.quarantine?(blobs) do
      open_incident(
        project_id,
        node,
        :secret_detected,
        :critical,
        "Secret detected in pushed snapshot",
        %{
          stage: :push_scan,
          patterns: patterns(blobs),
          sensitive_paths: sensitive_paths(blobs)
        }
      )
    end

    :ok
  end

  defp record_failure(project_id, node, reason)
       when reason in [:too_many_files, :too_many_bytes] do
    open_incident(
      project_id,
      node,
      :scan_incomplete,
      :critical,
      "Push scan incomplete",
      %{stage: :push_scan, reason: reason}
    )
  end

  defp record_failure(project_id, node, reason) do
    open_incident(
      project_id,
      node,
      :missing_objects,
      :high,
      "Pushed snapshot is unreadable",
      %{stage: :push_scan, reason: scan_reason(reason)}
    )
  end

  defp patterns(blobs) do
    blobs
    |> Enum.flat_map(&PublicContent.findings(&1.content))
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp sensitive_paths(blobs) do
    Enum.count(blobs, fn %{path: path} ->
      PublicContent.sensitive_path?(path) and not PublicContent.allowed_sensitive_path?(path)
    end)
  end

  defp open_incident(project_id, node, kind, severity, title, details) do
    _ =
      Incidents.open(%{
        project_id: project_id,
        node_id: node.id,
        kind: kind,
        severity: severity,
        title: title,
        details: details
      })

    :ok
  rescue
    # Alerting is best-effort: a failed insert leaves the push successful and
    # the read-path scan still quarantines risky content.
    _error -> :ok
  end

  defp scan_reason(reason) when is_atom(reason), do: reason
  defp scan_reason(_reason), do: :unknown
end
