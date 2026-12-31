defmodule Cadence.ServerWeb.TotpHTML do
  @moduledoc false

  use Cadence.ServerWeb, :html

  alias Cadence.ServerWeb.Components.{Auth, Core}

  embed_templates("totp_html/*")
end
