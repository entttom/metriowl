defmodule ReviewRelay.Insights.Recipients do
  @moduledoc """
  Notification recipients of the intelligence jobs (`usersForApp` of `src/lib/notifications.ts`): enabled users
  with access to the app. Notifications themselves go through `ReviewRelay.Notifications.Core.notify_user/4`.
  """

  require Ash.Query
  alias ReviewRelay.Accounts.User

  @doc "Enabled users that may access the app."
  def users_for_app(tenant_id, app_id) do
    User
    |> Ash.Query.filter(enabled == true)
    |> Ash.read!(ReviewRelay.Tenancy.system_opts(tenant_id))
    |> Enum.filter(&ReviewRelay.Auth.Access.user_can_access_app?(tenant_id, &1, app_id))
  end

  @doc """
  Notifies every user of the app (`notifyUser` per user). The intelligence jobs keep no notification state, so an
  identical notification of the last 24 hours is not repeated (`dedupe: true`).
  """
  def notify_app_users(tenant_id, app_id, type, title, body, filter \\ fn _ -> true end) do
    tenant_id
    |> users_for_app(app_id)
    |> Enum.filter(filter)
    |> Enum.each(fn user ->
      ReviewRelay.Notifications.Core.notify_user(tenant_id, user.id, type,
        title: title,
        body: body,
        app_id: app_id,
        dedupe: true
      )
    end)
  end
end
