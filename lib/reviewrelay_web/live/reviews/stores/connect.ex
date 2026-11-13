defmodule ReviewRelayWeb.StoresLive.Connect do
  @moduledoc """
  `/stores/new` (admins): “Connect account”. Step 1 asks for the store (`?store=apple|google`), step 2 shows the guide
  and the credential form of that store. After saving, the new account's page opens:

    * App Store: the key is tested, the apps of the account are fetched right away and the overview shows the
      checklist with the optional next step (sales data).
    * Google Play: the apps tab opens and loads the apps the service account can access, to pick from.
  """
  use ReviewRelayWeb, :live_view

  import ReviewRelayWeb.ReviewComponents
  import ReviewRelayWeb.ReviewsLive.Helpers
  import ReviewRelayWeb.StoresLive.Components

  alias ReviewRelay.Reviews.{AppSettings, Connections}
  alias ReviewRelayWeb.StepUpGuard

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket |> assign(page_title: tx("Konto verbinden", "Connect account"), store: nil) |> StepUpGuard.assign_state()}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    store = if params["store"] in ["apple", "google"], do: params["store"], else: nil
    {:noreply, assign(socket, store: store)}
  end

  @impl true
  # Security review finding 4: store credentials need a step-up.
  def handle_event("create", params, %{assigns: %{store: "apple"}} = socket) do
    StepUpGuard.run(socket, params, fn socket ->
      case Connections.create_connection(actor(socket), params) do
        {:ok, text, id} ->
          # Fetch the apps right away: the user should not need a second step before anything works.
          socket = socket |> flash(:info, text) |> result(Connections.sync(actor(socket), id))
          {:noreply, push_navigate(socket, to: "/stores/apple/#{id}?welcome=1")}

        {:error, text, detail, id} ->
          {:noreply, socket |> flash(:error, text, detail) |> push_navigate(to: "/stores/apple/#{id}?tab=access")}

        error ->
          {:noreply, result(socket, error)}
      end
    end)
  end

  def handle_event("create", params, %{assigns: %{store: "google"}} = socket) do
    StepUpGuard.run(socket, params, fn socket ->
      params = Map.put(params, "enabled", "1")

      case AppSettings.create_google_connection(actor(socket), params) do
        {:ok, text, id} ->
          {:noreply,
           socket |> flash(:info, text) |> push_navigate(to: "/stores/google/#{id}?tab=apps&discover=1&welcome=1")}

        error ->
          {:noreply, result(socket, error)}
      end
    end)
  end

  def handle_event("create", _params, socket), do: {:noreply, socket}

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
      title={tx("Konto verbinden", "Connect account")}
      description={
        tx(
          "Verbinde ein Konto bei App Store Connect oder der Google Play Console. Danach holt ReviewRelay die Apps und ihre Reviews.",
          "Connect an App Store Connect or Google Play Console account. ReviewRelay then fetches its apps and their reviews."
        )
      }
      back={%{href: ~p"/stores", label: tx("Store-Konten", "Store accounts")}}
    >
      <ol class="stSteps" aria-label={tx("Schritte", "Steps")}>
        <li class={if @store, do: "done", else: "current"} aria-current={if !@store, do: "step"}>
          {tx("Store wählen", "Choose store")}
        </li>
        <li class={if @store, do: "current"} aria-current={if @store, do: "step"}>
          {tx("Zugang eintragen", "Enter access")}
        </li>
        <li>{tx("Apps übernehmen", "Take over apps")}</li>
        <li>{tx("Optional: Verkaufszahlen", "Optional: sales data")}</li>
      </ol>

      <%= case @store do %>
        <% nil -> %>
          <div class="stChoice" id="store-choice">
            <.link patch="/stores/new?store=apple" class="stChoiceCard" id="choose-apple">
              <.store_tag store={:apple} />
              <strong>{tx("App Store Connect", "App Store Connect")}</strong>
              <span>
                {tx(
                  "Du brauchst einen API-Schlüssel (Key ID, Issuer ID und .p8-Datei). Dauert etwa 3 Minuten.",
                  "You need an API key (Key ID, Issuer ID and .p8 file). Takes about 3 minutes."
                )}
              </span>
            </.link>
            <.link patch="/stores/new?store=google" class="stChoiceCard" id="choose-google">
              <.store_tag store={:google} />
              <strong>{tx("Google Play Console", "Google Play Console")}</strong>
              <span>
                {tx(
                  "Du brauchst einen Service-Account aus der Google Cloud Console (JSON-Schlüssel). Dauert etwa 10 Minuten.",
                  "You need a service account from the Google Cloud Console (JSON key). Takes about 10 minutes."
                )}
              </span>
            </.link>
          </div>
        <% "apple" -> %>
          <form class="admConnForm" phx-submit="create" id="store-connect-form">
            <.adm_section
              title={tx("App-Store-Connect-API-Schlüssel", "App Store Connect API key")}
              description={
                tx(
                  "Der private Schlüssel wird verschlüsselt gespeichert und nie wieder angezeigt.",
                  "The private key is stored encrypted and never shown again."
                )
              }
            >
              <ReviewRelayWeb.SetupGuide.app_store
                id="connect-guide"
                submit={tx("Verbinden und testen", "Connect and test")}
              />
              <.apple_fields locale={@locale} />
              <ReviewRelayWeb.SecurityComponents.step_up_fields
                actor={@current_actor}
                locale={@locale}
                active={@step_up_active}
              />
              <:footer>
                <.link class="button secondary" patch="/stores/new">{tx("Zurück", "Back")}</.link>
                <span class="admFootNote">{tx(
                  "Der Schlüssel wird beim Verbinden getestet, danach werden die Apps abgerufen.",
                  "The key is tested when connecting; afterwards the apps are fetched."
                )}</span>
                <button class="button" type="submit" phx-disable-with={tx("Wird verbunden …", "Connecting …")}>
                  {tx("Verbinden und testen", "Connect and test")}
                </button>
              </:footer>
            </.adm_section>
          </form>
        <% "google" -> %>
          <form class="admConnForm" phx-submit="create" id="store-connect-form">
            <.adm_section
              title={tx("Google-Play-Service-Account", "Google Play service account")}
              description={
                tx(
                  "Die Zugangsdaten werden verschlüsselt gespeichert und nie wieder angezeigt.",
                  "The credentials are stored encrypted and never shown again."
                )
              }
            >
              <ReviewRelayWeb.SetupGuide.google_play id="connect-guide" onboarding={false} />
              <.google_fields />
              <ReviewRelayWeb.SecurityComponents.step_up_fields
                actor={@current_actor}
                locale={@locale}
                active={@step_up_active}
              />
              <:footer>
                <.link class="button secondary" patch="/stores/new">{tx("Zurück", "Back")}</.link>
                <span class="admFootNote">{tx(
                  "Danach lädst du die Apps, auf die der Service-Account Zugriff hat.",
                  "Afterwards you load the apps the service account can access."
                )}</span>
                <button class="button" type="submit" phx-disable-with={tx("Wird verbunden …", "Connecting …")}>
                  {tx("Verbinden", "Connect")}
                </button>
              </:footer>
            </.adm_section>
          </form>
      <% end %>
    </Layouts.settings>
    """
  end
end
