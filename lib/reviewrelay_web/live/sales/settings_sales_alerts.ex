defmodule ReviewRelayWeb.SettingsLive.SalesAlerts do
  @moduledoc """
  `/settings/sales/alerts` (admins): alert rules per kind with threshold, minimum sample, history, cooldown, minimum
  severity, app scope and the on/off switch (`ReviewRelay.Sales.Alerts`). Rules evaluate stored insights only; alerts
  about money reach only people with financial access.
  """
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.ReviewsLive.Helpers, only: [result: 2]

  alias ReviewRelay.Actor
  alias ReviewRelay.Sales.Alerts
  alias ReviewRelayWeb.SalesLive.State

  @severities ~w(info warning critical)

  @impl true
  def mount(_params, _session, socket) do
    if Actor.admin?(socket.assigns.current_actor) do
      {:ok,
       socket
       |> assign(
         page_title: dgettext("sales", "Alert rules"),
         apps: State.accessible_apps(socket.assigns.current_actor)
       )
       |> load()}
    else
      {:ok, push_navigate(socket, to: "/")}
    end
  end

  defp load(socket), do: assign(socket, rules: Alerts.list_rules(socket.assigns.current_actor))

  @impl true
  def handle_event("save_rule", params, socket) do
    case rule_attrs(params) do
      {:ok, attrs} ->
        socket =
          case Alerts.save_rule(socket.assigns.current_actor, attrs) do
            {:ok, _rule} -> put_flash(socket, :info, dgettext("sales", "Alert rule saved."))
            error -> result(socket, error)
          end

        {:noreply, load(socket)}

      {:error, message} ->
        {:noreply, put_flash(socket, :error, message)}
    end
  end

  # Whole-percent thresholds and counts; everything else is refused before it reaches the domain.
  defp rule_attrs(params) do
    kind = params["kind"]

    with true <- kind in Alerts.kinds() or {:error, dgettext("sales", "Unknown rule type.")},
         {:ok, threshold} <-
           number(
             params["threshold_pct"],
             dgettext("sales", "The threshold must be a number between 1 and 1000 percent."),
             1,
             1000
           ),
         {:ok, min_sample} <-
           integer(
             params["min_sample"],
             dgettext("sales", "The minimum sample must be a whole number between 0 and 100000."),
             0,
             100_000
           ),
         {:ok, history} <-
           integer(
             params["min_history_days"],
             dgettext("sales", "The history must be a whole number of days between 0 and 365."),
             0,
             365
           ),
         {:ok, cooldown} <-
           integer(
             params["cooldown_hours"],
             dgettext("sales", "The cooldown must be a whole number of hours between 0 and 720."),
             0,
             720
           ) do
      app_id = if params["app_id"] in [nil, ""], do: nil, else: params["app_id"]

      {:ok,
       %{
         kind: kind,
         app_id: app_id,
         enabled: params["enabled"] in ["1", "true", "on"],
         threshold_pct: threshold,
         min_sample: min_sample,
         min_history_days: history,
         cooldown_hours: cooldown,
         min_severity: if(params["min_severity"] in @severities, do: params["min_severity"], else: "info")
       }}
    else
      {:error, message} -> {:error, message}
      _ -> {:error, dgettext("sales", "The rule could not be saved.")}
    end
  end

  defp number(value, message, min, max) do
    case Float.parse(String.replace(to_string(value || ""), ",", ".")) do
      {n, ""} when n >= min and n <= max -> {:ok, n}
      _ -> {:error, message}
    end
  end

  defp integer(value, message, min, max) do
    case Integer.parse(to_string(value || "")) do
      {n, ""} when n >= min and n <= max -> {:ok, n}
      _ -> {:error, message}
    end
  end

  defp kind_label("revenue_drop"), do: dgettext("sales", "Revenue drop")
  defp kind_label("download_change"), do: dgettext("sales", "Download change")
  defp kind_label("conversion_change"), do: dgettext("sales", "Conversion change")
  defp kind_label("post_release"), do: dgettext("sales", "Change after a release")
  defp kind_label("review_revenue_combo"), do: dgettext("sales", "Reviews and revenue together")
  defp kind_label("sync_failure"), do: dgettext("sales", "Import problem")
  defp kind_label(other), do: other

  defp kind_hint("revenue_drop"),
    do: dgettext("sales", "Proceeds fall compared with the baseline. Only people with financial access are notified.")

  defp kind_hint("download_change"),
    do: dgettext("sales", "Downloads rise or fall compared with the weekday-aware baseline.")

  defp kind_hint("conversion_change"), do: dgettext("sales", "The ratio of downloads to page views falls.")

  defp kind_hint("post_release"),
    do: dgettext("sales", "Figures or ratings differ around a release. A coincidence in time, not a cause.")

  defp kind_hint("review_revenue_combo"),
    do: dgettext("sales", "Negative reviews and sales move together in the same period.")

  defp kind_hint("sync_failure"), do: dgettext("sales", "A source stops importing or lost permissions.")
  defp kind_hint(_), do: nil

  defp threshold_value(nil), do: ""
  defp threshold_value(%Decimal{} = d), do: d |> Decimal.normalize() |> Decimal.to_string(:normal)

  defp threshold_value(n) when is_float(n),
    do: if(n == Float.round(n, 0), do: Integer.to_string(round(n)), else: Float.to_string(n))

  defp threshold_value(n), do: to_string(n)

  defp scope_label(rule, apps) do
    case rule.app_id do
      nil -> dgettext("sales", "All apps")
      id -> Enum.find_value(apps, dgettext("sales", "One app"), &(&1.id == id && &1.name))
    end
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, kinds: Alerts.kinds(), severities: @severities)

    ~H"""
    <Layouts.settings
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      title={dgettext("sales", "Alert rules")}
      description={
        dgettext(
          "sales",
          "When ReviewRelay notifies about sales and download changes. Rules look at stored insights, never at raw data."
        )
      }
      back={%{href: "/settings/sales", label: dgettext("sales", "Sales data (Apple)")}}
    >
      <div class="notice info" role="note">
        <strong>{dgettext("sales", "How alerts work")}</strong>
        <p>
          {dgettext(
            "sales",
            "Alerts are skipped for imported history, limited per hour and sent only to people with access to the app. Alerts about money go only to people with financial access."
          )}
        </p>
      </div>

      <.adm_section
        id="alert-rules"
        title={dgettext("sales", "Rules")}
        description={
          dgettext(
            "sales",
            "The threshold is the change in percent that triggers an alert. Small samples never trigger one."
          )
        }
      >
        <.empty_state
          :if={@rules == []}
          compact
          icon="notifications"
          title={dgettext("sales", "No rules yet")}
          text={
            dgettext(
              "sales",
              "Default rules are created when the first source is connected. You can also add a rule below."
            )
          }
        />
        <div :if={@rules != []} class="sxRuleList">
          <form
            :for={rule <- @rules}
            id={"rule-#{rule.kind}-#{rule.app_id || "all"}"}
            phx-submit="save_rule"
            class="sxRule"
            aria-labelledby={"rule-#{rule.kind}-#{rule.app_id || "all"}-title"}
          >
            <input type="hidden" name="kind" value={rule.kind} />
            <input type="hidden" name="app_id" value={rule.app_id} />
            <div class="sxRuleHead">
              <h3 id={"rule-#{rule.kind}-#{rule.app_id || "all"}-title"}>{kind_label(rule.kind)}</h3>
              <span class="badge">{scope_label(rule, @apps)}</span>
              <span :if={rule.kind == "revenue_drop"} class="badge info">{dgettext("sales", "Financial")}</span>
            </div>
            <p :if={kind_hint(rule.kind)} class="fieldHint">{kind_hint(rule.kind)}</p>
            <div class="admGrid3">
              <.field label={dgettext("sales", "Threshold (%)")}>
                <input name="threshold_pct" inputmode="decimal" value={threshold_value(rule.threshold_pct)} required />
              </.field>
              <.field label={dgettext("sales", "Minimum sample")}>
                <input name="min_sample" inputmode="numeric" value={rule.min_sample} required />
              </.field>
              <.field label={dgettext("sales", "Minimum history (days)")}>
                <input name="min_history_days" inputmode="numeric" value={rule.min_history_days} required />
              </.field>
              <.field label={dgettext("sales", "Cooldown (hours)")}>
                <input name="cooldown_hours" inputmode="numeric" value={rule.cooldown_hours} required />
              </.field>
              <.field label={dgettext("sales", "Minimum severity")}>
                <select name="min_severity">
                  <option :for={s <- @severities} value={s} selected={rule.min_severity == s}>{severity_name(s)}</option>
                </select>
              </.field>
              <.check_field name="enabled" label={dgettext("sales", "Active")} checked={rule.enabled} />
            </div>
            <div class="formActions">
              <button type="submit" class="button secondary sm">{dgettext("sales", "Save rule")}</button>
            </div>
          </form>
        </div>
      </.adm_section>

      <.adm_section
        id="alert-add"
        title={dgettext("sales", "Add a rule for one app")}
        description={dgettext("sales", "A rule for an app replaces the all-apps rule of the same type for that app.")}
      >
        <form id="add-rule" phx-submit="save_rule" class="stack">
          <div class="admGrid2">
            <.field label={dgettext("sales", "Rule type")}>
              <select name="kind" required>
                <option :for={kind <- @kinds} value={kind}>{kind_label(kind)}</option>
              </select>
            </.field>
            <.field label={dgettext("sales", "App")}>
              <select name="app_id">
                <option value="">{dgettext("sales", "All apps")}</option>
                <option :for={app <- @apps} value={app.id}>{app.name}</option>
              </select>
            </.field>
            <.field label={dgettext("sales", "Threshold (%)")}>
              <input name="threshold_pct" inputmode="decimal" value="20" required />
            </.field>
            <.field label={dgettext("sales", "Minimum sample")}>
              <input name="min_sample" inputmode="numeric" value="50" required />
            </.field>
            <.field label={dgettext("sales", "Minimum history (days)")}>
              <input name="min_history_days" inputmode="numeric" value="28" required />
            </.field>
            <.field label={dgettext("sales", "Cooldown (hours)")}>
              <input name="cooldown_hours" inputmode="numeric" value="24" required />
            </.field>
            <.field label={dgettext("sales", "Minimum severity")}>
              <select name="min_severity">
                <option :for={s <- @severities} value={s} selected={s == "warning"}>{severity_name(s)}</option>
              </select>
            </.field>
          </div>
          <.check_field name="enabled" label={dgettext("sales", "Active")} checked />
          <div class="formActions"><button type="submit" class="button">{dgettext("sales", "Add rule")}</button></div>
        </form>
      </.adm_section>
    </Layouts.settings>
    """
  end

  defp severity_name("info"), do: dgettext("sales", "Notice")
  defp severity_name("warning"), do: dgettext("sales", "Warning")
  defp severity_name("critical"), do: dgettext("sales", "Critical")
end
