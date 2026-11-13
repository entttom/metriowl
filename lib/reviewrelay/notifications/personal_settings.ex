defmodule ReviewRelay.Notifications.PersonalSettings do
  @moduledoc """
  Saving the personal notification settings of the signed-in user (port of
  src/app/api/notifications/preferences/route.ts) and the push test (src/app/api/notifications/test-push/route.ts).

  `params` use the form field names of the Node.js page (`email`, `webEnabled`, `matrix_<type>_<channel>`, …).
  Results are `{:ok, message, detail}` or `{:error, message, detail}` with bilingual `%ReviewRelay.UserError{}` texts
  (`detail` may be nil).

  The account email is also the sign-in identity mirrored in the server-wide login directory: changing it needs the
  current password (step-up), must be unique across all tenants and updates the directory row.
  """

  require Ash.Query
  alias ReviewRelay.{Actor, Tenancy, UserError}
  alias ReviewRelay.Notifications.{Data, Ext, LocalTime, Notification, NotificationPreference, Preferences, WebPush}

  @email ~r/^[^\s@]+@[^\s@]+\.[^\s@]+$/
  @time ~r/^(?:[01]\d|2[0-3]):[0-5]\d$/

  defp err(de, en, detail \\ nil), do: {:error, UserError.new(de, en), detail}

  @doc "Saves preferences, the event × channel matrix and (with step-up) a changed sign-in email."
  def save(%Actor{tenant_id: tenant_id, user_id: user_id} = actor, params, client_ip) do
    params = Map.new(params, fn {k, v} -> {to_string(k), v} end)
    user = Data.user(tenant_id, user_id)
    existing = Preferences.row(tenant_id, user_id)
    email = params |> text("email") |> String.downcase() |> blank_nil()
    timezone = params |> text("timezone") |> blank_default("Europe/Vienna")
    quiet_start = params |> text("quietStart") |> blank_default("22:00")
    quiet_end = params |> text("quietEnd") |> blank_default("07:00")
    current = Preferences.for_user(tenant_id, user_id)
    max_rating = int(params["newReviewMaxRating"], 5)
    push_max_rating = int(params["newReviewPushMaxRating"], current.new_review_push_max_rating)
    digest_hour = int(params["digestHour"], 8)

    push_enabled =
      if params["pushEnabledPresent"] == "1",
        do: params["pushEnabled"] == "1",
        else: (existing && existing.push_enabled) || false

    telegram_enabled = params["telegramEnabled"] == "1"
    linked_telegram = present?(user && user.telegram_user_id)

    cond do
      is_nil(user) ->
        err("Benutzer nicht gefunden.", "User not found.")

      email && not Regex.match?(@email, email) ->
        err("Die E-Mail-Adresse ist ungültig.", "The email address is invalid.")

      not (is_integer(max_rating) and max_rating in 1..5) ->
        err("Die Sterne-Grenze ist ungültig.", "The star threshold is invalid.")

      not (is_integer(push_max_rating) and push_max_rating in 1..5) ->
        err("Die Sterne-Grenze für Push ist ungültig.", "The star threshold for push is invalid.")

      not (is_integer(digest_hour) and digest_hour in 0..23) ->
        err("Die Digest-Uhrzeit ist ungültig.", "The digest time is invalid.")

      not LocalTime.valid_zone?(timezone) ->
        err(
          "Die Zeitzone ist ungültig.",
          "The time zone is invalid.",
          UserError.new(
            "Bitte eine IANA-Zeitzone wie Europe/Vienna verwenden.",
            "Please use an IANA time zone such as Europe/Vienna."
          )
        )

      not Regex.match?(@time, quiet_start) or not Regex.match?(@time, quiet_end) ->
        err(
          "Die Ruhezeit ist ungültig.",
          "The quiet hours are invalid.",
          UserError.new("Bitte Zeiten im Format HH:MM verwenden.", "Please use times in HH:MM format.")
        )

      telegram_enabled and not linked_telegram ->
        err(
          "Für persönliche Telegram-Benachrichtigungen muss zuerst deine Telegram User-ID mit deinem ReviewRelay-Benutzer verknüpft werden.",
          "For personal Telegram notifications, your Telegram user ID must first be linked to your ReviewRelay user."
        )

      params["emailEnabled"] == "1" and is_nil(email) ->
        err(
          "Für E-Mail-Benachrichtigungen ist eine E-Mail-Adresse erforderlich.",
          "An email address is required for email notifications."
        )

      true ->
        values = %{
          web_enabled: params["webEnabled"] == "1",
          email_enabled: params["emailEnabled"] == "1",
          push_enabled: push_enabled,
          telegram_enabled: telegram_enabled,
          email_digest_enabled: params["emailDigestEnabled"] == "1",
          digest_hour: digest_hour,
          timezone: timezone,
          quiet_hours_enabled: params["quietHoursEnabled"] == "1",
          quiet_start: quiet_start,
          quiet_end: quiet_end,
          critical_bypass_quiet_hours: params["criticalBypassQuietHours"] == "1",
          new_review_enabled: true,
          new_review_max_rating: max_rating,
          assignment_enabled: true,
          mention_enabled: true,
          publish_error_enabled: true,
          approval_required_enabled: true,
          sla_enabled: true,
          new_review_push_max_rating: push_max_rating
        }

        values = values |> Map.merge(report_values(params, current)) |> Map.merge(muted_values(actor, params, current))

        matrix =
          for type <- Preferences.types(), channel <- Preferences.channels(), into: %{} do
            {"#{type}:#{channel}", params["matrix_#{type}_#{channel}"] == "1"}
          end

        with :ok <- change_email(actor, user, email, params, client_ip) do
          persist(actor, user, email, values, matrix)
        end
    end
  end

  # Report toggles and muted apps are only read when their form section was sent (`…Present`), so older or
  # partial forms keep the stored values.
  defp report_values(%{"reportsPresent" => "1"} = params, _current) do
    %{
      report_weekly_enabled: params["reportWeeklyEnabled"] == "1",
      report_brief_enabled: params["reportBriefEnabled"] == "1",
      report_sales_enabled: params["reportSalesEnabled"] == "1"
    }
  end

  defp report_values(_params, current),
    do: Map.take(current, [:report_weekly_enabled, :report_brief_enabled, :report_sales_enabled])

  # Only apps the user may access can be muted; unknown ids are dropped.
  defp muted_values(actor, %{"mutedAppsPresent" => "1"} = params, _current) do
    wanted = params |> Map.get("mutedApps", []) |> List.wrap() |> Enum.map(&to_string/1) |> MapSet.new()
    ids = actor |> Data.apps_for() |> Enum.map(& &1.id) |> Enum.filter(&MapSet.member?(wanted, &1))
    %{muted_app_ids_json: Jason.encode!(ids)}
  end

  defp muted_values(_actor, _params, current), do: %{muted_app_ids_json: current.muted_app_ids_json}

  @doc """
  Applies a matrix preset (`essential`, `balanced`, `all`, see `Preferences.preset_matrix/1`) to the actor's own
  matrix. Channel master toggles and other settings stay as they are.
  """
  def apply_preset(%Actor{tenant_id: tenant_id, user_id: user_id} = actor, preset) do
    if preset in Preferences.presets() do
      matrix = Preferences.preset_matrix(preset)
      :ok = Preferences.save_matrix(tenant_id, actor, user_id, matrix)

      with %{} = user <- Data.user(tenant_id, user_id) do
        prefs = Preferences.for_user(tenant_id, user_id)
        restatus(tenant_id, user, user.email, prefs, matrix)
      end

      ReviewRelay.Audit.log(tenant_id, "notifications.preset_applied",
        entity_type: "user",
        entity_id: user_id,
        actor: actor,
        detail: %{preset: preset}
      )

      {:ok, UserError.new("Die Voreinstellung wurde übernommen.", "The preset was applied."), nil}
    else
      err("Unbekannte Voreinstellung.", "Unknown preset.")
    end
  end

  defp change_email(actor, user, email, params, client_ip) do
    previous = user.email |> to_string() |> String.trim() |> String.downcase() |> blank_nil()

    cond do
      email == previous ->
        :ok

      is_nil(email) ->
        err(
          "Die E-Mail-Adresse ist zugleich deine Anmelde-Adresse und kann nicht entfernt werden.",
          "The email address is also your sign-in address and cannot be removed."
        )

      String.length(email) > 254 ->
        err("Die E-Mail-Adresse ist ungültig.", "The email address is invalid.")

      Ext.call(ReviewRelay.Auth.StepUp, :verify, [
        actor,
        %{"stepUpPassword" => to_string(params["currentPassword"] || "")},
        client_ip
      ]) != :ok ->
        err(
          "Zum Ändern der Anmelde-E-Mail-Adresse ist dein aktuelles Passwort erforderlich.",
          "Your current password is required to change your sign-in email address."
        )

      true ->
        case ReviewRelay.LoginDirectory.upsert(actor.tenant_id, user.id, email, user.enabled) do
          {:ok, _} ->
            :ok

          {:error, :login_email_already_exists} ->
            # Security review finding 11: no hint that the address exists elsewhere on the server.
            {:error, ReviewRelay.Auth.Users.email_unavailable_error(),
             ReviewRelay.Auth.Users.email_unavailable_detail()}

          {:error, _} ->
            err("Die Datenbankoperation ist fehlgeschlagen.", "The database operation failed.")
        end
    end
  end

  defp persist(%Actor{tenant_id: tenant_id} = actor, user, email, values, matrix) do
    Data.update!(tenant_id, user, %{email: email})

    NotificationPreference
    |> Ash.Changeset.for_create(:save_own, Map.put(values, :user_id, user.id))
    |> Ash.create!(Tenancy.opts(actor))

    :ok = Preferences.save_matrix(tenant_id, actor, user.id, matrix)
    restatus(tenant_id, user, email, values, matrix)

    ReviewRelay.Audit.log(tenant_id, "notifications.preferences_updated",
      entity_type: "user",
      entity_id: user.id,
      actor: actor,
      detail: values |> Map.put(:email, email) |> Map.put(:matrix, matrix)
    )

    {:ok,
     UserError.new(
       "Benachrichtigungseinstellungen und Kanal-Matrix wurden gespeichert.",
       "Notification settings and channel matrix were saved."
     ), nil}
  end

  # Pending deliveries follow the new settings right away (the delivery steps check again on send).
  defp restatus(tenant_id, user, email, values, matrix) do
    Notification
    |> Ash.Query.filter(
      user_id == ^user.id and
        (email_status in ["pending", "digest_pending"] or push_status == "pending" or telegram_status == "pending")
    )
    |> Ash.read!(Data.opts(tenant_id))
    |> Enum.each(fn row ->
      email_allowed = values.email_enabled and email != nil and matrix["#{row.type}:email"] == true
      push_allowed = values.push_enabled and matrix["#{row.type}:push"] == true

      telegram_allowed =
        values.telegram_enabled and present?(user.telegram_user_id) and matrix["#{row.type}:telegram"] == true

      changes =
        cond do
          not email_allowed and row.email_status in ["pending", "digest_pending"] ->
            %{email_status: "skipped", email_error: nil}

          email_allowed and values.email_digest_enabled and row.email_status == "pending" ->
            %{email_status: "digest_pending"}

          email_allowed and not values.email_digest_enabled and row.email_status == "digest_pending" ->
            %{email_status: "pending"}

          true ->
            %{}
        end

      changes =
        if not push_allowed and row.push_status == "pending",
          do: Map.put(changes, :push_status, "skipped"),
          else: changes

      changes =
        if not telegram_allowed and row.telegram_status == "pending",
          do: Map.merge(changes, %{telegram_status: "skipped", telegram_error: nil}),
          else: changes

      if changes != %{}, do: Data.update!(tenant_id, row, changes)
    end)
  end

  @doc "Sends a test push to the user's browsers right away."
  def test_push(%Actor{tenant_id: tenant_id, user_id: user_id} = actor) do
    if ReviewRelay.Notifications.Core.has_push_subscription?(tenant_id, user_id) do
      row =
        Data.create!(tenant_id, Notification, %{
          user_id: user_id,
          type: "escalation",
          title: "ReviewRelay Push-Test",
          body:
            "Web Push funktioniert. Diese Testnachricht wurde von ReviewRelay an deinen registrierten Browser gesendet.",
          email_status: "skipped",
          push_status: "pending",
          telegram_status: "skipped"
        })

      result = WebPush.process_pending(tenant_id, 50)
      row = Data.reload(tenant_id, row)
      status = row && row.push_status

      ReviewRelay.Audit.log(tenant_id, "debug.push_test",
        entity_type: "notification",
        entity_id: row && row.id,
        actor: actor,
        detail: %{result: result, status: status}
      )

      case status do
        "sent" ->
          {:ok,
           UserError.new(
             "Test-Push wurde erfolgreich an mindestens einen Browser zugestellt.",
             "Test push was delivered successfully to at least one browser."
           ), nil}

        "pending" ->
          {:ok, UserError.new("Test-Push wurde vorgemerkt.", "Test push was queued."),
           UserError.new(
             "Wegen deiner Ruhezeit wird er nach Ende der Ruhezeit zugestellt.",
             "Because of your quiet hours it will be delivered once they end."
           )}

        other ->
          detail =
            if present?(row && row.push_error),
              do: UserError.new(row.push_error, row.push_error),
              else: UserError.new("Status: #{other || "unbekannt"}", "Status: #{other || "unknown"}")

          err("Der Test-Push konnte nicht zugestellt werden.", "The test push could not be delivered.", detail)
      end
    else
      err(
        "Für deinen Benutzer ist noch kein Browser für Web Push registriert.",
        "No browser is registered for Web Push for your user yet.",
        UserError.new(
          "Aktiviere zuerst unter „Browser-Benachrichtigungen auf diesem Gerät“ die Push-Benachrichtigungen.",
          "First enable push notifications under “Browser notifications on this device”."
        )
      )
    end
  end

  defp text(params, key), do: params |> Map.get(key) |> to_string() |> String.trim()

  defp int(nil, default), do: default
  defp int("", default), do: default
  defp int(value, _default) when is_integer(value), do: value

  defp int(value, _default) do
    case Integer.parse(to_string(value)) do
      {n, ""} -> n
      _ -> :invalid
    end
  end

  defp blank_nil(""), do: nil
  defp blank_nil(value), do: value
  defp blank_default("", default), do: default
  defp blank_default(value, _default), do: value
  defp present?(value), do: is_binary(value) and value != ""
end
