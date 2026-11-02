defmodule ReviewRelayWeb.AILive.NotFoundError do
  @moduledoc "Raised when the tenant of a server AI subpage does not exist (renders 404)."
  defexception message: "not found", plug_status: 404
end
