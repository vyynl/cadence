defmodule Cadence.Server.DeletedProject do
  @moduledoc """
  Tombstone for a deleted project ID.

  The project row and all project-owned data are removed on deletion, but the
  ID is retained here so a daemon still holding that old local project cannot
  silently re-provision it on the next sync. New projects (with new UUIDs) can
  reuse the freed slug.
  """

  use Ecto.Schema

  @primary_key {:project_id, :binary_id, autogenerate: false}

  schema "deleted_projects" do
    field(:deleted_at, :utc_datetime_usec)
    field(:deleted_by, :binary_id)
  end
end
