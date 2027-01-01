defmodule Cadence.Shared.Project do
  @moduledoc """
  A Cadence project (spec §4.2).

  Owns the DAG of `Cadence.Shared.Node`s and carries docs/actions metadata.
  """

  use Ecto.Schema

  import Ecto.Changeset

  alias Cadence.Shared.Changeset, as: SharedChangeset
  alias Cadence.Shared.Ignore

  @primary_key {:id, Ecto.UUID, autogenerate: true}
  @visibilities [:public, :private]
  @max_ignore_patterns Ignore.max_patterns()
  @max_ignore_pattern_length Ignore.max_pattern_length()

  schema "projects" do
    field(:name, :string)
    field(:slug, :string)
    field(:description, :string)
    field(:starred, :boolean, default: false)
    field(:visibility, Ecto.Enum, values: @visibilities, default: :public)
    field(:ignore_patterns, {:array, :string}, default: [])
    field(:owner_id, Ecto.UUID)
    field(:docs_schema, :map, default: %{})
    field(:docker_image, :string)
    field(:created_at, :utc_datetime)
  end

  @doc "The allowed project visibility values."
  @spec visibilities() :: [atom()]
  def visibilities, do: @visibilities

  @doc """
  Builds a `Project` changeset.

  Requires `name`, `slug`, and `owner_id`; validates `slug` is URL-safe and
  `owner_id` is a UUID.
  """
  def changeset(project \\ %__MODULE__{}, attrs) do
    project
    |> cast(attrs, [
      :id,
      :name,
      :slug,
      :description,
      :starred,
      :visibility,
      :ignore_patterns,
      :owner_id,
      :docs_schema,
      :docker_image,
      :created_at
    ])
    |> normalize_description()
    |> normalize_ignore_patterns()
    |> put_default_created_at()
    |> truncate_created_at()
    |> validate_required([:name, :slug, :owner_id, :created_at, :visibility])
    |> validate_length(:description, max: 240, message: "must be at most 240 characters")
    |> validate_inclusion(:visibility, @visibilities)
    |> validate_ignore_patterns()
    |> validate_format(:slug, ~r/^[a-z0-9]+(?:-[a-z0-9]+)*$/)
    |> unique_constraint(:slug)
    |> SharedChangeset.validate_uuid(:owner_id)
  end

  defp normalize_ignore_patterns(changeset) do
    case get_change(changeset, :ignore_patterns) do
      patterns when is_list(patterns) ->
        if Enum.all?(patterns, &is_binary/1) do
          put_change(changeset, :ignore_patterns, Ignore.normalize(patterns))
        else
          add_error(changeset, :ignore_patterns, "must be a list of strings")
        end

      _other ->
        changeset
    end
  end

  defp validate_ignore_patterns(changeset) do
    case get_change(changeset, :ignore_patterns) do
      patterns when is_list(patterns) ->
        changeset
        |> validate_length(:ignore_patterns,
          max: @max_ignore_patterns,
          message: "must have at most #{@max_ignore_patterns} entries"
        )
        |> validate_ignore_pattern_lengths(patterns)

      _other ->
        changeset
    end
  end

  defp validate_ignore_pattern_lengths(changeset, patterns) do
    if Enum.any?(patterns, &(String.length(&1) > @max_ignore_pattern_length)) do
      add_error(
        changeset,
        :ignore_patterns,
        "entries must be at most #{@max_ignore_pattern_length} characters"
      )
    else
      changeset
    end
  end

  defp normalize_description(changeset) do
    case get_change(changeset, :description) do
      text when is_binary(text) ->
        normalized =
          text
          |> String.replace(~r/\s+/u, " ")
          |> String.trim()

        put_change(changeset, :description, if(normalized == "", do: nil, else: normalized))

      _other ->
        changeset
    end
  end

  defp put_default_created_at(changeset) do
    if get_field(changeset, :created_at) do
      changeset
    else
      put_change(changeset, :created_at, DateTime.utc_now())
    end
  end

  defp truncate_created_at(changeset) do
    update_change(changeset, :created_at, fn
      %DateTime{} = datetime -> DateTime.truncate(datetime, :second)
      value -> value
    end)
  end
end
