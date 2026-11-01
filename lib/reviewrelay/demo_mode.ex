defmodule ReviewRelay.DemoMode do
  @moduledoc """
  Public demo mode (off by default, `REVIEWRELAY_DEMO_MODE=1`). One module decides everything the demo restricts:

  * `enabled?/0` – read from `config :reviewrelay, :demo_mode` (set in `config/runtime.exs`).
  * **No outbound traffic** (`outbound_allowed?/0`, `outbound_error/0`): `ReviewRelay.ExternalHTTP` (user targets and
    vendor APIs: App Store, Google Play, OpenAI, Telegram, GitHub, webhooks, Web Push …) and the SMTP mailer refuse
    every request with a friendly `ReviewRelay.UserError`; the scheduler enqueues no store polls and starts no
    Telegram pollers, the delivery pass sends no email/push/Telegram/digests/webhooks (in-app notifications stay)
    and the processing pass skips competitor and feedback-source polls.
  * **Account and server safety** (`guard/1`): actions that would lock other visitors out of the shared demo
    accounts or export data are refused with a friendly message. Callers check `guard(action)` before acting:

    | action | where |
    |---|---|
    | `:password_change` | `ReviewRelay.Auth.PasswordChange` (tenant users and server admins) |
    | `:totp` | `ReviewRelayWeb.SecurityController.totp/2` |
    | `:sessions_revoke` | `ReviewRelayWeb.SecurityController.sessions/2` (signing out a shared account everywhere) |
    | `:passkeys` | passkey registration/removal (tenant and server) |
    | `:user_update` | `ReviewRelay.Auth.Users.update/3` (email, password, role, disable) |
    | `:api_token_create` | `ReviewRelay.Auth.ApiTokens.create/2` |
    | `:tenant_admin` | server admin: create, enable/disable tenants |
    | `:backup_export` | tenant database backup download |
    | `:recovery_export` | server recovery export |
    | `:ai_provider` | `ReviewRelay.AI.Settings.save_openai/2`, `ReviewRelay.AI.ServerAccess.save/2` (no real keys in the demo) |

  * **Simulated publishing** (`simulated_store_response/1`): `ReviewRelay.Reviews.Publishing.send_to_store/5` takes
    this answer instead of calling Apple or Google, so drafts can be published end to end; the response id starts
    with `demo-` (`simulated_response?/1`) and the review detail shows a store-style preview.
  * Nightly reset: `ReviewRelay.Workers.DemoReset` (Oban cron 03:30 UTC, added in `config/runtime.exs` only in demo
    mode) re-runs `ReviewRelay.DemoSeed.run(force: true)`; `ReviewRelay.DemoMode.Bootstrap` seeds once on start when
    the demo tenant does not exist yet.
  """

  alias ReviewRelay.UserError

  @actions %{
    password_change: {"Passwörter der Demo-Konten", "the demo accounts' passwords"},
    totp: {"Zwei-Faktor-Einstellungen der Demo-Konten", "two-factor settings of the demo accounts"},
    sessions_revoke: {"das Abmelden aller Sitzungen", "signing out all sessions"},
    passkeys: {"Passkeys der Demo-Konten", "passkeys of the demo accounts"},
    user_update: {"das Ändern oder Deaktivieren von Benutzern", "changing or disabling users"},
    api_token_create: {"das Erstellen von API-Tokens", "creating API tokens"},
    tenant_admin: {"das Anlegen und Deaktivieren von Mandanten", "creating and disabling tenants"},
    backup_export: {"Datenbank-Backups", "database backups"},
    recovery_export: {"der Wiederherstellungs-Export", "the recovery export"},
    ai_provider:
      {"eigene KI-Anbieter und API-Keys (die Demo nutzt die kostenlose Demo-KI)",
       "own AI providers and API keys (the demo uses the free demo AI)"}
  }

  @doc "True when the public demo mode is on (`REVIEWRELAY_DEMO_MODE=1`)."
  def enabled?, do: Application.get_env(:reviewrelay, :demo_mode, false) == true

  @doc "Actions refused by `guard/1` in demo mode."
  def guarded_actions, do: Map.keys(@actions)

  @doc "`:ok`, or `{:error, %UserError{}}` when `action` is not allowed in demo mode."
  def guard(action) when is_map_key(@actions, action) do
    if enabled?(), do: {:error, refused(action)}, else: :ok
  end

  @doc "The friendly error for a refused action."
  def refused(action) do
    {de, en} = Map.fetch!(@actions, action)

    UserError.new(
      "Im Demo-Modus nicht verfügbar: #{de}.",
      "Not available in demo mode: #{en}.",
      "Die Demo ist öffentlich und wird regelmäßig zurückgesetzt.",
      "The demo is public and reset regularly."
    )
  end

  @doc "`{message, detail}` of a refused action, for callers that show message and detail separately."
  def refused_pair(action) do
    error = refused(action)
    {UserError.new(error.de, error.en), UserError.new(error.detail_de, error.detail_en)}
  end

  @doc "False in demo mode: no request leaves the server."
  def outbound_allowed?, do: not enabled?()

  @doc "Error returned instead of an outbound request in demo mode."
  def outbound_error do
    UserError.new(
      "Im Demo-Modus sind externe Verbindungen deaktiviert (Stores, E-Mail, Push, Telegram, Webhooks, OpenAI).",
      "External connections are disabled in demo mode (stores, email, push, Telegram, webhooks, OpenAI)."
    )
  end

  @doc """
  The store answer of a simulated publish (Apple `customerReviewResponses` shape, also used for Google Play): the
  response is live at once, nothing leaves the server.
  """
  def simulated_store_response(body) do
    %{
      "id" => "demo-" <> (8 |> :crypto.strong_rand_bytes() |> Base.encode16(case: :lower)),
      "type" => "customerReviewResponses",
      "attributes" => %{
        "responseBody" => body,
        "state" => "PUBLISHED",
        "lastModifiedDate" => DateTime.utc_now() |> DateTime.truncate(:second) |> DateTime.to_iso8601()
      }
    }
  end

  @doc "True for the response id of a simulated publish."
  def simulated_response?(id), do: is_binary(id) and String.starts_with?(id, "demo-")

  @demo_accounts [
    {"admin@demo.test", "admin"},
    {"editor@demo.test", "editor"},
    {"viewer@demo.test", "viewer"}
  ]

  @doc "Demo accounts shown on the login page (`{email, role}`)."
  def accounts, do: @demo_accounts

  @doc "The server admin demo account."
  def server_account, do: "server-admin@demo.test"
end
