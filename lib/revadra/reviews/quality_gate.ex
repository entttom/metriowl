defmodule Revadra.Reviews.QualityGate do
  @moduledoc """
  Quality gate for draft responses (owner: Reviews, port of `src/lib/quality-gate.ts`): deterministic checks
  (length, forbidden claims, brand rules, public e-mail/phone/identifiers, policy guardrails), a budgeted OpenAI
  check through `Revadra.AI.OpenAI.respond/4` and the draft quality score of `Revadra.Insights.Analyst`. Every run
  stores a `quality_gate_results` row and an audit entry.
  """

  require Ash.Query

  alias Revadra.AI.BrandRule
  alias Revadra.Reviews.{Deps, QualityGateResult, Records, ReleaseNotes, ReviewDraft}
  alias Revadra.Tenancy
  alias Revadra.UserError

  @instructions ~S<You are a strict pre-publication quality gate for mobile app store developer responses. Check only the candidate public response against the supplied review and authoritative Revadra facts, brand rules and policies. Brand fact rules are authoritative. Forbidden brand terms and explicit policy violations must block publication. Never invent product facts, legal positions, refunds, guarantees, medical claims, or ETAs. Return ONLY JSON: {"status":"pass|warning|block","issues":[{"severity":"warning|block","code":"short_code","message":"clear explanation"}]}. Use block only for a definite factual contradiction, fabricated fix/release/refund/account claim, policy violation, forbidden brand terminology, materially wrong language, or response that could mislead the reviewer. Use warning for tone, clarity, preferred terminology, missing non-critical brand phrasing, unnecessary promises, weak specificity, excessive template similarity, or likely but non-definite concerns. If there is no issue, return pass with an empty issues array.>

  @doc """
  Runs the gate for a draft. `draft` is a `%ReviewDraft{}`, a map with `:body` (and optional `:id`) or the body text.
  Options: `:actor` (audit label), `:draft_id`. Returns `{:ok, %{id, draft_id, review_id, status, issues, model,
  checked_at}}` with status "pass" | "warning" | "block".
  """
  def run(tenant_id, review, draft, opts \\ []) do
    body = draft_body(draft)
    app = Records.get_app(tenant_id, review.app_id)
    draft_id = find_draft_id(tenant_id, review.id, body, opts[:draft_id] || draft_id(draft))
    issues = deterministic_issues(tenant_id, app, body)
    {issues, model} = semantic_check(tenant_id, review, app, body, issues)
    issues = issues ++ quality_issues(tenant_id, review, draft_id, body)
    status = derive_status(issues)

    result =
      Records.create!(tenant_id, QualityGateResult, %{
        draft_id: draft_id,
        review_id: review.id,
        status: status,
        issues_json: Jason.encode!(issues),
        model: model,
        checked_at: Records.now()
      })

    Revadra.Audit.log(tenant_id, "review.quality_gate_checked",
      entity_type: "review",
      entity_id: review.id,
      actor: opts[:actor] || "system",
      detail: %{resultId: result.id, draftId: draft_id, status: status, issueCount: length(issues)}
    )

    {:ok,
     %{
       id: result.id,
       draft_id: draft_id,
       review_id: review.id,
       status: status,
       issues: issues,
       model: model,
       checked_at: result.checked_at
     }}
  end

  defp draft_body(body) when is_binary(body), do: body
  defp draft_body(%{body: body}), do: to_string(body)

  defp draft_id(%{id: id}) when is_binary(id), do: id
  defp draft_id(_), do: nil

  defp find_draft_id(_tenant_id, _review_id, _body, preferred) when is_binary(preferred), do: preferred

  defp find_draft_id(tenant_id, review_id, body, _preferred) do
    ReviewDraft
    |> Ash.Query.filter(review_id == ^review_id and body == ^body)
    |> Ash.Query.sort(created_at: :desc)
    |> Ash.Query.limit(1)
    |> Ash.read_one!(Tenancy.system_opts(tenant_id))
    |> case do
      nil -> nil
      draft -> draft.id
    end
  end

  defp issue(severity, code, message), do: %{severity: severity, code: code, message: message}

  @doc "Deterministic checks (no network). Returns a list of issue maps."
  def deterministic_issues(tenant_id, app, body) do
    lower = String.downcase(body)

    []
    |> add_if(String.trim(body) == "", issue("block", "empty_response", "Die öffentliche Antwort ist leer."))
    |> add_if(
      is_integer(app.response_max_chars) and String.length(body) > app.response_max_chars,
      issue(
        "block",
        "too_long",
        "Die Antwort hat #{String.length(body)} Zeichen; erlaubt sind maximal #{app.response_max_chars}."
      )
    )
    |> Kernel.++(
      for phrase <- forbidden_phrases(app.forbidden_claims), String.contains?(lower, String.downcase(phrase)) do
        issue("block", "forbidden_claim", "Die Antwort enthält eine als verboten konfigurierte Aussage: „#{phrase}“.")
      end
    )
    |> Kernel.++(brand_issues(tenant_id, app.id, lower))
    |> Kernel.++(email_issues(app, body))
    |> add_if(
      Regex.match?(~r/(?<!\w)(?:\+?\d[\d\s().\/-]{6,}\d)(?!\w)/u, body),
      issue(
        "block",
        "public_phone_number",
        "Die Antwort enthält eine Telefonnummer. Bitte prüfen, ob personenbezogene Daten unbeabsichtigt öffentlich würden."
      )
    )
    |> add_if(
      Regex.match?(
        ~r/\b(?:order|bestellung|account|konto|customer|kunde|user|benutzer)[\s:#-]*(?:id[\s:#-]*)?[A-Z0-9][A-Z0-9-]{4,}\b/iu,
        body
      ),
      issue(
        "block",
        "public_identifier",
        "Die Antwort enthält möglicherweise eine Bestell-, Konto- oder Kundenkennung und würde diese öffentlich machen."
      )
    )
    |> Kernel.++(guardrail_issues(tenant_id, app.id, body, lower))
  end

  defp add_if(list, true, issue), do: list ++ [issue]
  defp add_if(list, _false, _issue), do: list

  defp forbidden_phrases(nil), do: []

  defp forbidden_phrases(raw) do
    raw
    |> String.split(~r/[\n;,]+/)
    |> Enum.map(&String.trim/1)
    |> Enum.filter(&(String.length(&1) >= 4))
    |> Enum.take(100)
  end

  defp email_issues(app, body) do
    ~r/\b[A-Z0-9._%+-]+@[A-Z0-9.-]+\.[A-Z]{2,}\b/i
    |> Regex.scan(body)
    |> Enum.map(&hd/1)
    |> Enum.reject(&(app.support_email && String.downcase(&1) == String.downcase(app.support_email)))
    |> Enum.map(fn email ->
      issue(
        "block",
        "public_personal_email",
        "Die Antwort enthält eine E-Mail-Adresse (#{email}), die nicht als öffentlicher Supportkontakt dieser App konfiguriert ist."
      )
    end)
  end

  @doc "Enabled brand rules of an app (AI resource, read-only)."
  def brand_rules(tenant_id, app_id) do
    BrandRule
    |> Ash.Query.filter(app_id == ^app_id and enabled == true)
    |> Ash.Query.sort(kind: :asc, created_at: :asc)
    |> Ash.read!(Tenancy.system_opts(tenant_id))
  rescue
    _ -> []
  end

  defp brand_issues(tenant_id, app_id, lower) do
    for rule <- brand_rules(tenant_id, app_id), issue = brand_issue(rule, lower), issue != nil, do: issue
  end

  defp brand_issue(%{kind: "forbidden_term", source_text: term}, lower) when is_binary(term) and term != "" do
    if String.contains?(lower, String.downcase(term)),
      do: issue("block", "brand_forbidden_term", "Verbotener Begriff verwendet: #{term}")
  end

  defp brand_issue(%{kind: "preferred_term", source_text: from, replacement_text: to}, lower)
       when is_binary(from) and from != "" and is_binary(to) and to != "" do
    if String.contains?(lower, String.downcase(from)) and not String.contains?(lower, String.downcase(to)),
      do: issue("warning", "brand_preferred_term", "Bevorzugte Terminologie: „#{to}“ statt „#{from}“.")
  end

  defp brand_issue(%{kind: "required_phrase", source_text: phrase}, lower) when is_binary(phrase) and phrase != "" do
    unless String.contains?(lower, String.downcase(phrase)),
      do: issue("warning", "brand_required_phrase", "Erforderliche Formulierung fehlt: #{phrase}")
  end

  defp brand_issue(_rule, _lower), do: nil

  defp brand_context(tenant_id, app_id) do
    case brand_rules(tenant_id, app_id) do
      [] ->
        ""

      rules ->
        "Brand voice and terminology rules:\n" <> Enum.map_join(rules, "\n", &brand_line/1)
    end
  end

  defp brand_line(%{kind: "preferred_term"} = r),
    do: "Terminology: use “#{r.replacement_text}” instead of “#{r.source_text}”."

  defp brand_line(%{kind: "forbidden_term"} = r),
    do: "Never use this term/phrase publicly: “#{r.source_text || r.instruction}”."

  defp brand_line(%{kind: "required_phrase"} = r),
    do: "Required public phrase when applicable: “#{r.source_text || r.instruction}”."

  defp brand_line(%{kind: "tone_rule"} = r), do: "Brand voice rule: #{r.instruction || r.source_text}"
  defp brand_line(r), do: "Verified app fact/rule: #{r.instruction || r.source_text}"

  defp context(tenant_id, app_id) do
    case Deps.intelligence().for_app(tenant_id, app_id) do
      %{} = context -> context
      _ -> %{}
    end
  rescue
    _ -> %{}
  end

  defp guardrail_issues(tenant_id, app_id, body, lower) do
    case Map.get(context(tenant_id, app_id), :guardrails) do
      guard when is_map(guard) -> guard_checks(guard, body, lower)
      _ -> []
    end
  end

  defp flag?(guard, key), do: Map.get(guard, key) in [true, 1]

  defp guard_checks(guard, body, lower) do
    []
    |> add_if(
      flag?(guard, :refund_promises) and
        Regex.match?(
          ~r/\b(?:we will refund|we refund|refund you|wir erstatten|wir erstatten ihnen|rückerstattung garantiert|geld zurück)\b/iu,
          body
        ),
      issue(
        "block",
        "refund_promise",
        "Die Antwort enthält ein Rückerstattungsversprechen, das durch die Policy-Guardrails untersagt ist."
      )
    )
    |> add_if(
      flag?(guard, :guarantee_promises) and
        Regex.match?(~r/\b(?:guarantee|guaranteed|100%|garantier|immer funktionieren|will always)\b/iu, body),
      issue(
        "block",
        "guarantee_promise",
        "Die Antwort enthält ein Garantieversprechen, das durch die Policy-Guardrails untersagt ist."
      )
    )
    |> add_if(
      flag?(guard, :liability_admissions) and
        Regex.match?(
          ~r/\b(?:our fault|we are liable|we accept liability|unsere schuld|wir haften|verschuldet)\b/iu,
          body
        ),
      issue("block", "liability_admission", "Die Antwort könnte ein rechtliches Schuldeingeständnis enthalten.")
    )
    |> add_if(
      flag?(guard, :medical_claims) and
        Regex.match?(
          ~r/\b(?:cures?|treats?|diagnoses?|prevents disease|heilt|behandelt|diagnostiziert|verhindert krankheit)\b/iu,
          body
        ),
      issue(
        "block",
        "medical_claim",
        "Die Antwort enthält möglicherweise eine medizinische Wirksamkeits- oder Diagnoseaussage."
      )
    )
    |> Kernel.++(custom_rule_issues(Map.get(guard, :custom_rules), lower))
  end

  defp custom_rule_issues(rules, lower) when is_binary(rules) do
    for raw <- rules |> String.split("\n") |> Enum.map(&String.trim/1),
        String.starts_with?(String.downcase(raw), "forbid:"),
        phrase = raw |> String.slice(7..-1//1) |> String.trim(),
        phrase != "" and String.contains?(lower, String.downcase(phrase)) do
      issue("block", "custom_policy", "App-Policy untersagt die Formulierung „#{phrase}“.")
    end
  end

  defp custom_rule_issues(_rules, _lower), do: []

  defp semantic_check(tenant_id, review, app, body, issues) do
    ctx = context(tenant_id, app.id)

    input =
      [
        "App: #{app.name}",
        review.app_version && "App version: #{review.app_version}",
        "Review rating: #{review.rating}/5",
        review.title && "Review title: #{review.title}",
        "Review body: #{review.body || "(no written text)"}",
        app.support_email && "Configured support email: #{app.support_email}",
        app.support_url && "Configured support URL: #{app.support_url}",
        app.tone && "Configured tone: #{app.tone}",
        app.allowed_claims && "Explicitly allowed claims:\n#{app.allowed_claims}",
        app.forbidden_claims && "Explicitly forbidden claims:\n#{app.forbidden_claims}",
        brand_context(tenant_id, app.id),
        context_text(Map.get(ctx, :known_issues)),
        ReleaseNotes.context(tenant_id, app.id, review.app_version),
        context_text(Map.get(ctx, :guardrails_text)),
        context_text(Map.get(ctx, :outage)),
        "Candidate public response (personal identifiers may be replaced with placeholders for privacy):\n#{body}"
      ]
      |> Enum.reject(&(&1 in [nil, "", false]))
      |> Enum.join("\n\n")

    params =
      %{instructions: @instructions, input: input, max_output_tokens: 700}
      |> then(&if(app.model_override in [nil, ""], do: &1, else: Map.put(&1, :model, String.trim(app.model_override))))

    case Deps.openai().respond(tenant_id, "quality_gate", params, app_id: app.id, review_id: review.id) do
      {:ok, %{text: text} = response} ->
        case parse_json(text) do
          {:ok, parsed} -> {merge_semantic(issues, parsed), response[:model]}
          :error -> {issues ++ [unavailable("OpenAI returned an invalid quality-gate response")], response[:model]}
        end

      {:error, %UserError{en: en}} ->
        {issues ++ [unavailable(en)], nil}

      {:error, :not_configured} ->
        {issues ++ [unavailable("OpenAI is not configured")], nil}

      {:error, reason} ->
        {issues ++ [unavailable(if(reason == :not_implemented, do: "OpenAI is not configured", else: inspect(reason)))],
         nil}
    end
  end

  defp context_text(nil), do: nil
  defp context_text([]), do: nil
  defp context_text(text) when is_binary(text), do: text
  defp context_text(list) when is_list(list), do: Enum.map_join(list, "\n", &context_text/1)
  defp context_text(%{} = map), do: Map.get(map, :text) || Map.get(map, :title) || Map.get(map, :summary)
  defp context_text(other), do: to_string(other)

  defp unavailable(message) do
    issue(
      "warning",
      "semantic_check_unavailable",
      String.slice("Semantische KI-Prüfung war nicht verfügbar: #{message}", 0, 1200)
    )
  end

  @doc "Parses the model's JSON object (strips code fences, falls back to the outermost braces)."
  def parse_json(raw) do
    text =
      raw
      |> to_string()
      |> String.trim()
      |> String.replace(~r/^```(?:json)?\s*/i, "")
      |> String.replace(~r/\s*```$/, "")
      |> String.trim()

    case Jason.decode(text) do
      {:ok, %{} = json} ->
        {:ok, json}

      _ ->
        with start when is_integer(start) <- index_of(text, "{"),
             last when is_integer(last) and last > start <- last_index_of(text, "}"),
             {:ok, %{} = json} <- Jason.decode(binary_part(text, start, last - start + 1)) do
          {:ok, json}
        else
          _ -> :error
        end
    end
  end

  defp index_of(text, char) do
    case :binary.match(text, char) do
      {pos, _} -> pos
      :nomatch -> nil
    end
  end

  defp last_index_of(text, char) do
    case :binary.matches(text, char) do
      [] -> nil
      matches -> matches |> List.last() |> elem(0)
    end
  end

  defp merge_semantic(issues, parsed) do
    issues =
      Enum.reduce(List.wrap(parsed["issues"]), issues, fn raw, acc ->
        case normalize_issue(raw) do
          nil ->
            acc

          issue ->
            if Enum.any?(acc, &(&1.code == issue.code and &1.message == issue.message)), do: acc, else: acc ++ [issue]
        end
      end)

    cond do
      parsed["status"] == "block" and not Enum.any?(issues, &(&1.severity == "block")) ->
        issues ++
          [
            issue(
              "block",
              "semantic_block",
              "Die semantische Prüfung hat die Antwort als nicht sicher veröffentlichbar eingestuft."
            )
          ]

      parsed["status"] == "warning" and issues == [] ->
        issues ++
          [
            issue(
              "warning",
              "semantic_warning",
              "Die semantische Prüfung empfiehlt eine bewusste menschliche Prüfung vor der Veröffentlichung."
            )
          ]

      true ->
        issues
    end
  end

  defp normalize_issue(%{"severity" => severity} = value) when severity in ["warning", "block"] do
    message = value |> Map.get("message", "") |> to_string() |> String.trim()

    if message == "" do
      nil
    else
      code = value |> Map.get("code", "ai_check") |> to_string() |> String.trim() |> String.slice(0, 80)
      issue(severity, if(code == "", do: "ai_check", else: code), String.slice(message, 0, 1200))
    end
  end

  defp normalize_issue(_), do: nil

  defp quality_issues(_tenant_id, _review, nil, _body), do: []

  defp quality_issues(tenant_id, review, _draft_id, body) do
    quality = Deps.analyst().score_draft_quality(tenant_id, review, body)
    brand = score(quality, :brand_voice_score)
    diversity = score(quality, :diversity_score)
    warnings = (is_map(quality) && (Map.get(quality, :warnings) || Map.get(quality, "warnings"))) || []

    []
    |> add_if(
      is_number(brand) and brand < 60,
      issue(
        "warning",
        "brand_voice",
        "Brand-Voice-Score nur #{brand}/100. #{List.first(warnings) || "Bitte Tonalität prüfen."}"
      )
    )
    |> add_if(
      is_number(diversity) and diversity < 30,
      issue(
        "warning",
        "reply_diversity",
        "Antwort ist sehr ähnlich zu früheren Antworten (Diversity #{diversity}/100). Bitte stärker auf diesen Review eingehen."
      )
    )
  rescue
    _ -> []
  end

  defp score(value, _key) when is_number(value), do: value
  defp score(%{} = map, key), do: Map.get(map, key) || Map.get(map, Atom.to_string(key))
  defp score(_, _key), do: nil

  defp derive_status(issues) do
    cond do
      Enum.any?(issues, &(&1.severity == "block")) -> "block"
      issues != [] -> "warning"
      true -> "pass"
    end
  end

  @doc "Overrides a blocking result (admin, reason ≥ 8 characters). Returns `:ok` or `{:error, %UserError{}}`."
  def override(tenant_id, result_id, user_id, reason, actor_label) do
    result = Ash.get!(QualityGateResult, result_id, Tenancy.system_opts(tenant_id, error?: false))
    clean = String.trim(to_string(reason || ""))

    cond do
      is_nil(result) ->
        {:error, UserError.new("Das Prüfergebnis wurde nicht gefunden.", "Quality-gate result not found")}

      result.status != "block" ->
        {:error,
         UserError.new(
           "Nur blockierende Prüfergebnisse können übersteuert werden.",
           "Only blocked quality-gate results can be overridden"
         )}

      String.length(clean) < 8 ->
        {:error,
         UserError.new(
           "Für die Übersteuerung ist eine Begründung mit mindestens 8 Zeichen erforderlich.",
           "Overriding requires a justification of at least 8 characters."
         )}

      true ->
        Records.update!(tenant_id, result, %{
          overridden_by_user_id: user_id,
          override_reason: clean,
          overridden_at: Records.now()
        })

        Revadra.Audit.log(tenant_id, "review.quality_gate_overridden",
          entity_type: "review",
          entity_id: result.review_id,
          user_id: user_id,
          actor: actor_label,
          detail: %{resultId: result_id, reason: clean}
        )

        :ok
    end
  end

  @doc "Latest gate result of a draft with decoded issues (or nil)."
  def latest_for_draft(tenant_id, draft_id) do
    QualityGateResult
    |> Ash.Query.filter(draft_id == ^draft_id)
    |> Ash.Query.sort(checked_at: :desc)
    |> Ash.Query.limit(1)
    |> Ash.read_one!(Tenancy.system_opts(tenant_id))
    |> case do
      nil -> nil
      row -> Map.put(row, :issues, decode_issues(row.issues_json))
    end
  end

  @doc "Latest gate results for a list of drafts (`%{draft_id => result}`)."
  def latest_for_drafts(tenant_id, draft_ids) do
    QualityGateResult
    |> Ash.Query.filter(draft_id in ^draft_ids)
    |> Ash.Query.sort(checked_at: :asc)
    |> Ash.read!(Tenancy.system_opts(tenant_id))
    |> Map.new(&{&1.draft_id, &1})
  end

  def decode_issues(json) do
    case Jason.decode(json || "[]") do
      {:ok, list} when is_list(list) ->
        Enum.map(list, fn i -> %{severity: i["severity"], code: i["code"], message: i["message"]} end)

      _ ->
        []
    end
  end
end
