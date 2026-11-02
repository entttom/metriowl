defmodule ReviewRelayWeb.NotificationsLive.NotFoundError do
  @moduledoc "Raised when a Telegram bot or target is missing or belongs to another tenant (renders 404)."
  defexception message: "not found", plug_status: 404
end
