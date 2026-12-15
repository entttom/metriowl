defmodule MetriOwl.AI.Privacy do
  @moduledoc """
  AI privacy filter (port of `src/lib/ai-privacy.ts`): masks personal data in user-provided text before it is sent
  to OpenAI. Settings live in the singleton `ai_privacy_settings` row (defaults: everything on).

  Rules (each toggleable): email → `[EMAIL]`, phone → `[PHONE]`, order/ticket ids → `[ORDER_ID]`, account/customer
  ids → `[ACCOUNT_ID]`, up to 30 custom regular expressions (one per line, case-insensitive) → `[REDACTED]`;
  invalid custom patterns are ignored and never break an AI workflow.
  """

  alias MetriOwl.AI.AIPrivacySetting
  alias MetriOwl.Tenancy

  # Match a whole address, including internationalized letters and combining marks, rather than relying on
  # the regex engine's definition of a word boundary. This is a redaction heuristic, not email validation.
  @email_local ~S([\p{L}\p{M}\p{N}._%+-])
  @email_label ~S([\p{L}\p{M}\p{N}-])
  @email "(?<!#{@email_local})#{@email_local}++@(?:#{@email_label}++\\.)+\\p{L}#{@email_label}+(?!#{@email_label})"
  @phone "(?<!\\w)(?:\\+?\\d[\\d\\s().\\/-]{6,}\\d)(?!\\w)"
  @order "\\b(?:order|bestellung|purchase|invoice|rechnung|ticket)[\\s:#-]*[A-Z0-9][A-Z0-9-]{4,}\\b"
  @account "\\b(?:account|konto|customer|kunde|user|benutzer)[\\s:#-]*(?:id[\\s:#-]*)?[A-Z0-9][A-Z0-9-]{4,}\\b"
  @caseless [:unicode, :caseless]
  @max_custom 30

  @doc "The privacy settings row, or `nil` (filter off) when it does not exist."
  def settings(tenant_id) do
    case Ash.get(AIPrivacySetting, 1, Tenancy.system_opts(tenant_id, not_found_error?: false)) do
      {:ok, %AIPrivacySetting{} = settings} -> settings
      _ -> nil
    end
  end

  @doc "Redacts `text` with the tenant's settings. Returns `%{text, redactions: [%{type, count}]}`."
  def redact(tenant_id, text) when is_binary(tenant_id), do: redact_with(settings(tenant_id), text)

  @doc "Redacted text only (`nil`/empty stay as they are)."
  def redact_text(_tenant_id, value) when value in [nil, ""], do: value
  def redact_text(tenant_id, value), do: redact(tenant_id, value).text

  @doc "Redacts a list of optional parts with one settings lookup (`redactAiParts`)."
  def redact_parts(tenant_id, parts) do
    settings = settings(tenant_id)
    Enum.map(parts, fn part -> if part in [nil, ""], do: part, else: redact_with(settings, part).text end)
  end

  @doc "Applies explicit settings (a map/struct with the `ai_privacy_settings` columns) to `text`."
  def redact_with(settings, text) do
    if is_nil(settings) or not truthy(settings.enabled) or text in [nil, ""] do
      %{text: text, redactions: []}
    else
      {text, redactions} =
        [
          {settings.redact_email, "email", @email, @caseless, "[EMAIL]"},
          {settings.redact_phone, "phone", @phone, [:unicode], "[PHONE]"},
          {settings.redact_order_ids, "order_id", @order, @caseless, "[ORDER_ID]"},
          {settings.redact_account_ids, "account_id", @account, @caseless, "[ACCOUNT_ID]"}
        ]
        |> Enum.filter(fn {enabled, _, _, _, _} -> truthy(enabled) end)
        |> Enum.map(fn {_, type, source, options, replacement} ->
          {type, Regex.compile!(source, options), replacement}
        end)
        |> Kernel.++(custom_rules(settings.custom_patterns))
        |> Enum.reduce({text, []}, fn {type, regex, replacement}, {acc, redactions} ->
          apply_rule(acc, redactions, type, regex, replacement)
        end)

      %{text: text, redactions: Enum.reverse(redactions)}
    end
  end

  defp apply_rule(text, redactions, type, regex, replacement) do
    count = regex |> Regex.scan(text) |> length()

    if count > 0 do
      {Regex.replace(regex, text, replacement), [%{type: type, count: count} | redactions]}
    else
      {text, redactions}
    end
  rescue
    # A pathological custom pattern (e.g. PCRE match limit) is ignored like an invalid one.
    _ -> {text, redactions}
  end

  defp custom_rules(patterns) do
    (patterns || "")
    |> String.split(~r/\r?\n/)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.take(@max_custom)
    |> Enum.flat_map(fn line ->
      case Regex.compile(line, @caseless) do
        {:ok, regex} -> [{"custom", regex, "[REDACTED]"}]
        _ -> []
      end
    end)
  end

  defp truthy(value), do: value in [true, 1]

  @doc """
  Saves the filter (`privacy_save` of `/api/platform`). `params` are the form fields `enabled`, `redactEmail`,
  `redactPhone`, `redactOrderIds`, `redactAccountIds` (checked = "1"/"on") and `customPatterns`.
  Returns `:ok` or `{:error, reason}`.
  """
  def save(%MetriOwl.Actor{} = actor, params) do
    opts = Tenancy.opts(actor)
    custom = params |> Map.get("customPatterns", "") |> to_string() |> String.trim()

    attrs = %{
      enabled: yes?(params, "enabled"),
      redact_email: yes?(params, "redactEmail"),
      redact_phone: yes?(params, "redactPhone"),
      redact_order_ids: yes?(params, "redactOrderIds"),
      redact_account_ids: yes?(params, "redactAccountIds"),
      custom_patterns: if(custom == "", do: nil, else: custom)
    }

    result =
      case Ash.get(AIPrivacySetting, 1, Keyword.put(opts, :not_found_error?, false)) do
        {:ok, %AIPrivacySetting{} = row} ->
          row |> Ash.Changeset.for_update(:update, attrs, opts) |> Ash.update(opts)

        {:ok, nil} ->
          AIPrivacySetting |> Ash.Changeset.for_create(:create, Map.put(attrs, :id, 1), opts) |> Ash.create(opts)

        error ->
          error
      end

    with {:ok, _} <- result do
      MetriOwl.Audit.log(actor.tenant_id, "ai.privacy_settings_updated",
        entity_type: "ai_privacy",
        entity_id: "1",
        actor: actor
      )

      :ok
    end
  end

  defp yes?(params, key), do: Map.get(params, key) in ["1", "on", "true"]
end
