defmodule ReviewRelay.AI.BrandRules do
  @moduledoc """
  Brand voice and terminology rules per app (port of `src/lib/brand-rules.ts`). Five kinds: `preferred_term`,
  `forbidden_term`, `required_phrase`, `tone_rule`, `fact_rule`. Enabled rules become prompt context for drafts and
  checks for the Reviews quality gate (`violations/3`).
  """

  require Ash.Query

  alias ReviewRelay.AI.{BrandRule, Feedback}
  alias ReviewRelay.{Tenancy, UserError}

  @kinds ~w(preferred_term forbidden_term required_phrase tone_rule fact_rule)

  def kinds, do: @kinds

  @doc "Rules of an app ordered by kind and creation (`opts`: Ash options, default system)."
  def list(tenant_id, app_id, opts \\ nil) do
    BrandRule
    |> Ash.Query.filter(app_id == ^app_id)
    |> Ash.Query.sort(kind: :asc, created_at: :asc)
    |> Ash.read!(opts || Tenancy.system_opts(tenant_id))
  end

  @doc "All rules the actor can see (settings page), ordered by kind and creation."
  def list_all(%ReviewRelay.Actor{} = actor) do
    BrandRule |> Ash.Query.sort(kind: :asc, created_at: :asc) |> Ash.read!(Tenancy.opts(actor))
  end

  defp enabled_rules(tenant_id, app_id) do
    BrandRule
    |> Ash.Query.filter(app_id == ^app_id and enabled == true)
    |> Ash.Query.sort(kind: :asc, created_at: :asc)
    |> Ash.read!(Tenancy.system_opts(tenant_id))
  end

  @doc """
  Saves a rule (`brand_save` of `/api/operations`): form params `id` (optional), `appId`, `kind`, `sourceText`,
  `replacementText`, `instruction`, `enabled`. Returns `{:ok, rule, %Feedback{}}` or `{:error, %UserError{}}`.
  """
  def save(%ReviewRelay.Actor{} = actor, params) do
    opts = Tenancy.opts(actor)
    kind = param(params, "kind", "tone_rule")
    app_id = param(params, "appId")
    source = blank(param(params, "sourceText"))
    replacement = blank(param(params, "replacementText"))
    instruction = blank(param(params, "instruction"))
    enabled = Map.get(params, "enabled") in ["1", "on", "true"]

    attrs = %{
      kind: kind,
      source_text: source,
      replacement_text: replacement,
      instruction: instruction,
      enabled: enabled
    }

    with :ok <- validate(kind, source, replacement, instruction),
         :ok <- app_exists(app_id, opts),
         {:ok, rule} <- upsert(blank(param(params, "id")), app_id, attrs, opts) do
      ReviewRelay.Audit.log(actor.tenant_id, "operations.brand_rule_saved",
        entity_type: "brand_rule",
        entity_id: rule.id,
        actor: actor
      )

      {:ok, rule, Feedback.new("Brand Rule gespeichert.", "Brand rule saved.")}
    end
  end

  defp validate(kind, source, replacement, instruction) do
    cond do
      kind not in @kinds ->
        {:error, UserError.new("Der Regeltyp ist ungültig.", "The rule type is invalid.")}

      kind == "preferred_term" and (is_nil(source) or is_nil(replacement)) ->
        {:error,
         UserError.new(
           "Ein bevorzugter Begriff braucht Ausgangstext und bevorzugten Ersatz.",
           "A preferred term needs a source text and a preferred replacement."
         )}

      kind != "preferred_term" and is_nil(source) and is_nil(instruction) ->
        {:error,
         UserError.new(
           "Bitte einen Ausgangstext oder eine Anweisung angeben.",
           "Please enter a source text or an instruction."
         )}

      true ->
        :ok
    end
  end

  defp app_exists(app_id, opts) when app_id != "" do
    case Ash.get(ReviewRelay.Reviews.App, app_id, Keyword.put(opts, :not_found_error?, false)) do
      {:ok, %{}} -> :ok
      _ -> {:error, UserError.new("Die App wurde nicht gefunden.", "The app was not found.")}
    end
  end

  defp app_exists(_app_id, _opts),
    do: {:error, UserError.new("Die App wurde nicht gefunden.", "The app was not found.")}

  defp upsert(id, app_id, attrs, opts) do
    existing =
      if id do
        BrandRule
        |> Ash.Query.filter(id == ^id and app_id == ^app_id)
        |> Ash.read_one!(opts)
      end

    result =
      case existing do
        %BrandRule{} = rule ->
          rule |> Ash.Changeset.for_update(:update, attrs, opts) |> Ash.update(opts)

        nil ->
          attrs = attrs |> Map.put(:app_id, app_id) |> then(&if(id, do: Map.put(&1, :id, id), else: &1))
          BrandRule |> Ash.Changeset.for_create(:create, attrs, opts) |> Ash.create(opts)
      end

    case result do
      {:ok, rule} ->
        {:ok, rule}

      {:error, %Ash.Error.Forbidden{}} ->
        {:error, forbidden()}

      {:error, _} ->
        {:error, UserError.new("Die Datenbankoperation ist fehlgeschlagen.", "The database operation failed.")}
    end
  end

  @doc "Deletes a rule (`brand_delete`). Returns `{:ok, %Feedback{}}` or `{:error, %UserError{}}`."
  def delete(%ReviewRelay.Actor{} = actor, id) do
    opts = Tenancy.opts(actor)

    with {:ok, %BrandRule{} = rule} <-
           Ash.get(BrandRule, to_string(id || ""), Keyword.put(opts, :not_found_error?, false)),
         :ok <- Ash.destroy(rule, opts) do
      ReviewRelay.Audit.log(actor.tenant_id, "operations.brand_rule_deleted",
        entity_type: "brand_rule",
        entity_id: rule.id,
        actor: actor
      )

      {:ok, Feedback.new("Brand Rule gelöscht.", "Brand rule deleted.")}
    else
      {:ok, nil} ->
        {:ok, Feedback.new("Brand Rule gelöscht.", "Brand rule deleted.")}

      {:error, %Ash.Error.Forbidden{}} ->
        {:error, forbidden()}

      {:error, _} ->
        {:error, UserError.new("Die Datenbankoperation ist fehlgeschlagen.", "The database operation failed.")}
    end
  end

  @doc "Prompt block with the enabled rules of an app (empty string when there are none)."
  def context(tenant_id, app_id) do
    case enabled_rules(tenant_id, app_id) do
      [] -> ""
      rules -> "Brand voice and terminology rules:\n" <> Enum.map_join(rules, "\n", &rule_line/1)
    end
  end

  defp rule_line(%{kind: "preferred_term"} = r),
    do: "Terminology: use “#{r.replacement_text}” instead of “#{r.source_text}”."

  defp rule_line(%{kind: "forbidden_term"} = r),
    do: "Never use this term/phrase publicly: “#{r.source_text || r.instruction}”."

  defp rule_line(%{kind: "required_phrase"} = r),
    do: "Required public phrase when applicable: “#{r.source_text || r.instruction}”."

  defp rule_line(%{kind: "tone_rule"} = r), do: "Brand voice rule: #{r.instruction || r.source_text}"
  defp rule_line(r), do: "Verified app fact/rule: #{r.instruction || r.source_text}"

  @doc """
  Brand rule violations of a draft text for the Reviews quality gate: `[%{type, message, message_en, blocking}]`.
  Forbidden terms block; a missing preferred term or required phrase is a warning. Case-insensitive.
  """
  def violations(tenant_id, app_id, text) do
    lower = String.downcase(text || "")

    tenant_id
    |> enabled_rules(app_id)
    |> Enum.flat_map(&violation(&1, lower))
  end

  defp violation(%{kind: "forbidden_term", source_text: source}, lower) when is_binary(source) and source != "" do
    if String.contains?(lower, String.downcase(source)) do
      [
        %{
          type: "brand_forbidden_term",
          message: "Verbotener Begriff verwendet: #{source}",
          message_en: "Forbidden term used: #{source}",
          blocking: true
        }
      ]
    else
      []
    end
  end

  defp violation(%{kind: "preferred_term", source_text: source, replacement_text: replacement}, lower)
       when is_binary(source) and source != "" and is_binary(replacement) and replacement != "" do
    if String.contains?(lower, String.downcase(source)) and not String.contains?(lower, String.downcase(replacement)) do
      [
        %{
          type: "brand_preferred_term",
          message: "Bevorzugte Terminologie: „#{replacement}“ statt „#{source}“.",
          message_en: "Preferred terminology: “#{replacement}” instead of “#{source}”.",
          blocking: false
        }
      ]
    else
      []
    end
  end

  defp violation(%{kind: "required_phrase", source_text: source}, lower) when is_binary(source) and source != "" do
    if String.contains?(lower, String.downcase(source)) do
      []
    else
      [
        %{
          type: "brand_required_phrase",
          message: "Erforderliche Formulierung fehlt: #{source}",
          message_en: "Required phrase missing: #{source}",
          blocking: false
        }
      ]
    end
  end

  defp violation(_rule, _lower), do: []

  defp forbidden,
    do: UserError.new("Für diese Aktion fehlen die Berechtigungen.", "You do not have permission for this action.")

  defp blank(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp param(params, key, default \\ ""), do: to_string(Map.get(params, key) || default)
end
