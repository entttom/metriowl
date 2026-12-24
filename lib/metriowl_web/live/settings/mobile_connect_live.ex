defmodule MetriOwlWeb.SettingsLive.MobileConnect do
  @moduledoc """
  "Connect mobile app" (`/mobile`, every signed-in user): QR code for the phone's camera, the address to type in, the
  store links and the person's own devices. While the page is open it looks for a newly signed-in device every few
  seconds and confirms it, so nobody has to guess whether the sign-in worked.

  Without a way to sign in (switched off for the server or workspace, an address no phone can reach, too many
  devices) the page names the reason instead of showing a code that leads nowhere.
  """
  use MetriOwlWeb, :live_view

  import MetriOwlWeb.SettingsComponents, only: [copy_button: 1, qr_code: 1]

  alias MetriOwl.Settings.MobileConnect

  @poll_ms 4_000
  # An open tab stops looking after 15 minutes; reloading starts again.
  @max_polls 225

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: schedule()
    address = MobileConnect.address()
    devices = MobileConnect.devices(socket.assigns.current_actor)

    {:ok,
     socket
     |> assign(:page_title, dgettext("settings", "Connect mobile app"))
     |> assign(:address, address)
     |> assign(:link, MobileConnect.link(address))
     |> assign(:stores, MobileConnect.store_urls())
     |> assign(:admin?, socket.assigns.current_actor.role == "admin")
     |> assign(:known_ids, MapSet.new(devices, & &1.id))
     |> assign(:polls, 0)
     |> assign(:connected_device, nil)
     |> assign_devices(devices)}
  end

  @impl true
  def handle_info(:look_for_device, socket) do
    devices = MobileConnect.devices(socket.assigns.current_actor)
    new = Enum.find(devices, &(not MapSet.member?(socket.assigns.known_ids, &1.id)))
    polls = socket.assigns.polls + 1
    if polls < @max_polls, do: schedule()

    socket = socket |> assign(:polls, polls) |> assign_devices(devices)

    if new do
      known = MapSet.new(devices, & &1.id)
      {:noreply, socket |> assign(:known_ids, known) |> assign(:connected_device, new)}
    else
      {:noreply, socket}
    end
  end

  def handle_info(_message, socket), do: {:noreply, socket}

  defp schedule, do: Process.send_after(self(), :look_for_device, @poll_ms)

  defp assign_devices(socket, devices) do
    socket
    |> assign(:devices, devices)
    |> assign(:state, MobileConnect.state(socket.assigns.current_actor, devices, socket.assigns.address))
  end

  defp waiting?(assigns), do: is_nil(assigns.connected_device) and assigns.polls < @max_polls

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :waiting?, waiting?(assigns))

    ~H"""
    <Layouts.app
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      main_class="admMain"
    >
      <div class="admContent admSingle">
        <.page_header
          class="admPageHeader"
          title={dgettext("settings", "Connect mobile app")}
          description={
            dgettext(
              "settings",
              "Answer reviews and support messages, approve drafts and see your numbers on iPhone, iPad and Android."
            )
          }
        />

        <div :if={@connected_device} class="notice good mcSuccess" role="status" id="mobile-connected">
          <span class="mcSuccessIcon" aria-hidden="true"><.icon name="check" size={18} /></span>
          <div>
            <strong>{dgettext("settings", "%{device} is connected.", device: @connected_device.name)}</strong>
            <p>{dgettext("settings", "You can put this page away and continue in the app.")}</p>
          </div>
        </div>

        <.blocked :if={@state not in [:ready, :device_limit]} state={@state} admin?={@admin?} address={@address} />

        <section
          :if={@state in [:ready, :device_limit]}
          class="card mcCard"
          id="mobile-connect"
          aria-labelledby="mobile-connect-title"
        >
          <div class="mcCode">
            <.qr_code
              id="mobile-qr"
              text={@link}
              label={dgettext("settings", "QR code to connect the app with %{address}", address: @address)}
            />
            <p :if={@waiting? and @state == :ready} class="mcWaiting" id="mobile-waiting">
              <span class="mcPulse" aria-hidden="true"></span>{dgettext("settings", "Waiting for your device …")}
            </p>
          </div>

          <div class="mcSteps">
            <h2 id="mobile-connect-title">{dgettext("settings", "Connected in three steps")}</h2>

            <p :if={@state == :device_limit} class="notice warn" id="mobile-limit">
              {dgettext(
                "settings",
                "You have signed in %{count} devices, the most possible. Remove one before you connect another.",
                count: length(@devices)
              )}
              <.link navigate="/security#devices">{dgettext("settings", "Manage devices")}</.link>
            </p>

            <ol>
              <li>
                <strong>{dgettext("settings", "Install the app")}</strong>
                <div class="mcStores">
                  <.store
                    url={@stores.ios}
                    label={dgettext("settings", "Download on the App Store")}
                    soon={dgettext("settings", "Soon on the App Store")}
                  />
                  <.store
                    url={@stores.android}
                    label={dgettext("settings", "Get it on Google Play")}
                    soon={dgettext("settings", "Soon on Google Play")}
                  />
                </div>
              </li>
              <li>
                <strong class="mcDesktop">{dgettext("settings", "Scan the code with the camera")}</strong>
                <strong class="mcTouch">{dgettext("settings", "Open the app with this address")}</strong>
                <p class="mcDesktop">
                  {dgettext("settings", "Point your phone's normal camera at the code and tap the link.")}
                </p>
                <div class="mcTouch">
                  <p>{dgettext("settings", "Is this the phone you want to connect? Then you need no code.")}</p>
                  <a class="button" id="mobile-open-app" href={@link}>
                    <.icon name="phone" />{dgettext("settings", "Open in the app")}
                  </a>
                </div>
              </li>
              <li>
                <strong>{dgettext("settings", "Sign in and confirm the device")}</strong>
                <p>{dgettext("settings", "Sign in the way you do here, also with a passkey or 2FA.")}</p>
              </li>
            </ol>

            <div class="mcAddress">
              <span class="fieldHint" id="mobile-address-label">
                {dgettext("settings", "No camera at hand? Type this address into the app:")}
              </span>
              <div class="mcAddressRow">
                <code id="mobile-address" aria-labelledby="mobile-address-label">{@address}</code>
                <.copy_button
                  id="mobile-address-copy"
                  class="button secondary small"
                  text={@address}
                  label={dgettext("settings", "Copy")}
                  copied_label={dgettext("settings", "Copied")}
                  failed_label={dgettext("settings", "Copying failed")}
                />
              </div>
            </div>
          </div>
        </section>

        <.adm_section
          :if={@devices != []}
          id="mobile-devices"
          flush
          title={dgettext("settings", "Your devices")}
        >
          <:action>
            <.link navigate="/security#devices" class="button secondary small">
              {dgettext("settings", "Manage devices")}
            </.link>
          </:action>
          <ul class="mcDevices">
            <li :for={device <- @devices} id={"mobile-device-#{device.id}"}>
              <.icon name="phone" size={18} />
              <span class="admRowMain">
                <span class="admRowTitle">{device.name}</span>
                <span class="admRowMeta">
                  {if device.platform == "android", do: "Android", else: "iOS / iPadOS"}
                </span>
              </span>
            </li>
          </ul>
        </.adm_section>

        <p class="fieldHint mcPrivacy">
          {dgettext(
            "settings",
            "The code only holds the address of this instance, no password. Your browser never sends the address to metriowl.com."
          )}
        </p>
      </div>
    </Layouts.app>
    """
  end

  attr :url, :string, default: nil
  attr :label, :string, required: true
  attr :soon, :string, required: true

  defp store(assigns) do
    ~H"""
    <a :if={@url} class="button secondary small" href={@url} target="_blank" rel="noopener noreferrer">{@label}</a>
    <span :if={!@url} class="badge">{@soon}</span>
    """
  end

  attr :state, :atom, required: true
  attr :admin?, :boolean, required: true
  attr :address, :string, required: true

  defp blocked(%{state: :server_off} = assigns) do
    ~H"""
    <.empty_state
      class="card"
      icon="phone"
      title={dgettext("settings", "Mobile apps are switched off on this server")}
      text={dgettext("settings", "The server operator can allow them again with METRIOWL_MOBILE_APPS=on.")}
    />
    """
  end

  defp blocked(%{state: :workspace_off} = assigns) do
    ~H"""
    <.empty_state
      class="card"
      icon="phone"
      title={dgettext("settings", "Mobile apps are switched off in this workspace")}
      text={
        if @admin?,
          do: dgettext("settings", "You can allow them under Security. Then every user can sign in with the app."),
          else: dgettext("settings", "Ask an admin of this workspace to allow them.")
      }
    >
      <:action>
        <.link :if={@admin?} navigate="/security#mobile-apps" class="button">
          {dgettext("settings", "Open Security")}
        </.link>
      </:action>
    </.empty_state>
    """
  end

  defp blocked(%{state: :address_unusable} = assigns) do
    ~H"""
    <.empty_state
      class="card"
      icon="phone"
      title={dgettext("settings", "Your phone cannot reach this address")}
      text={
        dgettext(
          "settings",
          "The app needs an https address that also works outside this computer. This instance names %{address}. The server operator sets it with METRIOWL_BASE_URL.",
          address: @address
        )
      }
    />
    """
  end
end
