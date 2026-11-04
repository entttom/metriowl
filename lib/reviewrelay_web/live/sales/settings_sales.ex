defmodule ReviewRelayWeb.SettingsLive.Sales do
  @moduledoc """
  `/settings/sales` (admins): sales data sources (App Store Connect connection + vendor number), role guidance, access
  check per report type, sync status and freshness, manual resync, the explicit "request Analytics reports" action,
  disconnect and delete-all-data (danger zone, step-up), financial access management and a link to the alert rules.

  The page never shows credentials: the connection is referenced by name only. Mutations go through
  `ReviewRelay.Sales.Sources` / `Sales.Access`, which authorise and audit them; `StepUpGuard` protects disconnect, data
  deletion and financial access changes.
  """
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.ReviewsLive.Helpers, only: [result: 2]

  alias ReviewRelay.Accounts.User
  alias ReviewRelay.{Actor, Tenancy, UserError}
  alias ReviewRelay.Reviews.Connections
  alias ReviewRelay.Sales.{Access, Sources}
  alias ReviewRelayWeb.{Format, StepUpGuard}
  alias ReviewRelayWeb.SecurityComponents

  @report_types ~w(sales subscriptions finance analytics)
  @max_resync_days 365

  @impl true
  def mount(_params, _session, socket) do
    if Actor.admin?(socket.assigns.current_actor) do
      {:ok,
       socket
       |> assign(page_title: dgettext("sales", "Sales data (Apple)"), connect_errors: %{})
       |> StepUpGuard.assign_state()
       |> load()}
    else
      {:ok, push_navigate(socket, to: "/")}
    end
  end

  defp load(socket) do
    actor = socket.assigns.current_actor
    grants = grants(actor)
    granted_ids = MapSet.new(grants, & &1.user_id)

    assign(socket,
      sources: Sources.list(actor),
      statuses: Map.new(Sources.status(actor), &{&1.source.id, &1}),
      connections: actor |> Connections.list() |> Enum.filter(& &1.enabled),
      grants: grants,
      candidates:
        actor
        |> users()
        |> Enum.reject(&(&1.role == "admin" or MapSet.member?(granted_ids, &1.id)))
    )
  end

  defp grants(actor) do
    case Access.list_grants(actor) do
      {:ok, grants} -> grants
      _ -> []
    end
  end

  defp users(actor) do
    User |> Ash.Query.sort(display_name: :asc) |> Ash.read!(Tenancy.opts(actor))
  rescue
    _ -> []
  end

  # ------------------------------------------------------------------------------------------------ events

  @impl true
  def handle_event("connect", params, socket) do
    case connect_attrs(params) do
      {:ok, attrs} ->
        {:noreply,
         socket
         |> source_result(Sources.connect(actor(socket), attrs), :connected)
         |> assign(connect_errors: %{})
         |> load()}

      {:error, errors} ->
        {:noreply,
         socket
         |> assign(connect_errors: errors)
         |> put_flash(:error, dgettext("sales", "Please check the highlighted fields."))}
    end
  end

  def handle_event("update_source", %{"source_id" => id} = params, socket) do
    attrs = Map.merge(toggle_attrs(params), history_attr(params))
    {:noreply, socket |> source_result(Sources.update(actor(socket), id, attrs), :updated) |> load()}
  end

  def handle_event("check_access", %{"id" => id}, socket) do
    socket =
      case Sources.check_access(actor(socket), id) do
        {:ok, _caps} ->
          put_flash(socket, :info, dgettext("sales", "Access checked. The result is shown per report type."))

        error ->
          result(socket, error)
      end

    {:noreply, load(socket)}
  end

  def handle_event("resync", %{"source_id" => id} = params, socket) do
    socket =
      case resync_range(params) do
        {:ok, from, to} ->
          case Sources.request_resync(actor(socket), id, from, to) do
            :ok -> put_flash(socket, :info, dgettext("sales", "Re-import requested. It runs with the next sync pass."))
            error -> result(socket, error)
          end

        {:error, message} ->
          put_flash(socket, :error, message)
      end

    {:noreply, load(socket)}
  end

  # Creating Analytics report requests is the only write at Apple and needs the Admin role there, so it is explicit.
  # The domain function is optional in the contract: without it the page says so instead of failing.
  def handle_event("request_analytics", %{"id" => id}, socket) do
    mod = sources_module()

    socket =
      if Code.ensure_loaded?(mod) and function_exported?(mod, :request_analytics, 2) do
        case mod.request_analytics(actor(socket), id) do
          ok when ok == :ok or (is_tuple(ok) and elem(ok, 0) == :ok) ->
            put_flash(
              socket,
              :info,
              dgettext("sales", "Analytics reports requested. Apple delivers the first data after one or two days.")
            )

          error ->
            result(socket, error)
        end
      else
        result(socket, {:error, UserError.new("noch nicht verfügbar", "not available yet")})
      end

    {:noreply, load(socket)}
  end

  def handle_event("disconnect", %{"source_id" => id} = params, socket) do
    StepUpGuard.run(socket, params, fn socket ->
      socket =
        case Sources.disconnect(actor(socket), id) do
          :ok -> put_flash(socket, :info, dgettext("sales", "The source was disconnected. Imported data is kept."))
          error -> result(socket, error)
        end

      {:noreply, load(socket)}
    end)
  end

  def handle_event("purge", %{"source_id" => id} = params, socket) do
    StepUpGuard.run(socket, params, fn socket ->
      socket =
        case Sources.purge(actor(socket), id) do
          :ok -> put_flash(socket, :info, dgettext("sales", "The source and all of its imported data were deleted."))
          error -> result(socket, error)
        end

      {:noreply, load(socket)}
    end)
  end

  def handle_event("grant", %{"user_id" => user_id} = params, socket) when user_id != "" do
    StepUpGuard.run(socket, params, fn socket ->
      socket =
        case Access.grant(actor(socket), user_id) do
          {:ok, _} -> put_flash(socket, :info, dgettext("sales", "Financial access granted."))
          error -> result(socket, error)
        end

      {:noreply, load(socket)}
    end)
  end

  def handle_event("grant", _params, socket),
    do: {:noreply, put_flash(socket, :error, dgettext("sales", "Choose a person first."))}

  def handle_event("revoke", %{"user_id" => user_id} = params, socket) do
    StepUpGuard.run(socket, params, fn socket ->
      socket =
        case Access.revoke(actor(socket), user_id) do
          :ok -> put_flash(socket, :info, dgettext("sales", "Financial access withdrawn."))
          error -> result(socket, error)
        end

      {:noreply, load(socket)}
    end)
  end

  defp actor(socket), do: socket.assigns.current_actor

  # `Sources.request_analytics/2` is optional in the contract (see the event); a variable keeps the compiler quiet.
  defp sources_module, do: Module.concat([ReviewRelay, Sales, Sources])

  defp source_result(socket, {:ok, _source}, :connected),
    do:
      put_flash(socket, :info, dgettext("sales", "Source connected. The first import starts with the next sync pass."))

  defp source_result(socket, {:ok, _source}, :updated),
    do: put_flash(socket, :info, dgettext("sales", "Settings saved."))

  defp source_result(socket, error, _what), do: result(socket, error)

  # ------------------------------------------------------------------------------------------------ parsing

  defp connect_attrs(params) do
    connection_id = String.trim(params["connection_id"] || "")
    vendor = String.trim(params["vendor_number"] || "")
    history = parse_date(params["history_from"])

    errors =
      %{}
      |> put_if(connection_id == "", :connection_id, dgettext("sales", "Choose an App Store Connect connection."))
      |> put_if(
        not Regex.match?(~r/\A\d{4,12}\z/, vendor),
        :vendor_number,
        dgettext("sales", "The vendor number consists of digits only (4 to 12).")
      )
      |> put_if(
        params["history_from"] not in [nil, ""] and history == nil,
        :history_from,
        dgettext("sales", "Enter a valid date.")
      )

    if errors == %{} do
      attrs =
        %{
          connection_id: connection_id,
          vendor_number: vendor,
          name: String.trim(params["name"] || ""),
          sales_enabled: truthy(params["sales_enabled"]),
          subscriptions_enabled: truthy(params["subscriptions_enabled"]),
          finance_enabled: truthy(params["finance_enabled"]),
          analytics_enabled: truthy(params["analytics_enabled"])
        }
        |> Map.reject(fn {_k, v} -> v == "" end)
        |> then(&if(history, do: Map.put(&1, :history_from, history), else: &1))

      {:ok, attrs}
    else
      {:error, errors}
    end
  end

  defp toggle_attrs(params) do
    %{
      enabled: truthy(params["enabled"]),
      sales_enabled: truthy(params["sales_enabled"]),
      subscriptions_enabled: truthy(params["subscriptions_enabled"]),
      finance_enabled: truthy(params["finance_enabled"]),
      analytics_enabled: truthy(params["analytics_enabled"])
    }
  end

  defp history_attr(params) do
    case parse_date(params["history_from"]) do
      nil -> %{}
      date -> %{history_from: date}
    end
  end

  defp resync_range(params) do
    today = ReviewRelay.Sales.Filters.pacific_today()

    with from when not is_nil(from) <- parse_date(params["from"]),
         to when not is_nil(to) <- parse_date(params["to"]) do
      {from, to} = if Date.compare(from, to) == :gt, do: {to, from}, else: {from, to}

      cond do
        Date.compare(to, today) != :lt ->
          {:error, dgettext("sales", "Apple has no report for today. Choose days up to yesterday (PT).")}

        Date.diff(today, from) > @max_resync_days ->
          {:error,
           dgettext("sales", "Apple keeps daily reports for one year. Choose a start date within the last 365 days.")}

        true ->
          {:ok, from, to}
      end
    else
      _ -> {:error, dgettext("sales", "Enter a valid date range.")}
    end
  end

  defp parse_date(value) when is_binary(value) do
    case Date.from_iso8601(String.trim(value)) do
      {:ok, date} -> date
      _ -> nil
    end
  end

  defp parse_date(_), do: nil

  defp truthy(value), do: value in ["1", "true", "on", true]

  defp put_if(map, true, key, message), do: Map.put(map, key, message)
  defp put_if(map, false, _key, _message), do: map

  # ------------------------------------------------------------------------------------------------ labels

  defp source_status(assigns) do
    {tone, label} =
      case assigns.status do
        "ok" -> {"good", dgettext("sales", "Up to date")}
        "new" -> {"info", dgettext("sales", "New")}
        "backfilling" -> {"info", dgettext("sales", "Importing history")}
        "attention" -> {"bad", dgettext("sales", "Needs attention")}
        "error" -> {"bad", dgettext("sales", "Error")}
        "paused" -> {"warn", dgettext("sales", "Paused")}
        "disconnected" -> {"warn", dgettext("sales", "Disconnected")}
        other -> {nil, other}
      end

    assigns = assign(assigns, tone: tone, label: label)

    ~H"""
    <.status_pill tone={@tone || "neutral"}>{@label}</.status_pill>
    """
  end

  defp capability_pill(assigns) do
    {tone, label} =
      case assigns.value do
        "ok" -> {"good", dgettext("sales", "Allowed")}
        "forbidden" -> {"bad", dgettext("sales", "Not allowed")}
        _ -> {"neutral", dgettext("sales", "Not checked")}
      end

    assigns = assign(assigns, tone: tone, label: label)

    ~H"""
    <.status_pill tone={@tone}>{@label}</.status_pill>
    """
  end

  defp report_label("sales"), do: dgettext("sales", "Sales and trends")
  defp report_label("subscriptions"), do: dgettext("sales", "Subscriptions")
  defp report_label("finance"), do: dgettext("sales", "Finance reports")
  defp report_label("analytics"), do: dgettext("sales", "Analytics reports")

  defp role_hint("sales"), do: dgettext("sales", "Needs the role Sales, Finance, Admin or Account Holder.")
  defp role_hint("subscriptions"), do: dgettext("sales", "Needs the role Sales, Finance, Admin or Account Holder.")
  defp role_hint("finance"), do: dgettext("sales", "Needs the role Finance, Admin or Account Holder.")

  defp role_hint("analytics"),
    do: dgettext("sales", "Reading needs Sales, Finance or Admin; creating report requests needs Admin.")

  defp freshness_label(%{state: :fresh}), do: dgettext("sales", "Current")

  defp freshness_label(%{state: :stale, days_behind: days}),
    do: dgettext("sales", "%{days} report days behind", days: days || 0)

  defp freshness_label(%{state: :never}), do: dgettext("sales", "Nothing imported yet")
  defp freshness_label(%{state: :paused}), do: dgettext("sales", "Paused")
  defp freshness_label(%{state: :disconnected}), do: dgettext("sales", "Disconnected")
  defp freshness_label(_), do: Format.dash()

  defp connection_name(connections, nil), do: connections |> List.first() |> then(&(&1 && &1.name)) || nil
  defp connection_name(connections, id), do: Enum.find_value(connections, &(&1.id == id && &1.name))

  # ------------------------------------------------------------------------------------------------ render

  @impl true
  def render(assigns) do
    assigns = assign(assigns, report_types: @report_types, today: ReviewRelay.Sales.Filters.pacific_today())

    ~H"""
    <Layouts.settings
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      title={dgettext("sales", "Sales data (Apple)")}
      description={
        dgettext(
          "sales",
          "Import Apple sales, subscription, analytics and finance reports. ReviewRelay only reads; the only write at Apple is the optional request for Analytics reports."
        )
      }
    >
      <.adm_section id="sales-roles" title={dgettext("sales", "Roles and permissions")}>
        <ul class="admList sxGuide">
          <li>
            <strong>{dgettext("sales", "Sales and Reports")}</strong>
            {dgettext(
              "sales",
              "(role Sales or Finance): downloads, units, subscriptions and Analytics reports can be read. No amounts are shown to people without financial access."
            )}
          </li>
          <li>
            <strong>{dgettext("sales", "Finance")}</strong>
            {dgettext(
              "sales",
              "(role Finance, Admin or Account Holder): finance reports with earnings per fiscal month. In ReviewRelay they are only visible to admins and people you authorise below."
            )}
          </li>
          <li>
            <strong>{dgettext("sales", "Admin")}</strong>
            {dgettext(
              "sales",
              "Creating the one-time Analytics report request at Apple needs the Admin role of the API key."
            )}
          </li>
        </ul>
        <p class="fieldHint">
          {dgettext(
            "sales",
            "Create the API key in App Store Connect under Users and Access, Integrations. The key is stored once, on the App Store Connect connection."
          )}
          <.link navigate="/connections">{dgettext("sales", "Manage connections")}</.link>
        </p>
      </.adm_section>

      <.adm_section
        id="sales-sources"
        title={dgettext("sales", "Sources")}
        description={dgettext("sales", "One source per App Store Connect account (vendor number).")}
      >
        <.empty_state
          :if={@sources == []}
          compact
          icon="revenue"
          title={dgettext("sales", "No source connected")}
          text={dgettext("sales", "Connect an account below. Without a source, the sales pages stay empty.")}
        />
        <div :if={@sources != []} class="sxSourceList">
          <.source_panel
            :for={source <- @sources}
            source={source}
            status={@statuses[source.id]}
            connection_name={connection_name(@connections, source.connection_id)}
            report_types={@report_types}
            locale={@locale}
            today={@today}
            step_up_active={@step_up_active}
            current_actor={@current_actor}
          />
        </div>
      </.adm_section>

      <.adm_section id="sales-connect" title={dgettext("sales", "Connect a source")}>
        <form id="connect-source" phx-submit="connect" class="stack" novalidate>
          <div :if={@connections == []} class="notice warn" role="status">
            <strong>{dgettext("sales", "No App Store Connect connection")}</strong>
            <p>
              {dgettext("sales", "Create a connection first.")}
              <.link navigate="/connections">{dgettext("sales", "Open connections")}</.link>
            </p>
          </div>
          <div class="admGrid2">
            <.field label={dgettext("sales", "App Store Connect connection")} error={@connect_errors[:connection_id]}>
              <select name="connection_id" required aria-invalid={to_string(@connect_errors[:connection_id] != nil)}>
                <option value="">{dgettext("sales", "Choose …")}</option>
                <option :for={c <- @connections} value={c.id}>{c.name}</option>
              </select>
            </.field>
            <.field
              label={dgettext("sales", "Vendor number")}
              hint={dgettext("sales", "Shown in App Store Connect under Sales and Trends, Reports.")}
              error={@connect_errors[:vendor_number]}
            >
              <input
                name="vendor_number"
                inputmode="numeric"
                pattern="[0-9]{4,12}"
                maxlength="12"
                required
                autocomplete="off"
                aria-invalid={to_string(@connect_errors[:vendor_number] != nil)}
              />
            </.field>
            <.field label={dgettext("sales", "Name")} optional={dgettext("sales", "optional")}>
              <input name="name" maxlength="80" autocomplete="off" />
            </.field>
            <.field
              label={dgettext("sales", "Import history from")}
              optional={dgettext("sales", "optional")}
              hint={dgettext("sales", "Apple keeps daily reports for one year; the default is 365 days back.")}
              error={@connect_errors[:history_from]}
            >
              <input
                type="date"
                name="history_from"
                min={Date.to_iso8601(Date.add(@today, -365))}
                max={Date.to_iso8601(@today)}
              />
            </.field>
          </div>
          <fieldset class="admFieldset">
            <legend>{dgettext("sales", "Report types")}</legend>
            <.check_field name="sales_enabled" label={dgettext("sales", "Sales and trends")} checked />
            <.check_field name="subscriptions_enabled" label={dgettext("sales", "Subscription reports")} checked />
            <.check_field
              name="finance_enabled"
              label={dgettext("sales", "Finance reports")}
              description={dgettext("sales", "Needs the Finance role. Only visible to financial users.")}
            />
            <.check_field
              name="analytics_enabled"
              label={dgettext("sales", "Analytics reports")}
              description={
                dgettext(
                  "sales",
                  "Impressions, page views and downloads by source. Requires a one-time request (see the source)."
                )
              }
            />
          </fieldset>
          <div class="formActions">
            <button class="button" type="submit" disabled={@connections == []}>{dgettext("sales", "Connect")}</button>
          </div>
        </form>
      </.adm_section>

      <.adm_section
        id="sales-finance-access"
        title={dgettext("sales", "Financial access")}
        description={
          dgettext(
            "sales",
            "Who may see proceeds, revenue and payouts. Admins always can; other people only with an explicit grant."
          )
        }
      >
        <ul :if={@grants != []} class="admList" aria-label={dgettext("sales", "People with financial access")}>
          <li :for={grant <- @grants} class="admRow">
            <span class="admRowMain">
              <span class="admRowTitle">{grant.display_name || grant.email || grant.user_id}</span>
              <span class="admRowMeta">{grant.email} · {grant.role}</span>
            </span>
            <form id={"revoke-#{grant.user_id}"} phx-submit="revoke" class="admRowActions">
              <input type="hidden" name="user_id" value={grant.user_id} />
              <SecurityComponents.step_up_fields
                actor={@current_actor}
                locale={@locale}
                active={@step_up_active}
                variant="plain"
              />
              <button type="submit" class="button secondary sm">{dgettext("sales", "Withdraw access")}</button>
            </form>
          </li>
        </ul>
        <p :if={@grants == []} class="fieldHint">{dgettext("sales", "Nobody except admins has financial access.")}</p>
        <form id="grant-access" phx-submit="grant" class="stack">
          <.field label={dgettext("sales", "Grant access to")}>
            <select name="user_id">
              <option value="">{dgettext("sales", "Choose a person …")}</option>
              <option :for={user <- @candidates} value={user.id}>{user.display_name} ({user.email})</option>
            </select>
          </.field>
          <SecurityComponents.step_up_fields actor={@current_actor} locale={@locale} active={@step_up_active} />
          <div class="formActions">
            <button class="button" type="submit">{dgettext("sales", "Grant financial access")}</button>
          </div>
        </form>
      </.adm_section>

      <.adm_section flush title={dgettext("sales", "Alerts")}>
        <.link_row navigate="/settings/sales/alerts">
          <:title>{dgettext("sales", "Alert rules")}</:title>
          <:meta>{dgettext("sales", "Thresholds, minimum sample and cooldown for sales and download alerts.")}</:meta>
        </.link_row>
      </.adm_section>
    </Layouts.settings>
    """
  end

  attr :source, :map, required: true
  attr :status, :map, default: nil
  attr :connection_name, :string, default: nil
  attr :report_types, :list, required: true
  attr :locale, :string, required: true
  attr :today, :any, required: true
  attr :step_up_active, :boolean, default: false
  attr :current_actor, :any, required: true

  def source_panel(assigns) do
    source = assigns.source
    caps = source.capabilities || %{}
    assigns = assign(assigns, caps: caps, enabled_types: enabled_types(source))

    ~H"""
    <article class="sxSource" id={"source-#{@source.id}"} aria-labelledby={"source-#{@source.id}-title"}>
      <header class="sxSourceHead">
        <h3 id={"source-#{@source.id}-title"}>
          {@source.name}
          <small class="muted">{dgettext("sales", "Vendor number")} {@source.vendor_number || Format.dash()}</small>
        </h3>
        <span class="sxSourceBadges">
          <.source_status status={@source.status} />
          <span :if={@source.demo} class="badge">{dgettext("sales", "Sample data")}</span>
        </span>
      </header>

      <dl class="sxFactGrid">
        <div>
          <dt>{dgettext("sales", "Connection")}</dt>
          <dd>{@connection_name || dgettext("sales", "none")}</dd>
        </div>
        <div>
          <dt>{dgettext("sales", "Sales data through (PT)")}</dt>
          <dd>{Format.date(@source.sales_synced_through, @locale)}</dd>
        </div>
        <div>
          <dt>{dgettext("sales", "Finance through (fiscal month)")}</dt>
          <dd>{@source.finance_synced_through || Format.dash()}</dd>
        </div>
        <div>
          <dt>{dgettext("sales", "Last successful import")}</dt>
          <dd>{Format.date_time(@source.last_success_at, @locale)}</dd>
        </div>
        <div :if={@status}>
          <dt>{dgettext("sales", "Freshness")}</dt>
          <dd>{freshness_label(@status.freshness)}</dd>
        </div>
        <div :if={@status}>
          <dt>{dgettext("sales", "Missing days / queued imports")}</dt>
          <dd>{length(@status.gaps)} / {@status.pending_imports}</dd>
        </div>
        <div :if={@source.rate_limited_until}>
          <dt>{dgettext("sales", "Rate limited until")}</dt>
          <dd>{Format.date_time(@source.rate_limited_until, @locale)}</dd>
        </div>
      </dl>

      <details :if={@source.last_error} class="admTech">
        <summary>{dgettext("sales", "Show last error")}</summary>
        <pre>{@source.last_error}</pre>
      </details>

      <div class="tableWrap sxTableWrap">
        <table class="compact">
          <caption class="srOnly">{dgettext("sales", "Access per report type")}</caption>
          <thead>
            <tr>
              <th scope="col">{dgettext("sales", "Report type")}</th>
              <th scope="col">{dgettext("sales", "Enabled")}</th>
              <th scope="col">{dgettext("sales", "Access")}</th>
              <th scope="col">{dgettext("sales", "Required role")}</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={type <- @report_types}>
              <th scope="row">{report_label(type)}</th>
              <td>{if type in @enabled_types, do: dgettext("sales", "yes"), else: dgettext("sales", "no")}</td>
              <td><.capability_pill value={@caps[type]} /></td>
              <td class="muted">{role_hint(type)}</td>
            </tr>
          </tbody>
        </table>
        <p :if={@caps["checked_at"]} class="fieldHint">
          {dgettext("sales", "Checked %{when}", when: Format.relative(@caps["checked_at"], @locale))}
        </p>
      </div>

      <div class="admRowActions">
        <button
          type="button"
          class="button secondary sm"
          phx-click="check_access"
          phx-value-id={@source.id}
          phx-disable-with={dgettext("sales", "Checking …")}
        >
          {dgettext("sales", "Check access")}
        </button>
        <button
          :if={@source.analytics_enabled}
          type="button"
          class="button secondary sm"
          phx-click="request_analytics"
          phx-value-id={@source.id}
          data-confirm={
            dgettext(
              "sales",
              "Create the Analytics report requests at Apple for all apps of this account? This needs the Admin role of the API key."
            )
          }
        >
          {dgettext("sales", "Request Analytics reports")}
        </button>
      </div>
      <p :if={@source.analytics_enabled} class="fieldHint">
        {dgettext(
          "sales",
          "Creates the ongoing Analytics report requests at Apple (Admin role needed). Apple delivers the first data after 24 to 48 hours; nothing else is changed at Apple."
        )}
      </p>

      <form id={"update-#{@source.id}"} phx-submit="update_source" class="stack sxSourceForm">
        <input type="hidden" name="source_id" value={@source.id} />
        <fieldset class="admFieldset">
          <legend>{dgettext("sales", "Settings of this source")}</legend>
          <.check_field name="enabled" label={dgettext("sales", "Import enabled")} checked={@source.enabled} />
          <.check_field name="sales_enabled" label={dgettext("sales", "Sales and trends")} checked={@source.sales_enabled} />
          <.check_field
            name="subscriptions_enabled"
            label={dgettext("sales", "Subscription reports")}
            checked={@source.subscriptions_enabled}
          />
          <.check_field
            name="finance_enabled"
            label={dgettext("sales", "Finance reports")}
            checked={@source.finance_enabled}
          />
          <.check_field
            name="analytics_enabled"
            label={dgettext("sales", "Analytics reports")}
            checked={@source.analytics_enabled}
          />
        </fieldset>
        <.field label={dgettext("sales", "Import history from")}>
          <input
            type="date"
            name="history_from"
            value={@source.history_from && Date.to_iso8601(@source.history_from)}
            min={Date.to_iso8601(Date.add(@today, -365))}
            max={Date.to_iso8601(@today)}
          />
        </.field>
        <div class="formActions"><button class="button secondary" type="submit">{dgettext("sales", "Save")}</button></div>
      </form>

      <form id={"resync-#{@source.id}"} phx-submit="resync" class="stack sxSourceForm">
        <input type="hidden" name="source_id" value={@source.id} />
        <fieldset class="admFieldset">
          <legend>{dgettext("sales", "Re-import a period")}</legend>
          <div class="admGrid2">
            <.field label={dgettext("sales", "From")}>
              <input
                type="date"
                name="from"
                required
                min={Date.to_iso8601(Date.add(@today, -365))}
                max={Date.to_iso8601(Date.add(@today, -1))}
              />
            </.field>
            <.field label={dgettext("sales", "To")}>
              <input
                type="date"
                name="to"
                required
                min={Date.to_iso8601(Date.add(@today, -365))}
                max={Date.to_iso8601(Date.add(@today, -1))}
              />
            </.field>
          </div>
          <small class="fieldHint">{dgettext(
            "sales",
            "Apple report days (PT), at most one year back. Apple corrections replace the old figures of those days."
          )}</small>
        </fieldset>
        <div class="formActions">
          <button class="button secondary" type="submit">{dgettext("sales", "Request re-import")}</button>
        </div>
      </form>

      <div class="sxDanger">
        <h4>{dgettext("sales", "Danger zone")}</h4>
        <form id={"disconnect-#{@source.id}"} phx-submit="disconnect" class="stack">
          <input type="hidden" name="source_id" value={@source.id} />
          <p class="fieldHint">
            {dgettext("sales", "Disconnecting stops the import. Imported data is kept and stays readable.")}
          </p>
          <SecurityComponents.step_up_fields actor={@current_actor} locale={@locale} active={@step_up_active} />
          <div class="formActions">
            <button class="button secondary" type="submit" disabled={@source.status == "disconnected"}>{dgettext(
              "sales",
              "Disconnect"
            )}</button>
          </div>
        </form>
        <form id={"purge-#{@source.id}"} phx-submit="purge" class="stack">
          <input type="hidden" name="source_id" value={@source.id} />
          <p class="fieldHint">
            {dgettext(
              "sales",
              "Deletes this source and all of its imported sales, subscription, analytics and finance data permanently. Reports at Apple are not affected, but the data can only be restored by importing it again."
            )}
          </p>
          <SecurityComponents.step_up_fields actor={@current_actor} locale={@locale} active={@step_up_active} />
          <div class="formActions">
            <button
              class="button danger"
              type="submit"
              data-confirm={
                dgettext("sales", "Delete the source “%{name}” and all of its imported data permanently?",
                  name: @source.name
                )
              }
            >{dgettext("sales", "Delete all data")}</button>
          </div>
        </form>
      </div>
    </article>
    """
  end

  defp enabled_types(source) do
    for {type, key} <- [
          {"sales", :sales_enabled},
          {"subscriptions", :subscriptions_enabled},
          {"finance", :finance_enabled},
          {"analytics", :analytics_enabled}
        ],
        Map.get(source, key),
        do: type
  end
end
