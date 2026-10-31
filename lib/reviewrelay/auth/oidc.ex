defmodule ReviewRelay.Auth.OIDC do
  @moduledoc """
  OpenID Connect sign-in per tenant (`src/lib/oidc.ts`).

  * Discovery, token exchange and JWKS go through the SSRF-safe `ReviewRelay.ExternalHTTP.request/3` (1 MB JSON limit,
    at most 100 JWKS keys, id_token at most 20 000 characters).
  * Authorization code flow with PKCE (S256), 24-byte state and nonce, 48-byte verifier; states live 10 minutes in
    `oidc_states` (single use).
  * The id_token is verified with JOSE against the provider's JWKS (asymmetric algorithms only), issuer and audience
    must match, the nonce must be the one of this sign-in.
  * Identities are linked by (issuer, subject). The first link needs an email the provider explicitly verified
    (`email_verified === true`) and an allowed domain; auto-provisioning creates a user with the default role and a
    random password.
  * Tenant routing for emails that are not in the login directory yet: an index of email domain → enabled tenants
    with OIDC enabled, auto-provisioning on and that domain explicitly allowed (cached for 5 minutes).
  """

  require Ash.Query
  require Logger
  alias ReviewRelay.Accounts.{OidcIdentity, OidcSetting, OidcState, User}
  alias ReviewRelay.{Crypto, ExternalHTTP, Tenancy, UserError}

  @json_limit 1024 * 1024
  @domain_ttl_ms 5 * 60 * 1000
  @index_key {__MODULE__, :domain_index}
  @algs ~w(RS256 RS384 RS512 PS256 PS384 PS512 ES256 ES384 ES512 EdDSA)

  # ------------------------------------------------------------------------------------------- settings

  @doc "OIDC settings of a tenant (defaults when the row is missing)."
  def settings(tenant_id) do
    case Ash.get(OidcSetting, 1, Tenancy.system_opts(tenant_id, not_found_error?: false)) do
      {:ok, %OidcSetting{} = row} ->
        row

      _ ->
        %OidcSetting{
          id: 1,
          enabled: false,
          scopes: "openid profile email",
          auto_provision: false,
          default_role: "viewer"
        }
    end
  end

  def enabled?(%OidcSetting{enabled: true, issuer: issuer, client_id: client_id})
      when is_binary(issuer) and issuer != "" and is_binary(client_id) and client_id != "",
      do: true

  def enabled?(_), do: false

  def enabled_for_tenant?(tenant_id), do: tenant_id |> settings() |> enabled?()

  @doc """
  Saves the settings of the actor's tenant (admin only, enforced by the resource policy). `client_secret`: nil keeps
  the stored secret, "" removes it, any other value replaces it.
  """
  def save_settings(%ReviewRelay.Actor{tenant_id: tenant_id} = actor, input) do
    issuer = input[:issuer] |> to_string() |> String.trim() |> String.trim_trailing("/")
    issuer = if issuer == "", do: nil, else: issuer

    with :ok <- validate_issuer(issuer),
         :ok <- validate_domains(input[:enabled] == true, input[:allowed_domains]) do
      client_id = input[:client_id] |> to_string() |> String.trim()
      role = if input[:default_role] in ["admin", "editor"], do: input[:default_role], else: "viewer"
      scopes = input[:scopes] |> to_string() |> String.trim()
      domains = input[:allowed_domains] |> to_string() |> String.trim()

      attrs =
        %{
          id: 1,
          enabled: input[:enabled] == true,
          issuer: issuer,
          client_id: if(client_id == "", do: nil, else: client_id),
          scopes: if(scopes == "", do: "openid profile email", else: scopes),
          allowed_domains: if(domains == "", do: nil, else: domains),
          auto_provision: input[:auto_provision] == true,
          default_role: role,
          updated_at: DateTime.utc_now()
        }
        |> put_secret(tenant_id, input[:client_secret])

      result =
        OidcSetting
        |> Ash.Changeset.for_create(:create, attrs)
        |> Ash.create(Tenancy.opts(actor, upsert?: true, upsert_fields: Map.keys(Map.delete(attrs, :id))))

      with {:ok, row} <- result do
        invalidate_domain_cache()

        ReviewRelay.Audit.log(tenant_id, "oidc.settings_updated",
          entity_type: "oidc",
          entity_id: "1",
          actor: actor,
          detail: %{enabled: attrs.enabled, issuer: issuer, autoProvision: attrs.auto_provision, defaultRole: role}
        )

        {:ok, row}
      end
    end
  end

  defp validate_domains(true, raw) do
    if domain_list(raw) == [],
      do:
        {:error,
         UserError.new(
           "Bitte mindestens eine erlaubte E-Mail-Domain angeben.",
           "Please enter at least one allowed email domain.",
           "Nur Konten dieser Domains können sich über SSO anmelden.",
           "Only accounts of these domains can sign in via SSO."
         )},
      else: :ok
  end

  defp validate_domains(false, _raw), do: :ok

  defp validate_issuer(nil), do: :ok

  defp validate_issuer(issuer) do
    case ExternalHTTP.validate_external_http_url(issuer, "OIDC Issuer") do
      {:ok, _} -> :ok
      error -> error
    end
  end

  defp put_secret(attrs, _tenant_id, nil), do: attrs
  defp put_secret(attrs, _tenant_id, ""), do: Map.put(attrs, :client_secret_encrypted, nil)

  defp put_secret(attrs, tenant_id, secret) do
    case String.trim(secret) do
      "" -> Map.put(attrs, :client_secret_encrypted, nil)
      value -> Map.put(attrs, :client_secret_encrypted, Crypto.encrypt_secret(tenant_id, value))
    end
  end

  # ------------------------------------------------------------------------------------------- domain index

  def invalidate_domain_cache, do: :persistent_term.erase(@index_key)

  @doc "Ids of enabled tenants that auto-provision SSO users of this email domain."
  def auto_provision_tenants_for_domain(domain) do
    key = domain |> to_string() |> String.trim() |> String.downcase()

    if key == "" do
      []
    else
      now = System.monotonic_time(:millisecond)

      index =
        case :persistent_term.get(@index_key, nil) do
          {built, index} when now - built <= @domain_ttl_ms -> index
          _ -> build_domain_index(now)
        end

      Map.get(index, key, [])
    end
  end

  defp build_domain_index(now) do
    index =
      Enum.reduce(ReviewRelay.Tenants.list(false), %{}, fn tenant, acc ->
        config = settings(tenant.id)

        if enabled?(config) and config.auto_provision do
          config.allowed_domains
          |> domain_list()
          |> Enum.uniq()
          |> Enum.reduce(acc, fn domain, acc -> Map.update(acc, domain, [tenant.id], &(&1 ++ [tenant.id])) end)
        else
          acc
        end
      end)

    :persistent_term.put(@index_key, {now, index})
    index
  rescue
    error ->
      Logger.warning("[oidc] could not index SSO domains: #{Exception.message(error)}")
      %{}
  end

  def domain_list(raw) do
    raw
    |> to_string()
    |> String.split(~r/[\s,;]+/)
    |> Enum.map(&(&1 |> String.trim() |> String.downcase()))
    |> Enum.reject(&(&1 == ""))
  end

  # Security review finding 7: an empty list allows nothing (fail closed); enabling SSO requires a domain list.
  defp allowed_domain?(email, raw) do
    case domain_list(raw) do
      [] -> false
      domains -> (email |> String.split("@") |> Enum.at(1, "") |> String.downcase()) in domains
    end
  end

  # ------------------------------------------------------------------------------------------- begin

  @doc "Starts a sign-in. Returns `{:ok, authorization_url}` (the URL carries the state)."
  def begin(tenant, base_url) do
    config = settings(tenant.id)

    with true <- enabled?(config) || {:error, not_configured_error()},
         {:ok, discovery} <- discover(config.issuer) do
      state = random(24)
      nonce = random(24)
      verifier = random(48)
      challenge = :crypto.hash(:sha256, verifier) |> Base.url_encode64(padding: false)

      redirect_uri =
        "#{String.trim_trailing(base_url, "/")}/api/auth/oidc/callback?tenant=#{URI.encode_www_form(to_string(tenant.slug))}"

      opts = Tenancy.system_opts(tenant.id)
      now = DateTime.utc_now()

      OidcState
      |> Ash.Query.filter(expires_at < ^now)
      |> Ash.bulk_destroy!(:destroy, %{}, Keyword.merge(opts, strategy: [:atomic, :stream], return_errors?: true))

      OidcState
      |> Ash.Changeset.for_create(:create, %{
        id: state,
        nonce: nonce,
        code_verifier: verifier,
        redirect_uri: redirect_uri,
        expires_at: DateTime.add(now, 10, :minute)
      })
      |> Ash.create!(opts)

      query =
        URI.encode_query(
          [
            response_type: "code",
            client_id: config.client_id,
            redirect_uri: redirect_uri,
            scope: config.scopes || "openid profile email",
            state: state,
            nonce: nonce,
            code_challenge: challenge,
            code_challenge_method: "S256"
          ],
          :www_form
        )

      {:ok, "#{discovery["authorization_endpoint"]}?#{query}"}
    end
  end

  # ------------------------------------------------------------------------------------------- complete

  @doc """
  Completes a sign-in in the tenant: state, token exchange, id_token verification, identity linking or
  provisioning. Returns `{:ok, user}` or `{:error, %UserError{} | :login_email_already_exists | term}`.
  """
  def complete(tenant, state, code) do
    config = settings(tenant.id)
    opts = Tenancy.system_opts(tenant.id)

    with true <- enabled?(config) || {:error, UserError.new("OIDC ist nicht aktiviert.", "OIDC is not enabled.")},
         {:ok, stored} <- take_state(opts, state),
         {:ok, discovery} <- discover(config.issuer),
         {:ok, id_token} <- exchange(tenant.id, config, discovery, stored, code),
         {:ok, jwks} <- fetch_jwks(discovery),
         {:ok, claims} <- verify_id_token(id_token, jwks, discovery["issuer"] || config.issuer, config.client_id),
         :ok <- check_nonce(claims, stored.nonce),
         {:ok, identity} <- identity(claims, discovery, config),
         {:ok, user} <- resolve_user(tenant.id, config, identity, claims) do
      if user.enabled do
        ReviewRelay.Auth.Login.record_tenant_login(
          tenant.id,
          user,
          "oidc:#{if identity.email != "", do: identity.email, else: identity.subject}",
          %{issuer: identity.issuer, subject: identity.subject},
          "user.oidc_login"
        )

        {:ok, user}
      else
        {:error,
         UserError.new(
           "Dieses ReviewRelay-Benutzerkonto ist deaktiviert.",
           "This ReviewRelay user account is disabled."
         )}
      end
    end
  end

  defp take_state(opts, state) do
    row = Ash.get(OidcState, state, Keyword.put(opts, :not_found_error?, false))

    expired =
      UserError.new("OIDC-Anmeldung ist abgelaufen oder ungültig.", "The OIDC sign-in has expired or is invalid.")

    case row do
      {:ok, %OidcState{} = stored} ->
        Ash.destroy!(stored, opts)

        if DateTime.compare(stored.expires_at, DateTime.utc_now()) == :lt,
          do: {:error, expired},
          else: {:ok, stored}

      _ ->
        {:error, expired}
    end
  end

  defp exchange(tenant_id, config, discovery, stored, code) do
    form =
      [
        grant_type: "authorization_code",
        code: code,
        redirect_uri: stored.redirect_uri,
        client_id: config.client_id,
        code_verifier: stored.code_verifier
      ] ++
        case Crypto.decrypt_secret_or_nil(tenant_id, config.client_secret_encrypted) do
          secret when is_binary(secret) -> [client_secret: secret]
          _ -> []
        end

    with {:ok, response} <-
           ExternalHTTP.request(:post, discovery["token_endpoint"],
             label: "OIDC Token Endpoint",
             headers: [{"content-type", "application/x-www-form-urlencoded"}, {"accept", "application/json"}],
             body: URI.encode_query(form, :www_form),
             max_body: @json_limit
           ) do
      if response.status in 200..299 do
        case json(response, "OIDC Token Response") do
          {:ok, %{"id_token" => token}} when is_binary(token) and byte_size(token) <= 20_000 ->
            {:ok, token}

          {:ok, _} ->
            {:error,
             UserError.new(
               "Der OIDC Provider hat kein gültiges ID Token geliefert.",
               "The OIDC provider did not return a valid ID token."
             )}

          error ->
            error
        end
      else
        Logger.error(
          "[oidc] token exchange failed (#{response.status}): #{ExternalHTTP.upstream_error_detail(response)}"
        )

        {:error,
         UserError.new(
           "Der OIDC Provider hat den Autorisierungscode abgelehnt (HTTP #{response.status}). Bitte Client-ID, Client-Secret und Redirect-URI beim Provider prüfen.",
           "The OIDC provider rejected the authorization code (HTTP #{response.status}). Please check the client ID, client secret and redirect URI at the provider."
         )}
      end
    end
  end

  defp fetch_jwks(discovery) do
    with {:ok, response} <-
           ExternalHTTP.request(:get, discovery["jwks_uri"],
             label: "OIDC JWKS Endpoint",
             headers: [{"accept", "application/json"}],
             max_body: @json_limit
           ) do
      if response.status in 200..299 do
        case json(response, "OIDC JWKS") do
          {:ok, %{"keys" => [_ | _] = keys}} when length(keys) <= 100 ->
            {:ok, keys}

          {:ok, _} ->
            {:error,
             UserError.new(
               "OIDC JWKS enthält keine gültige Schlüsselliste.",
               "OIDC JWKS does not contain a valid key list."
             )}

          error ->
            error
        end
      else
        {:error,
         UserError.new(
           "Die OIDC-Signaturschlüssel konnten nicht geladen werden (HTTP #{response.status}).",
           "The OIDC signing keys could not be loaded (HTTP #{response.status})."
         )}
      end
    end
  end

  @doc "Verifies signature, issuer, audience and lifetime of an id_token. Returns `{:ok, claims}`."
  def verify_id_token(token, keys, issuer, audience) do
    invalid = {:error, :id_token_invalid}

    with {:ok, %{"alg" => alg} = header} when alg in @algs <- protected_header(token),
         {:ok, claims} <- verify_signature(token, keys, alg, header["kid"]),
         true <- claims["iss"] == issuer || invalid,
         true <- audience_ok?(claims["aud"], audience) || invalid,
         true <- lifetime_ok?(claims) || invalid do
      {:ok, claims}
    else
      {:ok, _} -> invalid
      {:error, _} = error -> error
      _ -> invalid
    end
  end

  defp protected_header(token) do
    {_, header} = token |> JOSE.JWT.peek_protected() |> JOSE.JWS.to_map()
    {:ok, header}
  rescue
    _ -> {:error, :id_token_invalid}
  end

  defp verify_signature(token, keys, alg, kid) do
    keys
    |> Enum.filter(fn key -> is_map(key) and (is_nil(kid) or key["kid"] == kid) and key["use"] in [nil, "sig"] end)
    |> Enum.find_value({:error, :id_token_invalid}, fn key ->
      try do
        case JOSE.JWT.verify_strict(JOSE.JWK.from_map(key), [alg], token) do
          {true, %JOSE.JWT{fields: claims}, _} -> {:ok, claims}
          _ -> nil
        end
      rescue
        _ -> nil
      end
    end)
  end

  defp audience_ok?(aud, audience) when is_binary(aud), do: aud == audience
  defp audience_ok?(aud, audience) when is_list(aud), do: audience in aud
  defp audience_ok?(_, _), do: false

  defp lifetime_ok?(claims) do
    now = System.system_time(:second)
    exp_ok = is_number(claims["exp"]) and claims["exp"] > now
    nbf_ok = not is_number(claims["nbf"]) or claims["nbf"] <= now
    exp_ok and nbf_ok
  end

  defp check_nonce(claims, nonce) do
    if Crypto.secure_compare(to_string(claims["nonce"] || ""), nonce),
      do: :ok,
      else: {:error, UserError.new("Die OIDC-Nonce stimmt nicht überein.", "The OIDC nonce does not match.")}
  end

  defp identity(claims, discovery, config) do
    issuer = to_string(claims["iss"] || discovery["issuer"] || config.issuer) |> String.trim_trailing("/")
    subject = claims["sub"] |> to_string() |> String.trim()
    email = claims["email"] |> to_string() |> String.trim() |> String.downcase()

    cond do
      issuer == "" or subject == "" or String.length(subject) > 512 ->
        {:error,
         UserError.new(
           "Der OIDC Provider hat keine stabile Subject-ID geliefert.",
           "The OIDC provider did not return a stable subject ID."
         )}

      email != "" and String.length(email) > 254 ->
        {:error,
         UserError.new(
           "Der OIDC Provider hat keine gültige E-Mail-Adresse geliefert.",
           "The OIDC provider did not return a valid email address."
         )}

      email != "" and not allowed_domain?(email, config.allowed_domains) ->
        {:error,
         UserError.new(
           "Diese E-Mail-Domain ist für ReviewRelay SSO nicht freigegeben.",
           "This email domain is not allowed for ReviewRelay SSO."
         )}

      true ->
        {:ok, %{issuer: issuer, subject: subject, email: email}}
    end
  end

  defp resolve_user(tenant_id, config, identity, claims) do
    opts = Tenancy.system_opts(tenant_id)

    case identity_user(opts, identity) do
      %User{} = user -> {:ok, user}
      nil -> link_first(tenant_id, config, identity, claims)
    end
  end

  defp identity_user(opts, %{issuer: issuer, subject: subject}) do
    case OidcIdentity |> Ash.Query.filter(issuer == ^issuer and subject == ^subject) |> Ash.read_one(opts) do
      {:ok, %{user_id: user_id}} ->
        case Ash.get(User, user_id, Keyword.put(opts, :not_found_error?, false)) do
          {:ok, user} -> user
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp link_first(tenant_id, config, %{email: email} = identity, claims) do
    opts = Tenancy.system_opts(tenant_id)

    if email == "" or claims["email_verified"] != true do
      {:error,
       UserError.new(
         "Für die erstmalige OIDC-Verknüpfung ist eine vom Provider ausdrücklich bestätigte E-Mail-Adresse erforderlich.",
         "Linking an OIDC account for the first time requires an email address explicitly verified by the provider."
       )}
    else
      existing = User |> Ash.Query.filter(email == ^email) |> Ash.read_one!(opts)
      except = existing && {tenant_id, existing.id}

      with :ok <- ReviewRelay.LoginDirectory.ensure_available(email, except),
           {:ok, user} <- existing_or_provision(tenant_id, config, identity, claims, existing) do
        link_identity(opts, identity, user)

        ReviewRelay.Audit.log(tenant_id, "user.oidc_identity_linked",
          entity_type: "user",
          entity_id: user.id,
          user_id: user.id,
          actor: "oidc:#{email}",
          detail: %{issuer: identity.issuer, subject: identity.subject}
        )

        {:ok, user}
      end
    end
  end

  # Security review finding 7: an existing administrator or an account with two-factor sign-in is never linked
  # automatically (SSO would bypass its second factor); they keep signing in with password and 2FA.
  defp existing_or_provision(_tenant_id, _config, _identity, _claims, %User{} = user)
       when user.role == "admin" or user.totp_enabled,
       do:
         {:error,
          UserError.new(
            "Dieses bestehende Konto kann nicht automatisch mit SSO verknüpft werden.",
            "This existing account cannot be linked to SSO automatically.",
            "Administratoren und Konten mit Zwei-Faktor-Anmeldung melden sich mit Passwort und 2FA an.",
            "Administrators and accounts with two-factor sign-in use their password and 2FA."
          )}

  defp existing_or_provision(_tenant_id, _config, _identity, _claims, %User{} = user), do: {:ok, user}

  defp existing_or_provision(_tenant_id, %{auto_provision: false}, _identity, _claims, nil),
    do:
      {:error,
       UserError.new(
         "Für dieses SSO-Konto existiert noch kein ReviewRelay-Benutzer.",
         "No ReviewRelay user exists for this SSO account yet."
       )}

  defp existing_or_provision(tenant_id, config, %{email: email} = identity, claims, nil) do
    opts = Tenancy.system_opts(tenant_id)
    display = (claims["name"] || claims["preferred_username"] || email) |> to_string() |> String.trim()
    display = if display == "", do: email, else: String.slice(display, 0, 120)

    user =
      User
      |> Ash.Changeset.for_create(:create, %{
        username: unique_username(opts, email),
        display_name: display,
        email: email,
        password_hash: ReviewRelay.Auth.Passwords.hash(Crypto.random_token(32)),
        role: config.default_role,
        access_all_apps: false,
        enabled: true,
        last_login_at: DateTime.utc_now()
      })
      |> Ash.create!(opts)

    ReviewRelay.Audit.log(tenant_id, "user.oidc_provisioned",
      entity_type: "user",
      entity_id: user.id,
      user_id: user.id,
      actor: "oidc:#{email}",
      detail: %{role: config.default_role, issuer: identity.issuer}
    )

    {:ok, user}
  end

  defp link_identity(opts, identity, user) do
    OidcIdentity
    |> Ash.Changeset.for_create(:create, %{
      issuer: identity.issuer,
      subject: identity.subject,
      user_id: user.id,
      email_at_link: identity.email
    })
    |> Ash.create(opts)
    |> case do
      {:ok, _} ->
        :ok

      {:error, error} ->
        case identity_user(opts, identity) do
          %User{id: id} when id == user.id -> :ok
          _ -> raise error
        end
    end
  end

  defp unique_username(opts, email) do
    base =
      email
      |> String.split("@")
      |> hd()
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9._-]+/, "-")
      |> String.replace(~r/^-+|-+$/, "")
      |> String.slice(0, 40)

    base = if base == "", do: "user", else: base
    taken = fn name -> User |> Ash.Query.filter(username == ^name) |> Ash.exists?(opts) end

    if taken.(base) do
      Stream.iterate(2, &(&1 + 1))
      |> Stream.map(&"#{String.slice(base, 0, 34)}-#{&1}")
      |> Enum.find(&(not taken.(&1)))
    else
      base
    end
  end

  # ------------------------------------------------------------------------------------------- discovery

  @doc "Fetches and checks the provider's discovery document."
  def discover(issuer) do
    with {:ok, uri} <- ExternalHTTP.validate_external_http_url(issuer, "OIDC Issuer"),
         url = String.trim_trailing(URI.to_string(uri), "/") <> "/.well-known/openid-configuration",
         {:ok, response} <-
           ExternalHTTP.request(:get, url,
             label: "OIDC Discovery",
             headers: [{"accept", "application/json"}],
             max_body: @json_limit
           ),
         :ok <- discovery_status(response),
         {:ok, %{} = doc} <- json(response, "OIDC Discovery"),
         :ok <- discovery_complete(doc),
         :ok <- discovery_issuer(doc, issuer),
         {:ok, _} <-
           ExternalHTTP.validate_external_http_url(doc["authorization_endpoint"], "OIDC Authorization Endpoint"),
         {:ok, _} <- ExternalHTTP.validate_external_http_url(doc["token_endpoint"], "OIDC Token Endpoint"),
         {:ok, _} <- ExternalHTTP.validate_external_http_url(doc["jwks_uri"], "OIDC JWKS Endpoint") do
      {:ok, doc}
    end
  end

  defp discovery_status(%{status: status}) when status in 200..299, do: :ok

  defp discovery_status(%{status: status}),
    do:
      {:error,
       UserError.new(
         "OIDC Discovery ist fehlgeschlagen (HTTP #{status}). Bitte die Issuer-URL prüfen.",
         "OIDC discovery failed (HTTP #{status}). Please check the issuer URL."
       )}

  defp discovery_complete(doc) do
    if Enum.all?(["authorization_endpoint", "token_endpoint", "jwks_uri"], &(is_binary(doc[&1]) and doc[&1] != "")),
      do: :ok,
      else: {:error, incomplete_error()}
  end

  defp discovery_issuer(%{"issuer" => doc_issuer}, issuer) when is_binary(doc_issuer) and doc_issuer != "" do
    if String.trim_trailing(doc_issuer, "/") == String.trim_trailing(issuer, "/"),
      do: :ok,
      else:
        {:error,
         UserError.new(
           "Der Issuer im OIDC-Discovery-Dokument stimmt nicht mit der Konfiguration überein.",
           "The issuer in the OIDC discovery document does not match the configuration."
         )}
  end

  defp discovery_issuer(_, _), do: :ok

  defp incomplete_error,
    do: UserError.new("Das OIDC-Discovery-Dokument ist unvollständig.", "The OIDC discovery document is incomplete.")

  defp not_configured_error,
    do:
      UserError.new(
        "OIDC ist nicht aktiviert oder unvollständig konfiguriert.",
        "OIDC is not enabled or not fully configured."
      )

  defp json(response, label) do
    case ExternalHTTP.json(response, label) do
      {:ok, %{} = map} ->
        {:ok, map}

      {:ok, _} ->
        {:error, UserError.new("#{label} enthält kein gültiges JSON.", "#{label} does not contain valid JSON.")}

      error ->
        error
    end
  end

  defp random(bytes), do: Base.url_encode64(:crypto.strong_rand_bytes(bytes), padding: false)
end
