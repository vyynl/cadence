defmodule Cadence.Server.Repo.Migrations.AddIncidentReview do
  use Ecto.Migration

  def change do
    alter table(:incidents) do
      add(:resolution, :string)
    end

    create table(:incident_comments, primary_key: false) do
      add(:id, :binary_id, primary_key: true)
      add(:project_id, :binary_id, null: false)
      add(:incident_id, :binary_id, null: false)
      add(:author_id, :binary_id, null: false)
      add(:body, :text, null: false)
      add(:created_at, :utc_datetime_usec, null: false)
    end

    create(index(:incident_comments, [:project_id, :incident_id, :created_at]))
    create(index(:incident_comments, [:incident_id]))
  end
end
