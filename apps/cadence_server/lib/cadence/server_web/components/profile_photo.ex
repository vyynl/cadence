defmodule Cadence.ServerWeb.Components.ProfilePhoto do
  @moduledoc """
  Shared profile-picture panel for Account settings and Portfolio Studio
  (spec §7.4, §7.8). Upload/link/remove are ordinary CSRF-protected POST forms;
  the Studio passes `return_to="/account/portfolio"` so a upload returns to the
  editor instead of leaving the page.
  """

  use Phoenix.Component

  alias Cadence.Server.ProfilePhotos
  alias Cadence.ServerWeb.Components.Core

  attr :photo, :any, default: nil
  attr :user, :any, required: true
  attr :return_to, :string, default: "/account"

  def card(assigns) do
    assigns =
      assigns
      |> assign(:src, ProfilePhotos.src(assigns.photo))
      |> assign(:initial, user_initial(assigns.user))
      |> assign(:csrf, Plug.CSRFProtection.get_csrf_token())

    ~H"""
    <Core.section_card id="profile-picture" title="Profile picture" class="account-card">
      <p class="auth-note">
        Shown in Bio blocks on the public portfolio. Upload a PNG, JPEG, or WebP
        image up to 2 MB, or link an HTTPS image. The same picture is used here
        and in Portfolio Studio's Bio blocks.
      </p>

      <div class="profile-photo-editor">
        <div class="profile-photo-preview" aria-hidden="true">
          <img :if={@src} src={@src} alt="" class="profile-photo-image" />
          <span :if={!@src} class="profile-photo-monogram">{@initial}</span>
        </div>

        <div class="profile-photo-controls space-y-3">
          <form
            action="/account/profile/photo"
            method="post"
            enctype="multipart/form-data"
            class="profile-photo-form space-y-2"
          >
            <input type="hidden" name="_csrf_token" value={@csrf} />
            <input :if={@return_to != "/account"} type="hidden" name="return_to" value={@return_to} />
            <Core.field
              label="Upload a photo"
              for="profile-photo-file"
              hint="PNG, JPEG, or WebP, up to 2 MB."
            >
              <input
                id="profile-photo-file"
                type="file"
                name="photo"
                accept="image/png,image/jpeg,image/webp"
                required
                class="file-input file-input-bordered w-full"
              />
            </Core.field>
            <Core.button type="submit" variant={:primary} size={:sm}>
              Upload photo
            </Core.button>
          </form>

          <form action="/account/profile/photo" method="post" class="profile-photo-form space-y-2">
            <input type="hidden" name="_csrf_token" value={@csrf} />
            <input :if={@return_to != "/account"} type="hidden" name="return_to" value={@return_to} />
            <Core.input
              label="Or link an image URL"
              name="photo_url"
              id="profile-photo-url"
              type="url"
              placeholder="https://example.com/photo.jpg"
              hint="HTTPS only; the image loads from that URL."
            />
            <Core.button type="submit" variant={:outline} size={:sm}>
              Use image URL
            </Core.button>
          </form>

          <form :if={@photo} action="/account/profile/photo/delete" method="post">
            <input type="hidden" name="_csrf_token" value={@csrf} />
            <input :if={@return_to != "/account"} type="hidden" name="return_to" value={@return_to} />
            <Core.button type="submit" variant={:ghost} size={:sm}>
              Remove profile picture
            </Core.button>
          </form>
        </div>
      </div>
    </Core.section_card>
    """
  end

  defp user_initial(user) do
    display =
      case Map.get(user, :name) do
        name when is_binary(name) and name != "" -> name
        _other -> to_string(Map.get(user, :email, "?"))
      end

    display
    |> String.trim()
    |> String.first()
    |> case do
      nil -> "?"
      char -> String.upcase(char)
    end
  end
end
