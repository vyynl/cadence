defmodule Cadence.ServerWeb.ProfilePhotoControllerTest do
  use Cadence.ServerWeb.ConnCase, async: false

  import Plug.Conn
  import Phoenix.ConnTest

  alias Cadence.Server.Accounts.User
  alias Cadence.Server.ProfilePhotos
  alias Cadence.ServerWeb.PasskeyTestHelpers, as: H

  @png <<0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, "png-body">>

  setup do
    suffix = System.unique_integer([:positive])
    user = Ash.Seed.seed!(User, %{email: "avatar-#{suffix}@example.com", name: "Avatar User"})
    {:ok, user: user}
  end

  test "anonymous requests redirect to sign-in and store nothing", %{conn: conn, user: user} do
    conn = post(conn, "/account/profile/photo", %{"photo_url" => "https://example.com/a.png"})
    assert redirected_to(conn) == "/sign-in"
    assert ProfilePhotos.summary(user.id) == nil
  end

  test "uploads a validated image, serves it publicly, and redirects back", %{
    conn: conn,
    user: user
  } do
    conn = H.signed_conn(conn, user)

    response =
      conn
      |> put_req_header("content-type", "multipart/form-data; boundary=cadenceboundary")
      |> post(
        "/account/profile/photo",
        multipart_upload("photo", "me.png", "image/png", @png, "return_to", "/account")
      )

    assert redirected_to(response) == "/account"
    assert Phoenix.Flash.get(response.assigns.flash, :info) == "Profile picture updated."
    assert %{kind: "upload"} = ProfilePhotos.summary(user.id)

    avatar = build_conn() |> get("/avatars/#{user.id}")

    assert avatar.status == 200
    assert get_resp_header(avatar, "content-type") == ["image/png"]
    assert get_resp_header(avatar, "x-content-type-options") == ["nosniff"]
    assert get_resp_header(avatar, "content-disposition") == ["inline"]
    assert avatar.resp_body == @png
  end

  test "a Studio return_to redirects back to /account/portfolio", %{conn: conn, user: user} do
    conn = H.signed_conn(conn, user)

    response =
      post(conn, "/account/profile/photo", %{
        "photo_url" => "https://example.com/me.jpg",
        "return_to" => "/account/portfolio"
      })

    assert redirected_to(response) == "/account/portfolio"
    assert %{kind: "url", url: "https://example.com/me.jpg"} = ProfilePhotos.summary(user.id)
  end

  test "rejects unsupported files and unsafe return paths", %{conn: conn, user: user} do
    conn = H.signed_conn(conn, user)

    response =
      conn
      |> put_req_header("content-type", "multipart/form-data; boundary=cadenceboundary")
      |> post(
        "/account/profile/photo",
        multipart_upload(
          "photo",
          "evil.svg",
          "image/svg+xml",
          "<svg></svg>",
          "return_to",
          "//evil.example"
        )
      )

    assert redirected_to(response) == "/"
    assert Phoenix.Flash.get(response.assigns.flash, :error) =~ "PNG, JPEG, or WebP"
    assert ProfilePhotos.summary(user.id) == nil
  end

  test "validates linked image URLs", %{conn: conn, user: user} do
    conn = H.signed_conn(conn, user)

    response = post(conn, "/account/profile/photo", %{"photo_url" => "http://example.com/a.png"})
    assert redirected_to(response) == "/account"
    assert Phoenix.Flash.get(response.assigns.flash, :error) =~ "https://"
    assert ProfilePhotos.summary(user.id) == nil
  end

  test "saves crop focal point and zoom, and rejects invalid crops", %{conn: conn, user: user} do
    assert {:ok, _summary} = ProfilePhotos.set_upload(user.id, @png)
    conn = H.signed_conn(conn, user)

    response =
      post(conn, "/account/profile/photo/crop", %{
        "crop_x" => "25",
        "crop_y" => "75",
        "crop_zoom" => "2",
        "return_to" => "/account/portfolio"
      })

    assert redirected_to(response) == "/account/portfolio"
    assert Phoenix.Flash.get(response.assigns.flash, :info) == "Profile picture crop updated."
    summary = ProfilePhotos.summary(user.id)
    assert summary.crop_x == 25.0
    assert summary.crop_y == 75.0
    assert summary.crop_zoom == 2.0

    invalid =
      post(build_conn(), "/account/profile/photo/crop", %{
        "crop_x" => "500",
        "crop_y" => "50",
        "crop_zoom" => "1"
      })

    assert redirected_to(invalid) == "/sign-in"
  end

  test "rejects malformed crop params without changing the saved crop", %{conn: conn, user: user} do
    assert {:ok, _summary} = ProfilePhotos.set_upload(user.id, @png)
    assert {:ok, _summary} = ProfilePhotos.update_crop(user.id, 30, 40, 1.5)
    conn = H.signed_conn(conn, user)

    response =
      post(conn, "/account/profile/photo/crop", %{
        "crop_x" => "nope",
        "crop_y" => "40",
        "crop_zoom" => "1.5"
      })

    assert redirected_to(response) == "/account"
    assert Phoenix.Flash.get(response.assigns.flash, :error) =~ "Could not save that crop"
    summary = ProfilePhotos.summary(user.id)
    assert summary.crop_x == 30.0
    assert summary.crop_y == 40.0
    assert summary.crop_zoom == 1.5
  end

  test "removes the profile picture and the avatar route returns 404 afterwards", %{
    conn: conn,
    user: user
  } do
    assert {:ok, _summary} = ProfilePhotos.set_upload(user.id, @png)
    conn = H.signed_conn(conn, user)

    response = post(conn, "/account/profile/photo/delete", %{"return_to" => "/account"})
    assert redirected_to(response) == "/account"
    assert Phoenix.Flash.get(response.assigns.flash, :info) == "Profile picture removed."
    assert ProfilePhotos.summary(user.id) == nil

    missing = build_conn() |> get("/avatars/#{user.id}")
    assert missing.status == 404
    assert get_resp_header(missing, "content-type") == ["text/plain; charset=utf-8"]

    bad = build_conn() |> get("/avatars/not-a-uuid")
    assert bad.status == 404
  end

  defp multipart_upload(field, filename, type, bytes, extra_field, extra_value) do
    boundary = "cadenceboundary"

    [
      "--#{boundary}\r\n",
      "Content-Disposition: form-data; name=\"#{field}\"; filename=\"#{filename}\"\r\n",
      "Content-Type: #{type}\r\n\r\n",
      bytes,
      "\r\n--#{boundary}\r\n",
      "Content-Disposition: form-data; name=\"#{extra_field}\"\r\n\r\n",
      extra_value,
      "\r\n--#{boundary}--\r\n"
    ]
    |> IO.iodata_to_binary()
  end
end
