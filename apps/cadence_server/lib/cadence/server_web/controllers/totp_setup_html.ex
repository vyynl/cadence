defmodule Cadence.ServerWeb.TotpSetupHTML do
  @moduledoc false

  use Cadence.ServerWeb, :html

  alias Cadence.ServerWeb.Components.{Auth, Core}

  embed_templates("totp_setup_html/*")
end
