defmodule MetriOwl.Auth.Permissions do
  @moduledoc """
  API permissions and the per-tenant permission matrix (interface module of the Auth area; spec
  `openspec/changes/full-api-mcp-access/specs/api/permission-matrix`).

  * The catalog is code: every permission has a stable name, an area, a level (`:read`, `:write`, `:manage`,
    `:financial`, `:publish`), a minimum role, the roles it is on for by default and texts in German and English.
    The seven scopes that existed before the matrix (`reviews:read`, `analytics:read`, `incidents:read`,
    `usage:read`, `notes:write`, `responses:write`, `reviews:publish`) keep their meaning.
  * The matrix of a tenant is the default plus the deviations stored in `MetriOwl.Auth.ApiPermission`. Only a tenant
    admin changes it, after step-up (`set_matrix/4`); there is no API operation for it.
  * `effective/2` computes, on every call, what a credential may do: granted ∩ matrix of the user's current role ∩
    minimum role; `sales:financial` only with financial access in the web UI; `manage` only for a confirmed credential
    with an expiry date. Every missing permission gets a reason.
  """

  alias MetriOwl.{Actor, Audit, Tenancy, UserError}
  alias MetriOwl.Auth.{ApiPermission, StepUp}

  @roles ["admin", "editor", "viewer"]
  @rank %{"viewer" => 1, "editor" => 2, "admin" => 3}
  @all ["admin", "editor", "viewer"]
  @editors ["admin", "editor"]
  @admins ["admin"]

  @areas [
    {"analytics", "Analysen", "Analytics"},
    {"apps", "Apps und Stores", "Apps and stores"},
    {"reviews", "Reviews", "Reviews"},
    {"intelligence", "Intelligence", "Intelligence"},
    {"sales", "Verkaufsdaten", "Sales"},
    {"aso", "ASO", "ASO"},
    {"usage", "Nutzungsanalyse", "Product analytics"},
    {"support", "Support", "Support"},
    {"dashboards", "Dashboards", "Dashboards"},
    {"notifications", "Benachrichtigungen", "Notifications"},
    {"integrations", "Integrationen", "Integrations"},
    {"ai", "KI", "AI"},
    {"users", "Benutzer", "Users"},
    {"security", "Sicherheit", "Security"},
    {"settings", "Einrichtung", "Setup"}
  ]

  # {name, area, level, min_role, default roles, de, en}
  @catalog [
    {"analytics:read", "analytics", :read, "viewer", @all, "Analysen lesen",
     "Product Health, Executive Briefs, Wissensgraph, Analysen, Trends und Berichte", "Read analytics",
     "Product Health, executive briefs, knowledge graph, analytics, trends and reports"},
    {"analytics:manage", "analytics", :manage, "admin", [], "Analysen verwalten",
     "Analysen und Berichte starten, Fakten, Simulationen, Freigabelinks", "Manage analytics",
     "Run analyses and reports, facts, simulations, share links"},
    {"apps:read", "apps", :read, "viewer", @all, "Apps lesen",
     "Apps, Versionen und Sync-Zustand der Quellen, ohne Zugangsdaten", "Read apps",
     "Apps, versions and sync state of sources, without credentials"},
    {"apps:manage", "apps", :manage, "admin", [], "Apps und Stores verwalten",
     "App-Einstellungen, Zusammenführen, Store-Verbindungen, Verkaufsquellen, Abruf starten", "Manage apps and stores",
     "App settings, merging, store connections, sales sources, start a poll"},
    {"reviews:read", "reviews", :read, "viewer", @all, "Reviews lesen",
     "Reviews, Entwürfe, Notizen, Verlauf, Kontext, ähnliche Reviews, gespeicherte Ansichten", "Read reviews",
     "Reviews, drafts, notes, history, context, similar reviews, saved views"},
    {"reviews:write", "reviews", :write, "editor", @editors, "Reviews bearbeiten",
     "Zuweisen, Status, Zurückstellen, Labels, Priorität, Bulk, Inbox Zero, Entwürfe, Werkzeuge, Eskalation, Tickets",
     "Work on reviews",
     "Claim, status, snooze, labels, priority, bulk, inbox zero, drafts, tools, escalation, tickets"},
    {"reviews:manage", "reviews", :manage, "admin", [], "Reviews verwalten",
     "Vorlagen, Labels, Zuweisen an andere und Übernehmen", "Manage reviews",
     "Templates, labels, assigning to others and taking over"},
    {"notes:write", "reviews", :write, "editor", @editors, "Notizen schreiben", "Interne Notizen zu Reviews",
     "Write notes", "Internal notes on reviews"},
    {"responses:write", "reviews", :write, "editor", @editors, "Antworten schreiben",
     "Antworten speichern und nach den Freigaberegeln veröffentlichen", "Write responses",
     "Save responses and publish them under the approval rules"},
    {"reviews:publish", "reviews", :publish, "admin", @admins, "Antworten freigeben",
     "Sofort veröffentlichen, Freigaben erteilen, Quality Gate übersteuern", "Publish responses",
     "Publish at once, approve responses, override the quality gate"},
    {"incidents:read", "intelligence", :read, "viewer", @all, "Intelligence lesen",
     "Incidents, bekannte Probleme, Releases, Signale, Feedback", "Read intelligence",
     "Incidents, known issues, releases, signals, feedback"},
    {"intelligence:write", "intelligence", :write, "editor", @editors, "Feedback bearbeiten",
     "Feedback erfassen, Status setzen, verknüpfen, Entscheidungen", "Work on feedback",
     "Add feedback, set status, link, decisions"},
    {"intelligence:manage", "intelligence", :manage, "admin", [], "Intelligence verwalten",
     "Incidents, bekannte Probleme, Automatisierung, Triage, Freigaberegeln, Wettbewerber, Quellen, Release-Gates",
     "Manage intelligence",
     "Incidents, known issues, automation, triage, approval rules, competitors, sources, release gates"},
    {"sales:read", "sales", :read, "viewer", @all, "Verkaufsdaten lesen",
     "Verkaufs- und Abozahlen ohne Beträge, Hinweise, Berichte", "Read sales",
     "Sales and subscription counts without amounts, insights, reports"},
    {"sales:financial", "sales", :financial, "viewer", [], "Finanzdaten lesen",
     "Umsätze, Erlöse und Auszahlungen (nur mit Finanzzugriff im Web)", "Read financial data",
     "Revenue, proceeds and payouts (only with financial access in the web UI)"},
    {"sales:write", "sales", :write, "editor", @editors, "Verkaufshinweise bearbeiten",
     "Hinweise bestätigen und erledigen, KI-Erklärungen", "Work on sales insights",
     "Acknowledge and resolve insights, AI explanations"},
    {"sales:manage", "sales", :manage, "admin", [], "Verkaufsdaten verwalten",
     "Finanzfreigaben, Warnregeln, Ziele, Teamwährung", "Manage sales",
     "Financial access, alert rules, goals, team currency"},
    {"aso:read", "aso", :read, "viewer", @all, "ASO lesen", "Analysen, Vorschläge, Lokalisierung, Konversion",
     "Read ASO", "Analyses, suggestions, localization, conversion"},
    {"aso:write", "aso", :write, "editor", @editors, "ASO bearbeiten",
     "Metadaten abgleichen, Listings, Analysen, Vorschläge, Keywords, Lokalisierung", "Work on ASO",
     "Sync metadata, listings, analyses, suggestions, keywords, localization"},
    {"usage:read", "usage", :read, "viewer", @all, "Nutzungsanalyse lesen", "Nutzung, Ereignisse, Sitzungen, Fehler",
     "Read product analytics", "Usage, events, sessions, errors"},
    {"usage:manage", "usage", :manage, "admin", [], "Nutzungsanalyse verwalten",
     "App-Schlüssel, Funktionen, Feature-Flags, Einstellungen, Löschen von Nutzungsdaten", "Manage product analytics",
     "App keys, features, feature flags, settings, erasing usage data"},
    {"support:read", "support", :read, "viewer", @all, "Support lesen",
     "In-App-Konversationen, Diagnose-Kontext, Ankündigungen und deren Zählung, Bewertungen", "Read support",
     "In-app conversations, diagnostic context, announcements and their counts, ratings"},
    {"support:write", "support", :write, "editor", @editors, "Support bearbeiten",
     "Antworten, Status, Zuweisen, interne Notizen, Verknüpfen mit bekannten Problemen", "Work on support",
     "Replies, status, assignment, internal notes, linking to known issues"},
    {"support:manage", "support", :manage, "admin", [], "Support verwalten",
     "Installationen sperren und entsperren, Ankündigungen, Push-Zugangsdaten, Support-Einstellungen, Löschen von Konversationen",
     "Manage support",
     "Block and unblock installations, announcements, push credentials, support settings, deleting conversations"},
    {"dashboards:write", "dashboards", :write, "viewer", @all, "Eigene Dashboards",
     "Eigene Startseite und Dashboards, angeheftete Diagramme, eigene Währung", "Own dashboards",
     "Own home page and dashboards, pinned charts, own currency"},
    {"dashboards:manage", "dashboards", :manage, "admin", [], "Dashboard-Vorlagen verwalten",
     "Vorlagen veröffentlichen und löschen, Standard festlegen", "Manage dashboard templates",
     "Publish and delete templates, set the default"},
    {"notifications:read", "notifications", :read, "viewer", @all, "Eigene Benachrichtigungen lesen",
     "Eigener Posteingang und eigene Einstellungen", "Read own notifications", "Own inbox and own settings"},
    {"notifications:write", "notifications", :write, "viewer", @all, "Eigene Benachrichtigungen bearbeiten",
     "Gelesen markieren, erneut zustellen, eigene Einstellungen, Testnachricht", "Change own notifications",
     "Mark read, retry delivery, own settings, test message"},
    {"notifications:manage", "notifications", :manage, "admin", [], "Zustellung verwalten",
     "E-Mail-Versand, Web-Push, Telegram-Bots und -Ziele", "Manage delivery",
     "Email sending, web push, Telegram bots and targets"},
    {"integrations:manage", "integrations", :manage, "admin", [], "Integrationen verwalten",
     "Webhooks, Slack und Teams, Support-, Issue-, Telemetrie- und Statusintegrationen, GitHub App",
     "Manage integrations", "Webhooks, Slack and Teams, support, issue, telemetry and status integrations, GitHub App"},
    {"ai:manage", "ai", :manage, "admin", [], "KI verwalten",
     "Anbieter und Schlüssel, Budget, Datenschutz, Preise, Markenregeln, Stil-Lernen, Kosten", "Manage AI",
     "Provider and key, budget, privacy, prices, brand rules, style learning, costs"},
    {"users:manage", "users", :manage, "admin", [], "Benutzer verwalten",
     "Benutzer anlegen und ändern, Rollen, App-Zugriff, Telegram-Verknüpfung", "Manage users",
     "Create and change users, roles, app access, Telegram link"},
    {"security:manage", "security", :manage, "admin", [], "Sicherheit verwalten",
     "API-Tokens, KI-Verbindungen, SSO, Lesen der Matrix", "Manage security",
     "API tokens, AI connections, SSO, reading the matrix"},
    {"audit:read", "security", :read, "admin", @admins, "Aktivitätsprotokoll lesen", "Aktivitätsprotokoll",
     "Read activity log", "Activity log"},
    {"settings:manage", "settings", :manage, "admin", [], "Einrichtung verwalten",
     "Einrichtungsschritte, Konfigurationswarnungen, Diagnosetests, Abruf und Verarbeitung starten", "Manage setup",
     "Setup steps, configuration warnings, diagnostics, start polling and processing"}
  ]

  @legacy [
    "reviews:read",
    "analytics:read",
    "incidents:read",
    "usage:read",
    "notes:write",
    "responses:write",
    "reviews:publish"
  ]

  @max_manage_days 90

  @type permission :: %{
          name: String.t(),
          area: String.t(),
          level: :read | :write | :manage | :financial | :publish,
          min_role: String.t(),
          defaults: [String.t()],
          label_de: String.t(),
          description_de: String.t(),
          label_en: String.t(),
          description_en: String.t()
        }

  @doc "All permissions of the catalog, in display order."
  @spec catalog() :: [permission()]
  def catalog do
    Enum.map(@catalog, fn {name, area, level, min_role, defaults, label_de, desc_de, label_en, desc_en} ->
      %{
        name: name,
        area: area,
        level: level,
        min_role: min_role,
        defaults: defaults,
        label_de: label_de,
        description_de: desc_de,
        label_en: label_en,
        description_en: desc_en
      }
    end)
  end

  @doc "Names of all permissions."
  def names, do: Enum.map(@catalog, &elem(&1, 0))

  @doc "The scopes that existed before the matrix."
  def legacy, do: @legacy

  def roles, do: @roles

  @doc "Areas as `{key, label_de, label_en}`."
  def areas, do: @areas

  @doc "Maximum lifetime in days of a credential holding a `manage` permission."
  def max_manage_days, do: @max_manage_days

  def get(name), do: Enum.find(catalog(), &(&1.name == name))
  def known?(name), do: is_binary(name) and name in names()

  @doc "True for permissions of the `manage` level (confirmation and expiry required)."
  def manage?(name) do
    case get(name) do
      %{level: :manage} -> true
      _ -> false
    end
  end

  def label(%{label_de: de}, "de"), do: de
  def label(%{label_en: en}, _), do: en
  def description(%{description_de: de}, "de"), do: de
  def description(%{description_en: en}, _), do: en

  def area_label(key, locale) do
    case List.keyfind(@areas, key, 0) do
      {_, de, _} when locale == "de" -> de
      {_, _, en} -> en
      nil -> key
    end
  end

  @doc "True when `role` reaches the minimum role of the permission."
  def eligible?(name, role) do
    case get(name) do
      %{min_role: min} -> role_at_least?(role, min)
      nil -> false
    end
  end

  def role_at_least?(role, min), do: Map.get(@rank, to_string(role), 0) >= Map.fetch!(@rank, min)

  def default?(name, role) do
    case get(name) do
      %{defaults: defaults} -> role in defaults
      nil -> false
    end
  end

  # ----------------------------------------------------------------------------------------------- matrix

  @doc """
  The matrix of a tenant as `%{permission => MapSet of roles}`: the default plus stored deviations. Cells below the
  minimum role are never set, whatever is stored.
  """
  def matrix(tenant_id) when is_binary(tenant_id) do
    overrides =
      ApiPermission
      |> Ash.read!(Tenancy.system_opts(tenant_id))
      |> Map.new(&{{&1.permission, &1.role}, &1.allowed})

    Map.new(catalog(), fn p ->
      roles =
        for role <- @roles,
            role_at_least?(role, p.min_role),
            Map.get(overrides, {p.name, role}, role in p.defaults),
            into: MapSet.new(),
            do: role

      {p.name, roles}
    end)
  end

  @doc "True when the matrix allows `name` for `role`."
  def allowed?(matrix, name, role), do: matrix |> Map.get(name, MapSet.new()) |> MapSet.member?(role)

  @doc "Permissions the matrix allows for `role` (in catalog order)."
  def allowed_for_role(tenant_id, role) do
    m = matrix(tenant_id)
    Enum.filter(names(), &allowed?(m, &1, role))
  end

  @doc "True when the permission is off for every role (blocked for the tenant)."
  def disabled?(matrix, name), do: matrix |> Map.get(name, MapSet.new()) |> MapSet.size() == 0

  @doc """
  The matrix as rows for display and the API: `[%{name, area, level, minRole, roles: %{role => %{allowed,
  eligible, default}}}]`.
  """
  def matrix_rows(tenant_id) do
    m = matrix(tenant_id)

    Enum.map(catalog(), fn p ->
      %{
        name: p.name,
        area: p.area,
        level: p.level,
        min_role: p.min_role,
        roles:
          Map.new(@roles, fn role ->
            {role,
             %{
               allowed: allowed?(m, p.name, role),
               eligible: role_at_least?(role, p.min_role),
               default: role in p.defaults
             }}
          end)
      }
    end)
  end

  @doc """
  Sets the matrix (tenant admin, web only). `cells` is `%{{permission, role} => boolean}` with the wanted state of
  every changed cell; `params` carries the inline step-up fields. Cells below the minimum role are rejected. Writes
  one row per cell that differs from the default and removes rows equal to the default. Audit
  `api_permissions.updated` with the changed cells. Returns `{:ok, changed}` or `{:error, %UserError{}}`.
  """
  def set_matrix(%Actor{} = actor, cells, params \\ %{}, client_ip \\ nil) when is_map(cells) do
    with :ok <- admin(actor),
         :ok <- validate_cells(cells),
         :ok <- step_up(actor, params, client_ip) do
      current = matrix(actor.tenant_id)
      opts = Tenancy.opts(actor)

      changed =
        for {{name, role}, wanted} <- cells, allowed?(current, name, role) != wanted, do: {name, role, wanted}

      existing = ApiPermission |> Ash.read!(opts) |> Map.new(&{{&1.permission, &1.role}, &1})

      Enum.each(changed, fn {name, role, wanted} ->
        row = Map.get(existing, {name, role})

        cond do
          wanted == default?(name, role) and row ->
            Ash.destroy!(row, opts)

          wanted == default?(name, role) ->
            :ok

          row ->
            row
            |> Ash.Changeset.for_update(:update, %{allowed: wanted, updated_by: actor.user_id})
            |> Ash.update!(opts)

          true ->
            ApiPermission
            |> Ash.Changeset.for_create(:create, %{
              permission: name,
              role: role,
              allowed: wanted,
              updated_by: actor.user_id
            })
            |> Ash.create!(opts)
        end
      end)

      if changed != [] do
        Audit.log(actor.tenant_id, "api_permissions.updated",
          entity_type: "api_permissions",
          entity_id: actor.tenant_id,
          detail: %{changes: Enum.map(changed, fn {n, r, w} -> %{permission: n, role: r, allowed: w} end)},
          actor: actor
        )
      end

      {:ok, changed}
    end
  end

  @doc "Resets the matrix to the default (same rules as `set_matrix/4`)."
  def reset_matrix(%Actor{} = actor, params \\ %{}, client_ip \\ nil) do
    cells =
      for p <- catalog(), role <- @roles, role_at_least?(role, p.min_role), into: %{} do
        {{p.name, role}, role in p.defaults}
      end

    set_matrix(actor, cells, params, client_ip)
  end

  defp admin(%Actor{kind: :user} = actor) do
    if Actor.admin?(actor),
      do: :ok,
      else:
        {:error, UserError.new("Nur Admins können die Berechtigungen ändern.", "Only admins can change permissions.")}
  end

  defp admin(_actor),
    do:
      {:error,
       UserError.new(
         "Die Berechtigungen lassen sich nur in der Weboberfläche ändern.",
         "Permissions can only be changed in the web interface."
       )}

  defp validate_cells(cells) do
    invalid =
      Enum.reject(cells, fn
        {{name, role}, wanted} when is_boolean(wanted) -> known?(name) and role in @roles and eligible?(name, role)
        _ -> false
      end)

    if invalid == [],
      do: :ok,
      else:
        {:error,
         UserError.new(
           "Diese Berechtigung kann der Rolle nicht gegeben werden (Mindestrolle).",
           "This permission cannot be given to that role (minimum role)."
         )}
  end

  defp step_up(actor, params, client_ip) do
    case StepUp.verify(actor, params || %{}, client_ip) do
      :ok -> :ok
      {:error, error} -> {:error, error}
    end
  end

  # -------------------------------------------------------------------------------------------- effective

  @doc """
  Effective permissions of a credential. `opts`:

    * `:tenant_id`, `:role` – the user's tenant and current role
    * `:granted` – permissions stored on the token or connection
    * `:financial?` – the user has financial access in the web UI
    * `:confirmed?` – the credential was confirmed (step-up) when it was created
    * `:expires_at` – expiry of the credential (`manage` needs one, at most `max_manage_days/0` away)
    * `:matrix` – a precomputed matrix (else it is read)

  Returns `{effective, denied}` with `denied` mapping every catalog permission that is not effective to a reason:
  `:not_granted`, `:permission_disabled`, `:role`, `:financial_access` or `:confirmation_expired`.
  """
  def effective(opts) do
    role = Keyword.fetch!(opts, :role)
    granted = opts |> Keyword.get(:granted, []) |> List.wrap() |> Enum.filter(&known?/1) |> Enum.uniq()
    m = Keyword.get_lazy(opts, :matrix, fn -> matrix(Keyword.fetch!(opts, :tenant_id)) end)
    financial? = Keyword.get(opts, :financial?, false)
    confirmed? = Keyword.get(opts, :confirmed?, false)
    expires_at = Keyword.get(opts, :expires_at)

    reasons =
      Map.new(names(), fn name ->
        reason =
          cond do
            name not in granted -> :not_granted
            not eligible?(name, role) -> :role
            not allowed?(m, name, role) -> :permission_disabled
            name == "sales:financial" and not financial? -> :financial_access
            manage?(name) and not (confirmed? and is_struct(expires_at, DateTime)) -> :confirmation_expired
            true -> nil
          end

        {name, reason}
      end)

    effective = Enum.filter(names(), &is_nil(reasons[&1]))
    denied = for {name, reason} <- reasons, reason, into: %{}, do: {name, reason}
    {effective, denied}
  end

  @doc "Reason labels for `/permissions/me`."
  def reason_text(:not_granted, "de"), do: "Der Zugang hat diese Berechtigung nicht."
  def reason_text(:not_granted, _), do: "The credential does not have this permission."
  def reason_text(:permission_disabled, "de"), do: "Der Admin hat die Berechtigung für diese Rolle ausgeschaltet."
  def reason_text(:permission_disabled, _), do: "The admin switched this permission off for the role."
  def reason_text(:role, "de"), do: "Die Rolle des Benutzers reicht nicht aus."
  def reason_text(:role, _), do: "The user's role is not sufficient."
  def reason_text(:financial_access, "de"), do: "Der Benutzer hat keinen Finanzzugriff."
  def reason_text(:financial_access, _), do: "The user has no financial access."
  def reason_text(:confirmation_expired, "de"), do: "Verwalten braucht einen bestätigten Zugang mit Ablaufdatum."
  def reason_text(:confirmation_expired, _), do: "Manage needs a confirmed credential with an expiry date."

  def reason_text(:device_session, "de"),
    do: "Verwalten ist in den mobilen Apps nicht möglich. Bitte die Weboberfläche verwenden."

  def reason_text(:device_session, _), do: "Manage is not available in the mobile apps. Please use the web interface."
end
