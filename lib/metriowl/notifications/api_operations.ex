defmodule MetriOwl.Notifications.APIOperations do
  @moduledoc """
  API operations of the Notifications area (REST `/api/v1/notifications/…` and MCP, see `MetriOwl.Public.Operations`):
  the caller's own inbox and own notification settings (`notifications:read` / `notifications:write`, every role, only
  the rows of the token's user). Delivery settings for admins (SMTP, Web Push, Telegram, `notifications:manage`) come
  from `MetriOwl.Notifications.DeliveryAPIOperations`.

  The functions call the same domain functions as the LiveViews (`Inbox`, `Preferences`, `PersonalSettings`). The
  sign-in email is not changed here: it is an own sign-in credential (needs the current password in the web).
  """

  require Ash.Query

  alias MetriOwl.{Actor, Tenancy, UserError}
  alias MetriOwl.Notifications.{Data, DeliveryAPIOperations, Inbox, Mailer, Notification, PersonalSettings, Preferences}
  alias MetriOwl.Public.Operation

  @classes ["action", "info", "report"]
  @channels ["email", "push", "telegram"]

  # API field → form field of `PersonalSettings.save/3` (booleans).
  @flags [
    {"webEnabled", :web_enabled},
    {"emailEnabled", :email_enabled},
    {"pushEnabled", :push_enabled},
    {"telegramEnabled", :telegram_enabled},
    {"emailDigestEnabled", :email_digest_enabled},
    {"quietHoursEnabled", :quiet_hours_enabled},
    {"criticalBypassQuietHours", :critical_bypass_quiet_hours},
    {"reportWeeklyEnabled", :report_weekly_enabled},
    {"reportBriefEnabled", :report_brief_enabled},
    {"reportSalesEnabled", :report_sales_enabled}
  ]

  @values [
    {"digestHour", :digest_hour},
    {"timezone", :timezone},
    {"quietStart", :quiet_start},
    {"quietEnd", :quiet_end},
    {"newReviewMaxRating", :new_review_max_rating},
    {"newReviewPushMaxRating", :new_review_push_max_rating}
  ]

  def operations,
    do: inbox_operations() ++ settings_operations() ++ device_push_operations() ++ DeliveryAPIOperations.operations()

  # Push target of a device signed in with a MetriOwl app (`MetriOwl.Notifications.DevicePush`): only the device
  # session itself, no permission, REST only.
  defp device_push_operations do
    [
      Operation.new(
        name: "devices_self_push_set",
        method: :put,
        path: "/v1/devices/self/push",
        permissions: [],
        rest_only?: true,
        read_only?: false,
        idempotent?: true,
        summary: "Register or replace the push target of the calling device (relay address and device keys)",
        input: %{
          type: "object",
          properties: %{
            endpoint: %{type: "string", maxLength: 2048},
            p256dh: %{type: "string"},
            auth: %{type: "string"},
            signalEndpoint: %{type: "string", maxLength: 2048},
            signalTopics: %{
              type: "array",
              items: %{type: "string", enum: MetriOwl.Notifications.Signals.topics()}
            }
          },
          required: ["endpoint", "p256dh", "auth"],
          additionalProperties: false
        },
        run: &__MODULE__.set_device_push/2
      ),
      Operation.new(
        name: "devices_self_push_delete",
        method: :delete,
        path: "/v1/devices/self/push",
        permissions: [],
        rest_only?: true,
        read_only?: false,
        destructive?: true,
        idempotent?: true,
        summary: "Remove the push target of the calling device",
        run: &__MODULE__.delete_device_push/2
      )
    ]
  end

  @doc false
  def set_device_push(%Actor{} = actor, input) do
    case MetriOwl.Notifications.DevicePush.set_target(actor, input) do
      {:ok, target} -> {:ok, target}
      {:error, error} -> {:error, error}
    end
  end

  @doc false
  def delete_device_push(%Actor{} = actor, _input) do
    case MetriOwl.Notifications.DevicePush.remove_target(actor) do
      :ok -> {:ok, %{removed: true}}
      {:error, error} -> {:error, error}
    end
  end

  defp inbox_operations do
    [
      Operation.new(
        name: "notifications_inbox_list",
        method: :get,
        path: "/v1/notifications",
        permissions: ["notifications:read"],
        summary: "List the caller's own notifications (newest first, inbox channel)",
        description:
          "Own notifications of the token's user whose inbox (web) channel is enabled, newest first (at most 250). " <>
            "Filter by unread or by urgency class (action, info, report).",
        paginated?: true,
        input: %{
          type: "object",
          properties: %{
            unread: %{type: "boolean", description: "Only unread notifications"},
            class: %{type: "string", enum: @classes, description: "Urgency class"}
          },
          additionalProperties: false
        },
        run: &__MODULE__.inbox_list/2
      ),
      Operation.new(
        name: "notifications_inbox_summary_get",
        method: :get,
        path: "/v1/notifications/summary",
        permissions: ["notifications:read"],
        summary: "Unread counts of the caller's own inbox (total and per urgency class)",
        run: &__MODULE__.inbox_summary/2
      ),
      Operation.new(
        name: "notifications_inbox_read_all",
        method: :post,
        path: "/v1/notifications/read-all",
        permissions: ["notifications:write"],
        read_only?: false,
        idempotent?: true,
        summary: "Mark all own notifications as read (optionally only one urgency class)",
        input: %{
          type: "object",
          properties: %{class: %{type: "string", enum: @classes, description: "Only this urgency class"}},
          additionalProperties: false
        },
        run: &__MODULE__.read_all/2
      ),
      Operation.new(
        name: "notifications_inbox_read",
        method: :post,
        path: "/v1/notifications/:id/read",
        permissions: ["notifications:write"],
        read_only?: false,
        idempotent?: true,
        summary: "Mark one own notification as read",
        input: %{type: "object", properties: %{id: %{type: "string"}}, required: ["id"], additionalProperties: false},
        run: &__MODULE__.read_one/2
      ),
      Operation.new(
        name: "notifications_delivery_retry",
        method: :post,
        path: "/v1/notifications/:id/retry",
        permissions: ["notifications:write"],
        read_only?: false,
        summary: "Queue a failed email, push or Telegram delivery of an own notification again",
        input: %{
          type: "object",
          properties: %{id: %{type: "string"}, channel: %{type: "string", enum: @channels}},
          required: ["id", "channel"],
          additionalProperties: false
        },
        run: &__MODULE__.retry/2
      )
    ]
  end

  defp settings_operations do
    [
      Operation.new(
        name: "notifications_settings_get",
        method: :get,
        path: "/v1/notifications/settings",
        permissions: ["notifications:read"],
        summary:
          "Own notification settings: channels, event × channel matrix, digest, quiet hours, reports, muted apps",
        run: &__MODULE__.settings_get/2
      ),
      Operation.new(
        name: "notifications_settings_update",
        method: :patch,
        path: "/v1/notifications/settings",
        permissions: ["notifications:write"],
        read_only?: false,
        idempotent?: true,
        summary: "Change own notification settings (only the fields sent change)",
        description:
          "Changes the token user's own notification settings. Fields that are not sent keep their value; `matrix` " <>
            "changes only the listed cells. The sign-in email cannot be changed through the API.",
        input: %{
          type: "object",
          properties: settings_properties(),
          additionalProperties: false
        },
        run: &__MODULE__.settings_update/2
      ),
      Operation.new(
        name: "notifications_settings_preset_apply",
        method: :post,
        path: "/v1/notifications/settings/preset",
        permissions: ["notifications:write"],
        read_only?: false,
        idempotent?: true,
        summary: "Replace the own event × channel matrix with a preset (essential, balanced, all)",
        input: %{
          type: "object",
          properties: %{preset: %{type: "string", enum: Preferences.presets()}},
          required: ["preset"],
          additionalProperties: false
        },
        run: &__MODULE__.apply_preset/2
      ),
      Operation.new(
        name: "notifications_push_test",
        method: :post,
        path: "/v1/notifications/test-push",
        permissions: ["notifications:write"],
        read_only?: false,
        summary: "Send a test push to the caller's registered browsers",
        run: &__MODULE__.test_push/2
      )
    ]
  end

  defp settings_properties do
    flags = Map.new(@flags, fn {name, _} -> {name, %{type: "boolean"}} end)

    Map.merge(flags, %{
      "digestHour" => %{type: "integer", minimum: 0, maximum: 23, description: "Hour of the email digest (local)"},
      "timezone" => %{type: "string", maxLength: 100, description: "IANA time zone, e.g. Europe/Vienna"},
      "quietStart" => %{type: "string", description: "HH:MM"},
      "quietEnd" => %{type: "string", description: "HH:MM"},
      "newReviewMaxRating" => %{type: "integer", minimum: 1, maximum: 5},
      "newReviewPushMaxRating" => %{type: "integer", minimum: 1, maximum: 5},
      "mutedAppIds" => %{type: "array", items: %{type: "string"}, maxItems: 500},
      "matrix" => %{
        type: "array",
        maxItems: 100,
        description: "Matrix cells to change",
        items: %{
          type: "object",
          properties: %{
            type: %{type: "string", enum: Preferences.types()},
            channel: %{type: "string", enum: Preferences.channels()},
            enabled: %{type: "boolean"}
          },
          required: ["type", "channel", "enabled"]
        }
      }
    })
  end

  # ------------------------------------------------------------------------------------------- inbox

  @doc false
  def inbox_list(%Actor{} = actor, input) do
    page = Inbox.page(actor, input["unread"] == true, class_atom(input["class"]))
    {:ok, Enum.map(page.rows, &notification(actor, &1))}
  end

  @doc false
  def inbox_summary(%Actor{} = actor, _input) do
    page = Inbox.page(actor)

    {:ok,
     %{
       unread: page.unread,
       unread_by_class: Map.new(@classes, &{&1, Map.get(page.class_unread, class_atom(&1), 0)}),
       inbox_enabled: page.web_enabled
     }}
  end

  @doc false
  def read_all(%Actor{} = actor, input) do
    {:ok, _message} =
      case class_atom(input["class"]) do
        nil -> Inbox.mark_read(actor, nil)
        class -> Inbox.mark_class_read(actor, class)
      end

    {:ok, %{unread: Inbox.unread_count(actor)}}
  end

  @doc false
  def read_one(%Actor{} = actor, %{"id" => id}) do
    with %Notification{} <- own(actor, id) || {:error, :not_found},
         {:ok, _message} <- Inbox.mark_read(actor, id) do
      {:ok, notification(actor, own(actor, id))}
    end
  end

  @doc false
  def retry(%Actor{} = actor, %{"id" => id, "channel" => channel}) do
    with %Notification{} <- own(actor, id) || {:error, :not_found},
         {:ok, _message} <- Inbox.retry(actor, id, channel) do
      {:accepted, notification(actor, own(actor, id))}
    end
  end

  defp own(%Actor{user_id: user_id} = actor, id) do
    Notification
    |> Ash.Query.filter(id == ^id and user_id == ^user_id)
    |> Ash.read_one!(Tenancy.opts(actor))
  end

  defp class_atom("action"), do: :action
  defp class_atom("info"), do: :info
  defp class_atom("report"), do: :report
  defp class_atom(_), do: nil

  # Sales alerts and sales report announcements of a financial user carry amounts in title and body (see
  # `MetriOwl.Sales.Access`): without the effective permission `sales:financial` the text is withheld.
  defp notification(%Actor{} = actor, row) do
    withheld? = financial_text?(row) and not Actor.financial?(actor)

    %{
      id: row.id,
      type: row.type,
      class: Preferences.class(row.type),
      title: if(withheld?, do: withheld_title(row), else: row.title),
      body: if(withheld?, do: nil, else: row.body),
      text_withheld: withheld?,
      review_id: row.review_id,
      app_id: row.app_id,
      read: not is_nil(row.read_at),
      read_at: row.read_at,
      created_at: row.created_at,
      delivery: %{
        email: %{status: row.email_status, error: row.email_error, sent_at: row.email_sent_at},
        push: %{status: row.push_status, error: row.push_error, sent_at: row.push_sent_at},
        telegram: %{status: row.telegram_status, error: row.telegram_error, sent_at: row.telegram_sent_at}
      }
    }
  end

  defp financial_text?(%{type: "sales_alert"}), do: true

  defp financial_text?(%{type: "report", group_key: key}) when is_binary(key),
    do: String.contains?(key, "report:sales:")

  defp financial_text?(_), do: false

  defp withheld_title(%{type: "sales_alert"}), do: "Sales alert (needs sales:financial)"
  defp withheld_title(_), do: "Sales report (needs sales:financial)"

  # ------------------------------------------------------------------------------------------- own settings

  @doc false
  def settings_get(%Actor{tenant_id: tenant_id, user_id: user_id}, _input) do
    {:ok, settings(tenant_id, user_id)}
  end

  defp settings(tenant_id, user_id) do
    prefs = Preferences.for_user(tenant_id, user_id)
    matrix = Preferences.matrix(tenant_id, user_id)
    user = Data.user(tenant_id, user_id)

    prefs
    |> Map.take(Enum.map(@flags ++ @values, &elem(&1, 1)))
    |> Map.merge(%{
      muted_app_ids: Preferences.muted_app_ids(prefs),
      preset: Preferences.matching_preset(matrix),
      matrix:
        for type <- Preferences.types(), channel <- Preferences.channels() do
          %{type: type, class: Preferences.class(type), channel: channel, enabled: matrix["#{type}:#{channel}"]}
        end,
      email: user && user.email,
      telegram_linked: present?(user && user.telegram_user_id),
      email_delivery_available: Mailer.enabled?(tenant_id)
    })
  end

  @doc false
  def settings_update(%Actor{tenant_id: tenant_id, user_id: user_id} = actor, input) do
    current = settings(tenant_id, user_id)

    flags =
      Map.new(@flags, fn {name, key} -> {name, bit(Map.get(input, name, Map.fetch!(current, key)) == true)} end)

    values = Map.new(@values, fn {name, key} -> {name, to_string(Map.get(input, name) || Map.fetch!(current, key))} end)

    matrix =
      Enum.reduce(List.wrap(input["matrix"]), Map.new(current.matrix, &{"#{&1.type}:#{&1.channel}", &1.enabled}), fn
        %{"type" => type, "channel" => channel, "enabled" => enabled}, acc ->
          Map.put(acc, "#{type}:#{channel}", enabled)
      end)

    params =
      flags
      |> Map.merge(values)
      |> Map.merge(for {cell, true} <- matrix, into: %{}, do: {"matrix_" <> String.replace(cell, ":", "_"), "1"})
      |> Map.merge(%{
        # The sign-in email stays as it is (changing it needs the current password in the web).
        "email" => to_string(current.email || ""),
        "pushEnabledPresent" => "1",
        "reportsPresent" => "1",
        "mutedAppsPresent" => "1",
        "mutedApps" => input["mutedAppIds"] || current.muted_app_ids
      })

    case PersonalSettings.save(actor, params, nil) do
      {:ok, _message, _detail} -> {:ok, settings(tenant_id, user_id)}
      {:error, message, detail} -> {:error, with_detail(message, detail)}
    end
  end

  @doc false
  def apply_preset(%Actor{tenant_id: tenant_id, user_id: user_id} = actor, %{"preset" => preset}) do
    case PersonalSettings.apply_preset(actor, preset) do
      {:ok, _message, _detail} -> {:ok, settings(tenant_id, user_id)}
      {:error, message, detail} -> {:error, with_detail(message, detail)}
    end
  end

  @doc false
  def test_push(%Actor{} = actor, _input) do
    case PersonalSettings.test_push(actor) do
      # Delivered right away; with a detail it waits for the end of the quiet hours.
      {:ok, _message, nil} -> {:ok, %{status: "sent"}}
      {:ok, _message, _detail} -> {:accepted, %{status: "pending"}}
      {:error, message, detail} -> {:error, with_detail(message, detail)}
    end
  end

  @doc "Joins a domain message and its optional detail into one `%UserError{}` (API errors have one text)."
  def with_detail(%UserError{} = message, %UserError{} = detail),
    do: UserError.new(message.de <> " " <> detail.de, message.en <> " " <> detail.en)

  def with_detail(%UserError{} = message, _detail), do: message

  defp bit(true), do: "1"
  defp bit(_), do: "0"

  defp present?(value), do: is_binary(value) and value != ""
end
