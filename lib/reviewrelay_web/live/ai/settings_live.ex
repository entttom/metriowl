defmodule ReviewRelayWeb.AILive.Settings do
  @moduledoc """
  AI settings (port of `src/app/openai/page.tsx`). `/openai` is the overview (cost tiles, notices and one row per
  topic); each topic opens its own page:

    * `/openai/access` – AI access (the server administrator's access or an own OpenAI-compatible provider) with
      model, cost limit and system prompt. One page, because `save_openai` always saves all of these fields together
      (a blank system prompt or limit would reset them).
    * `/openai/privacy` – AI privacy filter (`privacy_save`)
    * `/openai/pricing` – model prices (`ai_price_save`)
    * `/openai/brand` – brand voice rules (`brand_save`, `brand_delete`)
    * `/openai/style` – learned response style (`style_decide`)

  Saving stays on the topic's page. Admins only (live session `:tenant_admin`); every write runs as the admin actor
  through Ash policies.
  """
  use ReviewRelayWeb, :live_view

  alias ReviewRelay.AI.{
    Access,
    BrandRules,
    Budget,
    Feedback,
    Models,
    OpenAI,
    Privacy,
    Providers,
    ServerAccess,
    StyleLearning,
    Usage
  }

  alias ReviewRelayWeb.{Format, UILabels}

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, dgettext("ai", "AI & OpenAI"))
     |> assign(:demo_mode, ReviewRelay.DemoMode.enabled?())
     |> ReviewRelayWeb.StepUpGuard.assign_state()
     |> load()}
  end

  @impl true
  def handle_params(_params, _uri, socket),
    do: {:noreply, assign(socket, :page_title, page_title(socket.assigns.live_action))}

  defp page_title(:access), do: dgettext("ai", "Access, cost limit & system prompt")
  defp page_title(:privacy), do: dgettext("ai", "AI privacy filter")
  defp page_title(:pricing), do: dgettext("ai", "Model pricing")
  defp page_title(:brand), do: dgettext("ai", "Brand voice & terminology")
  defp page_title(:style), do: dgettext("ai", "Learned response style")
  defp page_title(_index), do: dgettext("ai", "AI & OpenAI")

  # The page a save returns to: the topic's own page.
  defp page_path(:access), do: ~p"/openai/access"
  defp page_path(:privacy), do: ~p"/openai/privacy"
  defp page_path(:pricing), do: ~p"/openai/pricing"
  defp page_path(:brand), do: ~p"/openai/brand"
  defp page_path(:style), do: ~p"/openai/style"
  defp page_path(_index), do: ~p"/openai"

  defp load(socket) do
    actor = socket.assigns.current_actor
    tenant_id = actor.tenant_id
    opts = ReviewRelay.Tenancy.opts(actor)
    settings = Ash.get!(ReviewRelay.AI.OpenaiSetting, 1, Keyword.put(opts, :not_found_error?, false))
    mode = Access.mode_for(settings, tenant_id)
    server_available = ServerAccess.available?(tenant_id)
    server = if server_available, do: ServerAccess.settings()
    budget = Budget.status(tenant_id)
    cost = Usage.cost_dashboard(actor)

    current_model =
      if mode == :server, do: server.model, else: (settings && settings.model) || Models.default_model()

    current_price = Budget.model_price(tenant_id, current_model, mode)
    provider = (settings && settings.provider) || "openai"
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
      mode: mode,
      access_mode: initial_access_mode(settings, server_available),
      server_available: server_available,
      server: server,
      own_key: settings != nil and settings.api_key_encrypted not in [nil, ""],
      provider: provider,
      api_style: (settings && settings.api_style) || Providers.preset(provider).api_style,
      presets: Providers.presets(),
      budget: budget,
      cost: cost,
      current_model: current_model,
      current_price: current_price,
      pct: pct,
      own_budget: Budget.tenant_config(tenant_id),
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

  defp initial_access_mode(%{access_mode: "server"}, _available), do: "server"
  defp initial_access_mode(nil, true), do: "server"
  defp initial_access_mode(_settings, _available), do: "own"

  # -- events ---------------------------------------------------------------------------------------------------------

  @impl true
  def handle_event("form_change", params, socket) do
    a = socket.assigns
    access_mode = if params["accessMode"] in ["own", "server"], do: params["accessMode"], else: a.access_mode
    provider = if params["provider"] in Providers.ids(), do: params["provider"], else: a.provider

    api_style =
      cond do
        params["apiStyle"] in Providers.api_styles() and provider == "custom" -> params["apiStyle"]
        provider != a.provider -> Providers.preset(provider).api_style
        true -> a.api_style
      end

    {:noreply, assign(socket, access_mode: access_mode, provider: provider, api_style: api_style)}
  end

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
     |> push_navigate(to: page_path(socket.assigns.live_action))}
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

  defp custom_prompt?(settings, default_prompt),
    do: settings != nil and settings.system_prompt not in [nil, ""] and settings.system_prompt != default_prompt

  defp join_meta(parts), do: parts |> Enum.filter(&(is_binary(&1) and &1 != "")) |> Enum.join(" · ")

  # "OpenAI · gpt-5.4 · Limit $20.00 · Custom system prompt"
  defp access_meta(assigns) do
    provider =
      case assigns.mode do
        :server -> Providers.preset(assigns.server.provider).label
        :own -> Providers.preset(assigns.provider).label
        :none -> dgettext("ai", "No AI access set up yet")
      end

    limit =
      if assigns.budget.enabled,
        do: dgettext("ai", "Limit %{limit}", limit: usd(assigns.budget.monthly_limit_usd)),
        else: dgettext("ai", "No limit")

    prompt =
      if custom_prompt?(assigns.settings, assigns.default_prompt),
        do: dgettext("ai", "Custom system prompt"),
        else: dgettext("ai", "Default system prompt")

    join_meta([provider, assigns.mode != :none && assigns.current_model, limit, prompt])
  end

  # "Masks: Email addresses, Phone numbers · 2 custom patterns"
  defp privacy_meta(privacy) do
    if privacy && privacy.enabled do
      masked =
        [
          {privacy.redact_email, dgettext("ai", "Email addresses")},
          {privacy.redact_phone, dgettext("ai", "Phone numbers")},
          {privacy.redact_order_ids, dgettext("ai", "Order / ticket IDs")},
          {privacy.redact_account_ids, dgettext("ai", "Account / customer IDs")}
        ]
        |> Enum.filter(&elem(&1, 0))
        |> Enum.map(&elem(&1, 1))

      patterns =
        (privacy.custom_patterns || "") |> String.split("\n") |> Enum.count(&(String.trim(&1) != ""))

      case join_meta([
             masked != [] && dgettext("ai", "Masks: %{items}", items: Enum.join(masked, ", ")),
             patterns > 0 &&
               count_label(
                 patterns,
                 dgettext("ai", "1 custom pattern"),
                 dgettext("ai", "%{count} custom patterns", count: patterns)
               )
           ]) do
        "" -> dgettext("ai", "Nothing selected to mask")
        meta -> meta
      end
    else
      dgettext("ai", "Masks personal data before review texts are sent to the AI.")
    end
  end

  # "3 models · gpt-5.4: Input $1.25 · Output $10"
  defp pricing_meta(assigns) do
    count =
      case length(assigns.cost.prices) do
        0 -> dgettext("ai", "No prices stored yet")
        1 -> dgettext("ai", "1 model")
        n -> dgettext("ai", "%{count} models", count: n)
      end

    default =
      if assigns.current_price,
        do:
          "#{assigns.current_model}: Input $#{js_number(assigns.current_price.input)} · Output $#{js_number(assigns.current_price.output)}",
        else: dgettext("ai", "No price for %{model}", model: assigns.current_model)

    join_meta([count, default])
  end

  # "Pulse, Habit · 1 inactive"
  defp brand_meta(%{brand: []}),
    do:
      dgettext(
        "ai",
        "For example: “membership” instead of “subscription”, or a sentence every response must contain."
      )

  defp brand_meta(%{brand: brand, app_names: app_names}) do
    apps = brand |> Enum.map(&app_names[&1.app_id]) |> Enum.reject(&is_nil/1) |> Enum.uniq() |> Enum.join(", ")
    inactive = Enum.count(brand, &(!&1.enabled))
    join_meta([apps, inactive > 0 && dgettext("ai", "%{count} inactive", count: inactive)])
  end

  defp style_meta([]),
    do: dgettext("ai", "Suggestions appear when team members repeatedly edit AI drafts in similar ways.")

  defp style_meta(suggestions),
    do:
      dgettext("ai", "Accepted: %{accepted} of %{total}",
        accepted: Enum.count(suggestions, &(&1.status == "accepted")),
        total: length(suggestions)
      )

  defp back, do: %{href: ~p"/openai", label: dgettext("ai", "AI & OpenAI")}

  # -- status pills ---------------------------------------------------------------------------------------------------

  attr :mode, :atom, required: true
  attr :own_label, :string, required: true

  defp access_status(assigns) do
    ~H"""
    <.status_pill tone={if @mode != :none, do: "good", else: "neutral"}>
      {case @mode do
        :server -> dgettext("ai", "Server access")
        :own -> @own_label
        :none -> dgettext("ai", "Not configured")
      end}
    </.status_pill>
    """
  end

  attr :privacy, :any, required: true

  defp privacy_status(assigns) do
    ~H"""
    <.status_pill :if={@privacy && @privacy.enabled} tone="good">{dgettext("ai", "Active")}</.status_pill>
    <.status_pill :if={!(@privacy && @privacy.enabled)} tone="warn">{dgettext("ai", "Off")}</.status_pill>
    """
  end

  attr :current_price, :any, required: true
  attr :prices, :list, required: true
  attr :budget, :map, required: true

  defp pricing_status(assigns) do
    ~H"""
    <%= if @current_price do %>
      <.status_pill tone="good">
        {if length(@prices) == 1,
          do: dgettext("ai", "1 model"),
          else: dgettext("ai", "%{count} models", count: length(@prices))}
      </.status_pill>
    <% else %>
      <.status_pill tone={if @budget.enabled, do: "bad", else: "warn"}>
        {dgettext("ai", "Default model price missing")}
      </.status_pill>
    <% end %>
    """
  end

  attr :brand, :list, required: true

  defp brand_status(assigns) do
    ~H"""
    <.status_pill tone={if @brand != [], do: "good", else: "neutral"}>
      {case length(@brand) do
        0 -> dgettext("ai", "No rules")
        1 -> dgettext("ai", "1 rule")
        n -> dgettext("ai", "%{count} rules", count: n)
      end}
    </.status_pill>
    """
  end

  attr :pending, :integer, required: true
  attr :suggestions, :list, required: true

  defp style_status(assigns) do
    ~H"""
    <%= cond do %>
      <% @pending > 0 -> %>
        <.status_pill tone="warn">
          {count_label(
            @pending,
            dgettext("ai", "1 open suggestion"),
            dgettext("ai", "%{count} open suggestions", count: @pending)
          )}
        </.status_pill>
      <% @suggestions != [] -> %>
        <.status_pill tone="good">{dgettext("ai", "All decided")}</.status_pill>
      <% true -> %>
        <.status_pill>{dgettext("ai", "No suggestions")}</.status_pill>
    <% end %>
    """
  end

  attr :demo_mode, :boolean, required: true

  defp demo_notice(assigns) do
    ~H"""
    <p :if={@demo_mode} class="notice info" id="demo-ai-notice">
      {dgettext(
        "ai",
        "Demo mode: all AI features are answered by the free demo AI. No AI provider is called and no costs arise; own providers and API keys cannot be saved."
      )}
    </p>
    """
  end

  attr :suggestions, :list, required: true

  defp model_datalist(assigns) do
    ~H"""
    <datalist id="openai-model-suggestions">
      <option :for={model <- @suggestions} value={model.id}>{model.label}</option>
    </datalist>
    """
  end

  # -- render ---------------------------------------------------------------------------------------------------------

  @impl true
  def render(%{live_action: :access} = assigns) do
    ~H"""
    <Layouts.settings
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      title={dgettext("ai", "Access, cost limit & system prompt")}
      description={
        dgettext(
          "ai",
          "Which AI access response drafts use, the monthly cost limit and the base rules for all drafts."
        )
      }
      back={back()}
    >
      <.demo_notice demo_mode={@demo_mode} />

      <form class="admForm admStack" id="openai-form" phx-submit="save_openai" phx-change="form_change">
        <.model_datalist suggestions={@model_suggestions} />
        <.adm_section
          id="access"
          title={dgettext("ai", "AI access & model")}
          description={
            dgettext(
              "ai",
              "Use the server's AI access or your own OpenAI-compatible provider (OpenAI, Anthropic, OpenRouter or a custom URL)."
            )
          }
        >
          <:status>
            <.access_status mode={@mode} own_label={dgettext("ai", "Own provider")} />
          </:status>
          <fieldset class="admFieldset">
            <legend>{dgettext("ai", "Access")}</legend>
            <label class="admCheck">
              <input
                type="radio"
                name="accessMode"
                value="server"
                checked={@access_mode == "server"}
                disabled={!@server_available}
              />
              <span>
                <span class="admCheckLabel">{dgettext("ai", "Server access")}</span>
                <small class="fieldHint admHint">
                  {if @server_available,
                    do: dgettext("ai", "Provided by the server administrator. Model and cost limit are set there."),
                    else: dgettext("ai", "Not available: the server administrator has not set it up or released it.")}
                </small>
              </span>
            </label>
            <label class="admCheck">
              <input type="radio" name="accessMode" value="own" checked={@access_mode == "own"} />
              <span>
                <span class="admCheckLabel">{dgettext("ai", "Own provider")}</span>
                <small class="fieldHint admHint">
                  {dgettext("ai", "Your own key, model and cost limit. Costs are billed to your provider account.")}
                </small>
              </span>
            </label>
          </fieldset>

          <%= if @access_mode == "server" do %>
            <.fact_list
              :if={@server}
              items={[
                {dgettext("ai", "Provider"), Providers.preset(@server.provider).label},
                {dgettext("ai", "Model"), @server.model},
                {dgettext("ai", "Model for background tasks"), @server.fast_model || @server.model},
                {dgettext("ai", "Monthly cost limit"),
                 if(@budget.source == :server and @budget.enabled,
                   do: usd(@budget.monthly_limit_usd),
                   else: dgettext("ai", "No limit")
                 )}
              ]}
            />
            <p class="admFootNote">
              {dgettext(
                "ai",
                "Review texts are sent to the server administrator's provider account. The AI privacy filter still applies."
              )}
            </p>
          <% else %>
            <.field label={dgettext("ai", "Provider")}>
              <select name="provider">
                <option :for={preset <- @presets} value={preset.id} selected={preset.id == @provider}>
                  {preset.label}
                </option>
              </select>
            </.field>
            <%= if @provider == "custom" do %>
              <div class="admGrid2">
                <.field
                  label={dgettext("ai", "Base URL")}
                  hint={dgettext("ai", "HTTPS, e.g. https://api.example.com/v1")}
                  error={dgettext("ai", "Please enter a valid HTTPS URL.")}
                >
                  <input
                    name="baseUrl"
                    type="url"
                    required
                    value={@settings && @settings.provider == "custom" && @settings.base_url}
                    placeholder="https://…/v1"
                    autocomplete="off"
                    spellcheck="false"
                    class="admMono"
                  />
                </.field>
                <.field label={dgettext("ai", "API style")}>
                  <select name="apiStyle">
                    <option value="chat_completions" selected={@api_style == "chat_completions"}>
                      Chat Completions (/chat/completions)
                    </option>
                    <option value="responses" selected={@api_style == "responses"}>Responses (/responses)</option>
                  </select>
                </.field>
              </div>
            <% else %>
              <p class="admFootNote">
                {dgettext("ai", "Endpoint:")} <span class="admMono">{Providers.preset(@provider).base_url}</span>
              </p>
            <% end %>
            <.secret_field
              locale={@locale}
              label={dgettext("ai", "API key")}
              name="apiKey"
              configured={@own_key}
              required
              placeholder="sk-…"
              hint={dgettext("ai", "When the provider or URL changes, the key has to be entered again.")}
            />
            <div class="admGrid2">
              <.field
                label={dgettext("ai", "Default model")}
                hint={dgettext("ai", "Type for suggestions. Apps can override the model individually.")}
                error={dgettext("ai", "Please enter a model.")}
              >
                <input
                  name="model"
                  list="openai-model-suggestions"
                  value={(@settings && @settings.model) || Models.default_model()}
                  required
                  maxlength="120"
                  autocomplete="off"
                  spellcheck="false"
                  class="admMono"
                />
              </.field>
              <.field
                label={dgettext("ai", "Model for background tasks")}
                optional={dgettext("ai", "blank = same model")}
                hint={dgettext("ai", "Spam check, classification, translations and quality checks.")}
              >
                <input
                  name="fastModel"
                  list="openai-model-suggestions"
                  value={@settings && @settings.fast_model}
                  maxlength="120"
                  autocomplete="off"
                  spellcheck="false"
                  class="admMono"
                />
              </.field>
            </div>
          <% end %>
        </.adm_section>

        <.adm_section
          id="budget"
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
          <%= if @access_mode == "server" do %>
            <p>
              {if @budget.source == :server and @budget.enabled,
                do:
                  dgettext(
                    "ai",
                    "On the server access the server administrator sets the limit: %{limit} per month. You cannot change it here.",
                    limit: usd(@budget.monthly_limit_usd)
                  ),
                else:
                  dgettext(
                    "ai",
                    "On the server access the server administrator sets the limit. There is currently no limit for this tenant."
                  )}
            </p>
          <% else %>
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
                  value={@own_budget.limit && js_number(@own_budget.limit)}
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
                  value={@own_budget.warning_percent}
                  required
                />
              </.field>
            </div>
          <% end %>
        </.adm_section>

        <.adm_section
          id="system-prompt"
          title={dgettext("ai", "Global system prompt")}
          description={
            dgettext("ai", "Base rules for all response drafts. App-specific guidance is maintained under Apps.")
          }
        >
          <:status>
            <%= if custom_prompt?(@settings, @default_prompt) do %>
              <.status_pill tone="info">{dgettext("ai", "Customized")}</.status_pill>
            <% else %>
              <.status_pill>{dgettext("ai", "Default")}</.status_pill>
            <% end %>
          </:status>
          <.field label={dgettext("ai", "System prompt")} class="admVisuallyHiddenLabel">
            <textarea class="admTall" name="systemPrompt" required>{(@settings && @settings.system_prompt not in [nil, ""] && @settings.system_prompt) || @default_prompt}</textarea>
          </.field>
        </.adm_section>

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
    </Layouts.settings>
    """
  end

  def render(%{live_action: :privacy} = assigns) do
    ~H"""
    <Layouts.settings
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      title={dgettext("ai", "AI privacy filter")}
      description={dgettext("ai", "Masks personal data before review texts are sent to the AI.")}
      back={back()}
    >
      <form id="privacy-form" phx-submit="privacy_save" class="admForm admStack">
        <.adm_section id="ai-privacy" title={dgettext("ai", "Masking")}>
          <:status><.privacy_status privacy={@privacy} /></:status>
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
        </.adm_section>

        <div class="admSaveBar">
          <button class="button" type="submit">{dgettext("ai", "Save filter")}</button>
        </div>
      </form>
    </Layouts.settings>
    """
  end

  def render(%{live_action: :pricing} = assigns) do
    ~H"""
    <Layouts.settings
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      title={dgettext("ai", "Model pricing")}
      description={dgettext("ai", "Prices per 1M tokens enable cost estimates and the cost limit.")}
      back={back()}
    >
      <.model_datalist suggestions={@model_suggestions} />

      <.adm_section id="ai-cost" title={dgettext("ai", "Stored prices")}>
        <:status>
          <.pricing_status current_price={@current_price} prices={@cost.prices} budget={@budget} />
        </:status>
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
      </.adm_section>

      <form id="price-form" phx-submit="ai_price_save" class="admForm">
        <.adm_section id="ai-price-add" title={dgettext("ai", "Add or update price")}>
          <:footer>
            <button class="button secondary" type="submit">{dgettext("ai", "Save price")}</button>
          </:footer>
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
        </.adm_section>
      </form>
    </Layouts.settings>
    """
  end

  def render(%{live_action: :brand} = assigns) do
    ~H"""
    <Layouts.settings
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      title={dgettext("ai", "Brand voice & terminology")}
      description={
        dgettext(
          "ai",
          "Terms, required phrases and tone rules per app that AI drafts and the quality gate follow."
        )
      }
      back={back()}
    >
      <.adm_section id="brand" flush title={dgettext("ai", "Rules")}>
        <:status><.brand_status brand={@brand} /></:status>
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
        <details
          :if={@apps != []}
          id="brand-add"
          class="admDisclosure admAdd"
          phx-mounted={JS.ignore_attributes("open")}
          open={@brand == []}
        >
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
      </.adm_section>
    </Layouts.settings>
    """
  end

  def render(%{live_action: :style} = assigns) do
    ~H"""
    <Layouts.settings
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      title={dgettext("ai", "Learned response style")}
      description={
        dgettext(
          "ai",
          "ReviewRelay suggests style rules based on your edits. Only accepted suggestions are used in new AI drafts."
        )
      }
      back={back()}
    >
      <.adm_section id="style" flush title={dgettext("ai", "Suggestions")}>
        <:status><.style_status pending={@pending_suggestions} suggestions={@suggestions} /></:status>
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
      </.adm_section>
    </Layouts.settings>
    """
  end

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
        <.access_status mode={@mode} own_label={dgettext("ai", "Connected")} />
      </:actions>

      <.demo_notice demo_mode={@demo_mode} />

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
            Input ${js_number(@current_price.input)} · Output ${js_number(@current_price.output)} {dgettext(
              "ai",
              "per 1M tokens"
            )}
          </small>
          <small :if={@mode == :server}>{dgettext("ai", "Set by the server administrator")}</small>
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
        <p :if={@mode == :server}>
          {dgettext(
            "ai",
            "The server administrator has not stored a price for the server model. While the cost limit is active, ReviewRelay blocks calls without a price. Please contact the server administrator."
          )}
        </p>
        <p :if={@mode != :server}>
          {dgettext(
            "ai",
            "No price is stored for the default model. While a cost limit is active, ReviewRelay blocks calls without a price."
          )}
          <.link class="link" id="add-price-link" navigate={~p"/openai/pricing"} data-nav-transition="forward">
            {dgettext("ai", "Add one under “Model pricing”")}
          </.link>
        </p>
      </div>
      <div :if={(@mode == :none and @settings) && @settings.access_mode == "server"} class="notice bad" role="alert">
        <strong>{dgettext("ai", "Server access not available")}</strong>
        <p>
          {dgettext(
            "ai",
            "This tenant is set to the server's AI access, but the server administrator has not configured it or has not released it for this tenant. AI features are paused. Set up your own provider or contact the server administrator."
          )}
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
        <p :if={@budget.source == :server}>
          {if @budget.exceeded,
            do:
              dgettext(
                "ai",
                "The server administrator set this limit. AI drafts, translations and background AI steps are paused until the next UTC calendar month. To raise the limit, contact the server administrator, or set up your own provider."
              ),
            else:
              dgettext(
                "ai",
                "The server administrator set this limit. When it is reached, AI features pause until the next UTC calendar month."
              )}
        </p>
      </div>

      <.adm_section
        id="ai-topics"
        flush
        title={dgettext("ai", "Settings")}
        description={dgettext("ai", "Open a topic to change it.")}
      >
        <div class="admList">
          <.link_row id="topic-access" navigate={~p"/openai/access"}>
            <:title>{dgettext("ai", "Access, cost limit & system prompt")}</:title>
            <:meta>{access_meta(assigns)}</:meta>
            <:status><.access_status mode={@mode} own_label={dgettext("ai", "Own provider")} /></:status>
          </.link_row>
          <.link_row id="topic-privacy" navigate={~p"/openai/privacy"}>
            <:title>{dgettext("ai", "AI privacy filter")}</:title>
            <:meta>{privacy_meta(@privacy)}</:meta>
            <:status><.privacy_status privacy={@privacy} /></:status>
          </.link_row>
          <.link_row id="topic-pricing" navigate={~p"/openai/pricing"}>
            <:title>{dgettext("ai", "Model pricing")}</:title>
            <:meta>{pricing_meta(assigns)}</:meta>
            <:status>
              <.pricing_status current_price={@current_price} prices={@cost.prices} budget={@budget} />
            </:status>
          </.link_row>
          <.link_row id="topic-brand" navigate={~p"/openai/brand"}>
            <:title>{dgettext("ai", "Brand voice & terminology")}</:title>
            <:meta>{brand_meta(assigns)}</:meta>
            <:status><.brand_status brand={@brand} /></:status>
          </.link_row>
          <.link_row id="topic-style" navigate={~p"/openai/style"}>
            <:title>{dgettext("ai", "Learned response style")}</:title>
            <:meta>{style_meta(@suggestions)}</:meta>
            <:status><.style_status pending={@pending_suggestions} suggestions={@suggestions} /></:status>
          </.link_row>
        </div>
      </.adm_section>
    </Layouts.settings>
    """
  end
end
