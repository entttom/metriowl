defmodule ReviewRelayWeb.AILive.Settings do
  @moduledoc """
  AI settings page `/openai` (port of `src/app/openai/page.tsx`): OpenAI access/model/cost limit/system prompt
  (`save_openai`), AI privacy filter (`privacy_save`), model prices (`ai_price_save`), brand voice rules
  (`brand_save`, `brand_delete`) and learned response style (`style_decide`), plus the cost overview.
  Admins only (live session `:tenant_admin`); every write runs as the admin actor through Ash policies.
  """
  use ReviewRelayWeb, :live_view

  alias ReviewRelay.AI.{BrandRules, Budget, Feedback, Models, OpenAI, Privacy, StyleLearning, Usage}
  alias ReviewRelayWeb.{Format, UILabels}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, dgettext("ai", "AI & OpenAI"))
     |> ReviewRelayWeb.StepUpGuard.assign_state()
     |> load()}
  end

  defp load(socket) do
    actor = socket.assigns.current_actor
    tenant_id = actor.tenant_id
    opts = ReviewRelay.Tenancy.opts(actor)
    settings = Ash.get!(ReviewRelay.AI.OpenaiSetting, 1, Keyword.put(opts, :not_found_error?, false))
    budget = Budget.status(tenant_id)
    cost = Usage.cost_dashboard(actor)
    current_model = (settings && settings.model) || Models.default_model()
    current_price = Enum.find(cost.prices, &(&1.model == current_model))
    pct = if is_number(budget.percent_used), do: max(0.0, budget.percent_used), else: 0.0
    apps = ReviewRelay.Reviews.App |> Ash.read!(opts) |> Enum.sort_by(&String.downcase(&1.name || ""))
    app_names = Map.new(apps, &{&1.id, &1.name})

    brand =
      actor
      |> BrandRules.list_all()
      |> Enum.filter(&Map.has_key?(app_names, &1.app_id))
      |> Enum.sort_by(
        &{String.downcase(app_names[&1.app_id] || ""), &1.kind, DateTime.to_unix(&1.created_at, :microsecond)}
      )

    suggestions = StyleLearning.list(actor)

    assign(socket,
      settings: settings,
      budget: budget,
      cost: cost,
      current_model: current_model,
      current_price: current_price,
      pct: pct,
      privacy: Privacy.settings(tenant_id),
      apps: apps,
      app_names: app_names,
      brand: brand,
      suggestions: suggestions,
      pending_suggestions: Enum.count(suggestions, &(&1.status == "pending")),
      model_suggestions: Models.suggestions(),
      price_date: Models.price_date(),
      default_prompt: OpenAI.default_system_prompt()
    )
  end

  # -- events ---------------------------------------------------------------------------------------------------------

  @impl true
  # Security review finding 4: entering a new OpenAI key (a credential) needs a step-up.
  def handle_event("save_openai", params, socket) do
    save = fn socket -> respond(socket, ReviewRelay.AI.Settings.save_openai(socket.assigns.current_actor, params)) end

    if String.trim(to_string(params["apiKey"] || "")) == "",
      do: save.(socket),
      else: ReviewRelayWeb.StepUpGuard.run(socket, params, save)
  end

  def handle_event("privacy_save", params, socket) do
    case Privacy.save(socket.assigns.current_actor, params) do
      :ok -> respond(socket, {:ok, Feedback.new("KI-Datenschutzfilter gespeichert.", "AI privacy filter saved.")})
      {:error, %Ash.Error.Forbidden{}} -> respond(socket, {:error, forbidden()})
      {:error, error} -> respond(socket, {:error, error})
    end
  end

  def handle_event("ai_price_save", params, socket),
    do: respond(socket, Usage.save_price(socket.assigns.current_actor, params))

  def handle_event("brand_save", params, socket) do
    case BrandRules.save(socket.assigns.current_actor, params) do
      {:ok, _rule, feedback} -> respond(socket, {:ok, feedback})
      error -> respond(socket, error)
    end
  end

  def handle_event("brand_delete", %{"id" => id}, socket),
    do: respond(socket, BrandRules.delete(socket.assigns.current_actor, id))

  def handle_event("style_decide", %{"id" => id, "status" => status}, socket),
    do: respond(socket, StyleLearning.decide(socket.assigns.current_actor, id, status))

  defp respond(socket, {:ok, feedback}) do
    {:noreply,
     socket
     |> put_flash(:info, Feedback.flash(feedback, socket.assigns.locale))
     |> push_navigate(to: ~p"/openai")}
  end

  defp respond(socket, {:error, error}) do
    {:noreply, put_flash(socket, :error, Feedback.flash(error, socket.assigns.locale))}
  end

  defp forbidden,
    do:
      ReviewRelay.UserError.new(
        "Für diese Aktion fehlen die Berechtigungen.",
        "You do not have permission for this action."
      )

  # -- helpers --------------------------------------------------------------------------------------------------------

  @doc false
  def usd(value, digits \\ 2), do: "$" <> Budget.fixed(if(is_number(value), do: value, else: 0), digits)

  @doc false
  # JavaScript number → string (`2` not `2.0`, `0.2` stays `0.2`).
  def js_number(value) when is_integer(value), do: Integer.to_string(value)

  def js_number(value) when is_float(value) do
    if value == Float.round(value), do: value |> trunc() |> Integer.to_string(), else: Float.to_string(value)
  end

  def js_number(_), do: "0"

  defp brand_kind(kind) do
    case kind do
      "preferred_term" -> dgettext("ai", "Preferred term")
      "forbidden_term" -> dgettext("ai", "Disallowed term")
      "required_phrase" -> dgettext("ai", "Required phrase")
      "tone_rule" -> dgettext("ai", "Tone / style rule")
      "fact_rule" -> dgettext("ai", "Fact rule")
      other -> other
    end
  end

  defp rule_text(rule) do
    rule.instruction ||
      case [rule.source_text, rule.replacement_text] |> Enum.reject(&(&1 in [nil, ""])) |> Enum.join(" → ") do
        "" -> "—"
        text -> text
      end
  end

  defp suggestion_status(status, locale) do
    case status do
      s when s in ["accepted", "rejected"] -> UILabels.decision_label(s, locale)
      s -> UILabels.workflow_state_label(s, locale)
    end
  end

  defp count_label(1, one, _many), do: one
  defp count_label(_n, _one, many), do: many

  # -- render ---------------------------------------------------------------------------------------------------------

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.settings
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      title={dgettext("ai", "AI & OpenAI")}
      description={
        dgettext(
          "ai",
          "API access, model and cost limit for AI drafts, plus privacy filter, model prices and response style."
        )
      }
    >
      <:actions>
        <.status_pill tone={if @settings, do: "good", else: "neutral"}>
          {if @settings, do: dgettext("ai", "Connected"), else: dgettext("ai", "Not configured")}
        </.status_pill>
      </:actions>

      <div class="statGrid">
        <div class="card statTile">
          <span class="statLabel">{dgettext("ai", "AI cost this month")}</span>
          <strong class="metric">{usd(@budget.spent_usd, 4)}</strong>
          <%= if @budget.enabled do %>
            <div
              class={[
                "progress admProgress",
                cond do
                  @budget.exceeded -> "bad"
                  @budget.warning -> "warn"
                  true -> nil
                end
              ]}
              role="progressbar"
              aria-valuemin="0"
              aria-valuemax="100"
              aria-valuenow={min(100, round(@pct))}
              aria-label={dgettext("ai", "Cost limit usage")}
            >
              <span style={"width: #{min(100.0, @pct)}%"}></span>
            </div>
            <small>
              {dgettext("ai", "%{pct}% of %{limit} used",
                pct: Format.number(@pct, @locale, 0, 1),
                limit: usd(@budget.monthly_limit_usd)
              )}
            </small>
          <% else %>
            <small>{dgettext("ai", "No cost limit set")}</small>
          <% end %>
          <small :if={@budget.reserved_usd > 0}>
            {dgettext("ai", "In-flight reservations: %{amount}", amount: usd(@budget.reserved_usd, 4))}
          </small>
        </div>
        <div class="card statTile">
          <span class="statLabel">{dgettext("ai", "Default model")}</span>
          <strong class="metric admMono admMetricText">{@current_model}</strong>
          <small :if={@current_price}>
            Input ${js_number(@current_price.input_per_million_usd)} · Output ${js_number(
              @current_price.output_per_million_usd
            )} {dgettext("ai", "per 1M tokens")}
          </small>
          <small :if={!@current_price}>{dgettext("ai", "No price stored – costs cannot be estimated.")}</small>
        </div>
        <div class="card statTile">
          <span class="statLabel">{dgettext("ai", "Calls this month")}</span>
          <strong class="metric">{Format.int(@cost.month.calls, @locale)}</strong>
          <small>
            {Format.int(@cost.month.total_tokens, @locale)} Tokens · {dgettext("ai", "all time")} {usd(
              @cost.all_time.estimated_cost_usd,
              4
            )}
          </small>
        </div>
      </div>

      <div :if={!@current_price and @budget.enabled} class="notice bad" role="alert">
        <strong>{dgettext("ai", "AI calls are blocked")}</strong>
        <p>
          {dgettext(
            "ai",
            "No price is stored for the default model. While a cost limit is active, ReviewRelay blocks calls without a price."
          )} <a class="link" href="#ai-cost">{dgettext("ai", "Add one under “Model pricing”")}</a>
        </p>
      </div>
      <div :if={@budget.warning} class={["notice", if(@budget.exceeded, do: "bad", else: "warn")]} role="status">
        <strong>
          {if @budget.exceeded, do: dgettext("ai", "Cost limit reached"), else: dgettext("ai", "Cost warning")}
        </strong>
        <p>
          {dgettext("ai", "Current usage: %{used} of %{limit}.",
            used: usd(@budget.projected_usd, 4),
            limit: usd(@budget.monthly_limit_usd)
          )}
        </p>
      </div>

      <form class="admForm admStack" id="openai-form" phx-submit="save_openai">
        <datalist id="openai-model-suggestions">
          <option :for={model <- @model_suggestions} value={model.id}>{model.label}</option>
        </datalist>
        <.section
          id="access"
          open
          class="admSection admCollapsible"
          title={dgettext("ai", "API access & model")}
          description={dgettext("ai", "The key is stored encrypted and never shown again.")}
        >
          <:status>
            <.status_pill tone={if @settings, do: "good", else: "neutral"}>
              {if @settings, do: dgettext("ai", "Connected"), else: dgettext("ai", "Not configured")}
            </.status_pill>
          </:status>
          <div class="admSectionBody">
            <.secret_field
              locale={@locale}
              label="OpenAI API Key"
              name="apiKey"
              configured={@settings != nil}
              required
              placeholder="sk-…"
            />
            <.field
              label={dgettext("ai", "Default model")}
              hint={dgettext("ai", "Type for suggestions. Apps can override the model individually.")}
              error={dgettext("ai", "Please enter a model.")}
            >
              <input
                name="model"
                list="openai-model-suggestions"
                value={@current_model}
                required
                maxlength="120"
                autocomplete="off"
                spellcheck="false"
                class="admMono"
              />
            </.field>
          </div>
        </.section>

        <.section
          id="budget"
          class="admSection admCollapsible"
          title={dgettext("ai", "Monthly cost limit")}
          description={
            dgettext(
              "ai",
              "When the limit is reached, ReviewRelay pauses AI calls until the end of the month. Default prices for suggested models: %{date}.",
              date: @price_date
            )
          }
        >
          <:status>
            <.status_pill
              :if={@budget.enabled}
              tone={
                cond do
                  @budget.exceeded -> "bad"
                  @budget.warning -> "warn"
                  true -> "good"
                end
              }
            >
              {usd(@budget.monthly_limit_usd)}
            </.status_pill>
            <.status_pill :if={!@budget.enabled}>{dgettext("ai", "No limit")}</.status_pill>
          </:status>
          <div class="admSectionBody">
            <div class="admGrid2">
              <.field
                label={dgettext("ai", "Limit in USD")}
                optional={dgettext("ai", "blank = no limit")}
                error={dgettext("ai", "Between 0.01 and 1,000,000.")}
              >
                <input
                  name="monthlyBudgetUsd"
                  type="number"
                  inputmode="decimal"
                  min="0.01"
                  max="1000000"
                  step="0.01"
                  value={@budget.monthly_limit_usd && js_number(@budget.monthly_limit_usd)}
                  placeholder={dgettext("ai", "No limit")}
                />
              </.field>
              <.field label={dgettext("ai", "Warn at (%)")} error={dgettext("ai", "Between 1 and 100.")}>
                <input
                  name="budgetWarningPercent"
                  type="number"
                  inputmode="numeric"
                  min="1"
                  max="100"
                  step="1"
                  value={@budget.warning_percent}
                  required
                />
              </.field>
            </div>
          </div>
        </.section>

        <.section
          id="system-prompt"
          class="admSection admCollapsible"
          title={dgettext("ai", "Global system prompt")}
          description={
            dgettext("ai", "Base rules for all response drafts. App-specific guidance is maintained under Apps.")
          }
        >
          <:status>
            <%= if @settings && @settings.system_prompt not in [nil, ""] && @settings.system_prompt != @default_prompt do %>
              <.status_pill tone="info">{dgettext("ai", "Customized")}</.status_pill>
            <% else %>
              <.status_pill>{dgettext("ai", "Default")}</.status_pill>
            <% end %>
          </:status>
          <div class="admSectionBody">
            <.field label={dgettext("ai", "System prompt")} class="admVisuallyHiddenLabel">
              <textarea class="admTall" name="systemPrompt" required>{(@settings && @settings.system_prompt not in [nil, ""] && @settings.system_prompt) || @default_prompt}</textarea>
            </.field>
          </div>
        </.section>

        <ReviewRelayWeb.SecurityComponents.step_up_fields
          actor={@current_actor}
          locale={@locale}
          active={@step_up_active}
          hint={dgettext("ai", "Only needed when you enter a new API key; then valid for 10 minutes in this session.")}
        />
        <div class="admSaveBar">
          <span class="admFootNote">{dgettext("ai", "Saves access, cost limit and system prompt.")}</span>
          <button class="button" type="submit">{dgettext("ai", "Save changes")}</button>
        </div>
      </form>

      <form id="privacy-form" phx-submit="privacy_save">
        <.section
          id="ai-privacy"
          class="admSection admCollapsible"
          title={dgettext("ai", "AI privacy filter")}
          description={dgettext("ai", "Masks personal data before review texts are sent to the AI.")}
        >
          <:status>
            <.status_pill :if={@privacy && @privacy.enabled} tone="good">{dgettext("ai", "Active")}</.status_pill>
            <.status_pill :if={!(@privacy && @privacy.enabled)} tone="warn">{dgettext("ai", "Off")}</.status_pill>
          </:status>
          <:footer>
            <button class="button" type="submit">{dgettext("ai", "Save filter")}</button>
          </:footer>
          <div class="admSectionBody">
            <.check_field
              name="enabled"
              label={dgettext("ai", "Privacy filter enabled")}
              checked={!!(@privacy && @privacy.enabled)}
            />
            <fieldset class="admFieldset">
              <legend>{dgettext("ai", "Mask")}</legend>
              <div class="admCheckGrid">
                <.check_field
                  name="redactEmail"
                  label={dgettext("ai", "Email addresses")}
                  checked={!!(@privacy && @privacy.redact_email)}
                />
                <.check_field
                  name="redactPhone"
                  label={dgettext("ai", "Phone numbers")}
                  checked={!!(@privacy && @privacy.redact_phone)}
                />
                <.check_field
                  name="redactOrderIds"
                  label={dgettext("ai", "Order / ticket IDs")}
                  checked={!!(@privacy && @privacy.redact_order_ids)}
                />
                <.check_field
                  name="redactAccountIds"
                  label={dgettext("ai", "Account / customer IDs")}
                  checked={!!(@privacy && @privacy.redact_account_ids)}
                />
              </div>
            </fieldset>
            <.field
              label={dgettext("ai", "Custom patterns")}
              optional={dgettext("ai", "optional")}
              hint={dgettext("ai", "One regular expression per line.")}
            >
              <textarea name="customPatterns" spellcheck="false" class="admMono">{(@privacy && @privacy.custom_patterns) || ""}</textarea>
            </.field>
          </div>
        </.section>
      </form>

      <.section
        id="ai-cost"
        class="admSection admCollapsible"
        title={dgettext("ai", "Model pricing")}
        description={dgettext("ai", "Prices per 1M tokens enable cost estimates and the cost limit.")}
      >
        <:status>
          <%= if @current_price do %>
            <.status_pill tone="good">
              {if length(@cost.prices) == 1,
                do: dgettext("ai", "1 model"),
                else: dgettext("ai", "%{count} models", count: length(@cost.prices))}
            </.status_pill>
          <% else %>
            <.status_pill tone={if @budget.enabled, do: "bad", else: "warn"}>
              {dgettext("ai", "Default model price missing")}
            </.status_pill>
          <% end %>
        </:status>
        <div class="admSectionBody">
          <%= if @cost.prices != [] do %>
            <div class="admTableWrap admBleed">
              <table>
                <thead>
                  <tr>
                    <th>{dgettext("ai", "Model")}</th>
                    <th>Input / 1M</th>
                    <th>Output / 1M</th>
                  </tr>
                </thead>
                <tbody>
                  <tr :for={price <- @cost.prices}>
                    <td class="admMono">
                      {price.model}
                      <%= if price.model == @current_model do %>
                        <.status_pill tone="info">{dgettext("ai", "Default")}</.status_pill>
                      <% end %>
                    </td>
                    <td>${js_number(price.input_per_million_usd)}</td>
                    <td>${js_number(price.output_per_million_usd)}</td>
                  </tr>
                </tbody>
              </table>
            </div>
          <% else %>
            <.empty_state title={dgettext("ai", "No prices stored yet")}>
              {dgettext("ai", "Without a price ReviewRelay cannot estimate costs.")}
            </.empty_state>
          <% end %>
          <form id="price-form" phx-submit="ai_price_save" class="admForm">
            <h3 class="admSubhead">{dgettext("ai", "Add or update price")}</h3>
            <div class="admGrid3">
              <.field label={dgettext("ai", "Model")} error={dgettext("ai", "Please enter a model.")}>
                <input
                  name="model"
                  required
                  placeholder="gpt-…"
                  value={if @current_price, do: nil, else: @current_model}
                  list="openai-model-suggestions"
                  autocomplete="off"
                  spellcheck="false"
                  class="admMono"
                />
              </.field>
              <.field label="Input (USD / 1M)" error={dgettext("ai", "Number ≥ 0")}>
                <input name="inputPrice" type="number" inputmode="decimal" step="0.0001" min="0" required />
              </.field>
              <.field label="Output (USD / 1M)" error={dgettext("ai", "Number ≥ 0")}>
                <input name="outputPrice" type="number" inputmode="decimal" step="0.0001" min="0" required />
              </.field>
            </div>
            <div class="admRowActions">
              <button class="button secondary" type="submit">{dgettext("ai", "Save price")}</button>
            </div>
          </form>
        </div>
      </.section>

      <.section
        id="brand"
        class="admSection admCollapsible"
        title={dgettext("ai", "Brand voice & terminology")}
        description={
          dgettext(
            "ai",
            "Terms, required phrases and tone rules per app that AI drafts and the quality gate follow."
          )
        }
      >
        <:status>
          <.status_pill tone={if @brand != [], do: "good", else: "neutral"}>
            {case length(@brand) do
              0 -> dgettext("ai", "No rules")
              1 -> dgettext("ai", "1 rule")
              n -> dgettext("ai", "%{count} rules", count: n)
            end}
          </.status_pill>
        </:status>
        <div class="admSectionBody admFlush">
          <%= if @brand != [] do %>
            <ul class="admList">
              <li :for={rule <- @brand} class="admRow" id={"brand-#{rule.id}"}>
                <div class="admRowMain">
                  <span class="admRowTitle">
                    {brand_kind(rule.kind)}
                    <.status_pill :if={!rule.enabled}>{dgettext("ai", "Inactive")}</.status_pill>
                  </span>
                  <span class="admRowMeta">{@app_names[rule.app_id]} · {rule_text(rule)}</span>
                </div>
                <div class="admRowActions">
                  <button
                    type="button"
                    class="button danger"
                    phx-click="brand_delete"
                    phx-value-id={rule.id}
                    data-confirm={dgettext("ai", "Delete this brand rule?")}
                  >
                    {dgettext("ai", "Delete")}
                  </button>
                </div>
              </li>
            </ul>
          <% else %>
            <.empty_state title={dgettext("ai", "No brand rules yet")}>
              {dgettext(
                "ai",
                "For example: “membership” instead of “subscription”, or a sentence every response must contain."
              )}
            </.empty_state>
          <% end %>
          <details :if={@apps != []} class="admDisclosure admAdd" open={@brand == []}>
            <summary>
              <span class="admAddLabel">{dgettext("ai", "Add rule")}</span><span class="admChevron" aria-hidden="true"></span>
            </summary>
            <form id="brand-form" phx-submit="brand_save" class="admDisclosureBody">
              <div class="admGrid2">
                <.field label="App">
                  <select name="appId" required>
                    <option :for={app <- @apps} value={app.id}>{app.name}</option>
                  </select>
                </.field>
                <.field label={dgettext("ai", "Rule type")}>
                  <select name="kind">
                    <option :for={kind <- BrandRules.kinds()} value={kind}>{brand_kind(kind)}</option>
                  </select>
                </.field>
                <.field label={dgettext("ai", "Source text")} optional={dgettext("ai", "optional")}>
                  <input name="sourceText" autocomplete="off" />
                </.field>
                <.field label={dgettext("ai", "Preferred replacement")} optional={dgettext("ai", "optional")}>
                  <input name="replacementText" autocomplete="off" />
                </.field>
              </div>
              <.field
                label={dgettext("ai", "Instruction")}
                optional={dgettext("ai", "optional")}
                hint={dgettext("ai", "For tone and fact rules: what the AI should follow.")}
              >
                <textarea name="instruction" rows="2"></textarea>
              </.field>
              <.check_field name="enabled" label={dgettext("ai", "Active")} checked />
              <div class="admRowActions">
                <button class="button" type="submit">{dgettext("ai", "Save rule")}</button>
              </div>
            </form>
          </details>
        </div>
      </.section>

      <.section
        id="style"
        class="admSection admCollapsible"
        title={dgettext("ai", "Learned response style")}
        description={
          dgettext(
            "ai",
            "ReviewRelay suggests style rules based on your edits. Only accepted suggestions are used in new AI drafts."
          )
        }
      >
        <:status>
          <%= cond do %>
            <% @pending_suggestions > 0 -> %>
              <.status_pill tone="warn">
                {count_label(
                  @pending_suggestions,
                  dgettext("ai", "1 open suggestion"),
                  dgettext("ai", "%{count} open suggestions", count: @pending_suggestions)
                )}
              </.status_pill>
            <% @suggestions != [] -> %>
              <.status_pill tone="good">{dgettext("ai", "All decided")}</.status_pill>
            <% true -> %>
          <% end %>
        </:status>
        <div class="admSectionBody admFlush">
          <%= if @suggestions != [] do %>
            <ul class="admList">
              <li :for={s <- Enum.take(@suggestions, 30)} class="admRow" id={"style-#{s.id}"}>
                <div class="admRowMain">
                  <span class="admRowTitle">{s.suggestion}</span>
                  <span class="admRowMeta">
                    {@app_names[s.app_id] || dgettext("ai", "All apps")} · {s.evidence_count || 0} {dgettext(
                      "ai",
                      "evidence items"
                    )}
                  </span>
                </div>
                <%= if s.status == "pending" do %>
                  <div class="admRowActions">
                    <button
                      class="button secondary"
                      type="button"
                      phx-click="style_decide"
                      phx-value-id={s.id}
                      phx-value-status="accepted"
                    >
                      {dgettext("ai", "Accept")}
                    </button>
                    <button
                      class="button ghost"
                      type="button"
                      phx-click="style_decide"
                      phx-value-id={s.id}
                      phx-value-status="rejected"
                    >
                      {dgettext("ai", "Reject")}
                    </button>
                  </div>
                <% else %>
                  <.status_pill tone={if s.status == "accepted", do: "good", else: "neutral"}>
                    {suggestion_status(s.status, @locale)}
                  </.status_pill>
                <% end %>
              </li>
            </ul>
          <% else %>
            <.empty_state title={dgettext("ai", "No style suggestions yet")}>
              {dgettext("ai", "Suggestions appear when team members repeatedly edit AI drafts in similar ways.")}
            </.empty_state>
          <% end %>
        </div>
      </.section>
    </Layouts.settings>
    """
  end
end
