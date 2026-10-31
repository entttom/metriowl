defmodule ReviewRelay.Settings.ConfigStatus do
  @moduledoc """
  Configuration warnings of the diagnostics page and the settings hub (port of `src/lib/config-status.ts`).

  The storage check of the Node.js version (SQLite files outside `/data`) becomes a check of the data directory
  (generated runtime secrets live there in production).
  """

  alias ReviewRelay.Accounts.User
  alias ReviewRelay.Notifications.{NotificationPreference, SmtpSetting, WebPushSetting}
  alias ReviewRelay.Tenancy

  import ReviewRelayWeb.I18n, only: [tr: 3]

  @doc "List of `%{title, detail}` in the given locale."
  def warnings(tenant_id, locale \\ "de") do
    t = fn de, en -> tr(locale, de, en) end
    opts = Tenancy.system_opts(tenant_id)
    poll = ReviewRelay.RuntimeConfig.poll_interval_seconds()
    secrets = ReviewRelay.Settings.RuntimeStatus.secrets()

    storage =
      if Application.get_env(:reviewrelay, :env, config_env()) == :prod and
           not String.starts_with?(ReviewRelay.Env.data_dir() <> "/", "/data/") do
        [
          %{
            title: t.("Datenverzeichnis liegt möglicherweise nicht persistent", "Data directory may not be persistent"),
            detail:
              t.(
                "REVIEWRELAY_DATA_DIR sollte im persistenten /data-Volume liegen. Aktuell ist ein anderer Pfad konfiguriert.",
                "REVIEWRELAY_DATA_DIR should point into the persistent /data volume. A different path is currently configured."
              )
          }
        ]
      else
        []
      end

    poll_warning =
      if poll < 60,
        do: [
          %{
            title: t.("Polling-Intervall ist ungültig", "Polling interval is invalid"),
            detail:
              t.(
                "Bitte unter den Laufzeit-Einstellungen eine Zahl ab 60 Sekunden konfigurieren.",
                "Configure a value of at least 60 seconds in runtime settings."
              )
          }
        ],
        else: []

    secret_warnings =
      [
        (secrets.session_source == "file" and is_nil(secrets.session_path)) &&
          %{
            title: t.("Session-Secret konnte nicht lokalisiert werden", "Session secret could not be located"),
            detail: t.("Bitte das persistente Datenverzeichnis prüfen.", "Check the persistent data directory.")
          },
        (secrets.encryption_source == "file" and is_nil(secrets.encryption_path)) &&
          %{
            title: t.("Verschlüsselungs-Key konnte nicht lokalisiert werden", "Encryption key could not be located"),
            detail: t.("Bitte das persistente Datenverzeichnis prüfen.", "Check the persistent data directory.")
          }
      ]
      |> Enum.filter(&is_map/1)

    preferences = Ash.read!(NotificationPreference, opts)
    smtp = SmtpSetting |> Ash.Query.limit(1) |> Ash.read_one!(opts)
    push = WebPushSetting |> Ash.Query.limit(1) |> Ash.read_one!(opts)
    smtp_enabled = smtp != nil and smtp.enabled
    push_enabled = push != nil and push.enabled
    email_users = Enum.count(preferences, & &1.email_enabled)
    push_users = Enum.count(preferences, & &1.push_enabled)
    telegram_prefs = Enum.filter(preferences, & &1.telegram_enabled)
    users = User |> Ash.read!(opts) |> Map.new(&{&1.id, &1})

    telegram_without_link =
      Enum.count(telegram_prefs, fn p -> is_nil(get_in(users, [p.user_id, Access.key(:telegram_user_id)])) end)

    delivery =
      [
        (email_users > 0 and smtp_enabled != true) &&
          %{
            title: t.("E-Mail-Benachrichtigungen ohne aktives SMTP", "Email notifications enabled without SMTP"),
            detail:
              t.(
                "#{email_users} Benutzer haben E-Mail-Benachrichtigungen aktiviert, aber der SMTP-Versand ist nicht aktiv.",
                "#{email_users} users enabled email notifications, but SMTP delivery is not enabled."
              )
          },
        (smtp_enabled and smtp.base_url in [nil, ""]) &&
          %{
            title: t.("ReviewRelay Basis-URL für E-Mails fehlt", "ReviewRelay base URL is missing for email"),
            detail:
              t.(
                "SMTP ist aktiv, aber ohne Basis-URL enthalten Benachrichtigungsmails keinen direkten Link zum betroffenen Review.",
                "SMTP is enabled, but without a base URL notification emails cannot include a direct link to the affected review."
              )
          },
        (push_users > 0 and push_enabled != true) &&
          %{
            title:
              t.(
                "Web Push bei Benutzern aktiv, serverseitig aber aus",
                "Users enabled Web Push but server-side push is disabled"
              ),
            detail:
              t.(
                "#{push_users} Benutzer haben Push aktiviert. Erzeuge bzw. aktiviere die VAPID-Konfiguration unter Benachrichtigungen.",
                "#{push_users} users enabled push. Generate or enable the VAPID configuration under Notifications."
              )
          },
        telegram_without_link > 0 &&
          %{
            title:
              t.(
                "Telegram-Direktnachrichten ohne Benutzer-Verknüpfung",
                "Telegram direct messages enabled without user link"
              ),
            detail:
              t.(
                "#{telegram_without_link} Benutzer haben persönliche Telegram-Benachrichtigungen aktiviert, aber keine Telegram User-ID verknüpft.",
                "#{telegram_without_link} users enabled personal Telegram notifications but have no linked Telegram user ID."
              )
          }
      ]
      |> Enum.filter(&is_map/1)

    storage ++ poll_warning ++ secret_warnings ++ delivery
  end

  defp config_env, do: if(Code.ensure_loaded?(Mix), do: Mix.env(), else: :prod)
end
