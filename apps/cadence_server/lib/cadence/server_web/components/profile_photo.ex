defmodule Cadence.ServerWeb.Components.ProfilePhoto do
  @moduledoc """
  Shared profile-picture panel for Account settings and Portfolio Studio
  (spec §7.4, §7.8). Upload/link/remove/crop are ordinary CSRF-protected POST
  forms; the Studio passes `return_to="/account/portfolio"` so an upload returns
  to the editor instead of leaving the page.

  Clicking the current picture opens a native `<dialog>` crop editor; the
  browser script (`portfolio.js`) handles drag-to-move and zoom, while the
  server stores the validated focal-point/zoom values.
  """

  use Phoenix.Component

  alias Cadence.Server.ProfilePhotos
  alias Cadence.ServerWeb.Components.Core

  attr :photo, :any, default: nil
  attr :user, :any, required: true
  attr :return_to, :string, default: "/account"

  def card(assigns) do
    photo = assigns.photo

    assigns =
      assigns
      |> assign(:src, ProfilePhotos.src(photo))
      |> assign(:crop_style, ProfilePhotos.crop_style(photo))
      |> assign(:crop_x, crop_text(photo, :crop_x, 50.0))
      |> assign(:crop_y, crop_text(photo, :crop_y, 50.0))
      |> assign(:crop_zoom, crop_text(photo, :crop_zoom, 1.0))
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
        <div class="profile-photo-preview-wrap">
          <%= if @src do %>
            <button
              type="button"
              class="profile-photo-preview profile-photo-preview-button"
              data-photo-crop-open
              aria-label="Adjust profile picture crop"
              title="Click to adjust crop"
            >
              <img src={@src} alt="" class="profile-photo-image" style={@crop_style} />
            </button>
            <p class="field-hint">Click the picture to adjust crop.</p>
          <% else %>
            <div class="profile-photo-preview" aria-hidden="true">
              <span class="profile-photo-monogram">{@initial}</span>
            </div>
          <% end %>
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

      <dialog
        class="photo-crop-dialog"
        data-photo-crop-dialog
        aria-labelledby="photo-crop-title"
      >
        <form
          action="/account/profile/photo/crop"
          method="post"
          class="photo-crop-form"
          data-photo-crop-form
        >
          <input type="hidden" name="_csrf_token" value={@csrf} />
          <input :if={@return_to != "/account"} type="hidden" name="return_to" value={@return_to} />
          <input
            type="hidden"
            name="crop_x"
            value={@crop_x}
            data-photo-crop-input="x"
          />
          <input
            type="hidden"
            name="crop_y"
            value={@crop_y}
            data-photo-crop-input="y"
          />
          <input
            type="hidden"
            name="crop_zoom"
            value={@crop_zoom}
            data-photo-crop-input="zoom"
          />

          <h3 id="photo-crop-title" class="display-lg text-lg">Adjust profile picture</h3>
          <p class="muted text-sm">
            Drag the image to move it around the frame, or use the zoom slider.
          </p>

          <div
            class="photo-crop-stage"
            data-photo-crop-stage
            data-crop-x={@crop_x}
            data-crop-y={@crop_y}
            data-crop-zoom={@crop_zoom}
            tabindex="0"
            role="application"
            aria-label="Profile picture crop frame. Drag to move, or use arrow keys."
          >
            <img
              :if={@src}
              src={@src}
              alt=""
              class="photo-crop-image"
              data-photo-crop-preview
              style={@crop_style}
              draggable="false"
            />
          </div>

          <div class="photo-crop-controls">
            <label class="field-label" for="photo-crop-zoom">Zoom</label>
            <input
              id="photo-crop-zoom"
              type="range"
              min="1"
              max="3"
              step="0.01"
              value={@crop_zoom}
              data-photo-crop-zoom
            />
            <div class="photo-crop-actions">
              <Core.button type="submit" variant={:primary} size={:sm}>
                Save crop
              </Core.button>
              <Core.button type="button" variant={:ghost} size={:sm} data-photo-crop-reset>
                Center
              </Core.button>
              <Core.button type="button" variant={:outline} size={:sm} data-photo-crop-close>
                Cancel
              </Core.button>
            </div>
          </div>
        </form>
      </dialog>
    </Core.section_card>
    """
  end

  defp crop_text(photo, key, default) do
    value =
      case photo do
        %{^key => value} when is_number(value) -> value
        _other -> default
      end

    value
    |> min(if(key == :crop_zoom, do: 3.0, else: 100.0))
    |> max(if(key == :crop_zoom, do: 1.0, else: 0.0))
    |> Kernel.*(1.0)
    |> Float.round(2)
    |> :erlang.float_to_binary(decimals: 2)
    |> String.trim_trailing("0")
    |> String.trim_trailing(".")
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
