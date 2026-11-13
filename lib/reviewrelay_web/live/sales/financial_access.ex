defmodule ReviewRelayWeb.SettingsLive.FinancialAccess do
  @moduledoc """
  `/settings/sales/access` (admins): who may see proceeds, revenue and payouts. Admins always can; other people only
  with an explicit grant (`ReviewRelay.Sales.Access`, audited there). Grant and withdraw need a step-up.
  Formerly a section of the sales data settings; it is a question of people, not of store accounts.
  """
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.ReviewsLive.Helpers, only: [result: 2]

  alias ReviewRelay.Accounts.User
  alias ReviewRelay.{Actor, Tenancy}
  alias ReviewRelay.Sales.Access
  alias ReviewRelayWeb.{SecurityComponents, StepUpGuard}

  @impl true
  def mount(_params, _session, socket) do
    if Actor.admin?(socket.assigns.current_actor) do
      {:ok,
       socket
       |> assign(page_title: dgettext("sales", "Financial access"))
       |> StepUpGuard.assign_state()
       |> load()}
    else
      {:ok, push_navigate(socket, to: "/")}
    end
  end

  defp load(socket) do
    actor = socket.assigns.current_actor

    grants =
      case Access.list_grants(actor) do
        {:ok, grants} -> grants
        _ -> []
      end

    granted_ids = MapSet.new(grants, & &1.user_id)

    assign(socket,
      grants: grants,
      candidates: actor |> users() |> Enum.reject(&(&1.role == "admin" or MapSet.member?(granted_ids, &1.id)))
    )
  end

  defp users(actor) do
    User |> Ash.Query.sort(display_name: :asc) |> Ash.read!(Tenancy.opts(actor))
  rescue
    _ -> []
  end

  @impl true
  def handle_event("grant", %{"user_id" => user_id} = params, socket) when user_id != "" do
    StepUpGuard.run(socket, params, fn socket ->
      socket =
        case Access.grant(socket.assigns.current_actor, user_id) do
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
        case Access.revoke(socket.assigns.current_actor, user_id) do
          :ok -> put_flash(socket, :info, dgettext("sales", "Financial access withdrawn."))
          error -> result(socket, error)
        end

      {:noreply, load(socket)}
    end)
  end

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
      title={dgettext("sales", "Financial access")}
      description={
        dgettext(
          "sales",
          "Who may see proceeds, revenue and payouts. Admins always can; other people only with an explicit grant."
        )
      }
    >
      <.adm_section id="sales-finance-access" title={dgettext("sales", "People with financial access")}>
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
    </Layouts.settings>
    """
  end
end
