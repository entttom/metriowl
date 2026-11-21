defmodule ReviewRelay.Auth.ApiTokens do
  @moduledoc """
  API tokens (owner: Auth, port of `src/lib/api-tokens.ts`). Used by the REST API and MCP (Public area).

  * Token `rr_` + base64url(32 random bytes); only `sha256_hex(token)` and the first 12 characters are stored.
  * Scopes `reviews:read`, `analytics:read`, `incidents:read`, `usage:read` (product analytics), `notes:write`,
    `reviews:publish` (admin users only).
  * Optional expiry; revoking sets `enabled = false` and `revoked_at`.
  * A token acts as its user: role and app access of the user apply (`%ReviewRelay.Actor{kind: :api_token}`).
  """

  require Ash.Query
  alias ReviewRelay.Accounts.{ApiToken, User}
  alias ReviewRelay.{Actor, Crypto, Tenancy, UserError}

  @scopes [
    "reviews:read",
    "analytics:read",
    "incidents:read",
    "usage:read",
    "notes:write",
    "responses:write",
    "reviews:publish"
  ]

  def scopes, do: @scopes

  @doc """
  Authenticates `Authorization: Bearer rr_…` plus `X-ReviewRelay-Tenant` (request headers as `[{name, value}]`) for
  `scope`. Returns `{:ok, %ReviewRelay.Actor{kind: :api_token}}` or `:error`.
  """
  def authenticate(headers, scope) when is_list(headers) and is_binary(scope) do
    with slug when slug != "" <- header(headers, "x-reviewrelay-tenant") |> String.trim() |> String.downcase(),
         {:ok, %{enabled: true} = tenant} <- ReviewRelay.Tenants.get_by_slug(slug),
         [_, raw] <- Regex.run(~r/^Bearer\s+(.+)$/i, header(headers, "authorization")),
         {:ok, actor} <- authenticate_in_tenant(tenant, String.trim(raw), scope) do
      {:ok, actor}
    else
      _ -> :error
    end
  rescue
    _ -> :error
  end

  def authenticate(_, _), do: :error

  defp authenticate_in_tenant(tenant, raw, scope) do
    opts = Tenancy.system_opts(tenant.id)
    hash = Crypto.sha256_hex(raw)
    now = DateTime.utc_now()

    with %ApiToken{} = token <-
           ApiToken |> Ash.Query.filter(token_hash == ^hash and enabled == true) |> Ash.read_one!(opts),
         true <- is_nil(token.revoked_at),
         true <- is_nil(token.expires_at) or DateTime.compare(token.expires_at, now) == :gt,
         {:ok, %User{enabled: true} = user} <- Ash.get(User, token.user_id, Keyword.put(opts, :not_found_error?, false)),
         scopes = decode_scopes(token.scopes_json),
         true <- scope in scopes do
      token |> Ash.Changeset.for_update(:touch, %{last_used_at: now}) |> Ash.update(opts)

      actor =
        ReviewRelay.Auth.Access.actor_for_user(tenant, user,
          kind: :api_token,
          scopes: scopes,
          token_id: token.id,
          label: "api:#{token.id}"
        )

      {:ok, actor}
    else
      _ -> :error
    end
  end

  @doc "JSON body of a 401 for a missing/invalid token."
  def unauthorized_body(scope),
    do: %{
      error: "unauthorized",
      detail: "A valid bearer token with scope #{scope} and X-ReviewRelay-Tenant header is required."
    }

  @doc """
  Creates a token for a user of the admin actor's tenant. `expires_at` is a `DateTime` or nil.
  Returns `{:ok, %{id, token, prefix, scopes}}` or `{:error, %UserError{}}`.
  """
  def create(%Actor{} = actor, input) do
    with :ok <- ReviewRelay.DemoMode.guard(:api_token_create), do: do_create(actor, input)
  end

  defp do_create(%Actor{tenant_id: tenant_id} = actor, %{user_id: user_id, name: name, scopes: scopes} = input) do
    opts = Tenancy.opts(actor)
    name = name |> to_string() |> String.trim()
    scopes = scopes |> List.wrap() |> Enum.map(&to_string/1) |> Enum.filter(&(&1 in @scopes)) |> Enum.uniq()
    expires_at = input[:expires_at]

    user =
      case Ash.get(User, to_string(user_id), Tenancy.system_opts(tenant_id, not_found_error?: false)) do
        {:ok, %User{enabled: true} = user} -> user
        _ -> nil
      end

    cond do
      is_nil(user) ->
        {:error, UserError.new("Benutzer nicht gefunden oder deaktiviert.", "User not found or disabled.")}

      name == "" ->
        {:error, UserError.new("Bitte einen Token-Namen eingeben.", "Please enter a token name.")}

      scopes == [] ->
        {:error,
         UserError.new(
           "Mindestens eine Berechtigung (Scope) ist erforderlich.",
           "At least one permission (scope) is required."
         )}

      "reviews:publish" in scopes and user.role != "admin" ->
        {:error,
         UserError.new(
           "Der Publish-Scope kann nur für Admin-Benutzer erstellt werden.",
           "The publish scope can only be granted to admin users."
         )}

      expires_at && DateTime.compare(expires_at, DateTime.utc_now()) != :gt ->
        {:error, UserError.new("Das Ablaufdatum muss in der Zukunft liegen.", "The expiry date must be in the future.")}

      true ->
        raw = "rr_" <> Crypto.random_token(32)
        prefix = String.slice(raw, 0, 12)

        with {:ok, token} <-
               ApiToken
               |> Ash.Changeset.for_create(:create, %{
                 user_id: user.id,
                 name: name,
                 token_hash: Crypto.sha256_hex(raw),
                 token_prefix: prefix,
                 scopes_json: Jason.encode!(scopes),
                 enabled: true,
                 expires_at: expires_at
               })
               |> Ash.create(opts) do
          ReviewRelay.Audit.log(tenant_id, "api_token.created",
            entity_type: "api_token",
            entity_id: token.id,
            actor: actor,
            detail: %{owner: user.id, scopes: scopes}
          )

          {:ok, %{id: token.id, token: raw, prefix: prefix, scopes: scopes}}
        end
    end
  end

  @doc "Date-only form value (YYYY-MM-DD) → end of that day in UTC; nil for blank."
  def expiry_from_form(value) do
    value = value |> to_string() |> String.trim()

    cond do
      value == "" ->
        {:ok, nil}

      Regex.match?(~r/^\d{4}-\d{2}-\d{2}$/, value) ->
        case Date.from_iso8601(value) do
          {:ok, date} ->
            expires = DateTime.new!(date, ~T[23:59:59.999000], "Etc/UTC")

            if DateTime.compare(expires, DateTime.utc_now()) == :gt,
              do: {:ok, expires},
              else:
                {:error,
                 UserError.new("Das Ablaufdatum muss in der Zukunft liegen.", "The expiry date must be in the future.")}

          _ ->
            {:error, UserError.new("Das Ablaufdatum ist ungültig.", "The expiry date is invalid.")}
        end

      true ->
        case DateTime.from_iso8601(value) do
          {:ok, dt, _} -> {:ok, dt}
          _ -> {:error, UserError.new("Das Ablaufdatum ist ungültig.", "The expiry date is invalid.")}
        end
    end
  end

  @doc "Tokens of the tenant with their user's names (newest first)."
  def list(%Actor{} = actor) do
    opts = Tenancy.opts(actor)
    tokens = ApiToken |> Ash.Query.sort(created_at: :desc) |> Ash.read!(opts)
    users = User |> Ash.read!(opts) |> Map.new(&{&1.id, &1})

    Enum.map(tokens, fn token ->
      user = users[token.user_id]

      %{
        token: token,
        display_name: user && user.display_name,
        username: user && user.username,
        scopes: decode_scopes(token.scopes_json)
      }
    end)
  end

  def revoke(%Actor{tenant_id: tenant_id} = actor, id) when is_binary(id) do
    opts = Tenancy.opts(actor)

    with {:ok, %ApiToken{} = token} <- Ash.get(ApiToken, id, Keyword.put(opts, :not_found_error?, false)),
         {:ok, _} <- token |> Ash.Changeset.for_update(:revoke, %{}) |> Ash.update(opts) do
      ReviewRelay.Audit.log(tenant_id, "api_token.revoked", entity_type: "api_token", entity_id: id, actor: actor)
      :ok
    else
      {:ok, nil} -> {:error, UserError.new("API-Token wurde nicht gefunden.", "API token was not found.")}
      error -> error
    end
  end

  def live?(%ApiToken{} = token) do
    token.enabled and is_nil(token.revoked_at) and
      (is_nil(token.expires_at) or DateTime.compare(token.expires_at, DateTime.utc_now()) == :gt)
  end

  def decode_scopes(json) do
    case Jason.decode(json || "[]") do
      {:ok, list} when is_list(list) -> Enum.map(list, &to_string/1)
      _ -> []
    end
  end

  defp header(headers, name) do
    Enum.find_value(headers, "", fn {k, v} -> if String.downcase(to_string(k)) == name, do: to_string(v) end)
  end
end
