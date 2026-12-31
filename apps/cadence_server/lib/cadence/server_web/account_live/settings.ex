defmodule Cadence.ServerWeb.AccountLive.Settings do
  @moduledoc """
  Account settings (spec §7.4): email, local password, mandatory TOTP
  management, recovery codes, daemon token revocation, and session revocation.

  The route is behind `:require_sudo_mode`, and every event re-checks the sudo
  window before touching credentials. TOTP and recovery-code submissions also
  share the per-user verification limit.
  """

  use Cadence.ServerWeb, :live_view

  alias Cadence.Server.Accounts
  alias Cadence.Server.Accounts.LocalAuth
  alias Cadence.Server.Accounts.TOTP
  alias Cadence.Server.AuthRateLimit
  alias Cadence.Server.Passkeys.Config
  alias Cadence.Server.ProfilePhotos
  alias Cadence.ServerWeb.Components.{Core, ProfilePhoto}
  alias Cadence.ServerWeb.Presentation
  alias Cadence.ServerWeb.UserAuth

  @impl true
  def mount(_params, _session, socket) do
    socket =
      socket
      |> assign(:page_title, "Account · Cadence")
      |> assign(:active_nav, :account)
      |> assign(:active_account_tab, :account)
      |> assign(:enrollment, nil)
      |> assign(:recovery_codes, nil)
      |> assign(:form, to_form(%{"password" => "", "password_confirmation" => ""}, as: :password))

    {:ok, refresh_account(socket)}
  end

  @impl true
  def handle_event("change_password", %{"password" => params}, socket) do
    with_sudo(socket, fn socket, user ->
      password = Map.get(params, "password", "")
      confirmation = Map.get(params, "password_confirmation", "")

      case LocalAuth.set_password(user, password, confirmation) do
        {:ok, _updated} ->
          UserAuth.revoke_all_except(user.id, socket.assigns.current_session.id)

          {:noreply,
           socket
           |> put_flash(:info, "Password updated. Other sessions were signed out.")
           |> assign(
             :form,
             to_form(%{"password" => "", "password_confirmation" => ""}, as: :password)
           )}

        {:error, error} ->
          {:noreply, put_flash(socket, :error, password_error(error))}
      end
    end)
  end

  def handle_event("start_totp", _params, socket) do
    with_sudo(socket, fn socket, user ->
      if TOTP.enabled?(user) do
        {:noreply, put_flash(socket, :info, "Two-factor authentication is already enabled.")}
      else
        case TOTP.begin_enrollment(user) do
          {:ok, user, secret} ->
            {:noreply,
             socket
             |> assign(:current_user, user)
             |> assign(:enrollment, %{
               secret: TOTP.format_secret(secret),
               qr_data_uri: TOTP.qr_data_uri(user, secret),
               error: nil
             })}

          :error ->
            {:noreply, put_flash(socket, :error, "Could not start enrollment. Try again.")}
        end
      end
    end)
  end

  def handle_event("confirm_totp", %{"code" => code}, socket) do
    with_sudo(socket, fn socket, user ->
      if AuthRateLimit.allow_totp?(user.id) do
        case TOTP.confirm_enrollment(user, code) do
          {:ok, user, codes} ->
            {:noreply,
             socket
             |> assign(:current_user, user)
             |> assign(:enrollment, nil)
             |> assign(:recovery_codes, codes)
             |> put_flash(:info, "Two-factor authentication enabled.")
             |> refresh_account()}

          {:error, :invalid_code} ->
            {:noreply, put_enrollment_error(socket, user, "That code is not valid.")}

          {:error, _reason} ->
            {:noreply, put_flash(socket, :error, "Could not enable two-factor authentication.")}
        end
      else
        {:noreply, put_flash(socket, :error, "Too many attempts. Try again later.")}
      end
    end)
  end

  def handle_event("regenerate_recovery_codes", %{"code" => code}, socket) do
    with_sudo(socket, fn socket, user ->
      cond do
        not AuthRateLimit.allow_totp?(user.id) ->
          {:noreply, put_flash(socket, :error, "Too many attempts. Try again later.")}

        TOTP.verify(user, code) != :ok ->
          {:noreply, put_flash(socket, :error, "That code is not valid.")}

        true ->
          case TOTP.regenerate_recovery_codes(user) do
            {:ok, codes} ->
              {:noreply,
               socket
               |> assign(:recovery_codes, codes)
               |> put_flash(:info, "New recovery codes generated. Old codes no longer work.")
               |> refresh_account()}

            {:error, _reason} ->
              {:noreply, put_flash(socket, :error, "Could not generate recovery codes.")}
          end
      end
    end)
  end

  def handle_event("disable_totp", %{"code" => code}, socket) do
    with_sudo(socket, fn socket, user ->
      cond do
        not AuthRateLimit.allow_totp?(user.id) ->
          {:noreply, put_flash(socket, :error, "Too many attempts. Try again later.")}

        TOTP.verify(user, code) != :ok ->
          {:noreply, put_flash(socket, :error, "That code is not valid.")}

        true ->
          case TOTP.disable(user) do
            {:ok, updated} ->
              {:noreply,
               socket
               |> assign(:current_user, updated)
               |> assign(:recovery_codes, nil)
               |> put_flash(
                 :info,
                 "Two-factor authentication disabled. Password sign-in will require enrollment again."
               )
               |> refresh_account()}

            {:error, _reason} ->
              {:noreply,
               put_flash(socket, :error, "Could not disable two-factor authentication.")}
          end
      end
    end)
  end

  def handle_event("sign_out_everywhere", _params, socket) do
    with_sudo(socket, fn socket, user ->
      UserAuth.revoke_all(user.id)

      {:noreply,
       socket
       |> put_flash(:info, "Signed out of every session.")
       |> push_navigate(to: "/sign-in")}
    end)
  end

  def handle_event("revoke_token", %{"id" => token_id}, socket) do
    with_sudo(socket, fn socket, user ->
      case Accounts.revoke_api_key(user, token_id) do
        :ok ->
          {:noreply,
           socket
           |> put_flash(
             :info,
             "Daemon token revoked. Any daemon using it gets 401 until it is configured with a new token."
           )
           |> refresh_tokens()}

        {:error, :not_found} ->
          {:noreply,
           socket
           |> put_flash(:error, "That daemon token could not be found.")
           |> refresh_tokens()}

        {:error, _reason} ->
          {:noreply, put_flash(socket, :error, "Could not revoke that token. Try again.")}
      end
    end)
  end

  def handle_event("revoke_token", _params, socket) do
    with_sudo(socket, fn socket, _user ->
      {:noreply, put_flash(socket, :error, "That daemon token could not be found.")}
    end)
  end

  def handle_event("reload_account", _params, socket) do
    {:noreply, refresh_account(socket)}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="account-page page-reading space-y-5">
      <Core.page_header
        eyebrow="Account"
        title="Account"
        subtitle="Manage the credentials for this Cadence account."
      />

      <Core.section_card title="Email" class="account-card">
        <p class="account-value font-medium">{to_string(@current_user.email)}</p>
        <p class="auth-note">Accounts are created and reset by the operator.</p>
      </Core.section_card>

      <%= cond do %>
        <% @profile_photo.loading -> %>
          <Core.section_card title="Profile picture" class="account-card">
            <div class="space-y-2" aria-busy="true">
              <p class="sr-only">Loading profile picture…</p>
              <div class="skeleton-line w-1/2"></div>
              <div class="skeleton-line w-2/3"></div>
            </div>
          </Core.section_card>
        <% @profile_photo.failed -> %>
          <Core.section_card title="Profile picture" class="account-card">
            <p class="field-error" role="alert">Could not load your profile picture.</p>
            <Core.button
              variant={:outline}
              size={:sm}
              phx-click="reload_account"
              phx-disable-with="Reloading…"
            >
              Try again
            </Core.button>
          </Core.section_card>
        <% true -> %>
          <ProfilePhoto.card
            photo={@profile_photo.result}
            user={@current_user}
            return_to="/account"
          />
      <% end %>

      <Core.section_card title="Password" class="account-card">
        <p :if={@current_user.hashed_password} class="account-value">
          A local password is set.
        </p>
        <p :if={!@current_user.hashed_password} class="account-value">
          No local password is set. OAuth and passkeys are the current sign-in methods.
        </p>

        <.form
          for={@form}
          id="password-form"
          phx-submit="change_password"
          class="account-form space-y-3"
        >
          <Core.input
            label="New password"
            name="password[password]"
            id="password-password"
            type="password"
            autocomplete="new-password"
            required
          />
          <Core.input
            label="Confirm new password"
            name="password[password_confirmation]"
            id="password-password_confirmation"
            type="password"
            autocomplete="new-password"
            required
          />
          <Core.button type="submit" variant={:primary} phx-disable-with="Updating…">
            {if @current_user.hashed_password, do: "Change password", else: "Set password"}
          </Core.button>
        </.form>
        <p class="auth-note">At least 12 characters. Other sessions are signed out.</p>
      </Core.section_card>

      <Core.section_card title="Two-factor authentication" class="account-card">
        <%= cond do %>
          <% @recovery_count.loading -> %>
            <div class="space-y-2" aria-busy="true">
              <p class="sr-only">Loading recovery codes…</p>
              <div class="skeleton-line w-1/2"></div>
              <div class="skeleton-line w-2/3"></div>
            </div>
          <% @recovery_count.failed -> %>
            <p class="field-error" role="alert">Could not load the account state.</p>
            <Core.button
              variant={:outline}
              size={:sm}
              phx-click="reload_account"
              phx-disable-with="Reloading…"
            >
              Try again
            </Core.button>
          <% TOTP.enabled?(@current_user) -> %>
            <p class="account-value">
              TOTP is enabled. {recovery_count_label(@recovery_count.result)}
            </p>

            <form id="regenerate-form" phx-submit="regenerate_recovery_codes" class="account-form space-y-3">
              <Core.field label="Current code to regenerate recovery codes" for="regenerate-code">
                <input
                  id="regenerate-code"
                  type="text"
                  name="code"
                  inputmode="numeric"
                  autocomplete="one-time-code"
                  spellcheck="false"
                  class="input input-bordered w-full totp-code"
                  required
                />
              </Core.field>
              <Core.button type="submit" variant={:outline} size={:sm} phx-disable-with="Generating…">
                Regenerate recovery codes
              </Core.button>
            </form>

            <form id="disable-totp-form" phx-submit="disable_totp" class="account-form space-y-3">
              <Core.field label="Current code to disable TOTP" for="disable-code">
                <input
                  id="disable-code"
                  type="text"
                  name="code"
                  inputmode="numeric"
                  autocomplete="one-time-code"
                  spellcheck="false"
                  class="input input-bordered w-full totp-code"
                  required
                />
              </Core.field>
              <Core.button type="submit" variant={:error} size={:sm} phx-disable-with="Disabling…">
                Disable TOTP
              </Core.button>
            </form>
          <% @enrollment -> %>
            <div class="totp-step space-y-2">
              <h3 class="text-lg">1. Scan this QR code</h3>
              <div :if={@enrollment.qr_data_uri} class="qr-frame">
                <img
                  src={@enrollment.qr_data_uri}
                  alt="TOTP enrollment QR code"
                  class="qr-code totp-qr"
                />
              </div>
              <p class="auth-note">Or enter this secret manually:</p>
              <code class="totp-secret">{@enrollment.secret}</code>
            </div>
            <p :if={@enrollment.error} class="field-error" role="alert">{@enrollment.error}</p>
            <form id="confirm-totp-form" phx-submit="confirm_totp" class="account-form space-y-3">
              <Core.field label="2. Confirm the code" for="confirm-code">
                <input
                  id="confirm-code"
                  type="text"
                  name="code"
                  inputmode="numeric"
                  autocomplete="one-time-code"
                  spellcheck="false"
                  class="input input-bordered w-full totp-code"
                  required
                />
              </Core.field>
              <Core.button type="submit" variant={:primary} size={:sm} phx-disable-with="Enabling…">
                Enable two-factor authentication
              </Core.button>
            </form>
          <% true -> %>
            <p class="account-value">TOTP is not enabled.</p>
            <p class="auth-note">
              Password sign-in requires two-factor authentication; OAuth and passkey sign-ins may opt in.
            </p>
            <Core.button
              variant={:primary}
              size={:sm}
              phx-click="start_totp"
              phx-disable-with="Starting…"
            >
              Set up two-factor authentication
            </Core.button>
        <% end %>

        <div :if={@recovery_codes} class="recovery-panel">
          <h3>Save your recovery codes</h3>
          <p class="auth-note">Each code works once and will not be shown again.</p>
          <ul class="recovery-grid" aria-label="Recovery codes">
            <li :for={code <- @recovery_codes}><code>{code}</code></li>
          </ul>
        </div>
      </Core.section_card>

      <Core.section_card title="Security keys and passkeys" class="account-card">
        <p :if={Config.enabled?()} class="account-value">
          <Core.button href="/account/security" variant={:outline} size={:sm}>
            <Core.icon name="key" class="size-4" /> Manage security keys and passkeys
          </Core.button>
        </p>
        <p :if={!Config.enabled?()} class="auth-note">
          Passkeys are disabled on this deployment.
        </p>
      </Core.section_card>

      <Core.section_card title="Daemon tokens" class="account-card">
        <%= cond do %>
          <% @api_keys.loading -> %>
            <div class="space-y-2" aria-busy="true">
              <p class="sr-only">Loading daemon tokens…</p>
              <div class="skeleton-line w-2/3"></div>
              <div class="skeleton-line w-1/2"></div>
            </div>
          <% @api_keys.failed -> %>
            <p class="field-error" role="alert">Could not load your daemon tokens.</p>
            <Core.button
              variant={:outline}
              size={:sm}
              phx-click="reload_account"
              phx-disable-with="Reloading…"
            >
              Try again
            </Core.button>
          <% @api_keys.result == [] -> %>
            <p class="auth-note">No daemon tokens yet.</p>
          <% true -> %>
            <ul class="credential-list" aria-label="Your daemon tokens">
              <li :for={token <- @api_keys.result} class="credential-card">
                <div class="credential-main">
                  <h3>{token_name(token)}</h3>
                  <p class="muted text-sm">
                    created {Presentation.format_time(token.inserted_at)}
                    <span aria-hidden="true">·</span>
                    {token_expiry(token)}
                  </p>
                </div>

                <div class="credential-actions">
                  <button
                    type="button"
                    class="btn btn-error btn-sm hl"
                    phx-click="revoke_token"
                    phx-value-id={token.id}
                    phx-disable-with="Revoking…"
                    aria-label={"Revoke #{token_name(token)}"}
                    data-confirm={
                      "Revoke #{token_name(token)}? Any daemon using it stops syncing until a new token is configured."
                    }
                  >
                    Revoke
                  </button>
                </div>
              </li>
            </ul>
        <% end %>

        <p class="account-value auth-note">
          Daemons authenticate with these tokens. Revoking one takes effect on the next request.
        </p>
        <div class="mt-2 flex flex-wrap items-center gap-2">
          <Core.button href="/auth/tokens/new" variant={:outline} size={:sm}>
            <Core.icon name="plus" class="size-4" /> Create a daemon token
          </Core.button>
        </div>
      </Core.section_card>

      <Core.section_card title="Sessions" class="account-card">
        <p class="account-value">Signed in as {to_string(@current_user.email)}.</p>
        <Core.button
          variant={:outline}
          size={:sm}
          phx-click="sign_out_everywhere"
          phx-disable-with="Signing out…"
        >
          Sign out of every session
        </Core.button>
      </Core.section_card>
    </div>
    """
  end

  defp with_sudo(socket, fun) do
    if UserAuth.sudo_mode?(socket.assigns.current_session) do
      fun.(socket, socket.assigns.current_user)
    else
      {:noreply,
       socket
       |> put_flash(:error, "Re-authenticate to continue.")
       |> push_navigate(to: "/sign-in?sudo=1&return_to=/account")}
    end
  end

  defp refresh_account(socket) do
    user = socket.assigns.current_user

    socket
    |> assign_async([:recovery_count], fn ->
      {:ok, %{recovery_count: TOTP.count_unused(user)}}
    end)
    |> refresh_profile_photo()
    |> refresh_tokens()
  end

  defp refresh_profile_photo(socket) do
    user = socket.assigns.current_user

    assign_async(socket, :profile_photo, fn ->
      {:ok, %{profile_photo: ProfilePhotos.summary(user.id)}}
    end)
  end

  # A separate async op from the account state: a token read failure must not
  # blank the TOTP section.
  defp refresh_tokens(socket) do
    user = socket.assigns.current_user

    assign_async(socket, :api_keys, fn ->
      case Accounts.list_api_keys(user) do
        {:ok, api_keys} -> {:ok, %{api_keys: api_keys}}
        {:error, _reason} -> {:error, :storage_error}
      end
    end)
  end

  defp token_name(%{name: name}) when is_binary(name) do
    case String.trim(name) do
      "" -> "Unnamed token"
      trimmed -> trimmed
    end
  end

  defp token_name(_token), do: "Unnamed token"

  defp token_expiry(%{expires_at: %DateTime{} = expires_at}) do
    if DateTime.compare(expires_at, DateTime.utc_now()) == :lt do
      "expired #{Presentation.format_time(expires_at)}"
    else
      "expires #{Presentation.format_time(expires_at)}"
    end
  end

  defp token_expiry(_token), do: "no expiry"

  defp put_enrollment_error(socket, user, message) do
    socket
    |> assign(:current_user, user)
    |> assign(:enrollment, %{
      secret: nil,
      qr_data_uri: nil,
      error: message
    })
    |> then(fn socket ->
      case TOTP.begin_enrollment(user) do
        {:ok, _user, secret} ->
          assign(socket, :enrollment, %{
            secret: TOTP.format_secret(secret),
            qr_data_uri: TOTP.qr_data_uri(user, secret),
            error: message
          })

        :error ->
          socket
      end
    end)
  end

  defp password_error(:too_short), do: "Use at least #{LocalAuth.min_length()} characters."
  defp password_error(:too_long), do: "Use at most #{LocalAuth.max_length()} characters."
  defp password_error(:mismatch), do: "The passwords do not match."
  defp password_error(:blank), do: "Enter a password."
  defp password_error(_error), do: "Could not update the password."

  defp recovery_count_label(1), do: "One recovery code remaining."
  defp recovery_count_label(count), do: "#{count} recovery codes remaining."
end
