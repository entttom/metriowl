defmodule ReviewRelay.AI.Settings do
  @moduledoc """
  Saving the OpenAI settings (port of `src/app/api/openai/save/route.ts`), used by the AI settings page and the
  onboarding wizard: encrypted API key (required for the first save, at least 20 characters), model (≤120
  characters), global system prompt (blank → default) and the monthly cost limit with warning threshold.
  """

  alias ReviewRelay.AI.{Budget, Feedback, OpenAI, OpenaiSetting}
  alias ReviewRelay.{Tenancy, UserError}

  @doc """
  Saves the form params `apiKey`, `model`, `systemPrompt`, `monthlyBudgetUsd`, `budgetWarningPercent` as the
  given admin. Returns `{:ok, %Feedback{}}` or `{:error, %UserError{} | %Feedback{}}`.
  """
  def save_openai(%ReviewRelay.Actor{} = actor, params) do
    api_key = params |> param("apiKey") |> String.trim()
    model = params |> param("model") |> String.trim()
    system_prompt = params |> param("systemPrompt") |> String.trim() |> default_prompt()
    budget_raw = params |> param("monthlyBudgetUsd") |> String.trim()
    warning_raw = params |> param("budgetWarningPercent", "80") |> String.trim()
    monthly_budget = if budget_raw == "", do: nil, else: parse_number(budget_raw)
    warning = if warning_raw == "", do: 80, else: parse_number(warning_raw)
    opts = Tenancy.opts(actor)

    with :ok <- validate(model, budget_raw, monthly_budget, warning),
         {:ok, existing} <- existing(opts),
         :ok <- validate_key(existing, api_key),
         {:ok, _} <- write(actor, existing, api_key, model, system_prompt, opts),
         :ok <- Budget.set_monthly_budget(monthly_budget, warning, opts) do
      ReviewRelay.Audit.log(actor.tenant_id, "openai.settings_updated",
        entity_type: "openai_settings",
        entity_id: "1",
        actor: actor,
        detail:
          Jason.encode!(
            Jason.OrderedObject.new(model: model, monthlyBudgetUsd: monthly_budget, warningPercent: warning)
          )
      )

      {:ok, success(monthly_budget)}
    else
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

  defp existing(opts) do
    case Ash.get(OpenaiSetting, 1, Keyword.put(opts, :not_found_error?, false)) do
      {:ok, existing} -> {:ok, existing}
      {:error, error} -> {:error, error}
    end
  end

  defp validate_key(nil, ""),
    do:
      {:error,
       UserError.new(
         "Für die erste Einrichtung ist ein OpenAI-API-Key erforderlich.",
         "An OpenAI API key is required for the initial setup."
       )}

  defp validate_key(_existing, key) when key != "" and byte_size(key) < 20,
    do:
      {:error,
       Feedback.with_detail(
         "Der eingegebene OpenAI-API-Key ist ungewöhnlich kurz.",
         "The OpenAI API key entered is unusually short.",
         "Bitte den vollständigen API-Key einfügen.",
         "Please paste the complete API key."
       )}

  defp validate_key(_existing, _key), do: :ok

  defp write(actor, nil, api_key, model, system_prompt, opts) do
    OpenaiSetting
    |> Ash.Changeset.for_create(
      :create,
      %{
        id: 1,
        api_key_encrypted: encrypt(actor.tenant_id, api_key),
        model: model,
        system_prompt: system_prompt
      },
      opts
    )
    |> Ash.create(opts)
  end

  defp write(actor, %OpenaiSetting{} = existing, api_key, model, system_prompt, opts) do
    attrs = %{model: model, system_prompt: system_prompt}
    attrs = if api_key == "", do: attrs, else: Map.put(attrs, :api_key_encrypted, encrypt(actor.tenant_id, api_key))
    existing |> Ash.Changeset.for_update(:update, attrs, opts) |> Ash.update(opts)
  end

  defp encrypt(tenant_id, value) do
    case ReviewRelay.Crypto.encrypt_secret(tenant_id, value) do
      {:ok, encrypted} -> encrypted
      encrypted when is_binary(encrypted) -> encrypted
    end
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
