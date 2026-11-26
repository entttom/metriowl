defmodule ReviewRelayWeb.SettingsLive.SalesGoals do
  @moduledoc """
  `/settings/sales/goals` (admins): the team's target currency for converted amounts
  (`ReviewRelay.Sales.Preferences`) and the monthly earnings goal of the team and of single apps
  (`ReviewRelay.Sales.Goals`). A goal is set from a month on and stays valid until it is changed; an empty amount
  removes it from that month on.
  """
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.SalesComponents, only: [money: 3, month_label: 2]

  alias ReviewRelay.Actor
  alias ReviewRelay.Sales.{Filters, Goals, Preferences}
  alias ReviewRelayWeb.I18n
  alias ReviewRelayWeb.SalesLive.State

  @impl true
  def mount(_params, _session, socket) do
    if Actor.admin?(socket.assigns.current_actor) do
      today = Filters.pacific_today()
      current = month_key(today)
      next = month_key(Date.add(Date.end_of_month(today), 1))

      {:ok,
       socket
       |> assign(
         page_title: dgettext("sales", "Earnings goal"),
         apps: State.accessible_apps(socket.assigns.current_actor),
         currencies: Preferences.currencies(),
         months: [current, next],
         month: current
       )
       |> load()}
    else
      {:ok, push_navigate(socket, to: "/")}
    end
  end

  defp month_key(date), do: date |> Date.to_iso8601() |> binary_part(0, 7)

  defp load(socket) do
    actor = socket.assigns.current_actor

    assign(socket,
      team_currency: Preferences.team_currency(actor) || Preferences.fallback(),
      goals: Goals.for_month(actor, socket.assigns.month)
    )
  end

  @impl true
  def handle_event("pick_month", %{"month" => month}, socket) do
    if month in socket.assigns.months,
      do: {:noreply, socket |> assign(month: month) |> load()},
      else: {:noreply, socket}
  end

  def handle_event("save_currency", %{"currency" => code}, socket) do
    case Preferences.set_team_currency(socket.assigns.current_actor, code) do
      {:ok, _} -> {:noreply, socket |> put_flash(:info, dgettext("sales", "Target currency saved.")) |> load()}
      {:error, error} -> {:noreply, put_flash(socket, :error, I18n.error_message(error, socket.assigns.locale))}
    end
  end

  def handle_event("save_goal", params, socket) do
    app_id = if params["app_id"] in [nil, ""], do: nil, else: params["app_id"]
    month = if params["month"] in socket.assigns.months, do: params["month"], else: socket.assigns.month
    amount = if is_binary(params["amount"]), do: params["amount"], else: ""

    case Goals.set(socket.assigns.current_actor, app_id, month, amount) do
      {:ok, nil} -> {:noreply, socket |> put_flash(:info, dgettext("sales", "Goal removed.")) |> load()}
      {:ok, _} -> {:noreply, socket |> put_flash(:info, dgettext("sales", "Goal saved.")) |> load()}
      {:error, error} -> {:noreply, put_flash(socket, :error, I18n.error_message(error, socket.assigns.locale))}
    end
  end

  defp amount_value(nil), do: ""
  defp amount_value(%{amount: amount}), do: amount |> Decimal.normalize() |> Decimal.to_string(:normal)

  defp since(%{since: month}, locale) do
    [y, m] = String.split(month, "-")
    month_label(Date.new!(String.to_integer(y), String.to_integer(m), 1), locale)
  end

  defp month_name(key, locale), do: since(%{since: key}, locale)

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
      title={dgettext("sales", "Earnings goal")}
      description={
        dgettext(
          "sales",
          "The team's monthly earnings goal and the currency converted amounts are shown in. Only people with financial access see goals and earnings."
        )
      }
    >
      <.adm_section
        id="sales-target-currency"
        title={dgettext("sales", "Target currency")}
        description={
          dgettext(
            "sales",
            "Converted amounts and goals use this currency. Everyone can choose another one for themselves on the sales page."
          )
        }
      >
        <form id="target-currency" phx-submit="save_currency" class="stack">
          <.field label={dgettext("sales", "Currency")}>
            <select name="currency">
              <option :for={c <- @currencies} value={c} selected={c == @team_currency}>{c}</option>
            </select>
          </.field>
          <div class="formActions">
            <button type="submit" class="button secondary sm">{dgettext("sales", "Save")}</button>
          </div>
        </form>
      </.adm_section>

      <.adm_section
        id="sales-goals"
        title={dgettext("sales", "Monthly goal")}
        description={
          dgettext(
            "sales",
            "A goal applies from the chosen month on until it is changed; past months keep their goal. Leave the amount empty to remove it."
          )
        }
      >
        <form id="goal-month" phx-change="pick_month" class="stack">
          <.field label={dgettext("sales", "From month")}>
            <select name="month">
              <option :for={m <- @months} value={m} selected={m == @month}>{month_name(m, @locale)}</option>
            </select>
          </.field>
        </form>

        <form id="goal-team" phx-submit="save_goal" class="stack">
          <input type="hidden" name="month" value={@month} />
          <.field
            label={dgettext("sales", "Team goal (%{currency})", currency: @team_currency)}
            hint={
              @goals.total &&
                dgettext("sales", "Currently %{amount}, set from %{month}",
                  amount: money(@goals.total.amount, @locale, @goals.total.currency),
                  month: since(@goals.total, @locale)
                )
            }
          >
            <input
              name="amount"
              inputmode="decimal"
              value={amount_value(@goals.total)}
              placeholder="1500"
              autocomplete="off"
            />
          </.field>
          <div class="formActions"><button type="submit" class="button sm">{dgettext("sales", "Save goal")}</button></div>
        </form>

        <div :if={@apps != []} class="stack">
          <h3>{dgettext("sales", "Goals per app (optional)")}</h3>
          <form :for={app <- @apps} id={"goal-app-#{app.id}"} phx-submit="save_goal" class="admGrid2 sxGoalForm">
            <input type="hidden" name="month" value={@month} />
            <input type="hidden" name="app_id" value={app.id} />
            <.field label={app.name}>
              <input
                name="amount"
                inputmode="decimal"
                value={amount_value(Map.get(@goals.apps, app.id))}
                placeholder={dgettext("sales", "No goal")}
                autocomplete="off"
              />
            </.field>
            <div class="formActions">
              <button type="submit" class="button secondary sm">{dgettext("sales", "Save")}</button>
            </div>
          </form>
        </div>
      </.adm_section>
    </Layouts.settings>
    """
  end
end
