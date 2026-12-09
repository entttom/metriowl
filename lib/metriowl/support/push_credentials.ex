defmodule MetriOwl.Support.PushCredentials do
  @moduledoc """
  Push credentials of an app (`MetriOwl.Support.PushCredential`), kept by tenant admins in the support settings
  (`/settings/in-app-support`) and used by the delivery job (`MetriOwl.Support.Push`).

  * **APNs** (`"apns"`): `key_id` and `team_id` (10 characters), `bundle_id`, `environment` (`production` or
    `sandbox`, the default for tokens without one) and the `.p8` key (`private_key`, an EC P-256 key). **FCM**
    (`"fcm"`): the service account JSON (`service_account`; `project_id` and `client_email` are read from it).
  * The secret part (key resp. JSON) is stored encrypted (`MetriOwl.Crypto.encrypt_secret/2`) and is never shown
    again: `list/2` returns public fields only. Saving with an empty secret field keeps the stored secret, so the
    other fields can be changed without pasting the key again.
  * `test/3` asks the provider whether it accepts the credential (a push to a made-up token for APNs, a validate-only
    message for FCM) and records `verified_at` or the warning `last_error` (`"rejected"`). A rejected delivery sets the
    same warning (`mark_rejected/3`), a successful one clears it. Users only ever see fixed texts, never the answer of
    the provider.
  * Audit events (no secrets, no key material): `support.push_credentials_updated`, `support.push_credentials_removed`,
    `support.push_tested` (result `ok`, `rejected` or `unreachable`).

  Tenant admins with access to the app only; the runtime reads (`runtime/3`) are system work.
  """

  require Ash.Query

  alias MetriOwl.{Actor, Audit, Crypto, Tenancy, UserError}
  alias MetriOwl.Reviews.GooglePlay
  alias MetriOwl.Support.Push.{APNs, FCM}
  alias MetriOwl.Support.PushCredential

  @providers ~w(apns fcm)
  @ten ~r/^[A-Za-z0-9]{10}$/
  @bundle ~r/^[A-Za-z0-9][A-Za-z0-9.\-]{1,154}$/
  @project ~r/^[A-Za-z0-9][A-Za-z0-9:._\-]{2,99}$/
  @environments ~w(production sandbox)
  @max_secret 20_000
  @verified_refresh_s 3600

  @doc "The providers."
  def providers, do: @providers

  @type view :: %{
          provider: String.t(),
          config: map(),
          last_error: String.t() | nil,
          verified_at: DateTime.t() | nil
        }

  @doc "The credentials of an app without any secret, per provider (apns, fcm); nil when none is saved."
  @spec list(Actor.t(), String.t()) :: %{String.t() => view() | nil}
  def list(%Actor{} = actor, app_id) do
    rows =
      if Actor.admin?(actor) and Actor.can_access_app?(actor, app_id) do
        PushCredential
        |> Ash.Query.filter(app_id == ^app_id)
        |> Ash.Query.select([:id, :provider, :config, :last_error, :verified_at])
        |> Ash.read!(Tenancy.opts(actor))
      else
        []
      end

    Map.new(@providers, fn provider ->
      {provider, rows |> Enum.find(&(&1.provider == provider)) |> view()}
    end)
  end

  defp view(nil), do: nil

  defp view(row),
    do: %{provider: row.provider, config: row.config, last_error: row.last_error, verified_at: row.verified_at}

  @doc "Saves the credential of a provider. `params` (string keys) as described in the module doc."
  @spec save(Actor.t(), String.t(), String.t(), map()) :: :ok | {:error, UserError.t()}
  def save(%Actor{} = actor, app_id, provider, params) when provider in @providers and is_map(params) do
    with :ok <- admin(actor),
         :ok <- access(actor, app_id),
         existing = existing(actor.tenant_id, app_id, provider),
         {:ok, config, secret} <- build(provider, params, existing, actor.tenant_id) do
      attrs = %{
        app_id: app_id,
        provider: provider,
        config: config,
        secret_encrypted: Crypto.encrypt_secret(actor.tenant_id, secret),
        last_error: nil,
        verified_at: nil
      }

      result =
        if existing,
          do:
            existing
            |> Ash.Changeset.for_update(:update, Map.delete(attrs, :app_id), Tenancy.opts(actor))
            |> Ash.update(),
          else: PushCredential |> Ash.Changeset.for_create(:create, attrs, Tenancy.opts(actor)) |> Ash.create()

      case result do
        {:ok, _row} ->
          audit(actor, "support.push_credentials_updated", app_id, %{
            provider: provider,
            secret_replaced: secret_given?(provider, params)
          })

          :ok

        {:error, _} ->
          {:error,
           UserError.new("Die Zugangsdaten konnten nicht gespeichert werden.", "The credentials could not be saved.")}
      end
    end
  end

  def save(_actor, _app_id, _provider, _params), do: {:error, unknown_provider()}

  @doc "Removes the credential of a provider (the tokens of the installations stay; nothing is sent without one)."
  @spec remove(Actor.t(), String.t(), String.t()) :: :ok | {:error, UserError.t()}
  def remove(%Actor{} = actor, app_id, provider) when provider in @providers do
    with :ok <- admin(actor),
         :ok <- access(actor, app_id) do
      case existing(actor.tenant_id, app_id, provider) do
        nil ->
          :ok

        row ->
          Ash.destroy!(row, Tenancy.opts(actor))
          audit(actor, "support.push_credentials_removed", app_id, %{provider: provider})
          :ok
      end
    end
  end

  def remove(_actor, _app_id, _provider), do: {:error, unknown_provider()}

  @doc """
  Asks the provider whether it accepts the credential. `:ok`, or `{:error, UserError}` with a fixed text: the
  provider refused the credential (a warning stays at the credential), or it could not be reached (nothing changes).
  """
  @spec test(Actor.t(), String.t(), String.t()) :: :ok | {:error, UserError.t()}
  def test(%Actor{} = actor, app_id, provider) when provider in @providers do
    with :ok <- admin(actor),
         :ok <- access(actor, app_id),
         {:ok, credential} <- runtime(actor.tenant_id, app_id, provider) do
      outcome = check(provider, credential)

      case outcome do
        :ok ->
          mark_verified(actor.tenant_id, app_id, provider, force: true)
          audit(actor, "support.push_tested", app_id, %{provider: provider, result: "ok"})
          :ok

        :rejected ->
          mark_rejected(actor.tenant_id, app_id, provider)
          audit(actor, "support.push_tested", app_id, %{provider: provider, result: "rejected"})
          {:error, rejected()}

        {:retry, _} ->
          audit(actor, "support.push_tested", app_id, %{provider: provider, result: "unreachable"})
          {:error, unreachable(provider)}
      end
    else
      :none -> {:error, UserError.new("Es sind noch keine Zugangsdaten gespeichert.", "No credentials are saved yet.")}
      {:error, %UserError{}} = error -> error
    end
  end

  def test(_actor, _app_id, _provider), do: {:error, unknown_provider()}

  defp check("apns", credential), do: APNs.check(credential, credential.environment)
  defp check("fcm", credential), do: FCM.check(credential)

  # ------------------------------------------------------------------------------------------------ runtime

  @doc """
  The decrypted credential for the clients (system work): `{:ok, map}` or `:none` (not saved, or the stored secret
  cannot be decrypted any more).
  """
  @spec runtime(String.t(), String.t(), String.t()) :: {:ok, map()} | :none
  def runtime(tenant_id, app_id, provider) do
    with %PushCredential{} = row <- existing(tenant_id, app_id, provider),
         secret when is_binary(secret) <- Crypto.decrypt_secret_or_nil(tenant_id, row.secret_encrypted) do
      {:ok, runtime_map(provider, row.config, secret, tenant_id, app_id)}
    else
      _ -> :none
    end
  end

  defp runtime_map("apns", config, secret, tenant_id, app_id) do
    %{
      key_id: config["key_id"],
      team_id: config["team_id"],
      bundle_id: config["bundle_id"],
      environment: config["environment"] || "production",
      private_key: secret,
      tenant_id: tenant_id,
      app_id: app_id
    }
  end

  defp runtime_map("fcm", config, secret, tenant_id, app_id) do
    case GooglePlay.validate_service_account(secret) do
      {:ok, account} ->
        %{
          project_id: config["project_id"],
          client_email: account.client_email,
          private_key: account.private_key,
          tenant_id: tenant_id,
          app_id: app_id
        }

      _ ->
        %{project_id: config["project_id"], client_email: "", private_key: "", tenant_id: tenant_id, app_id: app_id}
    end
  end

  @doc "True when the app has a credential for the provider (no decryption)."
  @spec configured?(String.t(), String.t(), String.t()) :: boolean()
  def configured?(tenant_id, app_id, provider), do: existing(tenant_id, app_id, provider) != nil

  @doc "Records that the provider refused the credential: the warning of the settings page."
  @spec mark_rejected(String.t(), String.t(), String.t()) :: :ok
  def mark_rejected(tenant_id, app_id, provider),
    do: update_state(tenant_id, app_id, provider, %{last_error: "rejected"})

  @doc "Records a successful use: clears the warning; the time is refreshed at most once an hour unless `force: true`."
  @spec mark_verified(String.t(), String.t(), String.t(), keyword()) :: :ok
  def mark_verified(tenant_id, app_id, provider, opts \\ []) do
    now = DateTime.utc_now()

    case existing(tenant_id, app_id, provider) do
      %PushCredential{last_error: nil, verified_at: %DateTime{} = at} when not is_nil(at) ->
        if opts[:force] || DateTime.diff(now, at) >= @verified_refresh_s,
          do: update_state(tenant_id, app_id, provider, %{verified_at: now, last_error: nil}),
          else: :ok

      %PushCredential{} ->
        update_state(tenant_id, app_id, provider, %{verified_at: now, last_error: nil})

      nil ->
        :ok
    end
  end

  defp update_state(tenant_id, app_id, provider, attrs) do
    case existing(tenant_id, app_id, provider) do
      nil ->
        :ok

      row ->
        row |> Ash.Changeset.for_update(:update, attrs, Tenancy.system_opts(tenant_id)) |> Ash.update!()
        :ok
    end
  end

  defp existing(tenant_id, app_id, provider) do
    PushCredential
    |> Ash.Query.filter(app_id == ^app_id and provider == ^provider)
    |> Ash.read_one!(Tenancy.system_opts(tenant_id))
  end

  # ------------------------------------------------------------------------------------------------ validation

  defp build("apns", params, existing, tenant_id) do
    key_id = text(params["key_id"])
    team_id = text(params["team_id"])
    bundle_id = text(params["bundle_id"])
    environment = params["environment"] |> text() |> then(&if(&1 == "", do: "production", else: &1))
    pem = params["private_key"] |> to_string() |> String.replace("\r\n", "\n") |> String.trim()

    cond do
      not Regex.match?(@ten, key_id) ->
        {:error,
         UserError.new(
           "Die Key-ID hat 10 Zeichen (Buchstaben und Ziffern).",
           "The key ID has 10 characters (letters and digits)."
         )}

      not Regex.match?(@ten, team_id) ->
        {:error,
         UserError.new(
           "Die Team-ID hat 10 Zeichen (Buchstaben und Ziffern).",
           "The team ID has 10 characters (letters and digits)."
         )}

      not Regex.match?(@bundle, bundle_id) ->
        {:error, UserError.new("Ungültige Bundle-ID.", "Invalid bundle ID.")}

      environment not in @environments ->
        {:error, UserError.new("Ungültige Umgebung.", "Invalid environment.")}

      true ->
        with {:ok, secret} <- apns_secret(pem, existing, tenant_id) do
          {:ok, %{"key_id" => key_id, "team_id" => team_id, "bundle_id" => bundle_id, "environment" => environment},
           secret}
        end
    end
  end

  defp build("fcm", params, existing, tenant_id) do
    json = params["service_account"] |> to_string() |> String.trim()

    cond do
      json == "" and existing != nil ->
        case Crypto.decrypt_secret_or_nil(tenant_id, existing.secret_encrypted) do
          nil -> {:error, secret_missing()}
          secret -> {:ok, existing.config, secret}
        end

      json == "" ->
        {:error, secret_missing()}

      byte_size(json) > @max_secret ->
        {:error, UserError.new("Die Datei ist zu groß.", "The file is too large.")}

      true ->
        with {:ok, account} <- GooglePlay.validate_service_account(json),
             {:ok, project} <- project_id(json) do
          {:ok, %{"project_id" => project, "client_email" => account.client_email}, json}
        end
    end
  end

  defp apns_secret("", existing, tenant_id) when not is_nil(existing) do
    case Crypto.decrypt_secret_or_nil(tenant_id, existing.secret_encrypted) do
      nil -> {:error, secret_missing()}
      secret -> {:ok, secret}
    end
  end

  defp apns_secret("", _existing, _tenant_id), do: {:error, secret_missing()}

  defp apns_secret(pem, _existing, _tenant_id) do
    if byte_size(pem) <= @max_secret and ec_p256?(pem),
      do: {:ok, pem},
      else:
        {:error,
         UserError.new(
           "Der Schlüssel ist keine gültige .p8-Datei von Apple (EC-Schlüssel P-256).",
           "The key is not a valid .p8 file from Apple (an EC P-256 key)."
         )}
  end

  defp ec_p256?(pem) do
    jwk = JOSE.JWK.from_pem(pem)
    {_, map} = JOSE.JWK.to_map(jwk)
    # A signing round trip proves the private part is usable.
    {_, _token} = jwk |> JOSE.JWT.sign(%{"alg" => "ES256"}, %{"iat" => 0}) |> JOSE.JWS.compact()
    map["kty"] == "EC" and map["crv"] == "P-256" and is_binary(map["d"])
  rescue
    _ -> false
  catch
    _, _ -> false
  end

  defp project_id(json) do
    with {:ok, %{"project_id" => id}} when is_binary(id) <- Jason.decode(json),
         true <- Regex.match?(@project, id) do
      {:ok, id}
    else
      _ ->
        {:error,
         UserError.new(
           "In der Service-Account-Datei fehlt eine gültige project_id.",
           "The service account file has no valid project_id."
         )}
    end
  end

  defp secret_given?("apns", params), do: text(params["private_key"]) != ""
  defp secret_given?("fcm", params), do: text(params["service_account"]) != ""

  defp text(value), do: value |> to_string() |> String.replace(<<0>>, "") |> String.trim()

  defp secret_missing,
    do: UserError.new("Bitte den geheimen Schlüssel angeben.", "Please enter the secret key.")

  defp unknown_provider, do: UserError.new("Unbekannter Anbieter.", "Unknown provider.")

  defp rejected,
    do:
      UserError.new(
        "Der Anbieter hat die Zugangsdaten abgelehnt. Bitte Schlüssel, IDs und Bundle-ID bzw. Service-Account prüfen.",
        "The provider rejected the credentials. Check the key, the IDs and the bundle ID resp. the service account."
      )

  defp unreachable("apns"),
    do:
      UserError.new(
        "Apple ist gerade nicht erreichbar. Bitte später erneut testen.",
        "Apple cannot be reached right now. Try the test again later."
      )

  defp unreachable(_),
    do:
      UserError.new(
        "Google ist gerade nicht erreichbar. Bitte später erneut testen.",
        "Google cannot be reached right now. Try the test again later."
      )

  defp admin(actor) do
    if Actor.admin?(actor),
      do: :ok,
      else:
        {:error,
         UserError.new(
           "Nur Admins dürfen die Push-Zugangsdaten verwalten.",
           "Only admins can manage the push credentials."
         )}
  end

  defp access(actor, app_id) do
    if Actor.can_access_app?(actor, app_id),
      do: :ok,
      else: {:error, UserError.new("App nicht gefunden.", "App not found.")}
  end

  defp audit(actor, event, app_id, detail) do
    Audit.log(actor.tenant_id, event, entity_type: "app", entity_id: app_id, actor: actor, detail: detail)
  end
end
