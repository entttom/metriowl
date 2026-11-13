defmodule ReviewRelayWeb.SalesLive.SourceSetup do
  @moduledoc """
  Sales data of one store account, embedded in the tab “Sales & statistics” of the store account page
  (`ReviewRelayWeb.StoresLive.Account`). The account is already chosen there, so the forms only ask for what is
  missing: the vendor number (App Store) or the Cloud Storage bucket (Google Play) and which reports to import.

  The host LiveView forwards the events in `events/0` to `handle_event/3` (which returns `{:noreply, socket}` with a
  flash, without reloading) and reloads its data afterwards. Mutations go through `ReviewRelay.Sales.Sources`, which
  authorises and audits them; `StepUpGuard` protects disconnect and data deletion.
  """
  use ReviewRelayWeb, :html

  import ReviewRelayWeb.ReviewsLive.Helpers, only: [result: 2]

  alias ReviewRelay.Sales.Google.Client, as: GoogleClient
  alias ReviewRelay.Sales.Google.Errors, as: GoogleErrors
  alias ReviewRelay.Sales.Sources
  alias ReviewRelayWeb.{Format, SecurityComponents, StepUpGuard}

  @events ~w(connect connect_google update_source check_access resync request_analytics request_analytics_one_off
             disconnect purge)
  @max_resync_days 365

  @doc "Event names the host LiveView forwards to `handle_event/3`."
  def events, do: @events

  @doc "Whether a source imports the report type `type` (sales, subscriptions, finance or analytics)."
  def enabled?(source, "sales"), do: source.sales_enabled
  def enabled?(source, "subscriptions"), do: source.subscriptions_enabled
  def enabled?(source, "finance"), do: source.finance_enabled
  def enabled?(source, "analytics"), do: source.analytics_enabled
  def enabled?(_source, _type), do: false

  @doc "Report types of a store, in display order."
  def report_types("google_play"), do: ~w(sales finance analytics)
  def report_types(_apple), do: ~w(sales subscriptions finance analytics)

  # ------------------------------------------------------------------------------------------------ events

  def handle_event("connect", params, socket) do
    case connect_attrs(params) do
      {:ok, attrs} -> {:noreply, source_result(socket, Sources.connect(actor(socket), attrs), :connected)}
      {:error, message} -> {:noreply, put_flash(socket, :error, message)}
    end
  end

  def handle_event("connect_google", params, socket) do
    case google_connect_attrs(params) do
      {:ok, attrs} -> {:noreply, source_result(socket, Sources.connect(actor(socket), attrs), :connected)}
      {:error, message} -> {:noreply, put_flash(socket, :error, message)}
    end
  end

  def handle_event("update_source", %{"source_id" => id} = params, socket) do
    attrs = Map.merge(toggle_attrs(params), history_attr(params))
    {:noreply, source_result(socket, Sources.update(actor(socket), id, attrs), :updated)}
  end

  def handle_event("check_access", %{"id" => id}, socket) do
    case Sources.check_access(actor(socket), id) do
      {:ok, _caps} ->
        {:noreply, put_flash(socket, :info, dgettext("sales", "Access checked. The result is shown per report type."))}

      error ->
        {:noreply, result(socket, error)}
    end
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

    {:noreply, socket}
  end

  # Creating Analytics report requests is the only write at Apple and needs the Admin role there, so it is explicit.
  def handle_event("request_analytics", %{"id" => id}, socket) do
    socket =
      case Sources.request_analytics(actor(socket), id) do
        ok when ok == :ok or (is_tuple(ok) and elem(ok, 0) == :ok) ->
          put_flash(
            socket,
            :info,
            dgettext("sales", "Analytics reports requested. Apple delivers the first data after one or two days.")
          )

        error ->
          result(socket, error)
      end

    {:noreply, socket}
  end

  # One-off admin key: passed through to Sources and dropped, never assigned or stored. The outcome is kept in
  # `:analytics_one_off` (the host keeps it across its reload) and shown right at the form; on success the form is
  # emptied in the browser and closed.
  def handle_event("request_analytics_one_off", %{"source_id" => id} = params, socket) do
    key = Map.take(params, ["issuer_id", "key_id", "private_key"])

    case Sources.request_analytics(actor(socket), id, admin_key: key) do
      {:ok, tally} ->
        {:noreply,
         socket
         |> Phoenix.Component.assign(:analytics_one_off, %{source_id: id, result: {:ok, tally}})
         |> ReviewRelayWeb.FormReset.reset("admin-key-form-#{id}")
         |> put_flash(
           :info,
           dgettext(
             "sales",
             "Analytics requests created with the admin key (%{count} apps). The key was not stored; Apple delivers the first data after one or two days.",
             count: tally.created + tally.existing
           )
         )}

      error ->
        message = one_off_error(error, socket.assigns[:locale] || "de")

        {:noreply,
         socket
         |> Phoenix.Component.assign(:analytics_one_off, %{source_id: id, result: {:error, message}})
         |> put_flash(:error, message)}
    end
  end

  def handle_event("disconnect", %{"source_id" => id} = params, socket) do
    StepUpGuard.run(socket, params, fn socket ->
      case Sources.disconnect(actor(socket), id) do
        :ok ->
          {:noreply, put_flash(socket, :info, dgettext("sales", "The source was disconnected. Imported data is kept."))}

        error ->
          {:noreply, result(socket, error)}
      end
    end)
  end

  def handle_event("purge", %{"source_id" => id} = params, socket) do
    StepUpGuard.run(socket, params, fn socket ->
      case Sources.purge(actor(socket), id) do
        :ok ->
          {:noreply,
           put_flash(socket, :info, dgettext("sales", "The source and all of its imported data were deleted."))}

        error ->
          {:noreply, result(socket, error)}
      end
    end)
  end

  defp actor(socket), do: socket.assigns.current_actor

  defp one_off_error({:error, %ReviewRelay.UserError{} = error}, locale),
    do: ReviewRelayWeb.I18n.error_message(error, locale)

  defp one_off_error(_error, locale),
    do: ReviewRelayWeb.I18n.tr(locale, "Die Aktion ist fehlgeschlagen.", "The action failed.")

  defp put_flash(socket, kind, message), do: Phoenix.LiveView.put_flash(socket, kind, message)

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

    cond do
      connection_id == "" ->
        {:error, dgettext("sales", "Choose an App Store Connect connection.")}

      not Regex.match?(~r/\A\d{4,12}\z/, vendor) ->
        {:error, dgettext("sales", "The vendor number consists of digits only (4 to 12).")}

      params["history_from"] not in [nil, ""] and history == nil ->
        {:error, dgettext("sales", "Enter a valid date.")}

      true ->
        {:ok,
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
         |> then(&if(history, do: Map.put(&1, :history_from, history), else: &1))}
    end
  end

  # The form of a Google Play source: the Google Play account and the bucket ID (or the pasted gs:// URI).
  defp google_connect_attrs(params) do
    connection_id = String.trim(params["google_play_connection_id"] || "")
    bucket = GoogleClient.normalize_bucket(String.trim(params["gcs_bucket"] || ""))
    history = parse_date(params["history_from"])

    cond do
      connection_id == "" ->
        {:error, dgettext("sales", "Choose a Google Play connection.")}

      is_nil(bucket) ->
        {:error,
         dgettext(
           "sales",
           "Enter the bucket ID from the Play Console, for example pubsite_prod_rev_01234567890987654321."
         )}

      params["history_from"] not in [nil, ""] and history == nil ->
        {:error, dgettext("sales", "Enter a valid date.")}

      true ->
        {:ok,
         %{
           store: "google_play",
           google_play_connection_id: connection_id,
           gcs_bucket: bucket,
           name: String.trim(params["name"] || ""),
           sales_enabled: truthy(params["sales_enabled"]),
           finance_enabled: truthy(params["finance_enabled"]),
           analytics_enabled: truthy(params["analytics_enabled"])
         }
         |> Map.reject(fn {_k, v} -> v == "" end)
         |> then(&if(history, do: Map.put(&1, :history_from, history), else: &1))}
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
        # Google Play: monthly files; the domain function re-imports the months of the range (up to today, UTC).
        params["store"] == "google_play" ->
          {:ok, from, to}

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

  # ------------------------------------------------------------------------------------------------ labels

  @doc "What a report type gives the user, in plain words (store specific)."
  def report_label("google_play", "sales"), do: dgettext("sales", "Purchases and revenue (estimated)")
  def report_label("google_play", "finance"), do: dgettext("sales", "Payouts after Google's fee and taxes")
  def report_label("google_play", "analytics"), do: dgettext("sales", "Installs and uninstalls")
  def report_label(_apple, "sales"), do: dgettext("sales", "Downloads, purchases and revenue")
  def report_label(_apple, "subscriptions"), do: dgettext("sales", "Subscriptions")
  def report_label(_apple, "finance"), do: dgettext("sales", "Payouts per fiscal month")
  def report_label(_apple, "analytics"), do: dgettext("sales", "Page views and impressions")

  defp report_description("google_play", "sales"),
    do: dgettext("sales", "From Google's estimated sales reports. Free installs come from the install statistics.")

  defp report_description("google_play", "finance"),
    do: dgettext("sales", "Monthly earnings after Google's fee and taxes. Only visible to financial users.")

  defp report_description("google_play", "analytics"),
    do: dgettext("sales", "Installs, uninstalls and updates per day and country.")

  defp report_description(_apple, "sales"),
    do: dgettext("sales", "Units, downloads and proceeds per day, country and device.")

  defp report_description(_apple, "subscriptions"),
    do: dgettext("sales", "New subscriptions, renewals, cancellations and active subscribers.")

  defp report_description(_apple, "finance"),
    do: dgettext("sales", "Needs the Finance role. Only visible to financial users.")

  defp report_description(_apple, "analytics"),
    do:
      dgettext(
        "sales",
        "Impressions, page views and downloads by source. Apple has to prepare these reports once per app (see below)."
      )

  @doc "What is missing when the store refuses a report type, as a fix the user can carry out."
  def missing_permission("google_play", type, locale), do: GoogleErrors.capability_hint(type, "forbidden", locale)

  def missing_permission(_apple, type, _locale) when type in ["sales", "subscriptions", "analytics"],
    do:
      dgettext(
        "sales",
        "The API key lacks the role Sales (or Finance, Admin). Change the key's role in App Store Connect under Users and Access, Integrations, then check access again."
      )

  def missing_permission(_apple, "finance", _locale),
    do:
      dgettext(
        "sales",
        "The API key lacks the role Finance (or Admin). Change the key's role in App Store Connect under Users and Access, Integrations, then check access again."
      )

  defp access_pill(assigns) do
    {tone, label} =
      case assigns.value do
        "ok" -> {"good", dgettext("sales", "Access OK")}
        "forbidden" -> {"bad", dgettext("sales", "Permission missing")}
        "empty" -> {"info", dgettext("sales", "No data from the store yet")}
        _ -> {"neutral", dgettext("sales", "Not checked yet")}
      end

    assigns = assign(assigns, tone: tone, label: label)

    ~H"""
    <.status_pill tone={@tone}>{@label}</.status_pill>
    """
  end

  @doc "Status of a source in plain words."
  def status_label("ok"), do: {"good", dgettext("sales", "Up to date")}
  def status_label("new"), do: {"info", dgettext("sales", "First import pending")}
  def status_label("backfilling"), do: {"info", dgettext("sales", "Importing history")}
  def status_label("attention"), do: {"bad", dgettext("sales", "Needs attention")}
  def status_label("error"), do: {"bad", dgettext("sales", "Error")}
  def status_label("paused"), do: {"warn", dgettext("sales", "Paused")}
  def status_label("disconnected"), do: {"warn", dgettext("sales", "Disconnected")}
  def status_label(other), do: {"neutral", other}

  defp freshness_label(%{state: :fresh}), do: dgettext("sales", "Current")

  defp freshness_label(%{state: :stale, days_behind: days}),
    do: dgettext("sales", "%{days} report days behind", days: days || 0)

  defp freshness_label(%{state: :never}), do: dgettext("sales", "Nothing imported yet")
  defp freshness_label(%{state: :paused}), do: dgettext("sales", "Paused")
  defp freshness_label(%{state: :disconnected}), do: dgettext("sales", "Disconnected")
  defp freshness_label(_), do: Format.dash()

  # ------------------------------------------------------------------------------------------------ components

  @doc "Form that connects the sales data of an account (the account itself is fixed by the page)."
  attr :store, :string, required: true, doc: "\"apple\" | \"google_play\""
  attr :connection, :map, required: true
  attr :today, :any, required: true

  def connect_form(%{store: "google_play"} = assigns) do
    ~H"""
    <form id="connect-google-source" phx-submit="connect_google" class="admForm admStack" novalidate>
      <input type="hidden" name="google_play_connection_id" value={@connection.id} />
      <input type="hidden" name="name" value={@connection.name} />
      <ol class="sxSetupSteps" id="google-setup-steps">
        <li>
          {dgettext(
            "sales",
            "Open the Play Console, go to Download reports and copy the Cloud Storage URI. The bucket ID looks like pubsite_prod_rev_01234567890987654321; pasting the whole gs:// address is fine."
          )}
        </li>
        <li>
          {dgettext(
            "sales",
            "In the Play Console under Users and permissions, give the service account of this account the permissions View financial data and Download bulk reports, at account level (not only for single apps)."
          )}
        </li>
        <li>
          {dgettext("sales", "Paste the bucket ID below and connect. ReviewRelay then checks which reports it can read.")}
        </li>
      </ol>
      <.field
        label={dgettext("sales", "Bucket ID")}
        hint={dgettext("sales", "Play Console, Download reports, Copy Cloud Storage URI. gs://… is accepted.")}
      >
        <input
          name="gcs_bucket"
          maxlength="80"
          required
          autocomplete="off"
          spellcheck="false"
          class="admMono"
          placeholder="pubsite_prod_rev_01234567890987654321"
        />
      </.field>
      <.report_toggles store="google_play" />
      <.history_field store="google_play" today={@today} value={nil} />
      <div class="admRowActions">
        <button class="button" type="submit">{dgettext("sales", "Connect sales data")}</button>
      </div>
    </form>
    """
  end

  def connect_form(assigns) do
    ~H"""
    <form id="connect-source" phx-submit="connect" class="admForm admStack" novalidate>
      <input type="hidden" name="connection_id" value={@connection.id} />
      <input type="hidden" name="name" value={@connection.name} />
      <.field
        label={dgettext("sales", "Vendor number")}
        hint={dgettext("sales", "Shown in App Store Connect under Sales and Trends, Reports.")}
      >
        <input
          name="vendor_number"
          inputmode="numeric"
          pattern="[0-9]{4,12}"
          maxlength="12"
          required
          autocomplete="off"
          class="admMono"
        />
      </.field>
      <.report_toggles store="apple" />
      <.history_field store="apple" today={@today} value={nil} />
      <div class="admRowActions">
        <button class="button" type="submit">{dgettext("sales", "Connect sales data")}</button>
      </div>
    </form>
    """
  end

  attr :store, :string, required: true
  attr :source, :map, default: nil
  attr :caps, :map, default: %{}
  attr :locale, :string, default: "de"

  # One switch per report type, with its access state next to it once the source exists.
  defp report_toggles(assigns) do
    assigns = assign(assigns, types: report_types(assigns.store))

    ~H"""
    <fieldset class="admFieldset stReportToggles">
      <legend>{dgettext("sales", "What should be imported?")}</legend>
      <div :for={type <- @types} class="stReportToggle" data-report-type={type}>
        <.check_field
          name={"#{type}_enabled"}
          label={report_label(@store, type)}
          description={report_description(@store, type)}
          checked={if @source, do: enabled?(@source, type), else: default_on?(@store, type)}
        />
        <span :if={@source} class="stReportAccess"><.access_pill value={@caps[type]} /></span>
        <p :if={@source && @caps[type] == "forbidden"} class="notice warn stReportFix" role="status">
          {missing_permission(@store, type, @locale)}
        </p>
      </div>
    </fieldset>
    """
  end

  defp default_on?("google_play", _type), do: true
  defp default_on?(_apple, type), do: type in ["sales", "subscriptions"]

  attr :store, :string, required: true
  attr :today, :any, required: true
  attr :value, :any, default: nil

  defp history_field(assigns) do
    ~H"""
    <.field
      label={dgettext("sales", "Import history from")}
      optional={dgettext("sales", "optional")}
      hint={
        if @store == "google_play",
          do: dgettext("sales", "The default is 24 months back."),
          else: dgettext("sales", "Apple keeps daily reports for one year; the default is 365 days back.")
      }
    >
      <input
        type="date"
        name="history_from"
        value={@value && Date.to_iso8601(@value)}
        min={if @store != "google_play", do: Date.to_iso8601(Date.add(@today, -365))}
        max={Date.to_iso8601(@today)}
      />
    </.field>
    """
  end

  @doc "The connected sales data of an account: status, report switches, analytics requests and advanced actions."
  attr :source, :map, required: true
  attr :status, :map, default: nil
  attr :locale, :string, required: true
  attr :today, :any, required: true
  attr :step_up_active, :boolean, default: false
  attr :current_actor, :any, required: true
  attr :one_off, :map, default: nil, doc: "outcome of the last one-off admin key request (`:analytics_one_off`)"

  def source_panel(assigns) do
    source = assigns.source
    google? = source.store == "google_play"

    assigns =
      assign(assigns,
        caps: source.capabilities || %{},
        google?: google?,
        store: if(google?, do: "google_play", else: "apple"),
        status_pill: status_label(source.status)
      )

    ~H"""
    <article class="sxSource stSource" id={"source-#{@source.id}"} aria-labelledby={"source-#{@source.id}-title"}>
      <header class="sxSourceHead">
        <h3 id={"source-#{@source.id}-title"}>
          {if @google?, do: dgettext("sales", "Bucket"), else: dgettext("sales", "Vendor number")}
          <span class="admMono">{if @google?, do: @source.gcs_bucket, else: @source.vendor_number}</span>
        </h3>
        <span class="sxSourceBadges">
          <.status_pill tone={elem(@status_pill, 0)}>{elem(@status_pill, 1)}</.status_pill>
          <span :if={@source.demo} class="badge">{dgettext("sales", "Sample data")}</span>
        </span>
      </header>

      <p class="fieldHint" id={"source-#{@source.id}-summary"}>
        {dgettext("sales", "Data through %{date}", date: Format.date(@source.sales_synced_through, @locale))} · {dgettext(
          "sales",
          "Last successful import"
        )} {Format.date_time(@source.last_success_at, @locale)}
      </p>
      <p :if={@source.last_error} class="notice warn" role="status" data-source-error>
        {if @source.last_error_code,
          do: Sources.error_message(@source.last_error, @locale),
          else: dgettext("sales", "The last import failed. ReviewRelay tries again with the next sync pass.")}
      </p>

      <form id={"update-#{@source.id}"} phx-submit="update_source" class="admForm admStack sxSourceForm">
        <input type="hidden" name="source_id" value={@source.id} />
        <input type="hidden" name="enabled" value={if @source.enabled, do: "1", else: ""} />
        <.report_toggles store={@store} source={@source} caps={@caps} locale={@locale} />
        <div class="admRowActions">
          <button
            type="button"
            class="button secondary"
            phx-click="check_access"
            phx-value-id={@source.id}
            phx-disable-with={dgettext("sales", "Checking …")}
          >
            {dgettext("sales", "Check access")}
          </button>
          <button class="button" type="submit">{dgettext("sales", "Save")}</button>
        </div>
        <p :if={@caps["checked_at"]} class="fieldHint">
          {dgettext("sales", "Checked %{when}", when: Format.relative(@caps["checked_at"], @locale))}
        </p>
      </form>

      <.analytics_requests
        :if={@source.analytics_enabled && !@google?}
        source={@source}
        apps={(@status && Map.get(@status, :analytics_apps)) || []}
        locale={@locale}
        one_off={@one_off && @one_off.source_id == @source.id && @one_off.result}
      />

      <details class="admDisclosure stAdvanced" id={"source-#{@source.id}-advanced"}>
        <summary>
          <span class="admAddLabel">{dgettext("sales", "Advanced")}</span><span class="admChevron" aria-hidden="true"></span>
        </summary>
        <div class="admDisclosureBody admStack">
          <dl class="sxFactGrid">
            <div>
              <dt>
                {if @google?,
                  do: dgettext("sales", "Earnings through (calendar month)"),
                  else: dgettext("sales", "Finance through (fiscal month)")}
              </dt>
              <dd>{@source.finance_synced_through || Format.dash()}</dd>
            </div>
            <div :if={@status}>
              <dt>{dgettext("sales", "Freshness")}</dt>
              <dd>{freshness_label(@status.freshness)}</dd>
            </div>
            <div :if={@status && !@google?}>
              <dt>{dgettext("sales", "Missing days / queued imports")}</dt>
              <dd>{length(@status.gaps)} / {@status.pending_imports}</dd>
            </div>
            <div :if={@status && @google? && Map.has_key?(@status, :google)} data-google-months>
              <dt>{dgettext("sales", "Imported months / missing months")}</dt>
              <dd>{length(@status.google.months.sales)} / {length(@status.google.missing_months)}</dd>
            </div>
            <div :if={@source.rate_limited_until}>
              <dt>{dgettext("sales", "Rate limited until")}</dt>
              <dd>{Format.date_time(@source.rate_limited_until, @locale)}</dd>
            </div>
          </dl>
          <details :if={@source.last_error} class="admTech">
            <summary>{dgettext("sales", "Technical details")}</summary>
            <pre>{@source.last_error}</pre>
          </details>

          <form id={"history-#{@source.id}"} phx-submit="update_source" class="admForm admStack">
            <input type="hidden" name="source_id" value={@source.id} />
            <input
              :for={type <- report_types(@store)}
              type="hidden"
              name={"#{type}_enabled"}
              value={if enabled?(@source, type), do: "1", else: ""}
            />
            <.check_field
              name="enabled"
              label={dgettext("sales", "Import enabled")}
              description={dgettext("sales", "Switched off, nothing new is imported; existing data stays.")}
              checked={@source.enabled}
            />
            <.history_field store={@store} today={@today} value={@source.history_from} />
            <div class="admRowActions">
              <button class="button secondary" type="submit">{dgettext("sales", "Save")}</button>
            </div>
          </form>

          <form id={"resync-#{@source.id}"} phx-submit="resync" class="admForm admStack">
            <input type="hidden" name="source_id" value={@source.id} />
            <input type="hidden" name="store" value={@source.store} />
            <fieldset class="admFieldset">
              <legend>{dgettext("sales", "Re-import a period")}</legend>
              <div class="admGrid2">
                <.field label={dgettext("sales", "From")}>
                  <input
                    type="date"
                    name="from"
                    required
                    min={if !@google?, do: Date.to_iso8601(Date.add(@today, -365))}
                    max={Date.to_iso8601(if @google?, do: @today, else: Date.add(@today, -1))}
                  />
                </.field>
                <.field label={dgettext("sales", "To")}>
                  <input
                    type="date"
                    name="to"
                    required
                    min={if !@google?, do: Date.to_iso8601(Date.add(@today, -365))}
                    max={Date.to_iso8601(if @google?, do: @today, else: Date.add(@today, -1))}
                  />
                </.field>
              </div>
              <small class="fieldHint">
                {if @google?,
                  do:
                    dgettext(
                      "sales",
                      "Google Play files are monthly: every month touched by the period is downloaded and imported again, replacing its figures."
                    ),
                  else:
                    dgettext(
                      "sales",
                      "Apple report days (PT), at most one year back. Apple corrections replace the old figures of those days."
                    )}
              </small>
            </fieldset>
            <div class="admRowActions">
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
                <button class="button secondary" type="submit" disabled={@source.status == "disconnected"}>
                  {dgettext("sales", "Disconnect")}
                </button>
              </div>
            </form>
            <form id={"purge-#{@source.id}"} phx-submit="purge" class="stack">
              <input type="hidden" name="source_id" value={@source.id} />
              <p class="fieldHint">
                {dgettext(
                  "sales",
                  "Deletes this source and all of its imported sales, subscription, analytics and finance data permanently. Reports at the store are not affected, but the data can only be restored by importing it again."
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
        </div>
      </details>
    </article>
    """
  end

  attr :source, :map, required: true
  attr :apps, :list, required: true
  attr :locale, :string, required: true
  attr :one_off, :any, default: nil, doc: "nil | false | {:ok, tally} | {:error, message}"

  # Apple prepares the Analytics reports once per app after a request; the request needs the Admin role once.
  defp analytics_requests(assigns) do
    assigns =
      assign(assigns,
        succeeded: match?({:ok, _}, assigns.one_off),
        pending: Enum.filter(assigns.apps, &(&1.state in ["pending", "waiting"])),
        needs_admin: Enum.filter(assigns.apps, &(&1.state == "needs_admin")),
        active: Enum.filter(assigns.apps, &(&1.state == "active"))
      )

    ~H"""
    <section class="sxAnalyticsRequests stAnalytics" id="analytics" data-analytics-requests>
      <h4>{dgettext("sales", "Page views and impressions")}</h4>
      <p :if={@active != []} class="fieldHint" data-analytics-active>
        {dgettext("sales", "Apple delivers the reports for: %{apps}", apps: app_names(@active))}
      </p>
      <p :if={@pending != []} class="fieldHint" data-analytics-pending>
        {dgettext(
          "sales",
          "Apple is preparing the reports for: %{apps}. The first data usually arrives after one or two days.",
          apps: app_names(@pending)
        )}
      </p>
      <div :if={@needs_admin != []} class="notice warn" role="status" data-analytics-needs-admin>
        <p>
          {dgettext(
            "sales",
            "Apple has to be asked once per app before it prepares these reports, and only a key with the Admin role may ask. The stored key does not have it. Still missing: %{apps}.",
            apps: app_names(@needs_admin)
          )}
        </p>
        <p>
          {dgettext(
            "sales",
            "Either give the stored key the Admin role and press “Ask Apple now”, or use an admin key once below. Afterwards the stored key keeps downloading the reports."
          )}
        </p>
      </div>
      <div class="admRowActions">
        <button
          type="button"
          class="button secondary"
          phx-click="request_analytics"
          phx-value-id={@source.id}
          data-confirm={
            dgettext(
              "sales",
              "Create the Analytics report requests at Apple for all apps of this account? This needs the Admin role of the API key."
            )
          }
        >
          {dgettext("sales", "Ask Apple now")}
        </button>
      </div>
      <div
        :if={@succeeded}
        class="notice good"
        role="status"
        id={"admin-key-result-#{@source.id}"}
        data-admin-key-result="ok"
      >
        <strong>{dgettext("sales", "Done: Apple has received the requests.")}</strong>
        <p>
          {dgettext(
            "sales",
            "%{created} new, %{existing} already present. The admin key was used once and not stored; Apple delivers the first data after one or two days.",
            created: elem(@one_off, 1).created,
            existing: elem(@one_off, 1).existing
          )}
        </p>
        <p :if={elem(@one_off, 1).needs_admin > 0}>
          {dgettext("sales", "Still without a request: %{count} apps. Check that the key has the Admin role.",
            count: elem(@one_off, 1).needs_admin
          )}
        </p>
      </div>
      <details
        class="disclosure sxAdminKey"
        id={"admin-key-#{@source.id}"}
        open={(@needs_admin != [] and not @succeeded) or match?({:error, _}, @one_off)}
      >
        <summary>{dgettext("sales", "Use an admin key once")}</summary>
        <form id={"admin-key-form-#{@source.id}"} phx-submit="request_analytics_one_off" class="stack" autocomplete="off">
          <input type="hidden" name="source_id" value={@source.id} />
          <div :if={match?({:error, _}, @one_off)} id={"admin-key-error-#{@source.id}"}>
            <.inline_error error={elem(@one_off, 1)} />
          </div>
          <p class="fieldHint">
            {dgettext(
              "sales",
              "Use a team API key with the Admin role. It is used for this one request only and is not stored."
            )}
          </p>
          <.field label={dgettext("sales", "Issuer ID")}>
            <input name="issuer_id" required autocomplete="off" spellcheck="false" />
          </.field>
          <.field label={dgettext("sales", "Key ID")}>
            <input name="key_id" required autocomplete="off" spellcheck="false" maxlength="10" />
          </.field>
          <.field
            label={dgettext("sales", "Upload .p8 file")}
            hint={dgettext("sales", "The file is read in your browser only; the Key ID is taken from its name.")}
          >
            <input
              type="file"
              accept=".p8,application/pkcs8,text/plain"
              id={"admin-key-file-#{@source.id}"}
              phx-hook="AdminKeyFile"
              data-locale={@locale}
            />
          </.field>
          <.secret_field
            name="private_key"
            label={dgettext("sales", "… or paste the contents of the .p8 file")}
            multiline
            required
            locale={@locale}
          />
          <div class="formActions">
            <button class="button secondary" type="submit" phx-disable-with={dgettext("sales", "Requesting …")}>
              {dgettext("sales", "Create requests")}
            </button>
          </div>
        </form>
      </details>
    </section>
    """
  end

  defp app_names(apps), do: Enum.map_join(apps, ", ", & &1.name)
end
