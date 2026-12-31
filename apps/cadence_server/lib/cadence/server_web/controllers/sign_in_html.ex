defmodule Cadence.ServerWeb.SignInHTML do
  @moduledoc false

  use Cadence.ServerWeb, :html

  alias Cadence.ServerWeb.Components.{Auth, Core}

  embed_templates("sign_in_html/*")
end
