defmodule MetriOwl.Notifications.Inbox do
  @moduledoc """
  In-app notifications (owner: Notifications; port of src/app/notifications/page.tsx and the
  `/api/notifications/{read,retry-email,retry-delivery}` routes). Every function acts for the signed-in user and
  only touches the user's own rows (Ash policies enforce it as well).
  """

  require Ash.Query
  alias MetriOwl.{Actor, Tenancy, UserError}
  alias MetriOwl.Notifications.{Core, Notification, Preferences}

  @limit 250

  @doc """
  PubSub topic of a user's notifications. `:notifications_changed` is broadcast when a notification is created or
  marked read, so open inboxes (and a navigation badge that subscribes) can refresh.
  """
  def topic(tenant_id, user_id), do: "notifications:#{tenant_id}:#{user_id}"

  def subscribe(tenant_id, user_id), do: Phoenix.PubSub.subscribe(MetriOwl.PubSub, topic(tenant_id, user_id))

  def broadcast_changed(tenant_id, user_id),
    do: Phoenix.PubSub.broadcast(MetriOwl.PubSub, topic(tenant_id, user_id), :notifications_changed)

  @doc "Unread notifications of the actor whose web channel is enabled (navigation badge, API summary)."
  def unread_count(%Actor{kind: kind, tenant_id: tenant_id, user_id: user_id} = actor)
      when kind in [:user, :api_token] and is_binary(tenant_id) and is_binary(user_id) do
    ctx = Preferences.load(tenant_id, user_id)

    if ctx.prefs.web_enabled do
      hidden = hidden_types(ctx)

      Notification
      |> Ash.Query.filter(user_id == ^user_id and is_nil(read_at) and type not in ^hidden)
      |> Ash.count!(Tenancy.opts(actor))
    else
      0
    end
  end

  def unread_count(_actor), do: 0

  @doc """
  Unread notifications of the class action that the user's inbox shows: the count on the app icon, carried in every
  device message (`MetriOwl.Notifications.DevicePush.payload/3`). 0 when the inbox is switched off.
  """
  @spec action_badge(String.t(), String.t()) :: non_neg_integer()
  def action_badge(tenant_id, user_id) when is_binary(tenant_id) and is_binary(user_id) do
    ctx = Preferences.load(tenant_id, user_id)

    if ctx.prefs.web_enabled do
      types =
        Enum.filter(
          Preferences.types(),
          &(Preferences.class(&1) == :action and Preferences.channel_enabled?(ctx, &1, "web"))
        )

      Notification
      |> Ash.Query.filter(user_id == ^user_id and is_nil(read_at) and type in ^types)
      |> Ash.count!(Tenancy.system_opts(tenant_id))
    else
      0
    end
  end

  # Types whose web delivery is off (event toggles are always on since the matrix replaced them).
  defp hidden_types(ctx) do
    Enum.reject(Preferences.types(), &Preferences.channel_enabled?(ctx, &1, "web"))
  end

  @doc """
  The page data: `%{rows, visible_count, unread, web_enabled, class_unread}`. `rows` are the newest 250 rows filtered
  by the web channel, by urgency class when `class` is `:action`, `:info` or `:report` (`Preferences.class/1`) and by
  unread when `only_unread`. `visible_count` counts the rows of the class; `class_unread` the unread rows per class.
  """
  def page(%Actor{tenant_id: tenant_id, user_id: user_id} = actor, only_unread \\ false, class \\ nil) do
    ctx = Preferences.load(tenant_id, user_id)

    rows =
      Notification
      |> Ash.Query.filter(user_id == ^user_id)
      |> Ash.Query.sort(created_at: :desc)
      |> Ash.Query.limit(@limit)
      |> Ash.read!(Tenancy.opts(actor))
      |> Enum.filter(&Preferences.channel_enabled?(ctx, &1.type, "web"))

    class_unread =
      rows |> Enum.filter(&is_nil(&1.read_at)) |> Enum.frequencies_by(&Preferences.class(&1.type))

    rows = if class, do: Enum.filter(rows, &(Preferences.class(&1.type) == class)), else: rows

    %{
      rows: if(only_unread, do: Enum.filter(rows, &is_nil(&1.read_at)), else: rows),
      visible_count: length(rows),
      unread: unread_count(actor),
      class_unread: class_unread,
      web_enabled: ctx.prefs.web_enabled
    }
  end

  @doc "Marks all own unread notifications of an urgency class as read. Returns `{:ok, message}`."
  def mark_class_read(%Actor{} = actor, class) when class in [:action, :info, :report] do
    types = Enum.filter(Preferences.types(), &(Preferences.class(&1) == class))

    Notification
    |> Ash.Query.filter(user_id == ^actor.user_id and is_nil(read_at) and type in ^types)
    |> Ash.read!(Tenancy.opts(actor))
    |> Enum.each(&(&1 |> Ash.Changeset.for_update(:mark_read, %{}) |> Ash.update!(Tenancy.opts(actor))))

    broadcast_changed(actor.tenant_id, actor.user_id)

    {:ok,
     UserError.new(
       "Die Benachrichtigungen dieses Filters wurden als gelesen markiert.",
       "The notifications of this filter were marked as read."
     )}
  end

  @doc "Marks one own notification (or all when `id` is nil/blank) as read. Returns `{:ok, message}`."
  def mark_read(%Actor{} = actor, id) when id in [nil, ""] do
    # Row by row: the OwnRow policy is checked per changeset (a bulk update cannot pre-authorize a SimpleCheck).
    Notification
    |> Ash.Query.filter(user_id == ^actor.user_id and is_nil(read_at))
    |> Ash.read!(Tenancy.opts(actor))
    |> Enum.each(&(&1 |> Ash.Changeset.for_update(:mark_read, %{}) |> Ash.update!(Tenancy.opts(actor))))

    broadcast_changed(actor.tenant_id, actor.user_id)

    {:ok,
     UserError.new(
       "Alle Benachrichtigungen wurden als gelesen markiert.",
       "All notifications were marked as read."
     )}
  end

  def mark_read(%Actor{} = actor, id) do
    case own(actor, id) do
      nil ->
        not_found()

      row ->
        row |> Ash.Changeset.for_update(:mark_read, %{}) |> Ash.update!(Tenancy.opts(actor))
        broadcast_changed(actor.tenant_id, actor.user_id)

        {:ok, UserError.new("Benachrichtigung wurde als gelesen markiert.", "The notification was marked as read.")}
    end
  end

  @doc """
  Retries a failed delivery (`channel` "email", "push" or "telegram"). Only from status `error`; push and
  Telegram also require the channel to be enabled for the event and a subscription / linked Telegram id.
  """
  def retry(%Actor{} = actor, id, "email") do
    case own(actor, id) do
      nil ->
        not_found()

      %{email_status: "error"} = row ->
        requeue(actor, row, "email")

        {:ok,
         UserError.new(
           "Die E-Mail wurde erneut in die Versandwarteschlange gestellt.",
           "The email was queued for delivery again."
         )}

      _ ->
        {:error,
         UserError.new(
           "Für diese Benachrichtigung gibt es derzeit keinen fehlgeschlagenen E-Mail-Versand.",
           "There is currently no failed email delivery for this notification."
         )}
    end
  end

  def retry(%Actor{} = actor, id, channel) when channel in ["push", "telegram"] do
    with %{} = row <- own(actor, id) || :not_found,
         true <-
           Preferences.channel_enabled_for?(actor.tenant_id, actor.user_id, row.type, channel) || :channel_disabled do
      retry_channel(actor, row, channel)
    else
      :not_found ->
        not_found()

      :channel_disabled ->
        {:error,
         UserError.new(
           "Dieser Kanal ist für dieses Ereignis derzeit deaktiviert.",
           "This channel is currently disabled for this event."
         )}
    end
  end

  def retry(_actor, _id, _channel),
    do: {:error, UserError.new("Ungültiger Benachrichtigungskanal.", "Invalid notification channel.")}

  defp retry_channel(actor, row, "push") do
    cond do
      row.push_status != "error" ->
        {:error,
         UserError.new(
           "Für diese Benachrichtigung gibt es derzeit keinen fehlgeschlagenen Push-Versand.",
           "There is currently no failed push delivery for this notification."
         )}

      not Core.has_push_subscription?(actor.tenant_id, actor.user_id) ->
        {:error,
         UserError.new(
           "Für diesen Benutzer ist kein aktives Browser-Push-Abo vorhanden.",
           "This user has no active browser push subscription."
         )}

      true ->
        requeue(actor, row, "push")

        {:ok,
         UserError.new(
           "Die Push-Benachrichtigung wurde erneut in die Versandwarteschlange gestellt.",
           "The push notification was queued for delivery again."
         )}
    end
  end

  defp retry_channel(actor, row, "telegram") do
    cond do
      row.telegram_status != "error" ->
        {:error,
         UserError.new(
           "Für diese Benachrichtigung gibt es derzeit keinen fehlgeschlagenen Telegram-Versand.",
           "There is currently no failed Telegram delivery for this notification."
         )}

      telegram_id(actor) in [nil, ""] ->
        {:error,
         UserError.new(
           "Für deinen Benutzer ist keine Telegram User-ID verknüpft.",
           "No Telegram user ID is linked to your user."
         )}

      true ->
        requeue(actor, row, "telegram")

        {:ok,
         UserError.new(
           "Die Telegram-Benachrichtigung wurde erneut in die Versandwarteschlange gestellt.",
           "The Telegram notification was queued for delivery again."
         )}
    end
  end

  defp telegram_id(%Actor{tenant_id: tenant_id, user_id: user_id}) do
    case MetriOwl.Notifications.Data.user(tenant_id, user_id) do
      %{telegram_user_id: id} -> id
      _ -> nil
    end
  end

  defp requeue(actor, row, channel) do
    row |> Ash.Changeset.for_update(:requeue, %{channel: channel}) |> Ash.update!(Tenancy.opts(actor))
  end

  defp own(%Actor{} = actor, id) when is_binary(id) and id != "" do
    Notification
    |> Ash.Query.filter(id == ^id and user_id == ^actor.user_id)
    |> Ash.read_one!(Tenancy.opts(actor))
  end

  defp own(_actor, _id), do: nil

  defp not_found,
    do: {:error, UserError.new("Die Benachrichtigung wurde nicht gefunden.", "The notification was not found.")}
end
