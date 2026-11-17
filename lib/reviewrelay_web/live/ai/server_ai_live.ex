defmodule ReviewRelayWeb.ServerLive.AI do
  @moduledoc """
  Server page `/server/ai`: the AI access the server administrator provides to all tenants
  (`ReviewRelay.AI.ServerAccess`) – provider, key, models, prices and the default monthly cost limit – plus, per
  tenant, whether it may use the server access and which limit applies (`/server/ai/tenants/:id`, opened from the
  tenant list). Every change is confirmed with the password or 2FA code (like the runtime page).
  """
  use ReviewRelayWeb, :live_view

  alias ReviewRelay.AI.{Budget, Models, Providers, ServerAccess}
  alias ReviewRelayWeb.Feedback

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket |> assign(page_title: dgettext("ai", "AI access"), tenant_id: nil, tenant_row: nil, form_nonce: 0) |> load()}
  end

  @impl true
  def handle_params(%{"id" => id}, _uri, socket) do
    socket = socket |> assign(tenant_id: id) |> pick()

    case socket.assigns.tenant_row do
      nil -> raise ReviewRelayWeb.AILive.NotFoundError
      row -> {:noreply, assign(socket, page_title: row.tenant.name)}
    end
  end

  def handle_params(_params, _uri, socket),
    do: {:noreply, socket |> assign(tenant_id: nil, page_title: dgettext("ai", "AI access")) |> pick()}

  # The tenant row of the subpage (`/server/ai/tenants/:id`) from the loaded overview.
  defp pick(%{assigns: %{tenant_id: id, tenants: tenants}} = socket),
    do: assign(socket, tenant_row: id && Enum.find(tenants, &(&1.tenant.id == id)))

  defp load(socket) do
    settings = ServerAccess.settings()
    provider = (settings && settings.provider) || "openai"

    assign(socket,
      settings: settings,
      configured: ServerAccess.configured?(),
      provider: provider,
      api_style: (settings && settings.api_style) || Providers.preset(provider).api_style,
      tenants: ServerAccess.overview(),
      presets: Providers.presets(),
      model_suggestions: Models.suggestions()
    )
  end

  @impl true
  def handle_event("change", params, socket) do
    provider = if params["provider"] in Providers.ids(), do: params["provider"], else: socket.assigns.provider
    api_style = if params["apiStyle"] in Providers.api_styles(), do: params["apiStyle"], else: socket.assigns.api_style
    {:noreply, assign(socket, provider: provider, api_style: api_style)}
  end

  def handle_event("save", params, socket) do
    ReviewRelayWeb.StepUpGuard.run(socket, params, fn socket ->
      result(socket, ServerAccess.save(socket.assigns.current_actor, params))
    end)
  end

  def handle_event("remove_key", params, socket) do
    ReviewRelayWeb.StepUpGuard.run(socket, params, fn socket ->
      result(socket, ServerAccess.remove_key(socket.assigns.current_actor))
    end)
  end

  def handle_event("tenant_save", %{"tenantId" => tenant_id} = params, socket) do
    ReviewRelayWeb.StepUpGuard.run(socket, params, fn socket ->
      result(socket, ServerAccess.save_tenant_policy(socket.assigns.current_actor, tenant_id, params))
    end)
  end

  def handle_event("test", _params, socket) do
    case ServerAccess.test_connection(socket.assigns.current_actor) do
      {:ok, %{model: model, text: text}} ->
        short = String.slice(text, 0, 240)

        {:noreply,
         Feedback.put_success(
           socket,
           {"Verbindungstest erfolgreich.", "Connection test successful."},
           {"Modell: #{model} · Antwort: #{short}", "Model: #{model} · Response: #{short}"}
         )}

      {:error, error} ->
        {:noreply, Feedback.put_error(socket, error, :openai)}
    end
  end

  # A new form id after every successful save: the per-action password confirmation starts empty again.
  defp result(socket, {:ok, message}) do
    {:noreply, socket |> Feedback.put_success(message) |> update(:form_nonce, &(&1 + 1)) |> load() |> pick()}
  end

  defp result(socket, {:error, error}), do: {:noreply, Feedback.put_error(socket, error, :openai)}

  @doc false
  def usd(value, digits \\ 2), do: "$" <> Budget.fixed(if(is_number(value), do: value, else: 0), digits)

  defp number_value(nil), do: nil
  defp number_value(value), do: ReviewRelayWeb.AILive.Settings.js_number(value)

  defp mode_label(:own), do: dgettext("ai", "Own provider")
  defp mode_label(:server), do: dgettext("ai", "Server access")
  defp mode_label(:none), do: dgettext("ai", "No AI access")

  defp limit_label(%{policy: %{limit_mode: "unlimited"}}), do: dgettext("ai", "No limit")
  defp limit_label(%{limit: nil}), do: dgettext("ai", "No limit")

  defp limit_label(%{policy: %{limit_mode: "custom"}, limit: limit}),
    do: dgettext("ai", "%{amount} (custom)", amount: usd(limit))

  defp limit_label(%{limit: limit}), do: dgettext("ai", "%{amount} (default)", amount: usd(limit))

  # "This month: … · Limit on server access: …" of a tenant row.
  defp tenant_meta(row) do
    dgettext("ai", "This month: %{amount}", amount: usd(row.spent_usd, 4)) <>
      " · " <> dgettext("ai", "Limit on server access: %{limit}", limit: limit_label(row))
  end

  attr :row, :map, required: true

  defp tenant_status(assigns) do
    ~H"""
    <.status_pill tone={
      case @row.mode do
        :server -> "info"
        :own -> "good"
        :none -> "neutral"
      end
    }>
      {mode_label(@row.mode)}
    </.status_pill>
    <.status_pill :if={!@row.policy.server_access_allowed} tone="warn">
      {dgettext("ai", "Server access blocked")}
    </.status_pill>
    """
  end

  @impl true
  def render(%{tenant_row: %{}} = assigns) do
    ~H"""
    <Layouts.server
      flash={@flash}
      current_actor={@current_actor}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      main_class="admMain"
    >
      <div class="admContent admSingle">
        <.page_header
          class="admPageHeader"
          title={@tenant_row.tenant.name}
          description={tenant_meta(@tenant_row)}
          back={%{href: ~p"/server/ai", label: dgettext("ai", "AI access"), transition: "back"}}
        >
          <:actions><.tenant_status row={@tenant_row} /></:actions>
        </.page_header>

        <form id={"tenant-ai-form-#{@tenant_row.tenant.id}"} phx-submit="tenant_save" class="admForm admStack">
          <input type="hidden" name="tenantId" value={@tenant_row.tenant.id} />
          <.adm_section id="tenant-ai-access" title={dgettext("ai", "Server access")}>
            <.check_field
              name="serverAccessAllowed"
              label={dgettext("ai", "May use the server access")}
              checked={@tenant_row.policy.server_access_allowed}
            />
          </.adm_section>

          <.adm_section id="tenant-ai-limit" title={dgettext("ai", "Monthly cost limit")}>
            <div class="admGrid2">
              <.field label={dgettext("ai", "Monthly cost limit")}>
                <select name="limitMode">
                  <option value="default" selected={@tenant_row.policy.limit_mode == "default"}>
                    {dgettext("ai", "Default limit")}
                  </option>
                  <option value="custom" selected={@tenant_row.policy.limit_mode == "custom"}>
                    {dgettext("ai", "Custom limit")}
                  </option>
                  <option value="unlimited" selected={@tenant_row.policy.limit_mode == "unlimited"}>
                    {dgettext("ai", "No limit")}
                  </option>
                </select>
              </.field>
              <.field label={dgettext("ai", "Custom limit in USD")} optional={dgettext("ai", "only for “Custom limit”")}>
                <input
                  name="monthlyLimitUsd"
                  type="number"
                  inputmode="decimal"
                  min="0.01"
                  max="1000000"
                  step="0.01"
                  value={number_value(@tenant_row.policy.monthly_limit_usd)}
                />
              </.field>
            </div>
            <ReviewRelayWeb.SecurityComponents.step_up_fields
              actor={@current_actor}
              locale={@locale}
              active={false}
              key={"tenant-#{@form_nonce}"}
              hint={dgettext("ai", "Server changes are confirmed for every action.")}
            />
          </.adm_section>

          <div class="admSaveBar">
            <button class="button" type="submit">{dgettext("ai", "Save")}</button>
          </div>
        </form>
      </div>
    </Layouts.server>
    """
  end

  def render(assigns) do
    ~H"""
    <Layouts.server
      flash={@flash}
      current_actor={@current_actor}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      main_class="admMain"
    >
      <div class="admContent admSingle">
        <.page_header
          class="admPageHeader"
          eyebrow={dgettext("ai", "Server administration")}
          title={dgettext("ai", "AI access")}
          description={
            dgettext(
              "ai",
              "An AI access for all tenants without their own provider. Tenants can still use their own key and provider."
            )
          }
        />

        <div :if={@configured and is_nil(@settings.default_monthly_limit_usd)} class="notice warn" role="status">
          <strong>{dgettext("ai", "No default cost limit")}</strong>
          <p>
            {dgettext(
              "ai",
              "Tenants on the server access can spend without a limit. Costs are billed to the server's key."
            )}
          </p>
        </div>

        <form id="server-ai-form" phx-submit="save" phx-change="change">
          <datalist id="server-model-suggestions">
            <option :for={model <- @model_suggestions} value={model.id}>{model.label}</option>
          </datalist>
          <.adm_section
            id="server-ai-access"
            title={dgettext("ai", "Provider & key")}
            description={
              dgettext(
                "ai",
                "Used by every tenant that has no provider of its own. The key is stored encrypted and never shown again."
              )
            }
          >
            <:status>
              <.status_pill tone={if @configured, do: "good", else: "neutral"}>
                {if @configured, do: dgettext("ai", "Active"), else: dgettext("ai", "Not configured")}
              </.status_pill>
            </:status>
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
              configured={@configured}
              required
              hint={dgettext("ai", "When the provider or URL changes, the key has to be entered again.")}
            />
            <div class="admGrid2">
              <.field
                label={dgettext("ai", "Model for all tenants")}
                hint={dgettext("ai", "Drafts, analyses and translations of the public reply.")}
                error={dgettext("ai", "Please enter a model.")}
              >
                <input
                  name="model"
                  list="server-model-suggestions"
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
                  list="server-model-suggestions"
                  value={@settings && @settings.fast_model}
                  maxlength="120"
                  autocomplete="off"
                  spellcheck="false"
                  class="admMono"
                />
              </.field>
            </div>
          </.adm_section>

          <.adm_section
            id="server-ai-prices"
            title={dgettext("ai", "Prices")}
            description={
              dgettext(
                "ai",
                "USD per 1M tokens. Blank uses the built-in price of a suggested model. Without a price, an active cost limit blocks the calls."
              )
            }
          >
            <div class="admGrid2">
              <.field label={dgettext("ai", "Model: input")} optional={dgettext("ai", "optional")}>
                <input
                  name="modelInputPrice"
                  type="number"
                  inputmode="decimal"
                  min="0"
                  step="0.0001"
                  value={@settings && number_value(@settings.model_input_price)}
                />
              </.field>
              <.field label={dgettext("ai", "Model: output")} optional={dgettext("ai", "optional")}>
                <input
                  name="modelOutputPrice"
                  type="number"
                  inputmode="decimal"
                  min="0"
                  step="0.0001"
                  value={@settings && number_value(@settings.model_output_price)}
                />
              </.field>
              <.field label={dgettext("ai", "Background model: input")} optional={dgettext("ai", "optional")}>
                <input
                  name="fastModelInputPrice"
                  type="number"
                  inputmode="decimal"
                  min="0"
                  step="0.0001"
                  value={@settings && number_value(@settings.fast_model_input_price)}
                />
              </.field>
              <.field label={dgettext("ai", "Background model: output")} optional={dgettext("ai", "optional")}>
                <input
                  name="fastModelOutputPrice"
                  type="number"
                  inputmode="decimal"
                  min="0"
                  step="0.0001"
                  value={@settings && number_value(@settings.fast_model_output_price)}
                />
              </.field>
            </div>
          </.adm_section>

          <.adm_section
            id="server-ai-limit"
            title={dgettext("ai", "Default monthly cost limit")}
            description={
              dgettext(
                "ai",
                "Applies to every tenant on the server access unless you set a different limit below. Tenants see it but cannot change it."
              )
            }
          >
            <div class="admGrid2">
              <.field
                label={dgettext("ai", "Limit in USD")}
                optional={dgettext("ai", "blank = no limit")}
                error={dgettext("ai", "Between 0.01 and 1,000,000.")}
              >
                <input
                  name="defaultMonthlyLimitUsd"
                  type="number"
                  inputmode="decimal"
                  min="0.01"
                  max="1000000"
                  step="0.01"
                  value={
                    if @settings,
                      do: number_value(@settings.default_monthly_limit_usd),
                      else: "10"
                  }
                  placeholder={dgettext("ai", "No limit")}
                />
              </.field>
              <.field label={dgettext("ai", "Warn at (%)")} error={dgettext("ai", "Between 1 and 100.")}>
                <input
                  name="warningPercent"
                  type="number"
                  inputmode="numeric"
                  min="1"
                  max="100"
                  step="1"
                  value={(@settings && @settings.warning_percent) || 80}
                  required
                />
              </.field>
            </div>
            <ReviewRelayWeb.SecurityComponents.step_up_fields
              actor={@current_actor}
              locale={@locale}
              active={false}
              key={"save-#{@form_nonce}"}
              hint={dgettext("ai", "Server changes are confirmed for every action.")}
            />
            <:footer>
              <button :if={@configured} class="button secondary" type="button" phx-click="test" phx-disable-with="…">
                {dgettext("ai", "Test connection")}
              </button>
              <button class="button" type="submit">{dgettext("ai", "Save")}</button>
            </:footer>
          </.adm_section>
        </form>

        <.adm_section
          id="server-ai-tenants"
          title={dgettext("ai", "Tenants")}
          description={
            dgettext(
              "ai",
              "Which tenants may use the server access and which monthly limit applies. Costs of the current UTC month."
            )
          }
          flush
        >
          <%= if @tenants == [] do %>
            <.empty_state title={dgettext("ai", "No tenants yet")}>
              {dgettext("ai", "Tenants appear here once they are created.")}
            </.empty_state>
          <% else %>
            <div class="admList">
              <.link_row
                :for={row <- @tenants}
                id={"tenant-ai-#{row.tenant.id}"}
                navigate={~p"/server/ai/tenants/#{row.tenant.id}"}
              >
                <:title>{row.tenant.name}</:title>
                <:meta>{tenant_meta(row)}</:meta>
                <:status><.tenant_status row={row} /></:status>
              </.link_row>
            </div>
          <% end %>
        </.adm_section>

        <form :if={@configured} id="server-ai-remove" phx-submit="remove_key">
          <.adm_section
            id="server-ai-remove-section"
            tone="danger"
            title={dgettext("ai", "Remove server key")}
            description={
              dgettext(
                "ai",
                "Tenants without their own provider then have no AI access. Their background AI steps pause."
              )
            }
          >
            <ReviewRelayWeb.SecurityComponents.step_up_fields
              actor={@current_actor}
              locale={@locale}
              active={false}
              key={"remove-#{@form_nonce}"}
              hint={dgettext("ai", "Server changes are confirmed for every action.")}
            />
            <:footer>
              <button
                class="button danger"
                type="submit"
                data-confirm={dgettext("ai", "Remove the server's AI key?")}
              >
                {dgettext("ai", "Remove key")}
              </button>
            </:footer>
          </.adm_section>
        </form>
      </div>
    </Layouts.server>
    """
  end
end
