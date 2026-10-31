defmodule ReviewRelayWeb.SSLPolicy do
  @moduledoc "Decides at runtime whether Plug.SSL redirects to HTTPS: only when the public base URL is https."

  @doc "True (skip the redirect) unless REVIEWRELAY_BASE_URL starts with https://."
  def exclude?(_conn), do: not String.starts_with?(ReviewRelay.Env.app_env("BASE_URL", ""), "https://")
end
