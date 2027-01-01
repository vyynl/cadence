defmodule Cadence.Server.Repo.Migrations.WidenNodeMessageToText do
  use Ecto.Migration

  def change do
    alter table(:nodes) do
      modify(:message, :text, from: :string)
    end
  end
end
