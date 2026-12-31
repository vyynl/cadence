defmodule Cadence.Server.Repo.Migrations.AddProfilePhotoCrop do
  @moduledoc """
  Stores the CSS crop/focal-point tuning for a profile picture (spec §7.4,
  §7.8): horizontal/vertical focal percentages and a 1–3× zoom.
  """

  use Ecto.Migration

  def change do
    alter table(:user_profile_photos) do
      add(:crop_x, :float, null: false, default: 50.0)
      add(:crop_y, :float, null: false, default: 50.0)
      add(:crop_zoom, :float, null: false, default: 1.0)
    end

    create constraint(:user_profile_photos, :user_profile_photos_crop_bounds,
             check:
               "crop_x >= 0 AND crop_x <= 100 AND crop_y >= 0 AND crop_y <= 100 AND crop_zoom >= 1 AND crop_zoom <= 3"
           )
  end
end
