defmodule MetriOwlWeb.ProductAnalyticsComponents do
  @moduledoc """
  Building blocks of the product analytics pages (`/usage`, `/usage/apps/:id`, `/settings/usage`). Styles in
  `assets/css/areas/product_analytics.css` (prefix `pa`); cards, filters, tiles, definitions and charts reuse the
  classes and the server-rendered chart (`MetriOwlWeb.SalesComponents.chart/1`, hook `SalesChart`) of the sales
  pages, so the same things look the same everywhere.

  Hard rules: missing data is `—` (never `0`); installation figures without installation ids are "not available"
  and never replaced by session counts; a share always says what it is a share of.
  """
  use MetriOwlWeb, :html

  import MetriOwlWeb.InsightsComponents, only: [delta: 1, meter: 1]

  alias MetriOwl.ProductAnalytics.Filters
  alias MetriOwlWeb.Format

  @dash "—"

  def dash, do: @dash

  # ------------------------------------------------------------------------------------------------ formatting

  def count(nil, _locale), do: @dash
  def count(n, locale), do: Format.int(n, locale)

  def share(nil, _locale), do: @dash
  def share(ratio, locale), do: Format.pct(ratio, locale, 1)

  def decimal(nil, _locale), do: @dash
  def decimal(value, locale) when is_integer(value), do: Format.int(value, locale)

  def decimal(value, locale) when is_float(value),
    do: if(abs(value) >= 1000, do: Format.num(value, locale, 0), else: Format.num(value, locale, 2))

  def ratio(nil, _locale), do: @dash
  def ratio(value, locale), do: Format.num(value, locale, 1)

  def signed(nil, _locale), do: nil
  def signed(pct, locale), do: Format.signed_pct(pct, locale)

  def day(nil, _locale), do: @dash
  def day(%Date{} = date, locale), do: Format.date(date, locale)

  def platform_name("ios"), do: "iOS"
  def platform_name("ipados"), do: "iPadOS"
  def platform_name("macos"), do: "macOS"
  def platform_name("android"), do: "Android"
  def platform_name("watchos"), do: "watchOS"
  def platform_name("tvos"), do: "tvOS"
  def platform_name("visionos"), do: "visionOS"
  def platform_name("web"), do: "Web"
  def platform_name("windows"), do: "Windows"
  def platform_name("linux"), do: "Linux"
  def platform_name("other"), do: dgettext("product_analytics", "Other")
  def platform_name(""), do: dgettext("product_analytics", "Unknown")
  def platform_name(nil), do: dgettext("product_analytics", "Unknown")
  def platform_name(other), do: other

  def granularity_label("hour"), do: dgettext("product_analytics", "Hours")
  def granularity_label("day"), do: dgettext("product_analytics", "Days")
  def granularity_label("week"), do: dgettext("product_analytics", "Weeks")
  def granularity_label("month"), do: dgettext("product_analytics", "Months")

  @doc "Localized name of an ISO country code (the code itself when unknown)."
  def country_name(code) when is_binary(code) and code != "",
    do: MetriOwl.ProductAnalytics.Countries.name(code, Gettext.get_locale(MetriOwlWeb.Gettext))

  def country_name(_), do: dgettext("product_analytics", "Unknown")

  @doc "Name of an app from a map of names by id."
  def app_name(names, app_id), do: Map.get(names, app_id) || @dash

  def value_label(""), do: dgettext("product_analytics", "(not sent)")
  def value_label(nil), do: dgettext("product_analytics", "(not sent)")
  def value_label(value), do: value

  def range_label(%{from: from, to: to}, locale), do: "#{Format.date(from, locale)} – #{Format.date(to, locale)}"

  @doc "Buckets for `SalesComponents.chart/1`: one per UTC day; today is incomplete (dashed)."
  def day_buckets(rows, today \\ Date.utc_today()) do
    Enum.map(rows, fn row ->
      %{date: row.date, period_end: row.date, complete: Date.compare(row.date, today) == :lt, partial: false}
    end)
  end

  @doc "A link with the filter query (and `extra` params) to `path`."
  def href(path, query, extra \\ %{}) do
    params =
      query
      |> Map.merge(extra)
      |> Enum.reject(fn {_k, v} -> v in [nil, ""] end)
      |> Map.new()

    if params == %{}, do: path, else: path <> "?" <> URI.encode_query(params)
  end

  # ------------------------------------------------------------------------------------------------ definitions

  @doc "Definition text of a metric (also used on the page's definition list)."
  def definition_text(:active_installations),
    do:
      dgettext(
        "product_analytics",
        "Distinct installation ids with at least one event in the period (UTC days). Never the sum of daily values."
      )

  def definition_text(:active_windows),
    do:
      dgettext(
        "product_analytics",
        "Distinct installations active in the last 1, 7, 30 and 90 UTC days up to the end of the selected range."
      )

  def definition_text(:new_installations),
    do:
      dgettext(
        "product_analytics",
        "Installations whose first event ever received lies in the period. An installation deleted after the retention period and seen again counts as new."
      )

  def definition_text(:returning_installations),
    do: dgettext("product_analytics", "Installations active in the period that were first seen before it.")

  def definition_text(:sessions),
    do:
      dgettext(
        "product_analytics",
        "Distinct SDK session ids. The SDKs start a new session after one hour of inactivity; a session is not an installation."
      )

  def definition_text(:events), do: dgettext("product_analytics", "Number of events received in the period.")

  def definition_text(:users),
    do:
      dgettext(
        "product_analytics",
        "Daily users: distinct senders per UTC day, from a hash of IP address and User-Agent with a salt that changes every day (as in Aptabase), averaged over the days of the period. Not the same as installations; the IP address is never stored."
      )

  def definition_text(:median_duration),
    do:
      dgettext(
        "product_analytics",
        "Median time from the first to the last event of the sessions of the period (raw data period only). Sessions with a single event last 0 seconds."
      )

  def definition_text(:events_per_session),
    do: dgettext("product_analytics", "Events divided by sessions of the period.")

  def definition_text(:coverage),
    do:
      dgettext(
        "product_analytics",
        "Share of events that carry an installation id (sent by the app or inherited from another event of the same session)."
      )

  def definition_text(:dau),
    do:
      dgettext(
        "product_analytics",
        "Per UTC day: distinct installations with at least one event that day. Adding up days does not give the number of different installations."
      )

  def definition_text(:feature_enabled),
    do:
      dgettext(
        "product_analytics",
        "Installations whose last known feature_state (not older than the validity period) has the feature enabled. Counted from the newest state per installation, never from activation events."
      )

  def definition_text(:feature_share),
    do:
      dgettext(
        "product_analytics",
        "Enabled ÷ installations with a valid state that report this feature."
      )

  def definition_text(:feature_share_active),
    do:
      dgettext(
        "product_analytics",
        "Installations active in the range with the feature enabled ÷ all active installations. Active installations without a valid state count as unknown, so this is a lower bound."
      )

  def definition_text(:feature_usage),
    do:
      dgettext(
        "product_analytics",
        "Events defined as using the feature (for example absence_created) in the range, and the installations that sent them."
      )

  def definition_text(:numeric_properties),
    do:
      dgettext(
        "product_analytics",
        "Numeric properties: sum, average, median, minimum and maximum of the JSON numbers sent in a property of the selected event (raw data period only)."
      )

  def definition_text(:retention),
    do:
      dgettext(
        "product_analytics",
        "Share of a cohort (installations first seen on a UTC day) with at least one event exactly N days later. Only cohorts whose day N is over are counted."
      )

  attr :term, :atom, required: true
  attr :id, :string, required: true
  attr :label, :string, default: nil

  @doc "Small `?` button with a tooltip (keyboard and screen reader reachable)."
  def definition(assigns) do
    assigns = assign(assigns, text: definition_text(assigns.term))

    ~H"""
    <span class="sxDef">
      <button
        type="button"
        class="sxDefBtn"
        aria-describedby={"#{@id}-def"}
        aria-label={dgettext("product_analytics", "Definition") <> if(@label, do: ": #{@label}", else: "")}
      >?</button>
      <span role="tooltip" id={"#{@id}-def"} class="sxDefTip">{@text}</span>
    </span>
    """
  end

  attr :terms, :list, required: true

  @doc "Collapsible list of the definitions used on the page."
  def definitions(assigns) do
    ~H"""
    <details class="sxDefinitions">
      <summary>{dgettext("product_analytics", "How these figures are defined")}</summary>
      <ul>
        <li :for={term <- @terms}>{definition_text(term)}</li>
        <li>
          {dgettext(
            "product_analytics",
            "All days are UTC days. Events of debug builds are excluded unless “Include debug builds” is on."
          )}
        </li>
      </ul>
    </details>
    """
  end

  # ------------------------------------------------------------------------------------------------ tiles

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :value, :string, required: true
  attr :change, :any, default: nil, doc: "ratio or nil"
  attr :compare_label, :string, default: nil
  attr :term, :atom, default: nil
  attr :locale, :string, default: "de"
  slot :foot

  @doc "KPI tile with optional change against the previous period."
  def tile(assigns) do
    assigns = assign(assigns, shown: signed(assigns.change, assigns.locale))

    ~H"""
    <div class="ixKpi sxTile" id={@id}>
      <span class="ixKpiLabel">{@label}<.definition :if={@term} term={@term} id={@id} label={@label} /></span>
      <div class="ixKpiValueRow"><span class="ixKpiValue">{@value}</span></div>
      <div :if={@shown || @compare_label} class="ixKpiDelta">
        <.delta :if={@shown} value={@change} text={@shown} positive_is_good={true} label={@label} />
        <span :if={@compare_label} class="ixKpiCompare">{@compare_label}</span>
      </div>
      <div :if={@foot != []} class="ixKpiFoot">{render_slot(@foot)}</div>
    </div>
    """
  end

  attr :value, :any, required: true
  attr :label, :string, required: true
  attr :locale, :string, default: "de"

  @doc "Share as text plus meter."
  def share_cell(assigns) do
    ~H"""
    <span class="paShare">
      <span class="paShareValue">{share(@value, @locale)}</span>
      <.meter :if={is_number(@value)} value={@value} max={1} label={"#{@label}: #{share(@value, @locale)}"} />
    </span>
    """
  end

  # ------------------------------------------------------------------------------------------------ filters

  attr :id, :string, default: "usage-filters"
  attr :filters, :map, required: true
  attr :path, :string, required: true
  attr :apps, :list, default: [], doc: "[%App{}] for the app selector; [] hides it"
  attr :dims, :map, default: %{versions: [], os_names: [], platforms: []}
  attr :query_extra, :map, default: %{}

  attr :fields, :list,
    default: [:range, :granularity, :app, :platform, :version, :os, :event_name, :device, :country, :browser, :debug]

  attr :require_app, :boolean, default: false

  @doc "Filter form: presets are links, everything else is a `phx-change` form (event `filter`)."
  def filter_bar(assigns) do
    f = assigns.filters
    query = Filters.to_query(f, ["range", "from", "to"])

    assigns =
      assign(assigns,
        presets:
          for preset <- Filters.presets() do
            %{
              key: preset,
              href: href(assigns.path, Map.merge(query, assigns.query_extra), %{"range" => preset}),
              active: f.range == preset
            }
          end,
        reset_href: href(assigns.path, Map.take(Map.merge(query, assigns.query_extra), ["app", "tab"])),
        platforms: Enum.uniq(assigns.dims.platforms ++ List.wrap(f.platform))
      )

    ~H"""
    <form
      id={@id}
      class="sxFilters"
      phx-change="filter"
      phx-submit="filter"
      aria-label={dgettext("product_analytics", "Filters")}
    >
      <div :if={:range in @fields} class="sxPresets" role="group" aria-label={dgettext("product_analytics", "Period")}>
        <.link
          :for={p <- @presets}
          patch={p.href}
          class={["sxPreset", p.active && "active"]}
          aria-current={if p.active, do: "true"}
        >
          {preset_label(p.key)}
        </.link>
      </div>
      <div class="sxFilterGrid">
        <label :if={:range in @fields} class="sxField">
          <span>{dgettext("product_analytics", "From")}</span>
          <input type="date" name="from" value={Date.to_iso8601(@filters.from)} phx-debounce="400" />
        </label>
        <label :if={:range in @fields} class="sxField">
          <span>{dgettext("product_analytics", "To")}</span>
          <input type="date" name="to" value={Date.to_iso8601(@filters.to)} phx-debounce="400" />
        </label>
        <label :if={:app in @fields and @apps != []} class="sxField">
          <span>{dgettext("product_analytics", "App")}</span>
          <select name="app">
            <option :if={!@require_app} value="">{dgettext("product_analytics", "All apps")}</option>
            <option :for={app <- @apps} value={app.id} selected={@filters.app_id == app.id}>{app.name}</option>
          </select>
        </label>
        <label :if={:platform in @fields} class="sxField">
          <span>{dgettext("product_analytics", "Platform")}</span>
          <select name="platform">
            <option value="">{dgettext("product_analytics", "All")}</option>
            <option :for={p <- @platforms} value={p} selected={@filters.platform == p}>{platform_name(p)}</option>
          </select>
        </label>
        <label :if={:version in @fields} class="sxField">
          <span>{dgettext("product_analytics", "App version")}</span>
          <input
            type="text"
            name="version"
            value={@filters.version}
            maxlength="50"
            list={"#{@id}-versions"}
            autocomplete="off"
            phx-debounce="500"
          />
          <datalist id={"#{@id}-versions"}><option :for={v <- @dims.versions} value={v}></option></datalist>
        </label>
        <label :if={:os in @fields} class="sxField">
          <span>{dgettext("product_analytics", "Operating system")}</span>
          <select name="os">
            <option value="">{dgettext("product_analytics", "All")}</option>
            <option :for={os <- Enum.uniq(@dims.os_names ++ List.wrap(@filters.os))} value={os} selected={@filters.os == os}>
              {os}
            </option>
          </select>
        </label>
        <label :if={:event_name in @fields} class="sxField">
          <span>{dgettext("product_analytics", "Event")}</span>
          <input
            type="text"
            name="event_name"
            value={@filters.event_name}
            maxlength="60"
            list={"#{@id}-events"}
            autocomplete="off"
            phx-debounce="500"
          />
          <datalist id={"#{@id}-events"}><option :for={v <- Map.get(@dims, :events, [])} value={v}></option></datalist>
        </label>
        <label :if={:device in @fields} class="sxField">
          <span>{dgettext("product_analytics", "Device")}</span>
          <input
            type="text"
            name="device"
            value={@filters.device}
            maxlength="100"
            list={"#{@id}-devices"}
            autocomplete="off"
            phx-debounce="500"
          />
          <datalist id={"#{@id}-devices"}><option :for={v <- Map.get(@dims, :devices, [])} value={v}></option></datalist>
        </label>
        <label :if={:country in @fields and Map.get(@dims, :countries, []) != []} class="sxField">
          <span>{dgettext("product_analytics", "Country")}</span>
          <select name="country">
            <option value="">{dgettext("product_analytics", "All")}</option>
            <option
              :for={c <- Enum.uniq(Map.get(@dims, :countries, []) ++ List.wrap(@filters.country))}
              value={c}
              selected={@filters.country == c}
            >
              {country_name(c)}
            </option>
          </select>
        </label>
        <label :if={:browser in @fields and Map.get(@dims, :browsers, []) != []} class="sxField">
          <span>{dgettext("product_analytics", "Browser")}</span>
          <select name="browser">
            <option value="">{dgettext("product_analytics", "All")}</option>
            <option
              :for={b <- Enum.uniq(Map.get(@dims, :browsers, []) ++ List.wrap(@filters.browser))}
              value={b}
              selected={@filters.browser == b}
            >
              {b}
            </option>
          </select>
        </label>
        <label :if={:granularity in @fields} class="sxField">
          <span>{dgettext("product_analytics", "Resolution")}</span>
          <select name="g">
            <option value="">{dgettext("product_analytics", "Automatic")}</option>
            <option
              :for={g <- Filters.granularities()}
              value={g}
              selected={@filters.granularity_param == g}
            >
              {granularity_label(g)}
            </option>
          </select>
        </label>
        <label :if={:debug in @fields} class="sxField">
          <span>{dgettext("product_analytics", "Builds")}</span>
          <select name="debug">
            <option value="">{dgettext("product_analytics", "Release builds")}</option>
            <option value="1" selected={@filters.debug and not @filters.debug_only}>
              {dgettext("product_analytics", "Release and debug builds")}
            </option>
            <option value="only" selected={@filters.debug_only}>
              {dgettext("product_analytics", "Only debug builds")}
            </option>
          </select>
        </label>
      </div>
      <input :for={{k, v} <- @query_extra} type="hidden" name={k} value={v} />
      <div class="sxFilterActions">
        <button type="submit" class="button secondary sm">{dgettext("product_analytics", "Apply")}</button>
        <.link patch={@reset_href} class="button ghost sm">{dgettext("product_analytics", "Reset")}</.link>
      </div>
    </form>
    """
  end

  def preset_label("1d"), do: dgettext("product_analytics", "Today")
  def preset_label("today"), do: dgettext("product_analytics", "Today")
  def preset_label("24h"), do: dgettext("product_analytics", "24 hours")
  def preset_label("48h"), do: dgettext("product_analytics", "48 hours")
  def preset_label("yesterday"), do: dgettext("product_analytics", "Yesterday")
  def preset_label("14d"), do: dgettext("product_analytics", "14 days")
  def preset_label("month"), do: dgettext("product_analytics", "This month")
  def preset_label("last_month"), do: dgettext("product_analytics", "Last month")
  def preset_label("all"), do: dgettext("product_analytics", "All time")
  def preset_label("7d"), do: dgettext("product_analytics", "7 days")
  def preset_label("30d"), do: dgettext("product_analytics", "30 days")
  def preset_label("90d"), do: dgettext("product_analytics", "90 days")
  def preset_label("180d"), do: dgettext("product_analytics", "180 days")
  def preset_label("365d"), do: dgettext("product_analytics", "365 days")
  def preset_label(_), do: dgettext("product_analytics", "Custom")

  # ------------------------------------------------------------------------------------------------ map

  attr :id, :string, required: true
  attr :points, :list, required: true, doc: "[%{country, region, users}]"
  attr :locale, :string, required: true

  @doc """
  World map with one dot per country (area ~ active users), drawn on `/world.svg#world` (Natural Earth, public
  domain; equirectangular 1000 × 500). Each dot has a title for screen readers and tooltips.
  """
  def world_map(assigns) do
    by_country =
      assigns.points
      |> Enum.group_by(& &1.country)
      |> Enum.map(fn {country, rows} -> {country, rows |> Enum.map(& &1.users) |> Enum.sum()} end)

    max = by_country |> Enum.map(&elem(&1, 1)) |> Enum.max(fn -> 1 end) |> max(1)

    dots =
      for {country, users} <- by_country, {lon, lat} <- List.wrap(MetriOwl.ProductAnalytics.Countries.point(country)) do
        %{
          x: Float.round((lon + 180) / 360 * 1000, 1),
          y: Float.round((90 - lat) / 180 * 500, 1),
          r: Float.round(3 + 12 * :math.sqrt(users / max), 1),
          label: "#{country_name(country)}: #{count(users, assigns.locale)}"
        }
      end

    assigns = assign(assigns, dots: dots)

    ~H"""
    <svg
      class="paMap"
      id={@id}
      viewBox="0 30 1000 400"
      role="img"
      aria-label={dgettext("product_analytics", "World map of active users")}
    >
      <use href="/world.svg#world" class="paLand" />
      <circle :for={d <- @dots} class="paDot" cx={d.x} cy={d.y} r={d.r}>
        <title>{d.label}</title>
      </circle>
    </svg>
    """
  end

  # ------------------------------------------------------------------------------------------------ export

  attr :query, :map, required: true
  attr :kinds, :list, required: true
  attr :raw, :boolean, default: false, doc: "show the raw event export (admins)"

  @doc "CSV download links (`GET /api/usage/export`) for the current filters."
  def export_menu(assigns) do
    assigns =
      assign(assigns,
        links:
          for(
            kind <- assigns.kinds,
            do: %{
              kind: kind,
              label: export_label(kind),
              href: href("/api/usage/export", assigns.query, %{"kind" => kind})
            }
          ) ++ raw_links(assigns)
      )

    ~H"""
    <details class="sxExport" id="usage-export" phx-mounted={JS.ignore_attributes(["open"])}>
      <summary class="button secondary sm">{dgettext("product_analytics", "CSV export")}</summary>
      <div class="sxExportPanel">
        <ul>
          <li :for={link <- @links}>
            <a href={link.href} download data-export-kind={link.kind}>{link.label}</a>
          </li>
        </ul>
        <p class="muted">
          {dgettext(
            "product_analytics",
            "Aggregated figures only; no installation or session ids. Missing data is an empty cell."
          )}
        </p>
        <p :if={@raw} class="muted">
          {dgettext(
            "product_analytics",
            "Raw events (admins): every event of the filtered range with session and installation ids. The export is recorded in the audit log."
          )}
        </p>
      </div>
    </details>
    """
  end

  def export_label("daily"), do: dgettext("product_analytics", "Daily activity")
  def export_label("events"), do: dgettext("product_analytics", "Events")
  def export_label("versions"), do: dgettext("product_analytics", "App versions")
  def export_label("builds"), do: dgettext("product_analytics", "Builds")
  def export_label("os"), do: dgettext("product_analytics", "Operating systems")
  def export_label("countries"), do: dgettext("product_analytics", "Countries")
  def export_label("errors"), do: dgettext("product_analytics", "Errors")
  def export_label("features"), do: dgettext("product_analytics", "Feature adoption")
  def export_label("retention"), do: dgettext("product_analytics", "Retention cohorts")
  def export_label(other), do: other

  defp raw_links(%{raw: true, query: query}) do
    for format <- ~w(csv json) do
      %{
        kind: "raw-#{format}",
        label: raw_label(format),
        href: href("/api/usage/export/raw", Map.drop(query, ["tab"]), %{"format" => format})
      }
    end
  end

  defp raw_links(_assigns), do: []

  defp raw_label("csv"), do: dgettext("product_analytics", "Raw events (CSV)")
  defp raw_label(_), do: dgettext("product_analytics", "Raw events (JSON Lines)")

  # ------------------------------------------------------------------------------------------------ states

  attr :is_admin, :boolean, default: false

  @doc "No analytics data yet: what to do next."
  def no_data(assigns) do
    ~H"""
    <div class="emptyState paEmpty">
      <h3>{dgettext("product_analytics", "No usage data yet")}</h3>
      <p>
        {dgettext(
          "product_analytics",
          "Create an analytics app key, add the MetriOwl SDK to your app and set this server as host. Events appear here within seconds."
        )}
      </p>
      <div class="inline">
        <.link navigate="/usage/setup" class="button secondary sm">{dgettext("product_analytics", "Add the SDK")}</.link>
        <.link :if={@is_admin} navigate="/settings/usage" class="button sm">{dgettext(
          "product_analytics",
          "Set up analytics"
        )}</.link>
        <span :if={!@is_admin} class="muted">{dgettext(
          "product_analytics",
          "An administrator can set up analytics for an app."
        )}</span>
      </div>
    </div>
    """
  end

  attr :overview, :map, required: true
  attr :locale, :string, default: "de"

  @doc "Notes about missing installation ids and aggregated days."
  def data_notes(assigns) do
    ~H"""
    <div class="paNotes">
      <p :if={!@overview.has_installations and @overview.current.events > 0} class="paNote" role="note">
        <.icon name="alert" size={14} />
        {dgettext(
          "product_analytics",
          "These events carry no installation id. Installation figures are not available; sessions are shown instead and are not installations. Send props.installation_id from the app to count installations."
        )}
      </p>
      <p
        :if={@overview.has_installations and is_number(@overview.current.coverage) and @overview.current.coverage < 0.95}
        class="paNote"
        role="note"
      >
        <.icon name="alert" size={14} />
        {dgettext(
          "product_analytics",
          "Only %{share} of the events carry an installation id; installation figures are lower bounds.",
          share: share(@overview.current.coverage, @locale)
        )}
      </p>
      <p :if={Map.get(@overview, :filtered_partial)} class="paNote" role="note">
        <.icon name="database" size={14} />
        {dgettext(
          "product_analytics",
          "The event, device, country, region and browser filters work on raw data only: days before %{date} are left out.",
          date: day(@overview.raw_from, @locale)
        )}
      </p>
      <p :if={@overview.partial} class="paNote" role="note">
        <.icon name="database" size={14} />
        {dgettext(
          "product_analytics",
          "Raw data is kept from %{date}. Earlier days come from daily aggregates: event and session counts are complete, distinct installations over several days are not available.",
          date: day(@overview.raw_from, @locale)
        )}
      </p>
    </div>
    """
  end
end
