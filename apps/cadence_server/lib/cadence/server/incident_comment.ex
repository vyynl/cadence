defmodule Cadence.Server.IncidentComment do
  @moduledoc """
  A reviewer discussion note attached to an incident (spec §6.7, §7.2).

  Server-only and member/reviewer-scoped. Bodies are stored as plain text
  (trimmed, at most 4,000 characters), rendered escaped in the review UI, and
  never logged.
  """

  use Ecto.Schema

  import Ecto.Changeset

  alias Cadence.Shared.Changeset, as: SharedChangeset

  @primary_key {:id, Ecto.UUID, autogenerate: true}

  @max_body_length 4_000

  @type t :: %__MODULE__{}

  schema "incident_comments" do
    field(:project_id, Ecto.UUID)
    field(:incident_id, Ecto.UUID)
    field(:author_id, Ecto.UUID)
    field(:body, :string)
    field(:created_at, :utc_datetime_usec)
  end

  @doc "Maximum stored comment length in characters."
  @spec max_body_length() :: pos_integer()
  def max_body_length, do: @max_body_length

  @doc "Builds a comment changeset with a trimmed non-blank body."
  @spec changeset(t(), map()) :: Ecto.Changeset.t()
  def changeset(comment \\ %__MODULE__{}, attrs) do
    comment
    |> cast(attrs, [:project_id, :incident_id, :author_id, :body])
    |> update_change(:body, &String.trim/1)
    |> put_default_created_at()
    |> validate_required([:project_id, :incident_id, :author_id, :body, :created_at])
    |> validate_length(:body, max: @max_body_length, count: :graphemes)
    |> SharedChangeset.validate_uuid([:project_id, :incident_id, :author_id])
  end

  defp put_default_created_at(changeset) do
    if get_field(changeset, :created_at) do
      changeset
    else
      put_change(changeset, :created_at, DateTime.utc_now())
    end
  end
end
