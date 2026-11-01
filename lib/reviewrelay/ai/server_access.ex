defmodule ReviewRelay.AI.ServerAccess do
  @moduledoc """
  The AI access the server administrator provides to all tenants (owner: AI; tables `ai_server_settings` and
  `tenant_ai_policies` in the control schema).

    * A tenant without its own provider (no `openai_settings` row, or `access_mode = "server"`) uses this access when
      it is configured and the tenant is allowed (`tenant_ai_policies.server_access_allowed`, default true). There is
      no automatic switch from a failing own key to the server key.
    * Tenants on the server access always run the server models (app overrides do not apply) and the server's monthly
      limit: the default limit, a custom limit per tenant or none (`limit_mode`). The tenant cannot change it.
    * Prices for the server models: the price entered by the server admin, otherwise the built-in price of the
      suggested model (`ReviewRelay.AI.Models`). With an active limit an unknown price blocks the call.
    * The server key is never sent to a URL entered by a tenant.
  """

  alias ReviewRelay.{Actor, Crypto, UserError}
  alias ReviewRelay.AI.{Budget, Models, Providers, Transport}
  alias ReviewRelay.Control.{AIServerSetting, TenantAIPolicy}

  @limit_modes ~w(default custom unlimited)

  def limit_modes, do: @limit_modes

  @doc "The settings row or `nil`."
  def settings do
    case Ash.get(AIServerSetting, 1, actor: Actor.system(), not_found_error?: false) do
      {:ok, %AIServerSetting{} = settings} -> settings
      _ -> nil
    end
  end

  @doc "True when the server admin stored a key."
  def configured?, do: configured?(settings())

  defp configured?(%AIServerSetting{api_key_encrypted: key}) when is_binary(key) and key != "", do: true
  defp configured?(_), do: false

  @doc "The decision of the server admin for a tenant: `%{server_access_allowed, limit_mode, monthly_limit_usd}`."
  def policy(tenant_id) do
    case Ash.get(TenantAIPolicy, tenant_id, actor: Actor.system(), not_found_error?: false) do
      {:ok, %TenantAIPolicy{} = row} ->
        %{
          server_access_allowed: row.server_access_allowed,
          limit_mode: if(row.limit_mode in @limit_modes, do: row.limit_mode, else: "default"),
          monthly_limit_usd: row.monthly_limit_usd
        }

      _ ->
        %{server_access_allowed: true, limit_mode: "default", monthly_limit_usd: nil}
    end
  end

  @doc "Whether the tenant may use the server access right now (configured and allowed)."
  def available?(tenant_id), do: configured?() and policy(tenant_id).server_access_allowed

  @doc "Monthly limit for a tenant on the server access: `%{limit: float | nil, warning_percent}`."
  def limit_for(tenant_id), do: limit_for(settings(), policy(tenant_id))

  defp limit_for(settings, policy) do
    warning = (settings && settings.warning_percent) || 80

    limit =
      case policy.limit_mode do
        "unlimited" -> nil
        "custom" -> positive(policy.monthly_limit_usd)
        _ -> settings && positive(settings.default_monthly_limit_usd)
      end

    %{limit: limit, warning_percent: warning |> max(1) |> min(100)}
  end

  defp positive(value) when is_number(value) and value > 0, do: value * 1.0
  defp positive(_), do: nil

  @doc "Price per 1M tokens of a server model, `nil` when unknown or zero."
  def price(model), do: price(settings(), model)

  def price(nil, _model), do: nil

  def price(%AIServerSetting{} = settings, model) do
    entered =
      cond do
        model == settings.model -> {settings.model_input_price, settings.model_output_price}
        model == settings.fast_model -> {settings.fast_model_input_price, settings.fast_model_output_price}
        true -> {nil, nil}
      end

    case entered do
      {input, output} when is_number(input) and is_number(output) and (input > 0 or output > 0) ->
        %{input: input * 1.0, output: output * 1.0}

      _ ->
        builtin_price(model)
    end
  end

  defp builtin_price(model) do
    case Enum.find(Models.suggestions(), &(&1.id == model)) do
      %{input_per_million_usd: input, output_per_million_usd: output} -> %{input: input * 1.0, output: output * 1.0}
      nil -> nil
    end
  end

  @doc """
  Connection data of the server access: `{:ok, %{provider, base_url, api_style, api_key, model, fast_model}}` or
  `{:error, %UserError{}}`.
  """
  def connection, do: connection(settings())

  def connection(%AIServerSetting{api_key_encrypted: encrypted} = settings)
      when is_binary(encrypted) and encrypted != "" do
    case Crypto.decrypt_control_secret(encrypted) do
      {:ok, key} when is_binary(key) and key != "" ->
        {:ok,
         %{
           provider: settings.provider,
           base_url: settings.base_url,
           api_style: settings.api_style,
           api_key: key,
           model: settings.model,
           fast_model: blank_to_nil(settings.fast_model)
         }}

      _ ->
        {:error,
         UserError.new(
           "Der KI-Schlüssel des Servers kann nicht entschlüsselt werden. Der Server-Administrator muss ihn neu hinterlegen.",
           "The server's AI key cannot be decrypted. The server administrator has to save it again."
         )}
    end
  end

  def connection(_), do: {:error, not_available()}

  @doc false
  def not_available,
    do:
      UserError.new(
        "Der KI-Zugang des Servers ist nicht verfügbar. Bitte einen eigenen Anbieter einrichten oder den Server-Administrator kontaktieren.",
        "The server's AI access is not available. Please set up your own provider or contact the server administrator."
      )

  # -- saving ----------------------------------------------------------------------------------------------------

  @doc """
  Saves the server access from the form params `provider`, `baseUrl`, `apiStyle`, `apiKey`, `model`, `fastModel`,
  the four price fields, `defaultMonthlyLimitUsd` and `warningPercent`. Changing provider or URL needs a new key, so
  a stored key can never be redirected. Returns `{:ok, {de, en}}` or `{:error, %UserError{}}`.
  """
  def save(%Actor{} = actor, params) do
    with :ok <- ReviewRelay.DemoMode.guard(:ai_provider), do: save_settings(actor, params)
  end

  defp save_settings(actor, params) do
    existing = settings()
    api_key = params |> param("apiKey") |> String.trim()
    model = params |> param("model") |> String.trim()
    fast_model = params |> param("fastModel") |> String.trim()

    with {:ok, provider} <-
           Providers.normalize(param(params, "provider", "openai"), param(params, "baseUrl"), param(params, "apiStyle")),
         :ok <- validate_model(model, fast_model),
         {:ok, prices} <- prices(params),
         {:ok, limit} <- optional_amount(param(params, "defaultMonthlyLimitUsd")),
         {:ok, warning} <- warning(param(params, "warningPercent", "80")),
         :ok <- validate_key(existing, provider, api_key) do
      attrs =
        Map.merge(provider, %{
          id: 1,
          model: model,
          fast_model: blank_to_nil(fast_model),
          model_input_price: prices.model_input,
          model_output_price: prices.model_output,
          fast_model_input_price: prices.fast_input,
          fast_model_output_price: prices.fast_output,
          default_monthly_limit_usd: limit,
          warning_percent: warning
        })

      attrs = if api_key == "", do: attrs, else: Map.put(attrs, :api_key_encrypted, encrypt(api_key))

      with {:ok, _} <- write(existing, attrs, actor) do
        ReviewRelay.ControlAudit.log("ai.server_settings_updated",
          server_admin_id: actor.server_admin_id,
          detail: %{
            provider: attrs.provider,
            baseUrl: attrs.base_url,
            model: model,
            fastModel: attrs.fast_model,
            defaultMonthlyLimitUsd: limit,
            keyChanged: api_key != ""
          }
        )

        {:ok, {"KI-Zugang des Servers gespeichert.", "Server AI access saved."}}
      end
    end
  end

  defp encrypt(value) do
    case Crypto.encrypt_control_secret(value) do
      {:ok, encrypted} -> encrypted
      encrypted when is_binary(encrypted) -> encrypted
    end
  end

  defp write(nil, attrs, actor) do
    AIServerSetting
    |> Ash.Changeset.for_create(:create, attrs, actor: actor)
    |> Ash.create(actor: actor)
    |> db_result()
  end

  defp write(%AIServerSetting{} = existing, attrs, actor) do
    existing
    |> Ash.Changeset.for_update(:update, Map.delete(attrs, :id), actor: actor)
    |> Ash.update(actor: actor)
    |> db_result()
  end

  defp db_result({:ok, _} = ok), do: ok
  defp db_result({:error, %Ash.Error.Forbidden{}}), do: {:error, forbidden()}

  defp db_result({:error, _}),
    do: {:error, UserError.new("Die Datenbankoperation ist fehlgeschlagen.", "The database operation failed.")}

  defp validate_model(model, fast_model) do
    cond do
      model == "" ->
        {:error, UserError.new("Bitte ein Modell angeben.", "Please specify a model.")}

      String.length(model) > 120 or String.length(fast_model) > 120 ->
        {:error, UserError.new("Der Modellname ist ungültig.", "The model name is invalid.")}

      true ->
        :ok
    end
  end

  defp validate_key(existing, provider, api_key) do
    stored = configured?(existing)
    moved = stored and (existing.provider != provider.provider or existing.base_url != provider.base_url)

    cond do
      api_key != "" and byte_size(api_key) < 20 ->
        {:error,
         UserError.new(
           "Der eingegebene API-Key ist ungewöhnlich kurz. Bitte den vollständigen API-Key einfügen.",
           "The API key entered is unusually short. Please paste the complete API key."
         )}

      api_key == "" and not stored ->
        {:error,
         UserError.new(
           "Für die erste Einrichtung ist ein API-Key erforderlich.",
           "An API key is required for the initial setup."
         )}

      api_key == "" and moved ->
        {:error,
         UserError.new(
           "Beim Wechsel von Anbieter oder URL muss der API-Key neu eingegeben werden.",
           "When changing the provider or URL, the API key has to be entered again."
         )}

      true ->
        :ok
    end
  end

  defp prices(params) do
    with {:ok, model_input} <- optional_price(param(params, "modelInputPrice")),
         {:ok, model_output} <- optional_price(param(params, "modelOutputPrice")),
         {:ok, fast_input} <- optional_price(param(params, "fastModelInputPrice")),
         {:ok, fast_output} <- optional_price(param(params, "fastModelOutputPrice")) do
      {:ok, %{model_input: model_input, model_output: model_output, fast_input: fast_input, fast_output: fast_output}}
    end
  end

  defp optional_price(raw) do
    case parse(raw) do
      :blank ->
        {:ok, nil}

      {:ok, value} when value >= 0 and value <= 100_000 ->
        {:ok, value}

      _ ->
        {:error,
         UserError.new("Preise müssen größer oder gleich 0 sein.", "Prices must be greater than or equal to 0.")}
    end
  end

  defp optional_amount(raw) do
    case parse(raw) do
      :blank -> {:ok, nil}
      {:ok, value} when value >= 0.01 and value <= 1_000_000 -> {:ok, value}
      _ -> {:error, invalid_limit()}
    end
  end

  defp invalid_limit,
    do:
      UserError.new(
        "Das monatliche Kostenlimit muss zwischen $0,01 und $1.000.000 liegen.",
        "The monthly cost limit must be between $0.01 and $1,000,000."
      )

  defp warning(raw) do
    case parse(raw) do
      :blank ->
        {:ok, 80}

      {:ok, value} when value >= 1 and value <= 100 ->
        {:ok, round(value)}

      _ ->
        {:error,
         UserError.new(
           "Die Warnschwelle muss zwischen 1 und 100 Prozent liegen.",
           "The warning threshold must be between 1 and 100 percent."
         )}
    end
  end

  defp parse(raw) do
    case raw |> to_string() |> String.trim() |> String.replace(",", ".") do
      "" ->
        :blank

      value ->
        case Float.parse(value) do
          {number, ""} -> {:ok, number}
          _ -> :error
        end
    end
  end

  @doc "Removes the server key: tenants without their own provider then have no AI access. Returns `{:ok, {de, en}}`."
  def remove_key(%Actor{} = actor) do
    case settings() do
      nil ->
        {:ok, {"Es war kein Server-Schlüssel hinterlegt.", "No server key was stored."}}

      existing ->
        with {:ok, _} <- write(existing, %{api_key_encrypted: nil}, actor) do
          ReviewRelay.ControlAudit.log("ai.server_key_removed", server_admin_id: actor.server_admin_id)

          {:ok,
           {"Der Server-Schlüssel wurde entfernt. Mandanten ohne eigenen Anbieter haben jetzt keinen KI-Zugang.",
            "The server key was removed. Tenants without their own provider now have no AI access."}}
        end
    end
  end

  @doc """
  Saves the decision for one tenant from `serverAccessAllowed` (checkbox), `limitMode` and `monthlyLimitUsd`.
  Returns `{:ok, {de, en}}` or `{:error, %UserError{}}`.
  """
  def save_tenant_policy(%Actor{} = actor, tenant_id, params) do
    allowed = params["serverAccessAllowed"] in ["1", "on", "true", true]
    mode = param(params, "limitMode", "default")

    with :ok <- valid_mode(mode),
         {:ok, limit} <- tenant_limit(mode, param(params, "monthlyLimitUsd")),
         {:ok, tenant} <- tenant(tenant_id),
         {:ok, _} <-
           TenantAIPolicy
           |> Ash.Changeset.for_create(
             :upsert,
             %{tenant_id: tenant.id, server_access_allowed: allowed, limit_mode: mode, monthly_limit_usd: limit},
             actor: actor
           )
           |> Ash.create(actor: actor)
           |> db_result() do
      ReviewRelay.ControlAudit.log("ai.tenant_policy_updated",
        server_admin_id: actor.server_admin_id,
        tenant_id: tenant.id,
        detail: %{serverAccessAllowed: allowed, limitMode: mode, monthlyLimitUsd: limit}
      )

      {:ok, {"KI-Einstellungen für #{tenant.name} gespeichert.", "AI settings for #{tenant.name} saved."}}
    end
  end

  defp valid_mode(mode) when mode in @limit_modes, do: :ok

  defp valid_mode(_),
    do: {:error, UserError.new("Ungültige Auswahl für das Kostenlimit.", "Invalid choice for the cost limit.")}

  defp tenant_limit("custom", raw) do
    case optional_amount(raw) do
      {:ok, nil} -> {:error, invalid_limit()}
      other -> other
    end
  end

  defp tenant_limit(_mode, _raw), do: {:ok, nil}

  defp tenant(tenant_id) do
    case Ash.get(ReviewRelay.Control.Tenant, to_string(tenant_id), actor: Actor.system(), not_found_error?: false) do
      {:ok, %ReviewRelay.Control.Tenant{} = tenant} ->
        {:ok, tenant}

      _ ->
        {:error, UserError.new("Der Mandant wurde nicht gefunden.", "The tenant was not found.")}
    end
  end

  @doc """
  Connection test with the stored server access (no tenant, no budget). Returns `{:ok, %{model, text}}` or
  `{:error, %UserError{}}`. Writes `ai.server_test_completed`.
  """
  def test_connection(%Actor{} = actor) do
    with {:ok, conn} <- connection(),
         {:ok, %{text: text}} <-
           Transport.complete(conn, %{
             model: conn.model,
             instructions: "Reply with a short greeting.",
             input: "Say hello in one short sentence.",
             max_output_tokens: 200
           }),
         :ok <-
           ReviewRelay.AI.OpenAI.non_empty(
             text,
             "Der Anbieter hat eine leere Antwort geliefert.",
             "The provider returned an empty response."
           ) do
      ReviewRelay.ControlAudit.log("ai.server_test_completed",
        server_admin_id: actor.server_admin_id,
        detail: %{model: conn.model}
      )

      {:ok, %{model: conn.model, text: text}}
    end
  end

  @doc """
  Tenant rows for the server page: `[%{tenant, policy, limit, mode, spent_usd}]` (`mode`: `:own | :server | :none`),
  ordered by name.
  """
  def overview do
    settings = settings()

    ReviewRelay.Control.Tenant
    |> Ash.Query.sort(name: :asc)
    |> Ash.read!(actor: Actor.system())
    |> Enum.map(fn tenant ->
      policy = policy(tenant.id)

      %{
        tenant: tenant,
        policy: policy,
        limit: limit_for(settings, policy).limit,
        mode: safe(fn -> ReviewRelay.AI.Access.mode(tenant.id) end, :none),
        spent_usd: safe(fn -> Budget.month_spent(tenant.id) end, 0.0)
      }
    end)
  end

  defp safe(fun, fallback) do
    fun.()
  rescue
    _ -> fallback
  end

  defp forbidden,
    do: UserError.new("Für diese Aktion fehlen die Berechtigungen.", "You do not have permission for this action.")

  defp blank_to_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp blank_to_nil(_), do: nil

  defp param(params, key, default \\ ""), do: to_string(Map.get(params, key) || default)
end
