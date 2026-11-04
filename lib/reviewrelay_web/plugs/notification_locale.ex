defmodule ReviewRelayWeb.Plugs.NotificationLocale do
  @moduledoc """
  Remembers the UI language of a signed-in user as the language of their background notifications
  (`ReviewRelay.Notifications.UserLocale`). Runs after `fetch_current_actor`; writes only when the language differs
  from the one already synced in this session (`"notify_locale"`), so normally once per session.
  """
  import Plug.Conn

  alias ReviewRelay.Actor
  alias ReviewRelay.Notifications.UserLocale

  def init(opts), do: opts

  def call(conn, _opts) do
    locale = conn.assigns[:locale]

    case conn.assigns[:current_actor] do
      %Actor{kind: :user, tenant_id: tenant_id, user_id: user_id}
      when is_binary(tenant_id) and is_binary(user_id) and locale in ["de", "en"] ->
        if get_session(conn, "notify_locale") == locale do
          conn
        else
          UserLocale.remember(tenant_id, user_id, locale)
          put_session(conn, "notify_locale", locale)
        end

      _ ->
        conn
    end
  end
end
