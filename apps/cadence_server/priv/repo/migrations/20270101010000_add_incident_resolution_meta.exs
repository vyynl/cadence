defmodule Cadence.Server.Repo.Migrations.AddIncidentResolutionMeta do
  use Ecto.Migration

  def change do
    alter table(:incidents) do
      add(:resolution_meta, :map, null: false, default: %{})
    end
  end
end
