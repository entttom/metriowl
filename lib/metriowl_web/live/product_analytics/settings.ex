defmodule MetriOwlWeb.ProductAnalyticsLive.Settings do
  @moduledoc """
  `/settings/usage` (admins): analytics app keys (create, show/copy, assign to an app and platform, pause, rotate with
  a grace period, revoke), the SDK quick start, feature definitions, retention and limits, and deletion on request.
  Every change goes through `MetriOwl.ProductAnalytics.{Keys, Features, Config, Privacy}`, which check the role
  again and write the audit log.
  """
  use MetriOwlWeb, :live_view

  import MetriOwlWeb.ReviewsLive.Helpers, only: [result: 2]
  import MetriOwlWeb.ProductAnalyticsComponents, only: [platform_name: 1, day: 2]

  alias MetriOwl.Actor
  alias MetriOwl.ProductAnalytics.{AppKey, Config, Features, Flags, Keys, Privacy, Query}
  alias MetriOwlWeb.{Format, SettingsComponents}

  @impl true
  def mount(_params, _session, socket) do
    if Actor.admin?(socket.assigns.current_actor) do
      {:ok,
       socket
       |> assign(page_title: dgettext("product_analytics", "Product analytics"), editing: nil, new_key: nil)
       |> load()}
    else
      {:ok, push_navigate(socket, to: "/")}
    end
  end

  defp load(socket) do
    actor = socket.assigns.current_actor
    apps = Query.accessible_apps(actor)

    integrations =
      try do
        actor |> MetriOwl.Public.Telemetry.list_integrations() |> Enum.filter(&(&1.provider == "generic"))
      rescue
        _ -> []
      end

    requests =
      try do
        MetriOwl.Intelligence.FeatureRequests.list(actor.tenant_id, actor)
      rescue
        _ -> []
      end

    assign(socket,
      apps: apps,
      app_names: Map.new(apps, &{&1.id, &1.name}),
      keys: Keys.list(actor),
      features: Features.list_all(actor),
      flags: Flags.list(actor),
      settings: Config.for_actor(actor),
      rejections: rejections(actor),
      geo_mode: MetriOwl.ProductAnalytics.Geo.mode(),
      integrations: integrations,
      requests: requests,
      host: MetriOwlWeb.PublicURL.base_url()
    )
  end

  defp rejections(actor) do
    actor.tenant_id
    |> MetriOwl.ProductAnalytics.Rejections.summary()
    |> Enum.group_by(& &1.key_id)
  rescue
    _ -> %{}
  end

  @doc false
  def rejection_label("rate_limited"), do: dgettext("product_analytics", "rate limit")
  def rejection_label("payload_too_large"), do: dgettext("product_analytics", "too large")
  def rejection_label("invalid_json"), do: dgettext("product_analytics", "invalid JSON")
  def rejection_label("invalid_event"), do: dgettext("product_analytics", "invalid events")
  def rejection_label("quota_exceeded"), do: dgettext("product_analytics", "daily limit")
  def rejection_label("key_disabled"), do: dgettext("product_analytics", "key paused")
  def rejection_label("session_limit"), do: dgettext("product_analytics", "session limit")
  def rejection_label("debug_not_stored"), do: dgettext("product_analytics", "debug builds not stored")
  def rejection_label("error_quota_exceeded"), do: dgettext("product_analytics", "error report limit")
  def rejection_label("error_reports_invalid"), do: dgettext("product_analytics", "invalid error reports")
  def rejection_label(other), do: other

  # ------------------------------------------------------------------------------------------------ keys

  @impl true
  def handle_event("create_key", params, socket) do
    case Keys.create(socket.assigns.current_actor, Map.take(params, ~w(app_id platform label telemetry_integration_id))) do
      {:ok, key} ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           dgettext("product_analytics", "Key created. The guide “Add the SDK” (/usage/setup) shows how to use it.")
         )
         |> assign(new_key: key.id)
         |> load()}

      error ->
        {:noreply, result(socket, error)}
    end
  end

  def handle_event("update_key", %{"key_id" => id} = params, socket) do
    attrs = Map.take(params, ~w(app_id platform label telemetry_integration_id))

    case Keys.update(socket.assigns.current_actor, id, attrs) do
      {:ok, _} ->
        {:noreply,
         socket |> put_flash(:info, dgettext("product_analytics", "Key updated.")) |> assign(editing: nil) |> load()}

      error ->
        {:noreply, result(socket, error)}
    end
  end

  def handle_event("edit_key", %{"id" => id}, socket), do: {:noreply, assign(socket, editing: id)}
  def handle_event("cancel_edit", _params, socket), do: {:noreply, assign(socket, editing: nil)}

  def handle_event("disable_key", %{"id" => id}, socket),
    do:
      key_action(
        socket,
        Keys.disable(socket.assigns.current_actor, id),
        dgettext("product_analytics", "Key paused. Events with it are rejected (403).")
      )

  def handle_event("enable_key", %{"id" => id}, socket),
    do:
      key_action(
        socket,
        Keys.enable(socket.assigns.current_actor, id),
        dgettext("product_analytics", "Key active again.")
      )

  def handle_event("revoke_key", %{"id" => id}, socket),
    do: key_action(socket, Keys.revoke(socket.assigns.current_actor, id), dgettext("product_analytics", "Key revoked."))

  def handle_event("rotate_key", %{"key_id" => id} = params, socket) do
    case Keys.rotate(socket.assigns.current_actor, id, params["grace_days"] || "30") do
      {:ok, key} ->
        {:noreply,
         socket
         |> put_flash(
           :info,
           dgettext("product_analytics", "New key created. The old key keeps working until its grace period ends.")
         )
         |> assign(new_key: key.id)
         |> load()}

      error ->
        {:noreply, result(socket, error)}
    end
  end

  # ------------------------------------------------------------------------------------------------ features

  def handle_event("save_feature", params, socket) do
    attrs =
      params
      |> Map.take(~w(app_id key label description usage_events feature_request_id position))
      |> Map.put("id", params["feature_id"])

    case Features.save(socket.assigns.current_actor, attrs) do
      {:ok, _} -> {:noreply, socket |> put_flash(:info, dgettext("product_analytics", "Feature saved.")) |> load()}
      error -> {:noreply, result(socket, error)}
    end
  end

  def handle_event("delete_feature", %{"id" => id}, socket) do
    case Features.delete(socket.assigns.current_actor, id) do
      :ok -> {:noreply, socket |> put_flash(:info, dgettext("product_analytics", "Feature deleted.")) |> load()}
      error -> {:noreply, result(socket, error)}
    end
  end

  # ------------------------------------------------------------------------------------------------ flags

  def handle_event("save_flag", params, socket) do
    attrs =
      params
      |> Map.take(~w(app_id key value environment description))
      |> Map.put("id", params["flag_id"])
      |> Map.put("enabled", params["enabled"] == "true")

    case Flags.save(socket.assigns.current_actor, attrs) do
      {:ok, _} -> {:noreply, socket |> put_flash(:info, dgettext("product_analytics", "Flag saved.")) |> load()}
      error -> {:noreply, result(socket, error)}
    end
  end

  def handle_event("delete_flag", %{"id" => id}, socket) do
    case Flags.delete(socket.assigns.current_actor, id) do
      :ok -> {:noreply, socket |> put_flash(:info, dgettext("product_analytics", "Flag deleted.")) |> load()}
      error -> {:noreply, result(socket, error)}
    end
  end

  # ------------------------------------------------------------------------------------------------ settings

  def handle_event("save_settings", params, socket) do
    params =
      params
      |> Map.put_new("store_debug_events", "false")
      |> Map.put_new("geo_enabled", "false")
      |> Map.put_new("user_hash_enabled", "false")

    case Config.update(socket.assigns.current_actor, params) do
      {:ok, _} -> {:noreply, socket |> put_flash(:info, dgettext("product_analytics", "Settings saved.")) |> load()}
      error -> {:noreply, result(socket, error)}
    end
  end

  def handle_event("erase_installation", %{"app_id" => app_id, "installation_id" => id}, socket) do
    case Privacy.erase_installation(socket.assigns.current_actor, app_id, id) do
      {:ok, counts} ->
        {:noreply,
         put_flash(
           socket,
           :info,
           dgettext(
             "product_analytics",
             "Deleted: %{events} events, %{sessions} sessions, %{installations} installation, %{errors} error reports.",
             events: counts.events,
             sessions: counts.sessions,
             installations: counts.installations,
             errors: counts.errors
           )
         )}

      error ->
        {:noreply, result(socket, error)}
    end
  end

  def handle_event("erase_app", %{"app_id" => app_id}, socket) do
    case Privacy.erase_app(socket.assigns.current_actor, app_id) do
      {:ok, rows} ->
        {:noreply,
         put_flash(
           socket,
           :info,
           dgettext("product_analytics", "Deleted %{rows} analytics rows of the app.", rows: rows)
         )}

      error ->
        {:noreply, result(socket, error)}
    end
  end

  defp key_action(socket, {:ok, _}, message), do: {:noreply, socket |> put_flash(:info, message) |> load()}
  defp key_action(socket, error, _message), do: {:noreply, result(socket, error)}

  # ------------------------------------------------------------------------------------------------ view

  defp key_state(%AppKey{status: "revoked"}), do: {"bad", dgettext("product_analytics", "Revoked")}
  defp key_state(%AppKey{status: "disabled"}), do: {"warn", dgettext("product_analytics", "Paused")}
  defp key_state(%AppKey{expires_at: %DateTime{}}), do: {"info", dgettext("product_analytics", "Expiring")}
  defp key_state(_), do: {"good", dgettext("product_analytics", "Active")}

  defp environments do
    [
      {"", dgettext("product_analytics", "All builds")},
      {"release", dgettext("product_analytics", "Release builds")},
      {"debug", dgettext("product_analytics", "Debug builds")}
    ]
  end

  defp platform_label("ios"), do: "iOS / iPadOS"
  defp platform_label(p), do: platform_name(p)

  defp integration_name(integrations, id), do: Enum.find_value(integrations, &(&1.id == id && &1.name))

  defp swift_snippet(host, key) do
    """
    import MetriOwl

    MetriOwl.shared.initialize(
        appKey: "#{key}",
        with: InitOptions(host: "#{host}")
    )
    """
  end

  defp kotlin_snippet(host, key) do
    """
    import com.metriowl.sdk.InitOptions
    import com.metriowl.sdk.MetriOwl

    MetriOwl.instance.initialize(
        applicationContext,
        "#{key}",
        InitOptions(host = "#{host}")
    )
    """
  end

  @impl true
  def render(assigns) do
    sample = fn platforms ->
      case Enum.find(assigns.keys, &(&1.status == "active" and &1.platform in platforms)) do
        nil -> "A-SH-…"
        key -> key.key
      end
    end

    assigns = assign(assigns, apple_key: sample.(~w(ios macos)), android_key: sample.(~w(android)))

    ~H"""
    <Layouts.settings
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      title={dgettext("product_analytics", "Product analytics")}
      description={
        dgettext(
          "product_analytics",
          "Receive usage events from your apps with the MetriOwl SDK: one key per app and platform, your feature definitions, how long data is kept."
        )
      }
    >
      <.adm_section
        id="usage-keys"
        title={dgettext("product_analytics", "App keys")}
        description={
          dgettext(
            "product_analytics",
            "A key is built into the app and is therefore public. It only allows sending usage events of its app – never reading statistics or anything else. Anyone who extracts it from the app can send fake events; rate limits and quotas limit the damage."
          )
        }
      >
        <ul :if={@keys != []} class="admList" aria-label={dgettext("product_analytics", "App keys")}>
          <li :for={key <- @keys} class={["admRow paKeyRow", key.id == @new_key && "paNew"]} id={"key-#{key.id}"}>
            <% {tone, state} = key_state(key) %>
            <span class="admRowMain">
              <span class="admRowTitle">
                {Map.get(@app_names, key.app_id, key.app_id)} · {platform_label(key.platform)}
                <span :if={key.label} class="muted">· {key.label}</span>
                <.status_pill tone={tone}>{state}</.status_pill>
              </span>
              <code class="paKey admMono">{key.key}</code>
              <span class="admRowMeta">
                {dgettext("product_analytics", "Created %{date}", date: Format.date(key.created_at, @locale))} · {if key.last_used_at,
                  do: dgettext("product_analytics", "last event %{when}", when: Format.relative(key.last_used_at, @locale)),
                  else: dgettext("product_analytics", "no events yet")}
                <span :if={key.expires_at && key.status != "revoked"}>
                  · {dgettext("product_analytics", "expires %{date}", date: Format.date(key.expires_at, @locale))}
                </span>
                <span :if={key.telemetry_integration_id}>
                  · {dgettext("product_analytics", "error reports also → %{name}",
                    name: integration_name(@integrations, key.telemetry_integration_id) || "?"
                  )}
                </span>
              </span>
              <span :if={Map.get(@rejections, key.id)} class="admRowMeta" data-rejections={key.id}>
                {dgettext("product_analytics", "Rejected in the last 7 days:")}
                {Enum.map_join(
                  Map.get(@rejections, key.id),
                  ", ",
                  &"#{rejection_label(&1.reason)} #{Format.int(&1.count, @locale)}"
                )}
              </span>
            </span>
            <div :if={key.status != "revoked"} class="admRowActions">
              <SettingsComponents.copy_button
                id={"copy-#{key.id}"}
                text={key.key}
                label={dgettext("product_analytics", "Copy")}
                copied_label={dgettext("product_analytics", "Copied")}
                failed_label={dgettext("product_analytics", "Copy failed")}
              />
              <button type="button" class="button ghost sm" phx-click="edit_key" phx-value-id={key.id}>
                {dgettext("product_analytics", "Edit")}
              </button>
              <button
                :if={key.status == "active"}
                type="button"
                class="button ghost sm"
                phx-click="disable_key"
                phx-value-id={key.id}
              >
                {dgettext("product_analytics", "Pause")}
              </button>
              <button
                :if={key.status == "disabled"}
                type="button"
                class="button ghost sm"
                phx-click="enable_key"
                phx-value-id={key.id}
              >
                {dgettext("product_analytics", "Resume")}
              </button>
              <form :if={is_nil(key.expires_at)} id={"rotate-#{key.id}"} phx-submit="rotate_key" class="paInline">
                <input type="hidden" name="key_id" value={key.id} />
                <label class="srOnly" for={"grace-#{key.id}"}>{dgettext("product_analytics", "Grace period")}</label>
                <select
                  id={"grace-#{key.id}"}
                  name="grace_days"
                  aria-label={dgettext("product_analytics", "Grace period of the old key")}
                >
                  <option value="0">{dgettext("product_analytics", "old key stops now")}</option>
                  <option value="7">{dgettext("product_analytics", "old key 7 more days")}</option>
                  <option value="30" selected>{dgettext("product_analytics", "old key 30 more days")}</option>
                  <option value="90">{dgettext("product_analytics", "old key 90 more days")}</option>
                </select>
                <button type="submit" class="button ghost sm">{dgettext("product_analytics", "Rotate")}</button>
              </form>
              <button
                type="button"
                class="button danger sm"
                phx-click="revoke_key"
                phx-value-id={key.id}
                data-confirm={
                  dgettext(
                    "product_analytics",
                    "Revoke this key for good? Apps that still use it can no longer send events."
                  )
                }
              >
                {dgettext("product_analytics", "Revoke")}
              </button>
            </div>
            <form :if={@editing == key.id} id={"edit-#{key.id}"} phx-submit="update_key" class="paEdit stack">
              <input type="hidden" name="key_id" value={key.id} />
              <.field label={dgettext("product_analytics", "App")}>
                <select name="app_id">
                  <option :for={app <- @apps} value={app.id} selected={app.id == key.app_id}>{app.name}</option>
                </select>
              </.field>
              <.field label={dgettext("product_analytics", "Platform")}>
                <select name="platform">
                  <option :for={p <- AppKey.platforms()} value={p} selected={p == key.platform}>{platform_label(p)}</option>
                </select>
              </.field>
              <.field label={dgettext("product_analytics", "Label")} optional={dgettext("product_analytics", "optional")}>
                <input type="text" name="label" value={key.label} maxlength="80" />
              </.field>
              <.field
                label={dgettext("product_analytics", "Error reports (/api/v0/error)")}
                hint={
                  dgettext(
                    "product_analytics",
                    "A generic telemetry source of the same app receives the error reports of the Swift SDK."
                  )
                }
              >
                <select name="telemetry_integration_id">
                  <option value="">{dgettext("product_analytics", "Not received")}</option>
                  <option
                    :for={i <- Enum.filter(@integrations, &(&1.app_id == key.app_id))}
                    value={i.id}
                    selected={i.id == key.telemetry_integration_id}
                  >
                    {i.name}
                  </option>
                </select>
              </.field>
              <div class="formActions">
                <button class="button sm" type="submit">{dgettext("product_analytics", "Save")}</button>
                <button class="button ghost sm" type="button" phx-click="cancel_edit">{dgettext(
                  "product_analytics",
                  "Cancel"
                )}</button>
              </div>
            </form>
          </li>
        </ul>
        <p :if={@keys == []} class="fieldHint">{dgettext("product_analytics", "No keys yet.")}</p>

        <form id="create-key" phx-submit="create_key" class="stack">
          <h3 class="paSub">{dgettext("product_analytics", "New key")}</h3>
          <div class="paFormGrid">
            <.field label={dgettext("product_analytics", "App")}>
              <select name="app_id" required>
                <option value="">{dgettext("product_analytics", "Choose an app …")}</option>
                <option :for={app <- @apps} value={app.id}>{app.name}</option>
              </select>
            </.field>
            <.field
              label={dgettext("product_analytics", "Platform")}
              hint={
                dgettext(
                  "product_analytics",
                  "iPhone and iPad apps share one key; the dashboard still tells iOS and iPadOS apart."
                )
              }
            >
              <select name="platform">
                <option :for={p <- AppKey.platforms()} value={p}>{platform_label(p)}</option>
              </select>
            </.field>
            <.field label={dgettext("product_analytics", "Label")} optional={dgettext("product_analytics", "optional")}>
              <input type="text" name="label" maxlength="80" placeholder={dgettext("product_analytics", "e.g. production")} />
            </.field>
          </div>
          <div class="formActions">
            <button class="button" type="submit">{dgettext("product_analytics", "Create key")}</button>
          </div>
        </form>
      </.adm_section>

      <.adm_section
        id="usage-sdk"
        title={dgettext("product_analytics", "SDK quick start")}
        description={
          dgettext(
            "product_analytics",
            "Use the MetriOwl SDK with your app key and set this server as host (the Aptabase SDK works as an alternative). The step-by-step guide with installation, installation id, feature state and flags for iOS, macOS and Android is on the page “Add the SDK”."
          )
        }
      >
        <p>
          <.link navigate="/usage/setup" class="button sm">{dgettext("product_analytics", "Open the step-by-step guide")}</.link>
        </p>
        <p class="fieldHint">{dgettext("product_analytics", "Host")}: <code class="admMono">{@host}</code></p>
        <div class="paSnippets">
          <figure>
            <figcaption>{dgettext("product_analytics", "iOS, iPadOS, macOS (Swift)")}</figcaption>
            <pre class="paCode"><code>{swift_snippet(@host, @apple_key)}</code></pre>
          </figure>
          <figure>
            <figcaption>{dgettext("product_analytics", "Android (Kotlin)")}</figcaption>
            <pre class="paCode"><code>{kotlin_snippet(@host, @android_key)}</code></pre>
          </figure>
        </div>
        <p class="fieldHint">
          {dgettext(
            "product_analytics",
            "The MetriOwl SDK adds a random installation id (props.installation_id) to every event itself. With the Aptabase SDK your app has to send it; without it, sessions are shown, which are not installations."
          )}
        </p>
      </.adm_section>

      <.adm_section
        id="usage-features"
        title={dgettext("product_analytics", "Features")}
        description={
          dgettext(
            "product_analytics",
            "Define the features whose adoption you want to see. The app reports their current state in a feature_state event (key: 1 or 0); usage events count how often a feature is used."
          )
        }
      >
        <ul :if={@features != []} class="admList" aria-label={dgettext("product_analytics", "Features")}>
          <li :for={f <- @features} class="admRow">
            <form id={"feature-#{f.id}"} phx-submit="save_feature" class="paFeatureForm">
              <input type="hidden" name="feature_id" value={f.id} />
              <.field label={dgettext("product_analytics", "Label")}>
                <input type="text" name="label" value={f.label} maxlength="80" required />
              </.field>
              <.field label={dgettext("product_analytics", "Key")}>
                <input type="text" name="key" value={f.key} maxlength="50" class="admMono" required />
              </.field>
              <.field label={dgettext("product_analytics", "App")}>
                <select name="app_id">
                  <option value="">{dgettext("product_analytics", "All apps")}</option>
                  <option :for={app <- @apps} value={app.id} selected={app.id == f.app_id}>{app.name}</option>
                </select>
              </.field>
              <.field
                label={dgettext("product_analytics", "Usage events")}
                hint={dgettext("product_analytics", "Comma separated")}
              >
                <input type="text" name="usage_events" value={Enum.join(f.usage_events, ", ")} />
              </.field>
              <.field
                label={dgettext("product_analytics", "Feature request")}
                optional={dgettext("product_analytics", "optional")}
              >
                <select name="feature_request_id">
                  <option value="">{dgettext("product_analytics", "None")}</option>
                  <option :for={r <- @requests} value={r.id} selected={r.id == f.feature_request_id}>
                    {String.slice(r.title, 0, 80)}
                  </option>
                </select>
              </.field>
              <div class="formActions">
                <button type="submit" class="button secondary sm">{dgettext("product_analytics", "Save")}</button>
                <button
                  type="button"
                  class="button ghost sm"
                  phx-click="delete_feature"
                  phx-value-id={f.id}
                  data-confirm={dgettext("product_analytics", "Delete this feature definition? Reported states are kept.")}
                >{dgettext("product_analytics", "Delete")}</button>
              </div>
            </form>
          </li>
        </ul>
        <form id="new-feature" phx-submit="save_feature" class="stack">
          <h3 class="paSub">{dgettext("product_analytics", "New feature")}</h3>
          <div class="paFormGrid">
            <.field label={dgettext("product_analytics", "Label")}>
              <input
                type="text"
                name="label"
                maxlength="80"
                required
                placeholder={dgettext("product_analytics", "e.g. Absences")}
              />
            </.field>
            <.field
              label={dgettext("product_analytics", "Key")}
              hint={dgettext("product_analytics", "As in feature_state, e.g. absences")}
            >
              <input type="text" name="key" maxlength="50" class="admMono" required pattern="[a-z0-9][a-z0-9_.\-]{0,49}" />
            </.field>
            <.field label={dgettext("product_analytics", "App")}>
              <select name="app_id">
                <option value="">{dgettext("product_analytics", "All apps")}</option>
                <option :for={app <- @apps} value={app.id}>{app.name}</option>
              </select>
            </.field>
            <.field
              label={dgettext("product_analytics", "Usage events")}
              hint={dgettext("product_analytics", "Comma separated, e.g. absence_created")}
              optional={dgettext("product_analytics", "optional")}
            >
              <input type="text" name="usage_events" />
            </.field>
          </div>
          <div class="formActions">
            <button class="button" type="submit">{dgettext("product_analytics", "Add feature")}</button>
          </div>
        </form>
      </.adm_section>

      <.adm_section
        id="usage-flags"
        title={dgettext("product_analytics", "Feature flags")}
        description={
          dgettext(
            "product_analytics",
            "Simple values the app can read with its key at /api/v0/feature-flags (Aptabase-compatible), e.g. to switch a feature on remotely. Anyone with the app key can read them – never store secrets here."
          )
        }
      >
        <ul :if={@flags != []} class="admList" aria-label={dgettext("product_analytics", "Feature flags")}>
          <li :for={f <- @flags} class="admRow">
            <form id={"flag-#{f.id}"} phx-submit="save_flag" class="paFeatureForm">
              <input type="hidden" name="flag_id" value={f.id} />
              <.field label={dgettext("product_analytics", "App")}>
                <select name="app_id">
                  <option :for={app <- @apps} value={app.id} selected={app.id == f.app_id}>{app.name}</option>
                </select>
              </.field>
              <.field label={dgettext("product_analytics", "Key")}>
                <input type="text" name="key" value={f.key} maxlength="50" class="admMono" required />
              </.field>
              <.field label={dgettext("product_analytics", "Value")}>
                <input type="text" name="value" value={f.value} maxlength="1000" class="admMono" />
              </.field>
              <.field label={dgettext("product_analytics", "Builds")}>
                <select name="environment">
                  <option :for={{v, l} <- environments()} value={v} selected={v == f.environment}>{l}</option>
                </select>
              </.field>
              <.check_field
                name="enabled"
                value="true"
                checked={f.enabled}
                label={dgettext("product_analytics", "Delivered")}
              />
              <div class="formActions">
                <button type="submit" class="button secondary sm">{dgettext("product_analytics", "Save")}</button>
                <button
                  type="button"
                  class="button ghost sm"
                  phx-click="delete_flag"
                  phx-value-id={f.id}
                  data-confirm={dgettext("product_analytics", "Delete this flag? Apps no longer receive it.")}
                >{dgettext("product_analytics", "Delete")}</button>
              </div>
            </form>
          </li>
        </ul>
        <form id="new-flag" phx-submit="save_flag" class="stack">
          <h3 class="paSub">{dgettext("product_analytics", "New flag")}</h3>
          <input type="hidden" name="enabled" value="true" />
          <div class="paFormGrid">
            <.field label={dgettext("product_analytics", "App")}>
              <select name="app_id" required>
                <option value="">{dgettext("product_analytics", "Choose an app …")}</option>
                <option :for={app <- @apps} value={app.id}>{app.name}</option>
              </select>
            </.field>
            <.field label={dgettext("product_analytics", "Key")}>
              <input type="text" name="key" maxlength="50" class="admMono" required placeholder="new_onboarding" />
            </.field>
            <.field label={dgettext("product_analytics", "Value")}>
              <input type="text" name="value" maxlength="1000" class="admMono" placeholder="on" />
            </.field>
            <.field label={dgettext("product_analytics", "Builds")}>
              <select name="environment">
                <option :for={{v, l} <- environments()} value={v}>{l}</option>
              </select>
            </.field>
          </div>
          <div class="formActions">
            <button class="button" type="submit">{dgettext("product_analytics", "Add flag")}</button>
          </div>
        </form>
      </.adm_section>

      <.adm_section
        id="usage-retention"
        title={dgettext("product_analytics", "Retention and limits")}
        description={
          dgettext(
            "product_analytics",
            "Raw events, sessions and inactive installations are deleted after the raw data period. Daily aggregates contain no installation ids and can be kept longer."
          )
        }
      >
        <form id="usage-settings" phx-submit="save_settings" class="stack">
          <div class="paFormGrid">
            <.field label={dgettext("product_analytics", "Raw data (days)")} hint={dgettext("product_analytics", "60–730")}>
              <input type="number" name="raw_retention_days" min="60" max="730" value={@settings.raw_retention_days} />
            </.field>
            <.field
              label={dgettext("product_analytics", "Daily aggregates (days)")}
              hint={dgettext("product_analytics", "0 = keep, otherwise 365–3650")}
            >
              <input
                type="number"
                name="aggregate_retention_days"
                min="0"
                max="3650"
                value={@settings.aggregate_retention_days}
              />
            </.field>
            <.field
              label={dgettext("product_analytics", "Feature state valid for (days)")}
              hint={dgettext("product_analytics", "Older states count as stale")}
            >
              <input
                type="number"
                name="feature_state_max_age_days"
                min="1"
                max="365"
                value={@settings.feature_state_max_age_days}
              />
            </.field>
            <.field
              label={dgettext("product_analytics", "Events per day (workspace)")}
              hint={dgettext("product_analytics", "Then 429 until the next UTC day")}
            >
              <input type="number" name="daily_event_limit" min="1000" max="50000000" value={@settings.daily_event_limit} />
            </.field>
            <.field
              label={dgettext("product_analytics", "Events per session")}
              hint={dgettext("product_analytics", "Further events are dropped")}
            >
              <input
                type="number"
                name="max_events_per_session"
                min="100"
                max="100000"
                value={@settings.max_events_per_session}
              />
            </.field>
          </div>
          <div class="paFormGrid">
            <.field
              label={dgettext("product_analytics", "Raw data of debug builds (days)")}
              hint={dgettext("product_analytics", "0 = as release builds, otherwise 7–730")}
            >
              <input
                type="number"
                name="debug_raw_retention_days"
                min="0"
                max="730"
                value={@settings.debug_raw_retention_days}
              />
            </.field>
            <.field
              label={dgettext("product_analytics", "Error reports per day (workspace)")}
              hint={dgettext("product_analytics", "Then 403 until the next UTC day")}
            >
              <input type="number" name="max_errors_per_day" min="100" max="1000000" value={@settings.max_errors_per_day} />
            </.field>
          </div>
          <.check_field
            name="store_debug_events"
            value="true"
            checked={@settings.store_debug_events}
            label={dgettext("product_analytics", "Store events of debug builds")}
            description={
              dgettext(
                "product_analytics",
                "Shown with the build filter “Release and debug builds” or “Only debug builds”."
              )
            }
          />
          <.check_field
            name="user_hash_enabled"
            value="true"
            checked={@settings.user_hash_enabled}
            label={dgettext("product_analytics", "Count daily users (hash of IP address and User-Agent)")}
            description={
              dgettext(
                "product_analytics",
                "As in Aptabase: a hash with a salt that changes every day and is deleted after two days. The IP address is never stored. Switching it off deletes the salts at once."
              )
            }
          />
          <.check_field
            name="geo_enabled"
            value="true"
            checked={@settings.geo_enabled}
            label={dgettext("product_analytics", "Determine country and region (GeoIP)")}
            description={
              if @geo_mode == :off,
                do:
                  dgettext(
                    "product_analytics",
                    "GeoIP is switched off on this server (METRIOWL_GEOIP=off); only CDN country headers are used."
                  ),
                else:
                  dgettext(
                    "product_analytics",
                    "Country (and with METRIOWL_GEOIP=city the region) from the sender's IP address with the local DB-IP Lite database; only the result is stored. Declare “coarse location” in your App Store and Google Play privacy details when this is on."
                  )
            }
          />
          <div class="formActions">
            <button class="button" type="submit">{dgettext("product_analytics", "Save settings")}</button>
          </div>
        </form>
      </.adm_section>

      <.adm_section
        id="usage-privacy"
        title={dgettext("product_analytics", "Delete data on request")}
        description={
          dgettext(
            "product_analytics",
            "Delete everything stored for one installation id (raw events, sessions, installation and feature state), or all analytics data of an app. Aggregates without installation ids stay unless the app's data is deleted."
          )
        }
      >
        <form id="erase-installation" phx-submit="erase_installation" class="stack">
          <div class="paFormGrid">
            <.field label={dgettext("product_analytics", "App")}>
              <select name="app_id" required>
                <option :for={app <- @apps} value={app.id}>{app.name}</option>
              </select>
            </.field>
            <.field label={dgettext("product_analytics", "Installation id")}>
              <input type="text" name="installation_id" required maxlength="64" class="admMono" autocomplete="off" />
            </.field>
          </div>
          <div class="formActions">
            <button
              class="button secondary"
              type="submit"
              data-confirm={
                dgettext("product_analytics", "Delete all data of this installation id? This cannot be undone.")
              }
            >{dgettext("product_analytics", "Delete installation data")}</button>
          </div>
        </form>
        <form id="erase-app" phx-submit="erase_app" class="stack">
          <.field label={dgettext("product_analytics", "Delete all analytics data of")}>
            <select name="app_id" required>
              <option :for={app <- @apps} value={app.id}>{app.name}</option>
            </select>
          </.field>
          <div class="formActions">
            <button
              class="button danger"
              type="submit"
              data-confirm={
                dgettext(
                  "product_analytics",
                  "Delete all analytics data of this app, raw and aggregated? Keys stay. This cannot be undone."
                )
              }
            >{dgettext("product_analytics", "Delete app analytics data")}</button>
          </div>
        </form>
        <p class="fieldHint">
          {dgettext("product_analytics", "Raw data kept from: %{date}",
            date: day(Date.add(Date.utc_today(), 1 - @settings.raw_retention_days), @locale)
          )}
        </p>
      </.adm_section>
    </Layouts.settings>
    """
  end
end
