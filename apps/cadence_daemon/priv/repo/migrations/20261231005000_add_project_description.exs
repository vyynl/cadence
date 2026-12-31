defmodule Cadence.Daemon.Repo.Migrations.AddProjectDescription do
  use Ecto.Migration

  def change do
    alter table(:projects) do
      add(:description, :text)
    end
  end
end
