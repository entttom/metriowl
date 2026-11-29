defmodule MetriOwlWeb.SettingsLive.Api do
  @moduledoc """
  API & webhooks settings (`src/app/settings/api/page.tsx`): personal API tokens (creation needs a step-up), signed
  webhooks and Slack/Teams channels. New tokens and webhook secrets are shown once on the page (the Node.js version
  rendered a separate HTML page for that).

  `/settings/api` is an overview of the areas; each opens on its own page (`/settings/api/tokens`,
  `/settings/api/webhooks`, `/settings/api/channels`, `/settings/api/ai`) with a back link to the overview.
  `/settings/api/ai` switches the sign-in connection of AI apps to the MCP endpoint on or off for the tenant (on needs a
  step-up, off ends every connection) and lists all connected apps of the tenant (`MetriOwl.Auth.OAuth`).
  `/settings/api/permissions` is the permission matrix of the tenant (`MetriOwl.Auth.Permissions`): per role which API
  permissions tokens and AI apps may use; saving needs a step-up. The token form offers only what the matrix allows
  for the chosen user's role.
  """
  use MetriOwlWeb, :live_view

  import MetriOwlWeb.SecurityComponents, only: [step_up_fields: 1]
  import MetriOwlWeb.AuthComponents, only: [connected_apps_section: 1]
  import MetriOwlWeb.SettingsComponents, only: [copy_button: 1]

  alias MetriOwl.Auth.{ApiTokens, Integrations, OAuth, Permissions, StepUp}
  alias MetriOwl.{Tenancy, UserError}
  alias MetriOwlWeb.AuthLive.Helpers

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:client_ip, Helpers.client_ip(socket))
     |> assign(:revealed, nil)
     |> load()}
  end

  @impl true
  def handle_params(_params, _uri, socket),
    do: {:noreply, assign(socket, :page_title, title(socket.assigns.live_action))}

  defp title(:tokens), do: dgettext("auth", "Public API")
  defp title(:webhooks), do: "Webhooks / n8n"
  defp title(:channels), do: dgettext("auth", "Slack & Teams")
  defp title(:ai), do: dgettext("auth", "AI apps (MCP)")
  defp title(:permissions), do: dgettext("auth", "Permissions")
  defp title(_), do: dgettext("auth", "API & webhooks")

  defp load(socket) do
    actor = socket.assigns.current_actor
    opts = Tenancy.opts(actor)
    apps = MetriOwl.Reviews.App |> Ash.read!(opts) |> Enum.sort_by(&String.downcase(&1.name))

    all_users = MetriOwl.Auth.Users.list(actor)
    users = Enum.filter(all_users, & &1.enabled)

    tokens = ApiTokens.list(actor)
    webhooks = Integrations.list_webhooks(actor)
    channels = Integrations.list_channels(actor)

    socket
    |> assign(:apps, apps)
    |> assign(:users, users)
    |> assign(:tokens, tokens)
    |> assign(:webhooks, webhooks)
    |> assign(:channels, channels)
    |> assign(:recent_reviews, if(channels == [], do: [], else: recent_reviews(opts, apps)))
    |> assign(:live_tokens, Enum.count(tokens, &ApiTokens.live?(&1.token)))
    |> assign(:failing_hooks, Enum.count(webhooks, &(&1.enabled and &1.last_error not in [nil, ""])))
    |> assign(:step_up_active, StepUp.active?(actor))
    |> assign(:oauth_enabled, OAuth.enabled?(actor.tenant_id))
    |> assign(:oauth_apps, OAuth.list_grants(actor, :tenant))
    |> assign(:owners, Map.new(all_users, &{&1.id, &1.display_name}))
    |> assign(:min_date, Date.utc_today() |> Date.add(1) |> Date.to_iso8601())
    |> assign(:max_manage_date, Date.utc_today() |> Date.add(Permissions.max_manage_days()) |> Date.to_iso8601())
    |> assign(:matrix_rows, Permissions.matrix_rows(actor.tenant_id))
    |> assign_new(:token_user_id, fn -> users |> List.first() |> then(&(&1 && &1.id)) end)
    |> assign_token_scopes()
  end

  defp assign_token_scopes(socket) do
    user = Enum.find(socket.assigns.users, &(&1.id == socket.assigns.token_user_id)) || List.first(socket.assigns.users)
    role = if user, do: MetriOwl.Auth.Access.normalize_role(user.role), else: "viewer"
    allowed = Permissions.allowed_for_role(socket.assigns.current_actor.tenant_id, role)
    assign(socket, :token_scopes, allowed)
  end

  defp recent_reviews(opts, apps) do
    names = Map.new(apps, &{&1.id, &1.name})

    MetriOwl.Reviews.Review
    |> Ash.Query.sort(updated_at: :desc)
    |> Ash.Query.limit(30)
    |> Ash.read!(opts)
    |> Enum.map(&%{id: &1.id, rating: &1.rating, title: &1.title, app_name: names[&1.app_id] || "App"})
  end

  # ------------------------------------------------------------------------------------------- events

  @impl true
  def handle_event("api_token_create", params, socket) do
    actor = socket.assigns.current_actor

    with :ok <- step_up(actor, params, socket.assigns.client_ip),
         {:ok, expires_at} <- ApiTokens.expiry_from_form(params["expiresAt"]),
         {:ok, result} <-
           ApiTokens.create(actor, %{
             user_id: params["userId"],
             name: params["name"],
             scopes: List.wrap(params["scopes"] || []),
             expires_at: expires_at
           }) do
      {:noreply,
       socket
       |> assign(:revealed, %{title: dgettext("auth", "New MetriOwl API token"), value: result.token})
       |> MetriOwlWeb.FormReset.reset("token-form")
       |> load()}
    else
      {:error, error, detail} -> {:noreply, socket |> Helpers.flash(:error, error, detail) |> load()}
      {:error, %UserError{} = error} -> {:noreply, Helpers.flash(socket, :error, error)}
      _ -> {:noreply, Helpers.flash(socket, :error, failed())}
    end
  end

  def handle_event("token_form_change", params, socket) do
    {:noreply, socket |> assign(:token_user_id, params["userId"]) |> assign_token_scopes()}
  end

  def handle_event("matrix_save", params, socket) do
    actor = socket.assigns.current_actor

    result =
      if params["reset"] == "true",
        do: Permissions.reset_matrix(actor, params, socket.assigns.client_ip),
        else: Permissions.set_matrix(actor, matrix_cells(params["cells"]), params, socket.assigns.client_ip)

    case result do
      {:ok, []} ->
        {:noreply, socket |> Helpers.flash(:info, UserError.new("Keine Änderungen.", "No changes.")) |> load()}

      {:ok, _changed} ->
        message = UserError.new("Berechtigungen gespeichert.", "Permissions saved.")
        {:noreply, socket |> Helpers.flash(:info, message) |> load()}

      {:error, %UserError{} = error} ->
        {:noreply, socket |> Helpers.flash(:error, error, StepUp.detail(error)) |> load()}
    end
  end

  def handle_event("oauth_toggle", %{"enabled" => value} = params, socket) do
    actor = socket.assigns.current_actor
    enabled = value == "true"

    # Switching on widens access (needs a step-up), switching off only ends connections.
    with :ok <- if(enabled, do: step_up(actor, params, socket.assigns.client_ip), else: :ok),
         :ok <- OAuth.set_enabled(actor, enabled, socket.assigns.client_ip) do
      message =
        if enabled,
          do: UserError.new("KI-Apps können sich jetzt verbinden.", "AI apps can connect now."),
          else:
            UserError.new(
              "Ausgeschaltet. Alle verbundenen Apps wurden getrennt.",
              "Switched off. All connected apps were disconnected."
            )

      {:noreply, socket |> Helpers.flash(:info, message) |> load()}
    else
      {:error, error, detail} -> {:noreply, socket |> Helpers.flash(:error, error, detail) |> load()}
      {:error, %UserError{} = error} -> {:noreply, Helpers.flash(socket, :error, error)}
    end
  end

  def handle_event("oauth_disconnect", %{"grantId" => id}, socket) do
    case OAuth.disconnect(socket.assigns.current_actor, to_string(id)) do
      :ok -> {:noreply, socket |> Helpers.flash(:info, UserError.new("App getrennt.", "App disconnected.")) |> load()}
      {:error, %UserError{} = error} -> {:noreply, socket |> Helpers.flash(:error, error) |> load()}
    end
  end

  def handle_event("api_token_revoke", %{"tokenId" => id}, socket) do
    case ApiTokens.revoke(socket.assigns.current_actor, id) do
      :ok ->
        {:noreply,
         socket |> Helpers.flash(:info, UserError.new("API-Token widerrufen.", "API token revoked.")) |> load()}

      {:error, %UserError{} = error} ->
        {:noreply, Helpers.flash(socket, :error, error)}

      _ ->
        {:noreply, Helpers.flash(socket, :error, failed())}
    end
  end

  def handle_event(event, params, socket) when event in ["webhook_save", "collab_save", "collab_link"] do
    MetriOwlWeb.StepUpGuard.run(socket, params, &guarded_event(event, params, &1))
  end

  def handle_event("webhook_delete", %{"webhookId" => id}, socket) do
    case Integrations.delete_webhook(socket.assigns.current_actor, id) do
      :ok ->
        {:noreply, socket |> Helpers.flash(:info, UserError.new("Webhook gelöscht.", "Webhook deleted.")) |> load()}

      {:error, error} ->
        {:noreply, socket |> Helpers.flash(:error, failed(), error_detail(error)) |> load()}
    end
  end

  def handle_event("collab_delete", %{"channelId" => id}, socket) do
    Integrations.delete_channel(socket.assigns.current_actor, id)

    {:noreply,
     socket
     |> Helpers.flash(:info, UserError.new("Collaboration-Kanal gelöscht.", "Collaboration channel deleted."))
     |> load()}
  end

  def handle_event("collab_test", %{"reviewId" => review_id}, socket) do
    case Integrations.send_test_review(socket.assigns.current_actor, review_id) do
      {:ok, %{sent: sent, failed: failed}} ->
        {:noreply,
         Helpers.flash(
           socket,
           :info,
           UserError.new(
             "Collaboration-Test: #{sent} gesendet, #{failed} fehlgeschlagen.",
             "Collaboration test: #{sent} sent, #{failed} failed."
           )
         )}

      {:error, %UserError{} = error} ->
        {:noreply, Helpers.flash(socket, :error, error)}

      _ ->
        {:noreply, Helpers.flash(socket, :error, failed())}
    end
  end

  def handle_event("dismiss_secret", _params, socket), do: {:noreply, assign(socket, :revealed, nil)}

  # Security review finding 4: outbound destinations (webhooks, Slack/Teams channels and user links) need a step-up.
  defp guarded_event("webhook_save", params, socket) do
    input = %{
      id: params["webhookId"],
      app_id: params["appId"],
      name: params["name"],
      url: params["url"],
      events: List.wrap(params["events"] || []),
      enabled: params["enabled"] in ["1", "on", "true"],
      secret: params["secret"]
    }

    case Integrations.save_webhook(socket.assigns.current_actor, input) do
      {:ok, %{secret: secret}} when is_binary(secret) ->
        {:noreply,
         socket
         |> assign(:revealed, %{title: dgettext("auth", "New webhook secret"), value: secret})
         |> MetriOwlWeb.FormReset.reset("webhook-form")
         |> load()}

      {:ok, _} ->
        {:noreply, socket |> Helpers.flash(:info, UserError.new("Webhook gespeichert.", "Webhook saved.")) |> load()}

      {:error, %UserError{} = error} ->
        {:noreply, Helpers.flash(socket, :error, error)}

      _ ->
        {:noreply, Helpers.flash(socket, :error, failed())}
    end
  end

  defp guarded_event("collab_save", params, socket) do
    input = %{
      id: params["id"],
      app_id: params["appId"],
      kind: params["kind"],
      name: params["name"],
      webhook: params["webhook"],
      signing_secret: params["signingSecret"],
      enabled: params["enabled"] in ["1", "on", "true"]
    }

    case Integrations.save_channel(socket.assigns.current_actor, input) do
      {:ok, _} ->
        {:noreply,
         socket
         |> Helpers.flash(:info, UserError.new("Collaboration-Kanal gespeichert.", "Collaboration channel saved."))
         |> MetriOwlWeb.FormReset.reset("channel-form")
         |> load()}

      {:error, %UserError{} = error} ->
        {:noreply, Helpers.flash(socket, :error, error)}

      _ ->
        {:noreply, Helpers.flash(socket, :error, failed())}
    end
  end

  defp guarded_event("collab_link", params, socket) do
    case Integrations.link_user(
           socket.assigns.current_actor,
           params["channelId"],
           params["externalUserId"],
           params["userId"]
         ) do
      :ok ->
        {:noreply,
         socket
         |> Helpers.flash(:info, UserError.new("Externer Benutzer verknüpft.", "External user linked."))
         |> MetriOwlWeb.FormReset.reset("channel-link-form-#{params["channelId"]}")
         |> load()}

      {:error, %UserError{} = error} ->
        {:noreply, Helpers.flash(socket, :error, error)}

      _ ->
        {:noreply, Helpers.flash(socket, :error, failed())}
    end
  end

  # `cells[permission][role]` = "true" | "false" (a hidden "false" precedes every checkbox).
  defp matrix_cells(cells) when is_map(cells) do
    for {name, roles} <- cells, is_map(roles), {role, value} <- roles, into: %{} do
      {{name, role}, value |> List.wrap() |> List.last() == "true"}
    end
  end

  defp matrix_cells(_), do: %{}

  defp step_up(actor, params, ip) do
    case StepUp.verify(actor, params, ip) do
      :ok -> :ok
      {:error, error} -> {:error, error, StepUp.detail(error)}
    end
  end

  defp failed, do: UserError.new("Die Aktion konnte nicht abgeschlossen werden.", "The action could not be completed.")

  # Only user-facing errors are shown as detail; Ash/database errors stay out of the page (security review finding 12).
  defp error_detail(%UserError{} = error), do: error
  defp error_detail(_error), do: nil

  # ------------------------------------------------------------------------------------------- view helpers

  defp scope_label(scope, locale \\ Gettext.get_locale(MetriOwlWeb.Gettext)) do
    case Permissions.get(scope) do
      nil -> scope
      permission -> Permissions.label(permission, locale)
    end
  end

  # Catalog permissions grouped by area: `[{area_key, [permission]}]`, keeping the catalog order.
  defp grouped(permissions) do
    permissions
    |> Enum.chunk_by(& &1.area)
    |> Enum.map(fn [first | _] = list -> {first.area, list} end)
  end

  defp matrix_changes(rows),
    do: Enum.count(rows, fn row -> Enum.any?(row.roles, fn {_, c} -> c.eligible and c.allowed != c.default end) end)

  defp level_label(:manage), do: dgettext("auth", "Manage")
  defp level_label(:financial), do: dgettext("auth", "Financial data")

  defp event_label(event) do
    case event do
      "review.created" -> dgettext("auth", "New review")
      "review.rating_changed" -> dgettext("auth", "Rating changed")
      "incident.created" -> dgettext("auth", "Incident created")
      "known_issue.fixed" -> dgettext("auth", "Known issue fixed")
      "feature_request.threshold_reached" -> dgettext("auth", "Feature request threshold reached")
      "quality_gate.blocked" -> dgettext("auth", "Quality gate blocked")
      other -> other
    end
  end

  defp role_label("admin"), do: "Admin"
  defp role_label("editor"), do: dgettext("auth", "Editor")
  defp role_label(_), do: dgettext("auth", "Viewer")

  defp list_json(json) do
    case Jason.decode(json || "[]") do
      {:ok, list} when is_list(list) -> Enum.map(list, &to_string/1)
      _ -> []
    end
  end

  defp app_name(apps, id), do: Enum.find_value(apps, dgettext("auth", "Unknown app"), &(&1.id == id && &1.name))

  defp expired?(%{expires_at: at}), do: DateTime.compare(at, DateTime.utc_now()) != :gt

  defp day(value, locale), do: MetriOwlWeb.Format.date(value, locale)

  # One-line summaries of the overview rows.
  defp ngettext_changes(0), do: dgettext("auth", "default")
  defp ngettext_changes(1), do: dgettext("auth", "1 permission changed")
  defp ngettext_changes(n), do: dgettext("auth", "%{count} permissions changed", count: n)

  defp tokens_meta([], _locale), do: dgettext("auth", "No API tokens yet")

  defp tokens_meta(tokens, locale) do
    count =
      if length(tokens) == 1,
        do: dgettext("auth", "1 token"),
        else: dgettext("auth", "%{count} tokens", count: length(tokens))

    used = tokens |> Enum.map(& &1.token.last_used_at) |> Enum.reject(&is_nil/1) |> Enum.max(DateTime, fn -> nil end)

    if used,
      do: "#{count} · #{dgettext("auth", "Last used")} #{MetriOwlWeb.Format.date_time(used, locale)}",
      else: "#{count} · #{dgettext("auth", "Never used")}"
  end

  defp webhooks_meta([], _locale), do: dgettext("auth", "No webhooks yet")

  defp webhooks_meta(webhooks, locale) do
    active = Enum.count(webhooks, & &1.enabled)

    delivered =
      webhooks |> Enum.map(& &1.last_delivery_at) |> Enum.reject(&is_nil/1) |> Enum.max(DateTime, fn -> nil end)

    [
      dgettext("auth", "%{count} active", count: active),
      if(delivered,
        do: "#{dgettext("auth", "Last delivered")} #{MetriOwlWeb.Format.date_time(delivered, locale)}",
        else: dgettext("auth", "Nothing delivered yet")
      )
    ]
    |> Enum.join(" · ")
  end

  defp channels_meta([]), do: dgettext("auth", "No channels yet")

  defp channels_meta(channels) do
    services =
      channels
      |> Enum.map(&if(&1.channel.kind == "teams", do: "Teams", else: "Slack"))
      |> Enum.uniq()
      |> Enum.sort()

    links = channels |> Enum.map(& &1.user_links) |> Enum.sum()

    mappings =
      if links == 1,
        do: dgettext("auth", "1 user mapping"),
        else: dgettext("auth", "%{count} user mappings", count: links)

    Enum.join(services ++ [mappings], " · ")
  end

  attr :enabled, :boolean, required: true

  defp active_pill(assigns) do
    ~H"""
    <.status_pill :if={@enabled} tone="good">{dgettext("auth", "Active")}</.status_pill>
    <.status_pill :if={!@enabled}>{dgettext("auth", "Disabled")}</.status_pill>
    """
  end

  attr :enabled, :boolean, required: true

  defp ai_pill(assigns) do
    ~H"""
    <.status_pill tone={if @enabled, do: "good", else: "neutral"}>
      {if @enabled, do: dgettext("auth", "On"), else: dgettext("auth", "Off")}
    </.status_pill>
    """
  end

  defp ai_meta(false, []), do: dgettext("auth", "Connecting by signing in is off")
  defp ai_meta(_enabled, []), do: dgettext("auth", "No connected apps")
  defp ai_meta(_enabled, [_]), do: dgettext("auth", "1 connected app")
  defp ai_meta(_enabled, apps), do: dgettext("auth", "%{count} connected apps", count: length(apps))

  attr :live_tokens, :integer, required: true

  defp tokens_pill(assigns) do
    ~H"""
    <.status_pill tone={if @live_tokens > 0, do: "good", else: "neutral"}>
      {cond do
        @live_tokens == 1 -> dgettext("auth", "1 active token")
        @live_tokens > 0 -> dgettext("auth", "%{count} active tokens", count: @live_tokens)
        true -> dgettext("auth", "No tokens")
      end}
    </.status_pill>
    """
  end

  attr :webhooks, :list, required: true
  attr :failing, :integer, required: true

  defp webhooks_pill(assigns) do
    ~H"""
    <.status_pill :if={@failing > 0} tone="bad">{dgettext("auth", "Error")}</.status_pill>
    <.status_pill :if={@failing == 0} tone={if Enum.any?(@webhooks, & &1.enabled), do: "good", else: "neutral"}>
      {cond do
        length(@webhooks) == 1 -> dgettext("auth", "1 webhook")
        @webhooks != [] -> dgettext("auth", "%{count} webhooks", count: length(@webhooks))
        true -> dgettext("auth", "Not configured")
      end}
    </.status_pill>
    """
  end

  attr :channels, :list, required: true

  defp channels_pill(assigns) do
    ~H"""
    <.status_pill tone={if Enum.any?(@channels, & &1.channel.enabled), do: "good", else: "neutral"}>
      {cond do
        length(@channels) == 1 -> dgettext("auth", "1 channel")
        @channels != [] -> dgettext("auth", "%{count} channels", count: length(@channels))
        true -> dgettext("auth", "Not configured")
      end}
    </.status_pill>
    """
  end

  attr :revealed, :map, default: nil

  defp revealed_secret(assigns) do
    ~H"""
    <div :if={@revealed} class="notice warn" role="status" id="revealed-secret" tabindex="-1" phx-mounted={JS.focus()}>
      <strong>{@revealed.title}</strong>
      <p>{dgettext("auth", "This value is shown in plain text only this once. Please copy it somewhere safe.")}</p>
      <code class="admSecretCode">{@revealed.value}</code>
      <div class="admRowActions">
        <button type="button" class="button secondary" phx-click="dismiss_secret">{dgettext("auth", "Done")}</button>
      </div>
    </div>
    """
  end

  defp back, do: %{href: ~p"/settings/api", label: dgettext("auth", "API & webhooks")}

  @impl true
  def render(%{live_action: :tokens} = assigns) do
    ~H"""
    <Layouts.settings
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      title={dgettext("auth", "Public API")}
      description={dgettext("auth", "Personal API tokens for automations. A token never has more rights than its user.")}
      back={back()}
    >
      <:actions><.tokens_pill live_tokens={@live_tokens} /></:actions>
      <.revealed_secret revealed={@revealed} />

      <.adm_section id="api" flush title={dgettext("auth", "API tokens")}>
        <div :if={@tokens != []} class="admTableWrap admStackTable">
          <table>
            <thead>
              <tr>
                <th>{dgettext("auth", "Name")}</th>
                <th>{dgettext("auth", "User")}</th>
                <th>{dgettext("auth", "Permissions")}</th>
                <th>{dgettext("auth", "Expires")}</th>
                <th><span class="admVisuallyHidden">{dgettext("auth", "Actions")}</span></th>
              </tr>
            </thead>
            <tbody>
              <tr :for={row <- @tokens} id={"token-#{row.token.id}"}>
                <td data-label={dgettext("auth", "Name")}>
                  <strong>{row.token.name}</strong><br /><small class="admMono">{row.token.token_prefix}…</small>
                </td>
                <td data-label={dgettext("auth", "User")}>{row.display_name}</td>
                <td data-label={dgettext("auth", "Permissions")}>
                  <small>{if row.scopes == [], do: "—", else: Enum.map_join(row.scopes, ", ", &scope_label/1)}</small>
                </td>
                <td data-label={dgettext("auth", "Expires")}>
                  <%= if row.token.expires_at do %>
                    {day(row.token.expires_at, @locale)}
                    <.status_pill :if={expired?(row.token)} tone="warn">{dgettext("auth", "Expired")}</.status_pill>
                  <% else %>
                    <small>{dgettext("auth", "No expiry")}</small>
                  <% end %>
                  <%= if row.token.last_used_at do %>
                    <br /><small>{dgettext("auth", "Last used")} {MetriOwlWeb.Format.date_time(
                      row.token.last_used_at,
                      @locale
                    )}</small>
                  <% end %>
                </td>
                <td>
                  <form :if={row.token.enabled && is_nil(row.token.revoked_at)} phx-submit="api_token_revoke">
                    <input type="hidden" name="tokenId" value={row.token.id} />
                    <button
                      type="submit"
                      class="button danger"
                      data-confirm={
                        dgettext("auth", "Revoke API token “%{name}”? Integrations using it will stop working.",
                          name: row.token.name
                        )
                      }
                    >
                      {dgettext("auth", "Revoke")}
                    </button>
                  </form>
                  <.status_pill :if={!(row.token.enabled && is_nil(row.token.revoked_at))}>
                    {dgettext("auth", "Revoked")}
                  </.status_pill>
                </td>
              </tr>
            </tbody>
          </table>
        </div>
        <.empty_state
          :if={@tokens == []}
          title={dgettext("auth", "No API tokens yet")}
          text={dgettext("auth", "With a token, scripts or n8n read reviews and analytics through the REST API.")}
        />
        <details
          id="api-add-1"
          class="admDisclosure admAdd"
          phx-mounted={JS.ignore_attributes("open")}
          open={@tokens == []}
        >
          <summary>
            <span class="admAddLabel">{dgettext("auth", "Create token")}</span><span class="admChevron" aria-hidden="true"></span>
          </summary>
          <form phx-submit="api_token_create" phx-change="token_form_change" class="admDisclosureBody" id="token-form">
            <div class="admGrid3">
              <.field label={dgettext("auth", "Name")} error={dgettext("auth", "Please enter a name.")}>
                <input
                  name="name"
                  required
                  maxlength="100"
                  placeholder={dgettext("auth", "e.g. n8n export")}
                  autocomplete="off"
                />
              </.field>
              <.field label={dgettext("auth", "User")} hint={dgettext("auth", "The token acts with this user's rights.")}>
                <select name="userId" required>
                  <option :for={user <- @users} value={user.id} selected={user.id == @token_user_id}>
                    {user.display_name} · {role_label(user.role)}
                  </option>
                </select>
              </.field>
              <.field
                label={dgettext("auth", "Valid until (end of day, UTC)")}
                optional={dgettext("auth", "optional")}
                hint={
                  dgettext("auth", "Blank = never expires. With a Manage permission at most %{days} days.",
                    days: Permissions.max_manage_days()
                  )
                }
              >
                <input type="date" name="expiresAt" min={@min_date} />
              </.field>
            </div>
            <fieldset class="admFieldset" id="token-scopes">
              <legend>{dgettext("auth", "Permissions")}</legend>
              <p class="admHint">
                {dgettext(
                  "auth",
                  "Only what the permission matrix allows for the user's role. Manage permissions need an expiry date."
                )}
                <.link navigate={~p"/settings/api/permissions"}>{dgettext("auth", "Permission matrix")}</.link>
              </p>
              <p :if={@token_scopes == []} class="admHint">
                {dgettext("auth", "The matrix allows no permissions for this user's role.")}
              </p>
              <div
                :for={{area, perms} <- grouped(Enum.filter(Permissions.catalog(), &(&1.name in @token_scopes)))}
                class="authScopeGroup"
              >
                <h4 class="authScopeArea">{Permissions.area_label(area, @locale)}</h4>
                <div class="admCheckGrid">
                  <label :for={p <- perms} class="admCheck">
                    <input type="checkbox" name="scopes[]" value={p.name} />
                    <span>
                      <span class="admCheckLabel">
                        {Permissions.label(p, @locale)}
                        <.status_pill :if={p.level == :manage} tone="warn">{level_label(:manage)}</.status_pill>
                      </span>
                      <small class="fieldHint admHint">
                        <span class="admMono">{p.name}</span> · {Permissions.description(p, @locale)}
                      </small>
                    </span>
                  </label>
                </div>
              </div>
            </fieldset>
            <.step_up_fields actor={@current_actor} locale={@locale} active={@step_up_active} />
            <div class="admRowActions">
              <button class="button" type="submit">{dgettext("auth", "Create API token")}</button><span class="admHint">{dgettext(
                "auth",
                "The token is shown only once."
              )}</span>
            </div>
          </form>
        </details>
      </.adm_section>
    </Layouts.settings>
    """
  end

  def render(%{live_action: :permissions} = assigns) do
    ~H"""
    <Layouts.settings
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      title={dgettext("auth", "Permissions")}
      description={
        dgettext(
          "auth",
          "Per role, what API tokens and AI apps (MCP) may do. A switched-off permission applies at once to every token; switching one on adds it only to new tokens and connections."
        )
      }
      back={back()}
    >
      <form id="matrix-form" phx-submit="matrix_save">
        <.adm_section
          :for={{area, rows} <- grouped(@matrix_rows)}
          id={"matrix-#{area}"}
          flush
          title={Permissions.area_label(area, @locale)}
        >
          <div class="admTableWrap admStackTable">
            <table class="authMatrix">
              <thead>
                <tr>
                  <th>{dgettext("auth", "Permission")}</th>
                  <th :for={role <- Permissions.roles()} class="authMatrixRole">{role_label(role)}</th>
                </tr>
              </thead>
              <tbody>
                <tr :for={row <- rows} id={"matrix-row-#{String.replace(row.name, ":", "-")}"}>
                  <td data-label={dgettext("auth", "Permission")}>
                    <strong>{scope_label(row.name, @locale)}</strong>
                    <.status_pill :if={row.level in [:manage, :financial]} tone="warn">
                      {level_label(row.level)}
                    </.status_pill>
                    <br /><small class="admHint">
                      <span class="admMono">{row.name}</span>
                      · {Permissions.description(
                        Permissions.get(row.name),
                        @locale
                      )}
                    </small>
                  </td>
                  <td :for={role <- Permissions.roles()} data-label={role_label(role)} class="authMatrixCell">
                    <%= if row.roles[role].eligible do %>
                      <input type="hidden" name={"cells[#{row.name}][#{role}]"} value="false" />
                      <input
                        type="checkbox"
                        name={"cells[#{row.name}][#{role}]"}
                        value="true"
                        checked={row.roles[role].allowed}
                        aria-label={"#{row.name} · #{role_label(role)}"}
                      />
                    <% else %>
                      <span
                        class="authMatrixOff"
                        title={dgettext("auth", "Needs at least the %{role} role.", role: role_label(row.min_role))}
                      >
                        —
                      </span>
                      <small class="admVisuallyHidden">
                        {dgettext("auth", "Needs at least the %{role} role.", role: role_label(row.min_role))}
                      </small>
                    <% end %>
                  </td>
                </tr>
              </tbody>
            </table>
          </div>
        </.adm_section>
        <.adm_section id="matrix-save" title={dgettext("auth", "Save")}>
          <p class="admHint">
            {dgettext(
              "auth",
              "Manage permissions are off by default, only for admins, and need tokens with an expiry date of at most %{days} days. The matrix can only be changed here, never through the API.",
              days: Permissions.max_manage_days()
            )}
          </p>
          <.step_up_fields actor={@current_actor} locale={@locale} active={@step_up_active} />
          <div class="admRowActions">
            <button class="button" type="submit">{dgettext("auth", "Save permissions")}</button>
            <button
              class="button secondary"
              type="submit"
              name="reset"
              value="true"
              data-confirm={dgettext("auth", "Reset all permissions to the default?")}
            >
              {dgettext("auth", "Reset to default")}
            </button>
          </div>
        </.adm_section>
      </form>
    </Layouts.settings>
    """
  end

  def render(%{live_action: :ai} = assigns) do
    assigns = assign(assigns, :mcp_url, MetriOwl.Auth.OAuth.Config.resource())

    ~H"""
    <Layouts.settings
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      title={dgettext("auth", "AI apps (MCP)")}
      description={
        dgettext(
          "auth",
          "Claude, ChatGPT and other AI apps read reviews, analytics and incidents through the MCP endpoint, always with the rights of the signed-in user."
        )
      }
      back={back()}
    >
      <:actions><.ai_pill enabled={@oauth_enabled} /></:actions>

      <.adm_section
        id="ai-address"
        title={dgettext("auth", "MCP address")}
        description={dgettext("auth", "Enter this address in the app as a custom connector (MCP server).")}
      >
        <div class="admRowActions">
          <code class="admSecretCode" id="mcp-url">{@mcp_url}</code>
          <.copy_button
            id="mcp-url-copy"
            text={@mcp_url}
            label={dgettext("auth", "Copy")}
            copied_label={dgettext("auth", "Copied")}
            failed_label={dgettext("auth", "Copy failed")}
          />
        </div>
        <p class="fieldHint">
          {dgettext(
            "auth",
            "Claude and ChatGPT: add a custom connector with this address; the app opens MetriOwl for sign-in and consent."
          )}
        </p>
        <p class="fieldHint">
          {dgettext(
            "auth",
            "Claude Code and other CLI clients: add the address as an HTTP MCP server; without a token header Claude Code signs in the same way. Alternatively an API token with the X-MetriOwl-Tenant header."
          )}
        </p>
      </.adm_section>

      <.adm_section
        id="ai-switch"
        title={dgettext("auth", "Connect by signing in")}
        description={
          dgettext(
            "auth",
            "When on, every user of this workspace can connect an app with their own account and chooses what it may read. Switching off disconnects all apps at once."
          )
        }
      >
        <form phx-submit="oauth_toggle" id="oauth-toggle-form" class="stack">
          <input type="hidden" name="enabled" value={if @oauth_enabled, do: "false", else: "true"} />
          <.step_up_fields
            :if={!@oauth_enabled}
            actor={@current_actor}
            locale={@locale}
            active={@step_up_active}
          />
          <div class="admRowActions">
            <button
              type="submit"
              class={if @oauth_enabled, do: "button danger", else: "button"}
              data-confirm={
                @oauth_enabled && dgettext("auth", "Switch off? All connected apps of this workspace are disconnected.")
              }
            >
              {if @oauth_enabled, do: dgettext("auth", "Switch off"), else: dgettext("auth", "Switch on")}
            </button>
            <span class="admHint">
              {dgettext(
                "auth",
                "The provider of a connected app processes what it reads. Check whether you need a data processing agreement with it."
              )}
            </span>
          </div>
        </form>
      </.adm_section>

      <.connected_apps_section
        id="tenant-apps"
        apps={@oauth_apps}
        owners={@owners}
        locale={@locale}
        title={dgettext("auth", "Connected apps of this workspace")}
        description={
          dgettext("auth", "All apps the users of this workspace connected. Users see their own under Security.")
        }
        empty_text={
          if @oauth_enabled,
            do: dgettext("auth", "Nobody has connected an app yet."),
            else: dgettext("auth", "Switch on connecting by signing in to let users connect apps.")
        }
      />
    </Layouts.settings>
    """
  end

  def render(%{live_action: :webhooks} = assigns) do
    ~H"""
    <Layouts.settings
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      title="Webhooks / n8n"
      description={
        dgettext("auth", "Sends signed JSON events to external systems such as n8n, Zapier or your own services.")
      }
      back={back()}
    >
      <:actions><.webhooks_pill webhooks={@webhooks} failing={@failing_hooks} /></:actions>
      <.revealed_secret revealed={@revealed} />

      <.adm_section id="webhooks" flush title="Webhooks">
        <ul :if={@webhooks != []} class="admList">
          <li :for={hook <- @webhooks} class="admRow" id={"webhook-#{hook.id}"}>
            <div class="admRowMain">
              <span class="admRowTitle">
                {hook.name}
                <.status_pill :if={hook.last_error not in [nil, ""]} tone="bad">{dgettext("auth", "Error")}</.status_pill><.active_pill
                  :if={hook.last_error in [nil, ""]}
                  enabled={hook.enabled}
                />
              </span>
              <span class="admRowMeta">
                {if hook.app_id, do: app_name(@apps, hook.app_id), else: dgettext("auth", "All apps")} · {case list_json(
                                                                                                                 hook.events_json
                                                                                                               ) do
                  [] -> dgettext("auth", "No events")
                  events -> Enum.map_join(events, ", ", &event_label/1)
                end}{if hook.last_delivery_at,
                  do:
                    " · #{dgettext("auth", "Last delivered")} #{MetriOwlWeb.Format.date_time(hook.last_delivery_at, @locale)}"}
              </span>
              <details
                :if={hook.last_error not in [nil, ""]}
                id={"webhook-#{hook.id}-error"}
                class="admTech"
                phx-mounted={JS.ignore_attributes("open")}
              >
                <summary>{dgettext("auth", "Show last webhook error")}</summary>
                <pre>{hook.last_error}</pre>
              </details>
            </div>
            <form class="admRowActions" phx-submit="webhook_delete">
              <input type="hidden" name="webhookId" value={hook.id} />
              <button
                type="submit"
                class="button danger"
                data-confirm={dgettext("auth", "Delete webhook “%{name}”?", name: hook.name)}
              >
                {dgettext("auth", "Delete")}
              </button>
            </form>
          </li>
        </ul>
        <.empty_state
          :if={@webhooks == []}
          title={dgettext("auth", "No webhooks yet")}
          text={
            dgettext("auth", "Webhooks report new reviews, incidents or blocked responses to other systems right away.")
          }
        />
        <details
          id="api-add-2"
          class="admDisclosure admAdd"
          phx-mounted={JS.ignore_attributes("open")}
          open={@webhooks == []}
        >
          <summary>
            <span class="admAddLabel">{dgettext("auth", "Add webhook")}</span><span class="admChevron" aria-hidden="true"></span>
          </summary>
          <form phx-submit="webhook_save" class="admDisclosureBody" id="webhook-form">
            <div class="admGrid3">
              <.field label={dgettext("auth", "Name")} error={dgettext("auth", "Please enter a name.")}>
                <input name="name" required maxlength="100" autocomplete="off" />
              </.field>
              <.field label="App">
                <select name="appId">
                  <option value="">{dgettext("auth", "All apps")}</option>
                  <option :for={app <- @apps} value={app.id}>{app.name}</option>
                </select>
              </.field>
              <.field label="URL" error={dgettext("auth", "Please enter a full https URL.")}>
                <input
                  name="url"
                  type="url"
                  required
                  placeholder="https://n8n.example/webhook/…"
                  autocomplete="off"
                  spellcheck="false"
                />
              </.field>
            </div>
            <fieldset class="admFieldset">
              <legend>{dgettext("auth", "Events")}</legend>
              <div class="admCheckGrid">
                <label :for={event <- Integrations.webhook_events()} class="admCheck">
                  <input type="checkbox" name="events[]" value={event} />
                  <span>
                    <span class="admCheckLabel">{event_label(event)}</span>
                    <small class="fieldHint admHint"><span class="admMono">{event}</span></small>
                  </span>
                </label>
              </div>
            </fieldset>
            <.check_field name="enabled" label={dgettext("auth", "Active")} checked />
            <.step_up_fields actor={@current_actor} locale={@locale} active={@step_up_active} />
            <div class="admRowActions">
              <button class="button" type="submit">{dgettext("auth", "Add webhook")}</button><span class="admHint">{dgettext(
                "auth",
                "The signing secret is shown once after creation."
              )}</span>
            </div>
          </form>
        </details>
      </.adm_section>
    </Layouts.settings>
    """
  end

  def render(%{live_action: :channels} = assigns) do
    ~H"""
    <Layouts.settings
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      title={dgettext("auth", "Slack & Teams")}
      description={dgettext("auth", "Team channels for review notifications and actions right in chat.")}
      back={back()}
    >
      <:actions><.channels_pill channels={@channels} /></:actions>
      <.revealed_secret revealed={@revealed} />

      <.adm_section id="channels" title={dgettext("auth", "Channels")}>
        <ul :if={@channels != []} class="admList">
          <li :for={row <- @channels} class="admRow" id={"channel-#{row.channel.id}"}>
            <div class="admRowMain">
              <span class="admRowTitle">{row.channel.name}<.active_pill enabled={row.channel.enabled} /></span>
              <span class="admRowMeta">
                {if row.channel.kind == "teams", do: "Teams", else: "Slack"} · {row.app_name ||
                  dgettext("auth", "All apps")} · {if row.user_links == 1,
                  do: dgettext("auth", "1 user mapping"),
                  else: dgettext("auth", "%{count} user mappings", count: row.user_links)}
              </span>
              <form class="admRowActions" phx-submit="collab_link" id={"channel-link-form-#{row.channel.id}"}>
                <input type="hidden" name="channelId" value={row.channel.id} />
                <input
                  name="externalUserId"
                  aria-label={dgettext("auth", "External user ID")}
                  placeholder={dgettext("auth", "External user ID (e.g. U012AB3CD)")}
                  required
                  maxlength="200"
                  autocomplete="off"
                />
                <select name="userId" aria-label={dgettext("auth", "MetriOwl user")}>
                  <option :for={user <- @users} value={user.id}>{user.display_name}</option>
                </select>
                <.step_up_fields actor={@current_actor} locale={@locale} active={@step_up_active} />
                <button class="button secondary sm" type="submit">{dgettext("auth", "Map user")}</button>
              </form>
            </div>
            <form class="admRowActions" phx-submit="collab_delete">
              <input type="hidden" name="channelId" value={row.channel.id} />
              <button
                type="submit"
                class="button danger"
                data-confirm={dgettext("auth", "Delete channel “%{name}”?", name: row.channel.name)}
              >
                {dgettext("auth", "Delete")}
              </button>
            </form>
          </li>
        </ul>
        <.empty_state
          :if={@channels == []}
          title={dgettext("auth", "No channels yet")}
          text={
            dgettext(
              "auth",
              "A channel posts new reviews to Slack or Teams with buttons for AI draft, assign, support and approval."
            )
          }
        />
        <form :if={@channels != [] && @recent_reviews != []} class="admRowActions" phx-submit="collab_test">
          <select name="reviewId" aria-label={dgettext("auth", "Review for the test message")}>
            <option :for={review <- @recent_reviews} value={review.id}>
              {review.app_name} · {review.rating}★ · {review.title || dgettext("auth", "Untitled")}
            </option>
          </select>
          <button class="button secondary" type="submit">{dgettext("auth", "Send test review")}</button>
        </form>
        <details
          id="api-add-3"
          class="admDisclosure admAdd"
          phx-mounted={JS.ignore_attributes("open")}
          open={@channels == []}
        >
          <summary>
            <span class="admAddLabel">{dgettext("auth", "Add channel")}</span><span class="admChevron" aria-hidden="true"></span>
          </summary>
          <form phx-submit="collab_save" class="admDisclosureBody" id="channel-form">
            <div class="admGrid3">
              <.field label={dgettext("auth", "Name")} error={dgettext("auth", "Please enter a name.")}>
                <input name="name" required maxlength="100" autocomplete="off" />
              </.field>
              <.field label={dgettext("auth", "Service")}>
                <select name="kind">
                  <option value="slack">Slack</option>
                  <option value="teams">Teams</option>
                </select>
              </.field>
              <.field label="App">
                <select name="appId">
                  <option value="">{dgettext("auth", "All apps")}</option>
                  <option :for={app <- @apps} value={app.id}>{app.name}</option>
                </select>
              </.field>
              <.field label={dgettext("auth", "Webhook URL")} error={dgettext("auth", "Please enter a full https URL.")}>
                <input name="webhook" type="url" required autocomplete="off" spellcheck="false" />
              </.field>
              <.field label={dgettext("auth", "Slack signing secret")} optional={dgettext("auth", "for buttons in Slack")}>
                <input name="signingSecret" type="password" autocomplete="off" />
              </.field>
            </div>
            <.check_field name="enabled" label={dgettext("auth", "Active")} checked />
            <.step_up_fields actor={@current_actor} locale={@locale} active={@step_up_active} />
            <div class="admRowActions">
              <button class="button" type="submit">{dgettext("auth", "Save channel")}</button>
            </div>
          </form>
        </details>
      </.adm_section>
    </Layouts.settings>
    """
  end

  def render(assigns) do
    ~H"""
    <Layouts.settings
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
      title={dgettext("auth", "API & webhooks")}
      description={
        dgettext("auth", "Connect automations: API tokens for queries, webhooks for events, channels for team chats.")
      }
    >
      <.adm_section
        flush
        id="api-areas"
        title={dgettext("auth", "Interfaces")}
        description={dgettext("auth", "Open an area to configure it.")}
      >
        <div class="admList">
          <.link_row id="api-tokens-row" navigate={~p"/settings/api/tokens"}>
            <:title>{dgettext("auth", "Public API")}</:title>
            <:meta>{tokens_meta(@tokens, @locale)}</:meta>
            <:status><.tokens_pill live_tokens={@live_tokens} /></:status>
          </.link_row>
          <.link_row id="api-webhooks-row" navigate={~p"/settings/api/webhooks"}>
            <:title>Webhooks / n8n</:title>
            <:meta>{webhooks_meta(@webhooks, @locale)}</:meta>
            <:status><.webhooks_pill webhooks={@webhooks} failing={@failing_hooks} /></:status>
          </.link_row>
          <.link_row id="api-ai-row" navigate={~p"/settings/api/ai"}>
            <:title>{dgettext("auth", "AI apps (MCP)")}</:title>
            <:meta>{ai_meta(@oauth_enabled, @oauth_apps)}</:meta>
            <:status><.ai_pill enabled={@oauth_enabled} /></:status>
          </.link_row>
          <.link_row id="api-permissions-row" navigate={~p"/settings/api/permissions"}>
            <:title>{dgettext("auth", "Permissions")}</:title>
            <:meta>
              {dgettext("auth", "What tokens and AI apps may do per role")} · {ngettext_changes(
                matrix_changes(@matrix_rows)
              )}
            </:meta>
          </.link_row>
          <.link_row id="api-channels-row" navigate={~p"/settings/api/channels"}>
            <:title>{dgettext("auth", "Slack & Teams")}</:title>
            <:meta>{channels_meta(@channels)}</:meta>
            <:status><.channels_pill channels={@channels} /></:status>
          </.link_row>
        </div>
      </.adm_section>
    </Layouts.settings>
    """
  end
end
