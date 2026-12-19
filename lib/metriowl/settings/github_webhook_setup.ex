defmodule MetriOwl.Settings.GithubWebhookSetup do
  @moduledoc """
  Webhook and user authorization of the tenant's GitHub App (change `add-github-issues-inbox`, spec
  `settings/github-app`).

  * `webhook_url/2`, `callback_url/1`, `events/0` – what the app at GitHub needs: the webhook address of the tenant
    (`/api/github-app/webhook/<tenant id>`), the callback of the user authorization and the events `issues` and
    `issue_comment`. New apps get all of it through the manifest (`MetriOwl.Settings.GithubApp.manifest/2`).
  * `configure_webhook/3` – retrofits an existing app: sets the webhook address and a new secret through
    `PATCH /app/hook/config` (app JWT) and stores the secret encrypted. Audit `settings.github_webhook_configured`
    (address only, never the secret).
  * `save_client_secret/3` – the client secret of an existing app (write-only; the manifest conversion stores it for
    new apps). Audit `settings.github_client_secret_saved`.
  * `status/2` – the setup checklist: webhook address at GitHub, subscribed events (`GET /app`), client secret
    stored, last event with a valid signature. Steps that GitHub does not report (callback address, webhook active)
    are confirmed by their effect (a connected account, an event that arrived).
  * `webhook_secret/1`, `client_credentials/1`, `record_event/1` – used by the webhook controller and the user
    authorization.

  HTTP only through `MetriOwl.ExternalHTTP.vendor_request/3`; errors are shown in the user's words without GitHub's
  wording.
  """

  require Logger

  alias MetriOwl.{Audit, Crypto, ExternalHTTP, Tenancy, UserError}
  alias MetriOwl.Settings.{GithubApp, GithubAppConfig}

  @events ~w(issues issue_comment)

  @doc "Events the inbox needs."
  def events, do: @events

  @doc "Webhook address of the tenant."
  def webhook_url(tenant_id, origin), do: "#{trim(origin)}/api/github-app/webhook/#{tenant_id}"

  @doc "Callback address of the user authorization (the same for every tenant of the instance)."
  def callback_url(origin), do: "#{trim(origin)}/api/github-app/oauth/callback"

  @doc "Public origin of this instance for addresses given to GitHub (`METRIOWL_BASE_URL`, else the endpoint)."
  def origin, do: MetriOwlWeb.PublicURL.base_url(nil)

  defp trim(origin), do: origin |> to_string() |> String.trim_trailing("/")

  # ------------------------------------------------------------------------------------------------ secrets

  @doc "The webhook secret of the tenant's app, or nil."
  @spec webhook_secret(String.t()) :: String.t() | nil
  def webhook_secret(tenant_id),
    do: tenant_id |> GithubApp.get_config() |> decrypt(tenant_id, :webhook_secret_encrypted)

  @doc "`{:ok, %{client_id, client_secret}}` of the tenant's app, or `{:error, UserError}` when something is missing."
  def client_credentials(tenant_id) do
    config = GithubApp.get_config(tenant_id)

    case decrypt(config, tenant_id, :client_secret_encrypted) do
      secret when is_binary(secret) -> {:ok, %{client_id: config.client_id, client_secret: secret}}
      nil when is_nil(config) -> {:error, no_app()}
      nil -> {:error, missing_client_secret()}
    end
  end

  defp decrypt(nil, _tenant_id, _column), do: nil

  defp decrypt(config, tenant_id, column) do
    case Map.get(config, column) do
      value when is_binary(value) -> Crypto.decrypt_secret_or_nil(tenant_id, value)
      _ -> nil
    end
  end

  @doc "Notes the time of an event with a valid signature (setup checklist)."
  def record_event(tenant_id) do
    case GithubApp.get_config(tenant_id) do
      nil ->
        :ok

      config ->
        config
        |> Ash.Changeset.for_update(:update, %{webhook_last_event_at: DateTime.utc_now()})
        |> Ash.update(Tenancy.system_opts(tenant_id))

        :ok
    end
  end

  # ------------------------------------------------------------------------------------------------ retrofit

  @doc """
  Sets the webhook of the existing app at GitHub to this tenant's address with a new secret and stores the secret.
  Admins only. Returns `{:ok, url}` or `{:error, UserError}`.
  """
  def configure_webhook(%MetriOwl.Actor{} = actor, origin \\ origin()) do
    tenant_id = actor.tenant_id
    url = webhook_url(tenant_id, origin)
    secret = Crypto.random_token(32)

    with :ok <- admin(actor),
         {:ok, config} <- config(tenant_id),
         {:ok, jwt} <- GithubApp.app_jwt(tenant_id, config),
         :ok <- patch_hook(jwt, url, secret),
         {:ok, _} <-
           config
           |> Ash.Changeset.for_update(:update, %{webhook_secret_encrypted: Crypto.encrypt_secret(tenant_id, secret)})
           |> Ash.update(Tenancy.system_opts(tenant_id)) do
      Audit.log(tenant_id, "settings.github_webhook_configured",
        entity_type: "github_app",
        entity_id: "tenant",
        actor: actor,
        detail: %{url: url}
      )

      {:ok, url}
    else
      {:error, %UserError{}} = error -> error
      _ -> {:error, UserError.new("GitHub hat den Webhook nicht übernommen.", "GitHub did not accept the webhook.")}
    end
  end

  # GitHub's answer decides the hint; only the status code goes to the log, never GitHub's wording.
  defp patch_hook(jwt, url, secret) do
    case ExternalHTTP.vendor_request(:patch, "https://api.github.com/app/hook/config",
           headers: GithubApp.headers(jwt),
           json: %{url: url, content_type: "json", secret: secret, insecure_ssl: "0"},
           max_body: 64 * 1024,
           label: "GitHub"
         ) do
      {:ok, %{status: status}} when status in 200..299 ->
        :ok

      {:ok, %{status: status}} ->
        Logger.warning("[github] webhook config refused with HTTP #{status}")
        {:error, hook_error(status)}

      {:error, _} = error ->
        Logger.warning("[github] webhook config request failed")
        error
    end
  end

  # 404: the app has no active webhook yet; the API can change its address but cannot switch it on.
  defp hook_error(404),
    do:
      UserError.new(
        "Bei GitHub ist für diese App noch kein Webhook aktiv. Öffne die App-Einstellungen auf GitHub, setze unter General beim Webhook den Haken „Active“, trage die Webhook-Adresse von hier ein, speichere und klicke dann erneut auf „Webhook einrichten“.",
        "GitHub has no active webhook for this app yet. Open the app settings on GitHub, tick “Active” for the webhook under General, enter the webhook address from here, save, then click “Set up webhook” again."
      )

  defp hook_error(status) when status in [401, 403],
    do:
      UserError.new(
        "GitHub hat die Anmeldung der App abgelehnt. Prüfe, ob die App auf GitHub noch existiert und der private Schlüssel stimmt.",
        "GitHub refused the app's credentials. Check that the app still exists on GitHub and that its private key is valid."
      )

  defp hook_error(422),
    do:
      UserError.new(
        "GitHub hat die Webhook-Adresse abgelehnt. Sie muss öffentlich per https erreichbar sein.",
        "GitHub rejected the webhook address. It must be reachable publicly over https."
      )

  defp hook_error(status),
    do:
      UserError.new(
        "GitHub hat den Webhook nicht übernommen (HTTP #{status}).",
        "GitHub did not accept the webhook (HTTP #{status})."
      )

  @doc "Stores the client secret of the app (admins). Returns `:ok` or `{:error, UserError}`."
  def save_client_secret(%MetriOwl.Actor{} = actor, secret) do
    secret = secret |> to_string() |> String.trim()
    tenant_id = actor.tenant_id

    with :ok <- admin(actor),
         {:ok, config} <- config(tenant_id),
         :ok <- valid_secret(secret),
         {:ok, _} <-
           config
           |> Ash.Changeset.for_update(:update, %{client_secret_encrypted: Crypto.encrypt_secret(tenant_id, secret)})
           |> Ash.update(Tenancy.system_opts(tenant_id)) do
      Audit.log(tenant_id, "settings.github_client_secret_saved",
        entity_type: "github_app",
        entity_id: "tenant",
        actor: actor
      )

      :ok
    else
      {:error, %UserError{}} = error -> error
      _ -> {:error, UserError.new("Das hat nicht geklappt.", "That did not work.")}
    end
  end

  defp valid_secret(secret) do
    if byte_size(secret) in 20..200 and Regex.match?(~r/^[A-Za-z0-9_.-]+$/, secret),
      do: :ok,
      else:
        {:error,
         UserError.new(
           "Das Client-Secret hat nicht das erwartete Format.",
           "The client secret does not have the expected format."
         )}
  end

  # ------------------------------------------------------------------------------------------------ status

  @doc """
  The setup checklist: `%{webhook_url, callback_url, hook: :ok | :wrong_url | :unknown, events: :ok | {:missing,
  [event]} | :unknown, client_secret: boolean, webhook_secret: boolean, last_event_at}`. GitHub answers are read
  with the app JWT; when GitHub cannot be asked the entries are `:unknown`.
  """
  def status(tenant_id, origin \\ origin()) do
    config = GithubApp.get_config(tenant_id)
    url = webhook_url(tenant_id, origin)

    base = %{
      webhook_url: url,
      callback_url: callback_url(origin),
      hook: :unknown,
      events: :unknown,
      client_secret: not is_nil(config) and is_binary(config.client_secret_encrypted),
      webhook_secret: not is_nil(config) and is_binary(config.webhook_secret_encrypted),
      last_event_at: config && config.webhook_last_event_at
    }

    with %GithubAppConfig{} <- config,
         {:ok, jwt} <- GithubApp.app_jwt(tenant_id, config) do
      base
      |> Map.put(:events, events_state(jwt))
      |> Map.put(:hook, hook_state(jwt, url))
    else
      _ -> base
    end
  end

  defp events_state(jwt) do
    case get_json("https://api.github.com/app", jwt) do
      {:ok, %{"events" => events}} when is_list(events) ->
        case Enum.reject(@events, &(&1 in events)) do
          [] -> :ok
          missing -> {:missing, missing}
        end

      _ ->
        :unknown
    end
  end

  defp hook_state(jwt, url) do
    case get_json("https://api.github.com/app/hook/config", jwt) do
      {:ok, %{"url" => ^url}} -> :ok
      {:ok, %{}} -> :wrong_url
      _ -> :unknown
    end
  end

  defp get_json(url, jwt) do
    case ExternalHTTP.vendor_request(:get, url, headers: GithubApp.headers(jwt), max_body: 256 * 1024, label: "GitHub") do
      {:ok, %{status: status} = response} when status in 200..299 -> ExternalHTTP.json(response, "GitHub response")
      _ -> :error
    end
  end

  # ------------------------------------------------------------------------------------------------ helpers

  defp config(tenant_id) do
    case GithubApp.get_config(tenant_id) do
      nil -> {:error, no_app()}
      config -> {:ok, config}
    end
  end

  defp admin(actor) do
    if MetriOwl.Actor.admin?(actor),
      do: :ok,
      else: {:error, UserError.new("Das dürfen nur Admins.", "Only admins can do this.")}
  end

  defp no_app,
    do:
      UserError.new(
        "In MetriOwl ist noch keine GitHub App eingerichtet.",
        "No GitHub App has been set up in MetriOwl yet."
      )

  defp missing_client_secret,
    do:
      UserError.new(
        "Für die GitHub App fehlt noch das Client-Secret. Ein Admin trägt es auf der GitHub-Seite ein.",
        "The client secret of the GitHub App is missing. An admin enters it on the GitHub page."
      )
end
