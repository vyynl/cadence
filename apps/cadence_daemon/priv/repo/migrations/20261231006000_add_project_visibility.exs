defmodule Cadence.Daemon.Repo.Migrations.AddProjectVisibility do
  use Ecto.Migration

  def change do
    alter table(:projects) do
      add(:visibility, :string, null: false, default: "public")
    end
  end
end
