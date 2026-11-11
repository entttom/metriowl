defmodule ReviewRelayWeb.DemoLive.Stats do
  @moduledoc """
  Server page `/server/demo-stats` (demo mode only): anonymous visitor statistics of the public demo
  (`ReviewRelay.DemoMode.Stats`) – visitors, time spent, bounce rate, funnel, pages, actions, sources, devices and
  languages for the last 7, 30 or 90 days, plus sandboxes in use right now. The public demo server account
  (`ReviewRelay.DemoMode.server_account/0`) cannot open it; only real server administrators can.
  """
  use ReviewRelayWeb, :live_view

  alias ReviewRelay.DemoMode
  alias ReviewRelayWeb.Format

  @periods [7, 30, 90]
  @refresh_ms 30_000

  @impl true
  def mount(_params, _session, socket) do
    cond do
      not DemoMode.enabled?() ->
        {:ok, redirect(socket, to: "/server/tenants")}

      public_demo_account?(socket.assigns.current_actor) ->
        {:ok,
         socket
         |> put_flash(:error, %{
           message: dgettext("demo", "The demo statistics are only available to the real server administrators."),
           detail: nil
         })
         |> redirect(to: "/server/tenants")}

      true ->
        if connected?(socket), do: :timer.send_interval(@refresh_ms, :refresh)
        {:ok, assign(socket, page_title: dgettext("demo", "Demo statistics"), days: 30)}
    end
  end

  defp public_demo_account?(%ReviewRelay.Actor{server_admin: %{email: email}}),
    do: String.downcase(to_string(email)) == DemoMode.server_account()

  defp public_demo_account?(_actor), do: false

  @impl true
  def handle_params(params, _url, socket) do
    days =
      case Integer.parse(if(is_binary(params["days"]), do: params["days"], else: "")) do
        {days, ""} when days in @periods -> days
        _ -> 30
      end

    {:noreply, socket |> assign(:days, days) |> load()}
  end

  @impl true
  def handle_info(:refresh, socket), do: {:noreply, load(socket)}

  defp load(socket), do: assign(socket, :stats, ReviewRelay.DemoMode.Stats.dashboard(socket.assigns.days))

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.server
      flash={@flash}
      current_actor={@current_actor}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      main_class="demoStats"
    >
      <.page_header
        title={dgettext("demo", "Demo statistics")}
        description={
          dgettext(
            "demo",
            "Anonymous figures of the public demo: counted on this server per sandbox, without tracking cookies, IP addresses or third parties."
          )
        }
      >
        <:actions>
          <nav class="demoPeriods" aria-label={dgettext("demo", "Period")}>
            <.link
              :for={days <- periods()}
              patch={"/server/demo-stats?days=#{days}"}
              class={["button sm", days == @days && "secondary"]}
              aria-current={if days == @days, do: "page"}
            >
              {dgettext("demo", "%{days} days", days: days)}
            </.link>
          </nav>
        </:actions>
      </.page_header>

      <.stat_grid label={dgettext("demo", "Right now")}>
        <.stat_tile label={dgettext("demo", "Online now")} value={@stats.live.online} tone="accent" />
        <.stat_tile label={dgettext("demo", "Sandboxes in use")} value={@stats.live.active} />
        <.stat_tile label={dgettext("demo", "Sandboxes ready")} value={@stats.live.pool} />
      </.stat_grid>

      <.stat_grid label={dgettext("demo", "Period")}>
        <.stat_tile label={dgettext("demo", "Visitors")} value={Format.int(@stats.totals.visitors, @locale)} />
        <.stat_tile
          label={dgettext("demo", "Median time spent")}
          value={seconds(@stats.totals.median_active_seconds, @locale)}
          hint={dgettext("demo", "Average %{value}", value: seconds(@stats.totals.avg_active_seconds, @locale))}
        />
        <.stat_tile
          label={dgettext("demo", "Bounce rate")}
          value={"#{@stats.totals.bounce_rate} %"}
          hint={dgettext("demo", "Less than 30 s and no action")}
        />
        <.stat_tile
          label={dgettext("demo", "Pages per visit")}
          value={Format.num(@stats.totals.avg_page_views, @locale)}
          hint={dgettext("demo", "%{count} actions per visit", count: Format.num(@stats.totals.avg_actions, @locale))}
        />
      </.stat_grid>

      <div class="demoStatsGrid">
        <.adm_section id="demo-funnel" title={dgettext("demo", "Funnel")}>
          <table class="demoTable">
            <tbody>
              <tr :for={{step, count} <- @stats.funnel}>
                <th scope="row">{funnel_label(step)}</th>
                <td class="num">{Format.int(count, @locale)}</td>
                <td class="demoFunnelCell">
                  <div class="demoFunnelBar" style={"width:#{share(count, @stats.totals.visitors)}%"}></div>
                </td>
              </tr>
            </tbody>
          </table>
        </.adm_section>

        <.adm_section id="demo-daily" title={dgettext("demo", "Per day")}>
          <.empty_list :if={@stats.daily == []} />
          <table :if={@stats.daily != []} class="demoTable">
            <thead>
              <tr>
                <th>{dgettext("demo", "Day")}</th>
                <th class="num">{dgettext("demo", "Visitors")}</th>
                <th class="num">{dgettext("demo", "Median time")}</th>
                <th class="num">{dgettext("demo", "Actions")}</th>
              </tr>
            </thead>
            <tbody>
              <tr :for={row <- @stats.daily}>
                <td>{Format.date(row.day, @locale)}</td>
                <td class="num">{Format.int(row.visitors, @locale)}</td>
                <td class="num">{seconds(row.median_active_seconds, @locale)}</td>
                <td class="num">{Format.int(row.actions, @locale)}</td>
              </tr>
            </tbody>
          </table>
        </.adm_section>

        <.adm_section id="demo-pages" title={dgettext("demo", "Pages")}>
          <.event_table rows={@stats.pages} locale={@locale} />
        </.adm_section>

        <.adm_section id="demo-actions" title={dgettext("demo", "Actions")}>
          <.event_table rows={@stats.actions} locale={@locale} />
        </.adm_section>

        <.adm_section id="demo-sources" title={dgettext("demo", "Sources")}>
          <.key_table rows={@stats.sources} locale={@locale} empty={dgettext("demo", "Direct / unknown")} />
        </.adm_section>

        <.adm_section id="demo-devices" title={dgettext("demo", "Devices and languages")}>
          <.key_table rows={@stats.devices} locale={@locale} empty={dgettext("demo", "Unknown")} />
          <.key_table rows={@stats.locales} locale={@locale} empty={dgettext("demo", "Unknown")} />
        </.adm_section>
      </div>
    </Layouts.server>
    """
  end

  attr :rows, :list, required: true
  attr :locale, :string, required: true

  defp event_table(assigns) do
    ~H"""
    <.empty_list :if={@rows == []} />
    <table :if={@rows != []} class="demoTable">
      <thead>
        <tr>
          <th>{dgettext("demo", "Name")}</th>
          <th class="num">{dgettext("demo", "Count")}</th>
          <th class="num">{dgettext("demo", "Visitors")}</th>
        </tr>
      </thead>
      <tbody>
        <tr :for={row <- @rows}>
          <td><code>{row.name}</code></td>
          <td class="num">{Format.int(row.count, @locale)}</td>
          <td class="num">{Format.int(row.visitors, @locale)}</td>
        </tr>
      </tbody>
    </table>
    """
  end

  attr :rows, :list, required: true
  attr :locale, :string, required: true
  attr :empty, :string, required: true

  defp key_table(assigns) do
    ~H"""
    <.empty_list :if={@rows == []} />
    <table :if={@rows != []} class="demoTable">
      <tbody>
        <tr :for={row <- @rows}>
          <td>{if row.key == "", do: @empty, else: row.key}</td>
          <td class="num">{Format.int(row.count, @locale)}</td>
        </tr>
      </tbody>
    </table>
    """
  end

  defp empty_list(assigns) do
    ~H"""
    <p class="fieldHint">{dgettext("demo", "No visits in this period yet.")}</p>
    """
  end

  defp periods, do: @periods

  defp seconds(value, _locale) when value < 60, do: "#{value} s"
  defp seconds(value, locale), do: Format.duration(value * 1000, locale)

  defp share(_count, 0), do: 0
  defp share(count, total), do: round(count * 100 / total)

  defp funnel_label(:started), do: dgettext("demo", "Demo started")
  defp funnel_label(:explored), do: dgettext("demo", "Viewed 3+ pages")
  defp funnel_label(:acted), do: dgettext("demo", "Did something")
  defp funnel_label(:ai_draft), do: dgettext("demo", "Generated an AI draft")
  defp funnel_label(:published), do: dgettext("demo", "Tried to publish")
end
