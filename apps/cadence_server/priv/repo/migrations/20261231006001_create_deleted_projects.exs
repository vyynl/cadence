defmodule Cadence.Server.Repo.Migrations.CreateDeletedProjects do
  use Ecto.Migration

  def change do
    create table(:deleted_projects, primary_key: false) do
      add(:project_id, :binary_id, primary_key: true)
      add(:deleted_at, :utc_datetime_usec, null: false)
      add(:deleted_by, :binary_id)
    end
  end
end
