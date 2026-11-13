defmodule ReviewRelayWeb.StoresLive.DetachedSource do
  @moduledoc """
  `/stores/sources/:id` (admins): sales data that belongs to no store account any more (disconnected, or its account
  was removed). Imported data stays readable in the sales pages; here it is attached to an account of the same store
  again (`Sources.update/3` with the connection – the import resumes and keeps its history) or deleted with everything
  imported (`purge`, step-up). Sources that are attached to an account are managed on that account's page instead.
  """
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.ReviewComponents
  import ReviewRelayWeb.ReviewsLive.Helpers

  alias ReviewRelay.Reviews.{AppSettings, Connections}
  alias ReviewRelay.Sales.Sources
  alias ReviewRelayWeb.SalesLive.SourceSetup
  alias ReviewRelayWeb.StepUpGuard
  alias ReviewRelayWeb.StoresLive.Data

  @sales_events SourceSetup.events()

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    socket = socket |> assign(source_id: id, analytics_one_off: nil) |> StepUpGuard.assign_state() |> load()

    case socket.assigns.source do
      nil -> raise ReviewRelayWeb.ReviewsLive.NotFoundError
      :attached -> {:ok, push_navigate(socket, to: "/stores")}
      source -> {:ok, assign(socket, page_title: source.name)}
    end
  end

  defp load(socket) do
    actor = actor(socket)
    status = Enum.find(Sources.status(actor), &(&1.source.id == socket.assigns.source_id))
    source = status && status.source

    {source, status} =
      case source do
        %{} -> if Data.detached?(source), do: {source, status}, else: {:attached, nil}
        nil -> {nil, nil}
      end

    accounts =
      case source do
        %{store: "google_play"} -> AppSettings.google_connections(actor)
        %{} -> Connections.list(actor)
        _ -> []
      end

    assign(socket, source: source, status: status, accounts: Enum.filter(accounts, & &1.enabled))
  end

  # Re-attached or deleted (here or elsewhere): the source is no longer managed on this page.
  defp leave_if_gone(%{assigns: %{source: %{}}} = socket), do: socket
  defp leave_if_gone(socket), do: push_navigate(socket, to: "/stores")

  @impl true
  def handle_event(event, params, socket) when event in @sales_events do
    {:noreply, socket} = SourceSetup.handle_event(event, params, socket)
    {:noreply, socket |> load() |> leave_if_gone()}
  end

  def handle_event("reattach", %{"account_id" => account_id}, %{assigns: %{source: %{} = source}} = socket)
      when account_id != "" do
    {key, store} =
      if source.store == "google_play", do: {:google_play_connection_id, "google"}, else: {:connection_id, "apple"}

    case Sources.update(actor(socket), source.id, %{key => account_id}) do
      {:ok, _} ->
        {:noreply,
         socket
         |> flash(:info, {"Die Verkaufsdaten sind wieder verbunden.", "The sales data is attached again."})
         |> push_navigate(to: "/stores/#{store}/#{account_id}?tab=sales")}

      error ->
        {:noreply, result(socket, error)}
    end
  end

  def handle_event("reattach", _params, socket),
    do: {:noreply, flash(socket, :error, {"Bitte ein Konto auswählen.", "Please choose an account."})}

  @impl true
  def render(%{source: %{}} = assigns) do
    assigns = assign(assigns, today: ReviewRelay.Sales.Filters.pacific_today())

    ~H"""
    <Layouts.settings
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      title={@source.name}
      description={
        tx(
          "Getrennte Verkaufsdaten: Sie gehören zu keinem Store-Konto mehr. Die importierten Daten bleiben lesbar.",
          "Detached sales data: it belongs to no store account any more. The imported data stays readable."
        )
      }
      back={%{href: ~p"/stores", label: tx("Store-Konten", "Store accounts")}}
    >
      <.adm_section
        id="detached-reattach"
        title={tx("Wieder mit einem Konto verbinden", "Attach to an account again")}
        description={
          tx(
            "Der Import läuft dann mit dem Zugang dieses Kontos weiter; die bisherigen Daten bleiben erhalten.",
            "The import then continues with this account's access; the existing data is kept."
          )
        }
      >
        <%= if @accounts == [] do %>
          <p class="fieldHint">
            {tx("Es gibt kein aktives Konto dieses Stores.", "There is no active account of this store.")}
            <.link class="link" navigate="/stores/new">{tx("Konto verbinden", "Connect account")}</.link>
          </p>
        <% else %>
          <form id="reattach-form" phx-submit="reattach" class="admForm admStack">
            <.field label={tx("Konto", "Account")}>
              <select name="account_id" required>
                <option value="">{tx("Konto wählen …", "Choose an account …")}</option>
                <option :for={account <- @accounts} value={account.id}>{account.name}</option>
              </select>
            </.field>
            <div class="admRowActions">
              <button class="button" type="submit">{tx("Verbinden", "Attach")}</button>
            </div>
          </form>
        <% end %>
      </.adm_section>

      <.adm_section id="sales-source" title={tx("Verkaufsdaten", "Sales data")}>
        <SourceSetup.source_panel
          source={@source}
          status={@status}
          locale={@locale}
          today={@today}
          step_up_active={@step_up_active}
          current_actor={@current_actor}
          one_off={@analytics_one_off}
        />
      </.adm_section>
    </Layouts.settings>
    """
  end

  # Attached to an account meanwhile: that account's page manages it.
  def render(assigns), do: ~H""
end
