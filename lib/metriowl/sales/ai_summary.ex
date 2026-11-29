defmodule MetriOwl.Sales.AISummary do
  @moduledoc """
  On-request, evidence-bound AI explanation of an insight or report. **Owner: intelligence agent (3). Consumer: UI
  agent ("Erklären"/"Explain" button), nothing calls it automatically.**

  ## How it works

  * The target is always **reloaded with the actor's rights** (`Insights.get/2`, `Reports.get/3`), so a non-financial
    actor can neither request nor receive an explanation of a financial insight or of the money part of a report. The
    payload contains only aggregated figures, caveat codes, the release version and the language-neutral evidence of
    the record: **no review texts, no customer identifiers**; the few free-text strings (app name, version) pass
    `AI.Privacy.redact_text/2`. Money of reports is never included (the stored text is shared); money of financial insights is only reachable for financial actors.
  * `MetriOwl.AI.OpenAI.respond/4` is called with the operation `"sales_insight"` after `OpenAI.configured?/1`
    (tests swap the client with `Application.put_env(:metriowl, :sales_ai, FakeModule)`). The prompt forbids
    invented numbers and causal claims and demands the wording "correlation, not a proven cause".
  * The answer is parsed leniently (JSON, code fences allowed) and **validated**: it must cite at least one evidence id
    and every cited id must exist in the supplied evidence; every number must occur in the supplied figures; causal
    phrases ("caused by", "verursacht", ...) are refused; the correlation wording must be present. A failed validation
    or an unparsable answer falls back to the deterministic, rule-based text (labelled as such) - the user never sees
    an unchecked claim and never raw upstream text.
  * Only editors and admins (web sessions and API credentials) request explanations; viewers get a `UserError`.
  * Demo mode never calls the AI: the rule-based text is returned, labelled as an example.
  * The text is stored in `ai_summary`/`ai_model` of the record (the first stored text wins unless `force: true`; it
    is stored in the language it was requested in) and the call is audited as `sales.ai_summary_created`.
  """

  alias MetriOwl.{Actor, Audit, DemoMode, Tenancy, UserError}
  alias MetriOwl.AI.{OpenAI, Privacy}
  alias MetriOwl.Insights.ProductAnalyst
  alias MetriOwl.Sales.{Insights, InsightText, Reports, SalesInsight, SalesReport}

  @operation "sales_insight"

  @type target :: Insights.insight() | Reports.report() | {:insight, String.t()} | {:report, String.t()}

  defp causal,
    do:
      ~r/\b(caused by|because of|due to|as a result of|led to|resulted in|responsible for|is the reason)\b|verursacht|aufgrund|infolge|führte zu|führten zu|ist schuld|ursache (war|ist)/iu

  defp correlation,
    do:
      ~r/correlation|coincid|same period|not proven|no proof|korrelation|zeitgleich|selben zeitraum|gleichen zeitraum|nicht belegt|nicht bewiesen|kein beleg/iu

  @doc ~S(Explains an insight or report in plain language. Options: `locale: "de" | "en"`, `force: boolean`.)
  @spec explain(Actor.t(), target(), keyword()) :: {:ok, String.t()} | {:error, UserError.t()}
  def explain(actor, target, opts \\ []) do
    locale = if to_string(Keyword.get(opts, :locale, "de")) == "en", do: "en", else: "de"

    with :ok <- require_editor(actor),
         {:ok, {type, record}} <- load(actor, target, locale) do
      cond do
        is_binary(record.ai_summary) and record.ai_summary != "" and not Keyword.get(opts, :force, false) ->
          {:ok, record.ai_summary}

        DemoMode.enabled?() ->
          store(actor, type, record, demo_text(type, record, locale), "demo-rule-based")

        true ->
          generate(actor, type, record, locale)
      end
    end
  end

  # The web page offers the button to editors and admins only; the rule lives here so that every caller obeys it.
  defp require_editor(%Actor{} = actor) do
    if Actor.editor?(actor) or Actor.system?(actor),
      do: :ok,
      else:
        {:error,
         UserError.new(
           "Nur Bearbeiter und Administratoren können Erklärungen anfordern.",
           "Only editors and admins can request explanations."
         )}
  end

  defp require_editor(_actor), do: {:error, UserError.new("Eintrag nicht gefunden", "Record not found")}

  # ------------------------------------------------------------------------------------------------ loading

  defp load(actor, {:insight, id}, _locale), do: tag(Insights.get(actor, id), :insight)
  defp load(actor, {:report, id}, locale), do: tag(Reports.get(actor, id, locale: locale), :report)
  defp load(actor, %{insight_key: _, id: id}, _locale), do: tag(Insights.get(actor, id), :insight)
  defp load(actor, %{body: _, id: id}, locale), do: tag(Reports.get(actor, id, locale: locale), :report)
  defp load(_actor, _target, _locale), do: {:error, UserError.new("Eintrag nicht gefunden", "Record not found")}

  defp tag({:ok, record}, type), do: {:ok, {type, record}}
  defp tag({:error, _} = error, _type), do: error

  # ------------------------------------------------------------------------------------------------ generation

  defp generate(%Actor{tenant_id: tenant_id} = actor, type, record, locale) do
    ai = ai_client()

    if ai.configured?(tenant_id) do
      payload = payload(type, record, tenant_id, Actor.financial?(actor))
      params = %{instructions: instructions(locale), input: Jason.encode!(payload.facts), max_output_tokens: 700}

      case ai.respond(tenant_id, @operation, params, user_id: actor.user_id, app_id: record.app_id) do
        {:ok, %{text: text} = answer} ->
          {summary, model} =
            case validate(text, payload) do
              {:ok, summary} -> {summary, Map.get(answer, :model)}
              :error -> {fallback_text(type, record, locale), "rule-based"}
            end

          store(actor, type, record, summary, model)

        {:error, %UserError{} = error} ->
          {:error, error}

        _ ->
          {:error,
           UserError.new(
             "Die KI-Erklärung ist gerade nicht verfügbar.",
             "The AI explanation is not available right now."
           )}
      end
    else
      {:error,
       UserError.new(
         "Die KI ist nicht eingerichtet. Hinterlegen Sie einen Zugang in den KI-Einstellungen.",
         "AI is not set up. Add access in the AI settings."
       )}
    end
  end

  defp ai_client, do: Application.get_env(:metriowl, :sales_ai, OpenAI)

  defp instructions(locale) do
    language = if locale == "en", do: "English", else: "German"

    "You explain one detected change in an app's sales data (Apple report days, Pacific time) to a product team. " <>
      "Use ONLY the JSON facts supplied. Never invent numbers, dates, causes, competitors, forecasts or revenue; every number you write must occur in the facts. " <>
      "Never claim a cause: write 'coincides with' / 'in the same period' and state explicitly that this is correlation, not a proven cause. " <>
      "The data comes from two stores (App Store and Google Play) with different definitions: always name the store of a figure, never add or equate Apple downloads and Google Play installs (daily user installs), never compare their sizes, and never claim proceeds for Google Play (not reported). " <>
      "Mention the confidence and the most relevant caveats. At most 120 words. Write in #{language}. " <>
      "Return ONLY JSON: {\"summary\":\"...\",\"evidence\":[\"<evidence id>\"],\"caveats\":[\"...\"]}. Evidence ids must come from the facts (the \"evidence\" list)."
  end

  # ------------------------------------------------------------------------------------------------ payload

  @doc false
  # The aggregated facts handed to the model plus the ids a valid answer may cite.
  def payload(:insight, insight, tenant_id, financial?) do
    figures =
      %{
        "observed" => number(insight.observed_value),
        "baseline" => number(insight.baseline_value),
        "change_ratio" => insight.change_pct,
        "currency" => insight.currency,
        "sample_size" => insight.sample_size
      }
      |> Enum.reject(fn {_k, v} -> is_nil(v) end)
      |> Map.new()

    figures = if insight.financial and not financial?, do: %{}, else: figures
    params = get_in(insight.evidence, ["params"]) || %{}

    evidence =
      [
        {"figures", "observed value, baseline and change", figures},
        {"series", "daily values against their weekday baseline", insight.evidence["series"]},
        {"store", "store and measure definition", store_facts(insight)},
        {"release", "release around the period", release(insight)},
        {"reviews", "aggregated review figures (no texts)", insight.evidence["reviews"]},
        {"details", "language-neutral parameters of the detection", params}
      ]
      |> Enum.reject(fn {_id, _label, data} -> data in [nil, %{}, []] end)

    facts = %{
      "type" => "insight",
      "kind" => insight.kind,
      "metric" => insight.metric,
      "store" => Map.get(insight, :store),
      "app" => Privacy.redact_text(tenant_id, insight.app_name),
      "period" => %{"from" => Date.to_iso8601(insight.period_start), "to" => Date.to_iso8601(insight.period_end)},
      "severity" => insight.severity,
      "confidence" => insight.confidence,
      "caveats" => Enum.map(insight.caveats, & &1.en),
      "evidence" => Enum.map(evidence, fn {id, label, data} -> %{"id" => id, "label" => label, "data" => data} end)
    }

    %{facts: facts, ids: Enum.map(evidence, &elem(&1, 0)), numbers: numbers(facts)}
  end

  # QA finding: the generated text is stored on the report and shown to everybody who may read it, so the money part
  # of a report (`report.finance`) is never part of the facts, not even for a financial requester. Financial insights
  # are different: they are invisible to non-financial actors as a whole.
  def payload(:report, report, tenant_id, _financial?) do
    body = report.body

    evidence =
      [
        {"kpis", "counts of the period (downloads, units, impressions, reviews)", counts(body.kpis)},
        {"previous", "counts of the previous period", body.previous && counts(body.previous)},
        {"change", "relative change against the previous period", body.delta && change(body.delta)},
        {"reviews", "aggregated review figures (no texts)", body.reviews},
        {"stores", "counts per store (different definitions: Apple downloads, Google Play installs; do not add them)",
         body |> Map.get(:stores, []) |> Enum.map(&%{store: &1.store, counts: counts(&1.kpis)})},
        {"countries", "top countries by downloads", body.top_countries},
        {"insights", "notable changes detected in the period",
         Enum.map(body.insights, &Map.take(&1, [:kind, :severity, :confidence]))},
        {"recommendations", "rule-based hints", Enum.map(report.recommendations, & &1.en)}
      ]
      |> Enum.reject(fn {_id, _label, data} -> data in [nil, false, %{}, []] end)

    facts = %{
      "type" => "report",
      "kind" => report.kind,
      "app" => Privacy.redact_text(tenant_id, report.app_name || "all apps"),
      "period" => %{"from" => Date.to_iso8601(report.period_start), "to" => Date.to_iso8601(report.period_end)},
      "evidence" =>
        Enum.map(evidence, fn {id, label, data} -> %{"id" => id, "label" => label, "data" => json(data)} end)
    }

    %{facts: facts, ids: Enum.map(evidence, &elem(&1, 0)), numbers: numbers(facts)}
  end

  # What the measure of the insight means in its store (so the model does not equate the stores).
  defp store_facts(%{store: store, metric: metric}) when is_binary(store) do
    case {store, metric} do
      {"google_play", "installs"} ->
        %{
          "store" => "Google Play",
          "measure" => "daily user installs from the Google install statistics (not downloads)"
        }

      {"google_play", "customer_billing"} ->
        %{
          "store" => "Google Play",
          "measure" => "customer billing incl. taxes in the buyer currency (no proceeds reported)"
        }

      {"all", _} ->
        %{
          "store" => "App Store and Google Play",
          "measure" => "customer billing per currency of both stores, only on days both stores imported"
        }

      {"apple", _} ->
        %{"store" => "App Store", "measure" => "Apple sales and trends figures (downloads = first-time + re-downloads)"}

      _ ->
        nil
    end
  end

  defp store_facts(_insight), do: nil

  defp release(%{release_version: nil}), do: nil

  defp release(%{release_version: version, evidence: evidence}),
    do: %{"version" => version, "window" => get_in(evidence, ["release"])}

  defp number(nil), do: nil
  defp number(%Decimal{} = d), do: Decimal.to_float(d)
  defp number(n), do: n

  defp counts(kpis), do: kpis |> Enum.reject(fn {_k, v} -> is_nil(v) end) |> Map.new()
  defp change(delta), do: delta |> Enum.reject(fn {_k, v} -> is_nil(v.pct) end) |> Map.new(fn {k, v} -> {k, v.pct} end)

  defp json(data), do: data |> MetriOwl.Insights.SQL.json_safe() |> Jason.encode!() |> Jason.decode!()

  # Every number that appears in the facts (as written and as a percentage), for the "no invented numbers" check.
  defp numbers(facts) do
    text = Jason.encode!(facts)
    tokens = ~r/\d+(?:[.,]\d+)*/ |> Regex.scan(text) |> List.flatten() |> MapSet.new()

    %{
      tokens: tokens,
      values: tokens |> Enum.flat_map(&candidates/1) |> Enum.flat_map(&[&1, abs(&1) * 100]) |> Enum.uniq()
    }
  end

  # ------------------------------------------------------------------------------------------------ validation

  @doc false
  # `{:ok, summary}` for an answer that cites valid evidence, uses only supplied numbers, claims no cause and carries
  # the correlation wording; `:error` otherwise.
  def validate(text, %{ids: ids} = payload) when is_binary(text) do
    with {:ok, %{} = parsed} <- ProductAnalyst.parse_json(text),
         summary when is_binary(summary) <- parsed["summary"],
         summary = String.trim(summary),
         true <- String.length(summary) in 20..1200,
         cited when is_list(cited) <- parsed["evidence"],
         true <- cited != [] and Enum.all?(cited, &(&1 in ids)),
         false <- Regex.match?(causal(), summary),
         true <- Regex.match?(correlation(), summary),
         true <- numbers_supported?(summary, payload.numbers) do
      {:ok, summary}
    else
      _ -> :error
    end
  end

  def validate(_text, _payload), do: :error

  defp numbers_supported?(summary, %{tokens: tokens, values: values}) do
    ~r/\d+(?:[.,]\d+)*/
    |> Regex.scan(summary)
    |> List.flatten()
    |> Enum.all?(fn token ->
      MapSet.member?(tokens, token) or
        Enum.any?(candidates(token), fn value ->
          value <= 31 or (value >= 2020 and value <= 2040) or Enum.any?(values, &close?(&1, value))
        end)
    end)
  end

  # The values a token can mean: thousands separators removed, or the last separator read as decimal point.
  defp candidates(token) do
    plain = String.replace(token, ~r/[.,]/, "")
    last = ~r/[.,]\d+$/ |> Regex.run(token) |> List.wrap() |> List.first()

    decimal =
      case last do
        nil ->
          nil

        sep ->
          token
          |> String.replace(~r/[.,](?=\d+[.,])/, "")
          |> String.replace(sep |> String.first(), ".", global: false)
          |> parse_float()
      end

    Enum.reject([parse_float(plain), decimal], &is_nil/1)
  end

  defp parse_float(text) do
    case Float.parse(text) do
      {value, ""} -> value
      _ -> nil
    end
  end

  defp close?(a, b), do: abs(a - b) <= max(0.06, abs(a) * 0.015)

  # ------------------------------------------------------------------------------------------------ fallback, storing

  defp demo_text(type, record, locale) do
    label = if locale == "en", do: "Example text (rule-based, no AI):", else: "Beispieltext (regelbasiert, ohne KI):"
    label <> " " <> rule_text(type, record, locale)
  end

  defp fallback_text(type, record, locale) do
    label =
      if locale == "en",
        do: "Rule-based summary (the AI answer could not be verified):",
        else: "Regelbasierte Zusammenfassung (die KI-Antwort war nicht überprüfbar):"

    label <> " " <> rule_text(type, record, locale)
  end

  defp rule_text(:insight, insight, locale) do
    texts = %{de: InsightText.summary(insight).de, en: InsightText.summary(insight).en}
    Map.fetch!(texts, String.to_existing_atom(locale))
  end

  defp rule_text(:report, report, locale) do
    summary = report.summary || %{de: "", en: ""}
    Map.fetch!(summary, String.to_existing_atom(locale))
  end

  defp store(%Actor{tenant_id: tenant_id} = actor, type, record, text, model) do
    sys = Tenancy.system_opts(tenant_id)
    resource = if type == :insight, do: SalesInsight, else: SalesReport

    case Ash.get(resource, record.id, Keyword.put(sys, :not_found_error?, false)) do
      {:ok, %{} = stored} ->
        stored |> Ash.Changeset.for_update(:update, %{ai_summary: text, ai_model: model}, sys) |> Ash.update!(sys)

        Audit.log(tenant_id, "sales.ai_summary_created",
          entity_type: Atom.to_string(type),
          entity_id: record.id,
          detail: %{model: model, kind: Map.get(record, :kind)},
          actor: actor
        )

        {:ok, text}

      _ ->
        {:error, UserError.new("Eintrag nicht gefunden", "Record not found")}
    end
  end
end
