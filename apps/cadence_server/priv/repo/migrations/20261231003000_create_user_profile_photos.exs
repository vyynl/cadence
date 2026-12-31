defmodule Cadence.Server.Repo.Migrations.CreateUserProfilePhotos do
  @moduledoc """
  Per-user profile pictures (spec §7.4, §7.8). Uploads live in their own row
  (never on `users`, which is loaded on every authenticated request); a linked
  image stores only its validated HTTPS URL.
  """

  use Ecto.Migration

  def change do
    create table(:user_profile_photos, primary_key: false) do
      add(
        :user_id,
        references(:users, type: :binary_id, on_delete: :delete_all),
        primary_key: true,
        null: false
      )

      add(:kind, :string, null: false)
      add(:url, :text)
      add(:data, :binary)
      add(:content_type, :string)
      add(:sha256, :string)
      timestamps(type: :utc_datetime_usec)
    end

    create constraint(:user_profile_photos, :user_profile_photos_kind,
             check: "kind IN ('upload', 'url')"
           )

    create constraint(:user_profile_photos, :user_profile_photos_payload,
             check:
               "(kind = 'upload' AND data IS NOT NULL AND content_type IS NOT NULL AND sha256 IS NOT NULL) OR (kind = 'url' AND url IS NOT NULL)"
           )
  end
end
