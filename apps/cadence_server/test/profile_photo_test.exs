defmodule Cadence.Server.ProfilePhotosTest do
  use ExUnit.Case, async: false

  alias Cadence.Server.Accounts.User
  alias Cadence.Server.{ProfilePhotos, Repo}

  @png <<0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, "png-body">>
  @jpeg <<0xFF, 0xD8, 0xFF, 0xE0, "jpeg-body">>
  @webp <<"RIFF", 0::little-32, "WEBP", "webp-body">>

  setup do
    pid = Ecto.Adapters.SQL.Sandbox.start_owner!(Repo, shared: false)
    on_exit(fn -> Ecto.Adapters.SQL.Sandbox.stop_owner(pid) end)
    suffix = System.unique_integer([:positive])
    user = Ash.Seed.seed!(User, %{email: "photo-#{suffix}@example.com", name: "Photo User"})
    {:ok, user: user}
  end

  test "detects PNG, JPEG, and WebP magic bytes and rejects other payloads", %{user: user} do
    assert ProfilePhotos.image_content_type(@png) == "image/png"
    assert ProfilePhotos.image_content_type(@jpeg) == "image/jpeg"
    assert ProfilePhotos.image_content_type(@webp) == "image/webp"
    assert ProfilePhotos.image_content_type("<svg></svg>") == nil
    assert ProfilePhotos.image_content_type("GIF89a") == nil

    assert {:ok, summary} = ProfilePhotos.set_upload(user.id, @png)
    assert summary.kind == "upload"
    assert summary.user_id == user.id
    assert summary.crop_x == 50.0
    assert summary.crop_y == 50.0
    assert summary.crop_zoom == 1.0
    assert String.starts_with?(ProfilePhotos.src(summary), "/avatars/#{user.id}?v=")

    assert {:ok, %{data: @png, content_type: "image/png", sha256: sha}} =
             ProfilePhotos.upload(user.id)

    assert String.length(sha) == 64

    assert {:error, :unsupported_type} = ProfilePhotos.set_upload(user.id, "<svg></svg>")
    assert {:error, :empty} = ProfilePhotos.set_upload(user.id, "")

    assert {:error, :too_large} =
             ProfilePhotos.set_upload(
               user.id,
               <<0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A>> <>
                 :binary.copy("x", ProfilePhotos.max_upload_bytes())
             )
  end

  test "supports JPEG and WebP uploads and overwrites the single row per user", %{user: user} do
    assert {:ok, first} = ProfilePhotos.set_upload(user.id, @png)
    assert {:ok, second} = ProfilePhotos.set_upload(user.id, @webp)
    assert second.sha256 != first.sha256
    assert ProfilePhotos.summary(user.id).kind == "upload"
    assert {:ok, %{content_type: "image/webp"}} = ProfilePhotos.upload(user.id)
  end

  test "validates HTTPS image URLs and clears pictures", %{user: user} do
    for invalid <- [
          "http://example.com/a.png",
          "javascript:alert(1)",
          "https://",
          "https://example.com/has space.png",
          "data:image/png;base64,abc",
          String.duplicate("https://example.com/", 40)
        ] do
      assert {:error, :invalid_url} = ProfilePhotos.set_url(user.id, invalid)
    end

    assert {:ok, summary} = ProfilePhotos.set_url(user.id, " https://example.com/me.jpg ")
    assert summary.kind == "url"
    assert summary.url == "https://example.com/me.jpg"
    assert ProfilePhotos.src(summary) == "https://example.com/me.jpg"
    assert {:error, :not_upload} = ProfilePhotos.upload(user.id) |> normalize_error()

    assert :ok = ProfilePhotos.clear(user.id)
    assert ProfilePhotos.summary(user.id) == nil
    assert :ok = ProfilePhotos.clear(user.id)
    assert ProfilePhotos.avatar_src("not-a-uuid") == nil
    assert ProfilePhotos.summary("not-a-uuid") == nil
  end

  test "stores validated crop focal points/zoom and resets them on a new picture", %{user: user} do
    assert {:error, :no_photo} = ProfilePhotos.update_crop(user.id, 25, 75, 2)

    assert {:ok, _summary} = ProfilePhotos.set_upload(user.id, @png)
    assert {:ok, cropped} = ProfilePhotos.update_crop(user.id, "25", 75, 2.0)
    assert cropped.crop_x == 25.0
    assert cropped.crop_y == 75.0
    assert cropped.crop_zoom == 2.0

    style = ProfilePhotos.crop_style(cropped)
    assert style =~ "object-position: 25% 75%"
    assert style =~ "translate(-25%, 25%)"
    assert style =~ "scale(2)"

    for {x, y, zoom} <- [{101, 50, 1}, {-1, 50, 1}, {50, 50, 0.5}, {50, 50, 4}, {"nope", 50, 1}] do
      assert {:error, :invalid_crop} = ProfilePhotos.update_crop(user.id, x, y, zoom)
    end

    assert {:ok, reset} = ProfilePhotos.set_url(user.id, "https://example.com/me.jpg")
    assert reset.crop_x == 50.0
    assert reset.crop_y == 50.0
    assert reset.crop_zoom == 1.0
  end

  test "the migration created the profile photo table and crop columns", %{user: user} do
    assert %{rows: [[1]]} =
             Repo.query!(
               "SELECT count(*) FROM information_schema.tables WHERE table_name = 'user_profile_photos'"
             )

    assert %{rows: [[3]]} =
             Repo.query!(
               "SELECT count(*) FROM information_schema.columns WHERE table_name = 'user_profile_photos' AND column_name IN ('crop_x', 'crop_y', 'crop_zoom')"
             )

    assert {:ok, _summary} = ProfilePhotos.set_upload(user.id, @jpeg)
  end

  defp normalize_error(:error), do: {:error, :not_upload}
  defp normalize_error(other), do: other
end
