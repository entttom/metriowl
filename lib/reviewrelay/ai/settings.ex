defmodule ReviewRelay.AI.Settings do
  @moduledoc """
  Saving the AI settings (port of `src/app/api/openai/save/route.ts`), used by the AI settings page and the
  onboarding wizard.

    * `accessMode = "own"` (default): provider (`ReviewRelay.AI.Providers`), encrypted API key (required for the
      first own save and whenever provider or URL change, at least 20 characters), model and optional fast model
      (≤120 characters), global system prompt (blank → default) and the monthly cost limit with warning threshold.
    * `accessMode = "server"`: the server administrator's access (`ReviewRelay.AI.ServerAccess`); only the system
      prompt is saved, a stored own key is kept for switching back, the limit is the server's.
  """

  alias ReviewRelay.AI.{Budget, Feedback, OpenAI, OpenaiSetting, Providers, ServerAccess}
  alias ReviewRelay.{Crypto, Tenancy, UserError}

  @doc """
  Saves the form params `accessMode`, `provider`, `baseUrl`, `apiStyle`, `apiKey`, `model`, `fastModel`,
  `systemPrompt`, `monthlyBudgetUsd`, `budgetWarningPercent` as the given admin. Returns `{:ok, %Feedback{}}` or
  `{:error, %UserError{} | %Feedback{}}`.
  """
  def save_openai(%ReviewRelay.Actor{} = actor, params) do
    cond do
      ReviewRelay.DemoMode.enabled?() -> ReviewRelay.DemoMode.guard(:ai_provider)
      param(params, "accessMode", "own") == "server" -> save_server_mode(actor, params)
      true -> save_own(actor, params)
    end
  end

  defp save_server_mode(actor, params) do
    system_prompt = params |> param("systemPrompt") |> String.trim() |> default_prompt()
    opts = Tenancy.opts(actor)

    with :ok <- server_available(actor.tenant_id),
         {:ok, existing} <- existing(opts),
         {:ok, _} <- write_server_mode(existing, system_prompt, opts) do
      ReviewRelay.Audit.log(actor.tenant_id, "openai.settings_updated",
        entity_type: "openai_settings",
        entity_id: "1",
        actor: actor,
        detail: Jason.encode!(Jason.OrderedObject.new(accessMode: "server"))
      )

      {:ok,
       Feedback.new(
         "KI-Einstellungen wurden gespeichert. Der Mandant nutzt den KI-Zugang des Servers.",
         "AI settings were saved. The tenant uses the server's AI access."
       )}
    else
      error -> map_error(error)
    end
  end

  defp server_available(tenant_id) do
    if ServerAccess.available?(tenant_id), do: :ok, else: {:error, ServerAccess.not_available()}
  end

  defp write_server_mode(nil, system_prompt, opts) do
    OpenaiSetting
    |> Ash.Changeset.for_create(
      :create,
      %{
        id: 1,
        api_key_encrypted: "",
        model: ReviewRelay.AI.Models.default_model(),
        system_prompt: system_prompt,
        access_mode: "server"
      },
      opts
    )
    |> Ash.create(opts)
  end

  defp write_server_mode(%OpenaiSetting{} = existing, system_prompt, opts) do
    existing
    |> Ash.Changeset.for_update(:update, %{access_mode: "server", system_prompt: system_prompt}, opts)
    |> Ash.update(opts)
  end

  defp save_own(actor, params) do
    api_key = params |> param("apiKey") |> String.trim()
    fast_model = params |> param("fastModel") |> String.trim()
    model = params |> param("model") |> String.trim()
    system_prompt = params |> param("systemPrompt") |> String.trim() |> default_prompt()
    budget_raw = params |> param("monthlyBudgetUsd") |> String.trim()
    warning_raw = params |> param("budgetWarningPercent", "80") |> String.trim()
    monthly_budget = if budget_raw == "", do: nil, else: parse_number(budget_raw)
    warning = if warning_raw == "", do: 80, else: parse_number(warning_raw)
    opts = Tenancy.opts(actor)

    with :ok <- validate(model, budget_raw, monthly_budget, warning),
         :ok <- validate_fast_model(fast_model),
         {:ok, provider} <-
           Providers.normalize(param(params, "provider", "openai"), param(params, "baseUrl"), param(params, "apiStyle")),
         {:ok, existing} <- existing(opts),
         :ok <- validate_key(existing, provider, api_key),
         fields =
           Map.merge(provider, %{model: model, fast_model: nil_if_blank(fast_model), system_prompt: system_prompt}),
         {:ok, _} <- write(actor, existing, api_key, fields, opts),
         :ok <- Budget.set_monthly_budget(monthly_budget, warning, opts) do
      ReviewRelay.Audit.log(actor.tenant_id, "openai.settings_updated",
        entity_type: "openai_settings",
        entity_id: "1",
        actor: actor,
        detail: Jason.encode!(audit_detail(provider, model, monthly_budget, warning))
      )

      {:ok, success(monthly_budget)}
    else
      error -> map_error(error)
    end
  end

  # The TS fields first (unchanged for OpenAI), the provider only when it is not OpenAI.
  defp audit_detail(%{provider: "openai"}, model, monthly_budget, warning),
    do: Jason.OrderedObject.new(model: model, monthlyBudgetUsd: monthly_budget, warningPercent: warning)

  defp audit_detail(provider, model, monthly_budget, warning),
    do:
      Jason.OrderedObject.new(
        model: model,
        monthlyBudgetUsd: monthly_budget,
        warningPercent: warning,
        provider: provider.provider,
        baseUrl: provider.base_url
      )

  defp map_error(error) do
    case error do
      {:error, %Ash.Error.Forbidden{}} ->
        {:error, forbidden()}

      {:error, %UserError{}} = error ->
        error

      {:error, %Feedback{}} = error ->
        error

      {:error, _} ->
        {:error, UserError.new("Die Datenbankoperation ist fehlgeschlagen.", "The database operation failed.")}
    end
  end

  defp validate(model, budget_raw, monthly_budget, warning) do
    cond do
      model == "" ->
        {:error, UserError.new("Bitte ein OpenAI-Modell angeben.", "Please specify an OpenAI model.")}

      String.length(model) > 120 ->
        {:error,
         Feedback.with_detail(
           "Der Modellname ist ungültig.",
           "The model name is invalid.",
           "Bitte einen gültigen OpenAI-Modellnamen eintragen.",
           "Please enter a valid OpenAI model name."
         )}

      budget_raw != "" and (is_nil(monthly_budget) or monthly_budget < 0.01 or monthly_budget > 1_000_000) ->
        {:error,
         Feedback.with_detail(
           "Das monatliche Kostenlimit ist ungültig.",
           "The monthly cost limit is invalid.",
           "Erlaubt sind $0,01 bis $1.000.000 oder ein leeres Feld zum Deaktivieren.",
           "Allowed are $0.01 to $1,000,000, or leave the field empty to disable it."
         )}

      is_nil(warning) or warning < 1 or warning > 100 ->
        {:error,
         UserError.new(
           "Die Warnschwelle muss zwischen 1 und 100 Prozent liegen.",
           "The warning threshold must be between 1 and 100 percent."
         )}

      true ->
        :ok
    end
  end

  defp validate_fast_model(fast_model) do
    if String.length(fast_model) > 120,
      do: {:error, UserError.new("Der Modellname ist ungültig.", "The model name is invalid.")},
      else: :ok
  end

  defp existing(opts) do
    case Ash.get(OpenaiSetting, 1, Keyword.put(opts, :not_found_error?, false)) do
      {:ok, existing} -> {:ok, existing}
      {:error, error} -> {:error, error}
    end
  end

  defp validate_key(existing, _provider, "") when is_nil(existing) or existing.api_key_encrypted == "",
    do:
      {:error,
       UserError.new(
         "Für die erste Einrichtung ist ein OpenAI-API-Key erforderlich.",
         "An OpenAI API key is required for the initial setup."
       )}

  # A stored key may only be used with the provider and URL it was entered for (a changed URL would send it there).
  defp validate_key(%OpenaiSetting{} = existing, provider, "") do
    if existing.provider == provider.provider and stored_url(existing) == provider.base_url,
      do: :ok,
      else:
        {:error,
         UserError.new(
           "Beim Wechsel von Anbieter oder URL muss der API-Key neu eingegeben werden.",
           "When changing the provider or URL, the API key has to be entered again."
         )}
  end

  defp validate_key(_existing, _provider, key) when byte_size(key) < 20,
    do:
      {:error,
       Feedback.with_detail(
         "Der eingegebene OpenAI-API-Key ist ungewöhnlich kurz.",
         "The OpenAI API key entered is unusually short.",
         "Bitte den vollständigen API-Key einfügen.",
         "Please paste the complete API key."
       )}

  defp validate_key(_existing, _provider, _key), do: :ok

  defp stored_url(%OpenaiSetting{base_url: url, provider: provider}),
    do: nil_if_blank(url) || Providers.preset(provider).base_url

  defp write(actor, nil, api_key, fields, opts) do
    OpenaiSetting
    |> Ash.Changeset.for_create(
      :create,
      Map.merge(fields, %{
        id: 1,
        access_mode: "own",
        api_key_encrypted: Crypto.encrypt_secret(actor.tenant_id, api_key)
      }),
      opts
    )
    |> Ash.create(opts)
  end

  defp write(actor, %OpenaiSetting{} = existing, api_key, fields, opts) do
    attrs = Map.put(fields, :access_mode, "own")

    attrs =
      if api_key == "",
        do: attrs,
        else: Map.put(attrs, :api_key_encrypted, Crypto.encrypt_secret(actor.tenant_id, api_key))

    existing |> Ash.Changeset.for_update(:update, attrs, opts) |> Ash.update(opts)
  end

  defp success(nil),
    do:
      Feedback.new(
        "OpenAI-Einstellungen wurden gespeichert. Das Kostenlimit ist deaktiviert.",
        "OpenAI settings were saved. The cost limit is disabled."
      )

  defp success(limit) do
    fixed = Budget.fixed(limit, 2)

    Feedback.new(
      "OpenAI-Einstellungen wurden gespeichert. Monatliches Kostenlimit: $#{fixed}.",
      "OpenAI settings were saved. Monthly cost limit: $#{fixed}."
    )
  end

  defp nil_if_blank(nil), do: nil

  defp nil_if_blank(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp default_prompt(""), do: OpenAI.default_system_prompt()
  defp default_prompt(prompt), do: prompt

  defp forbidden,
    do: UserError.new("Für diese Aktion fehlen die Berechtigungen.", "You do not have permission for this action.")

  @doc false
  # Like JavaScript `Number(raw)`: integral values stay integers (JSON `80`, not `80.0`).
  def parse_number(raw) do
    case Float.parse(raw) do
      {value, ""} -> if value == Float.round(value) and abs(value) < 1.0e15, do: trunc(value), else: value
      _ -> nil
    end
  end

  defp param(params, key, default \\ ""), do: to_string(Map.get(params, key) || default)
end
