defmodule MetriOwl.Reviews.AppSettings do
  @moduledoc """
  Admin settings of apps (`/api/apps/update`) and the Google Play settings (`/api/platform` actions
  `google_connection_save`, `google_connection_delete`, `google_app_save`, `google_test`). Results: `{:ok, text}`
  or `{:error, text, detail}` with `{de, en}` pairs. Secrets are never written to audit details.
  """

  require Ash.Query

  alias MetriOwl.Actor
  alias MetriOwl.Notifications.TelegramTarget
  alias MetriOwl.Reviews.{AndroidApps, App, FriendlyError, GooglePlay, GooglePlayConnection, Records}
  alias MetriOwl.Tenancy
  alias MetriOwl.UserError

  defp str(params, key), do: params |> Map.get(key, "") |> to_string() |> String.trim()
  defp yes?(params, key), do: Map.get(params, key) == "1"
  defp blank(""), do: nil
  defp blank(value), do: value

  def apps(%Actor{} = actor), do: App |> Ash.Query.sort(name: :asc) |> Ash.read!(Tenancy.opts(actor))

  @doc "One app the actor may see (App policies: tenant member with access to the app), or nil."
  def app(%Actor{} = actor, id) when is_binary(id) and id != "" do
    case Ash.get(App, id, Tenancy.opts(actor, error?: false)) do
      {:ok, %App{} = app} -> app
      _ -> nil
    end
  rescue
    _ -> nil
  end

  def app(_actor, _id), do: nil

  @doc "One Google Play connection the actor may see (tenant admins only), or nil."
  def google_connection(%Actor{} = actor, id) when is_binary(id) and id != "" do
    case Ash.get(GooglePlayConnection, id, Tenancy.opts(actor, error?: false)) do
      {:ok, %GooglePlayConnection{} = connection} -> connection
      _ -> nil
    end
  rescue
    _ -> nil
  end

  def google_connection(_actor, _id), do: nil

  # App settings and store accounts are tenant-admin work. The web pages sit in the `tenant_admin` live session;
  # this check keeps the rule when another caller (REST, MCP) reaches the functions.
  defp admin_only(%Actor{} = actor, fun) do
    if Actor.admin?(actor),
      do: fun.(),
      else:
        {:error,
         {"Nur Admins dürfen Apps und Store-Konten verwalten.", "Only admins may manage apps and store accounts."}, nil}
  end

  def telegram_targets(tenant_id) do
    TelegramTarget |> Ash.read!(Tenancy.system_opts(tenant_id)) |> Enum.sort_by(&String.downcase(to_string(&1.name)))
  rescue
    _ -> []
  end

  def google_connections(%Actor{} = actor),
    do: GooglePlayConnection |> Ash.Query.sort(name: :asc) |> Ash.read!(Tenancy.opts(actor))

  defp valid_email?(""), do: true
  defp valid_email?(value), do: Regex.match?(~r/^[^\s@]+@[^\s@]+\.[^\s@]+$/, value)

  defp valid_url?(""), do: true

  defp valid_url?(value) do
    case URI.parse(value) do
      %URI{scheme: scheme, host: host} when scheme in ["http", "https"] and is_binary(host) and host != "" -> true
      _ -> false
    end
  end

  defp valid_repo?(""), do: true
  defp valid_repo?(value), do: Regex.match?(~r/^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+$/, value)

  defp int(value) do
    case Integer.parse(value) do
      {n, ""} -> n
      _ -> :invalid
    end
  end

  @doc "Saves the per-app settings form (`/api/apps/update`)."
  def update_app(%Actor{} = actor, params), do: admin_only(actor, fn -> do_update_app(actor, params) end)

  defp do_update_app(actor, params) do
    tenant_id = actor.tenant_id
    app_id = str(params, "appId")
    app = app_id != "" && Records.get_app(tenant_id, app_id)
    telegram_target_id = blank(str(params, "telegramTargetId"))
    model_override = blank(str(params, "modelOverride"))
    support_email = params |> str("supportEmail") |> String.downcase()
    support_url = str(params, "supportUrl")
    max_raw = str(params, "responseMaxChars")
    response_max = if max_raw == "", do: nil, else: int(max_raw)
    github_repo = str(params, "githubRepo")
    sla_low = params |> str("slaLowHours") |> then(&if(&1 == "", do: 4, else: int(&1)))
    sla_normal = params |> str("slaNormalHours") |> then(&if(&1 == "", do: 24, else: int(&1)))

    form = %{
      app_id: app_id,
      app: app,
      telegram_target_id: telegram_target_id,
      model_override: model_override,
      support_email: support_email,
      support_url: support_url,
      response_max: response_max,
      github_repo: github_repo,
      sla_low: sla_low,
      sla_normal: sla_normal
    }

    case app_error(tenant_id, form) do
      nil ->
        save_app(actor, app, params, form)

      error ->
        error
    end
  end

  defp app_error(tenant_id, form) do
    [
      fn -> form.app_id == "" && {:error, {"Es wurde keine App ausgewählt.", "No app was selected."}, nil} end,
      fn ->
        !form.app &&
          {:error, {"Die ausgewählte App wurde nicht gefunden.", "The selected app was not found."},
           {"Bitte die Apps erneut mit App Store Connect synchronisieren.",
            "Please sync the apps with App Store Connect again."}}
      end,
      fn ->
        form.telegram_target_id && not target_exists?(tenant_id, form.telegram_target_id) &&
          {:error,
           {"Das ausgewählte Telegram-Ziel existiert nicht mehr.", "The selected Telegram target no longer exists."},
           {"Bitte ein anderes Ziel auswählen oder unter Telegram ein neues Ziel anlegen.",
            "Please choose another target or create a new one under Telegram."}}
      end,
      fn ->
        form.model_override && String.length(form.model_override) > 120 &&
          {:error,
           {"Der OpenAI-Modellname ist zu lang bzw. ungültig.", "The OpenAI model name is too long or invalid."}, nil}
      end,
      fn ->
        not valid_email?(form.support_email) &&
          {:error, {"Die Support-E-Mail-Adresse ist ungültig.", "The support email address is invalid."}, nil}
      end,
      fn ->
        not valid_url?(form.support_url) &&
          {:error, {"Die Support-URL ist ungültig.", "The support URL is invalid."},
           {"Bitte inklusive http:// oder https:// angeben.", "Please include http:// or https://."}}
      end,
      fn ->
        invalid_range?(form.response_max, 100, 4000, true) &&
          {:error, {"Die maximale Antwortlänge ist ungültig.", "The maximum response length is invalid."},
           {"Erlaubt sind 100 bis 4000 Zeichen oder leer für kein zusätzliches Limit.",
            "Allowed are 100 to 4000 characters, or leave empty for no additional limit."}}
      end,
      fn ->
        not valid_repo?(form.github_repo) &&
          {:error, {"Das GitHub-Repository ist ungültig.", "The GitHub repository is invalid."},
           {"Bitte im Format owner/repository eingeben, z. B. entttom/metriowl.",
            "Please enter it in the format owner/repository, e.g. entttom/metriowl."}}
      end,
      fn ->
        invalid_range?(form.sla_low, 1, 720, false) &&
          {:error, {"Das SLA für 1–2 Sterne ist ungültig.", "The SLA for 1–2 stars is invalid."},
           {"Erlaubt sind 1 bis 720 Stunden.", "Allowed are 1 to 720 hours."}}
      end,
      fn ->
        invalid_range?(form.sla_normal, 1, 720, false) &&
          {:error, {"Das SLA für 3–5 Sterne ist ungültig.", "The SLA for 3–5 stars is invalid."},
           {"Erlaubt sind 1 bis 720 Stunden.", "Allowed are 1 to 720 hours."}}
      end
    ]
    |> Enum.find_value(fn check -> check.() || nil end)
  end

  defp invalid_range?(nil, _min, _max, true), do: false
  defp invalid_range?(value, min, max, _nil_ok), do: not (is_integer(value) and value >= min and value <= max)

  defp save_app(actor, app, params, form) do
    tenant_id = actor.tenant_id
    telegram_target_id = form.telegram_target_id
    model_override = form.model_override
    support_email = form.support_email
    support_url = form.support_url
    response_max = form.response_max
    github_repo = form.github_repo
    sla_low = form.sla_low
    sla_normal = form.sla_normal

    token = str(params, "githubToken")

    token_encrypted =
      cond do
        yes?(params, "clearGithubToken") -> nil
        token != "" -> MetriOwl.Crypto.encrypt_secret(tenant_id, token)
        true -> app.github_token_encrypted
      end

    values = %{
      telegram_target_id: telegram_target_id,
      model_override: model_override,
      ai_prompt: blank(str(params, "aiPrompt")),
      support_email: blank(support_email),
      support_url: blank(support_url),
      tone: blank(str(params, "tone")),
      addressing: blank(str(params, "addressing")),
      known_issues: blank(str(params, "knownIssues")),
      allowed_claims: blank(str(params, "allowedClaims")),
      forbidden_claims: blank(str(params, "forbiddenClaims")),
      response_max_chars: response_max,
      requires_admin_approval: yes?(params, "requiresAdminApproval"),
      auto_classify_reviews: yes?(params, "autoClassifyReviews"),
      github_repo: blank(github_repo),
      github_token_encrypted: token_encrypted,
      enabled: yes?(params, "enabled"),
      sla_enabled: yes?(params, "slaEnabled"),
      sla_low_hours: sla_low,
      sla_normal_hours: sla_normal
    }

    app |> Ash.Changeset.for_update(:update, values) |> Ash.update!(Tenancy.opts(actor))

    detail =
      values
      |> Map.merge(%{
        github_token_encrypted: if(token_encrypted, do: "stored"),
        ai_prompt: values.ai_prompt != nil,
        known_issues: values.known_issues != nil,
        allowed_claims: values.allowed_claims != nil,
        forbidden_claims: values.forbidden_claims != nil
      })

    audit(actor, "app.settings_updated", "app", app.id, detail)
    {:ok, {"Einstellungen für „#{app.name}“ wurden gespeichert.", "Settings for \"#{app.name}\" were saved."}}
  end

  defp target_exists?(tenant_id, id) do
    match?({:ok, %{}}, Ash.get(TelegramTarget, id, Tenancy.system_opts(tenant_id, error?: false)))
  rescue
    _ -> false
  end

  @doc "Adds an Android-only app (`/api/apps/create-android`)."
  def create_android(%Actor{} = actor, params) do
    case AndroidApps.create(actor, params) do
      {:ok, app} ->
        {:ok,
         {"Android-App „#{app.name}“ angelegt. Google-Play-Reviews werden beim nächsten Abruf importiert.",
          "Android app “#{app.name}” added. Google Play reviews are imported on the next poll."}}

      {:error, %UserError{de: de, en: en}} ->
        {:error, {de, en}, nil}
    end
  end

  # --------------------------------------------------------------------------------------------- Google Play

  @doc "Creates or updates a Google Play connection (blank JSON keeps the stored service account)."
  def save_google_connection(%Actor{} = actor, params) do
    case admin_only(actor, fn -> store_google_connection(actor, params) end) do
      {:ok, text, _id} -> {:ok, text}
      error -> error
    end
  end

  @doc "Creates a Google Play connection like `save_google_connection/2` and returns its id: `{:ok, text, id}`."
  def create_google_connection(%Actor{} = actor, params),
    do: admin_only(actor, fn -> store_google_connection(actor, Map.delete(params, "connectionId")) end)

  defp store_google_connection(%Actor{} = actor, params) do
    tenant_id = actor.tenant_id
    id = str(params, "connectionId")
    name = params |> str("name") |> String.slice(0, 100)
    raw = str(params, "serviceAccountJson")
    existing = id != "" && GooglePlay.get_connection(tenant_id, id)
    enabled = yes?(params, "enabled")

    with :ok <-
           fail_if(
             id != "" and !existing,
             {"Die Google-Play-Verbindung wurde nicht gefunden.", "The Google Play connection was not found."}
           ),
         :ok <-
           fail_if(
             name == "",
             {"Bitte einen Namen für die Google-Play-Verbindung eingeben.",
              "Please enter a name for the Google Play connection."}
           ),
         {:ok, encrypted} <- encrypt_account(tenant_id, raw),
         :ok <-
           fail_if(
             !existing and is_nil(encrypted),
             {"Das Service-Account-JSON fehlt.", "The service account JSON is missing."}
           ) do
      if existing do
        attrs =
          %{name: name, enabled: enabled}
          |> then(&if(encrypted, do: Map.merge(&1, %{service_account_encrypted: encrypted, last_error: nil}), else: &1))

        existing |> Ash.Changeset.for_update(:update, attrs) |> Ash.update!(Tenancy.opts(actor))

        audit(actor, "google_play.connection_updated", "google_play_connection", existing.id, %{
          name: name,
          enabled: enabled,
          credentialsReplaced: encrypted != nil
        })

        {:ok, {"Google-Play-Verbindung „#{name}“ gespeichert.", "Google Play connection “#{name}” saved."}, existing.id}
      else
        connection =
          GooglePlayConnection
          |> Ash.Changeset.for_create(:create, %{name: name, service_account_encrypted: encrypted, enabled: enabled})
          |> Ash.create!(Tenancy.opts(actor))

        audit(actor, "google_play.connection_created", "google_play_connection", connection.id, %{
          name: name,
          enabled: enabled,
          credentialsReplaced: false
        })

        {:ok, {"Google-Play-Verbindung angelegt.", "Google Play connection created."}, connection.id}
      end
    end
  end

  defp fail_if(condition, text, detail \\ nil)
  defp fail_if(true, text, detail), do: {:error, text, detail}
  defp fail_if(false, _text, _detail), do: :ok

  defp encrypt_account(_tenant_id, ""), do: {:ok, nil}

  defp encrypt_account(_tenant_id, raw) when byte_size(raw) > 64 * 1024 do
    {:error, {"Das Service-Account-JSON ist unerwartet groß.", "The service account JSON is unexpectedly large."}, nil}
  end

  defp encrypt_account(tenant_id, raw) do
    case GooglePlay.validate_service_account(raw) do
      {:ok, _} -> {:ok, MetriOwl.Crypto.encrypt_secret(tenant_id, raw)}
      {:error, %UserError{de: de, en: en}} -> {:error, {de, en}, nil}
    end
  end

  def delete_google_connection(%Actor{} = actor, id),
    do: admin_only(actor, fn -> do_delete_google_connection(actor, id) end)

  defp do_delete_google_connection(actor, id) do
    connection = GooglePlay.get_connection(actor.tenant_id, id)

    if is_nil(connection) do
      {:error, {"Die Google-Play-Verbindung wurde nicht gefunden.", "The Google Play connection was not found."}, nil}
    else
      used =
        App
        |> Ash.Query.filter(google_play_connection_id == ^connection.id)
        |> Ash.count!(Tenancy.system_opts(actor.tenant_id))

      if used > 0 do
        {:error,
         {"„#{connection.name}“ ist noch #{used} App(s) zugeordnet und kann nicht gelöscht werden.",
          "“#{connection.name}” is still assigned to #{used} app(s) and cannot be deleted."},
         {"Ordne die Apps auf ihrer App-Seite unter „Stores“ zuerst einem anderen Google-Play-Konto oder „Keine“ zu – oder deaktiviere das Konto stattdessen.",
          "First assign those apps to another Google Play account or “None” under “Stores” on their app page – or disable the account instead."}}
      else
        Ash.destroy!(connection, Tenancy.opts(actor))

        audit(actor, "google_play.connection_deleted", "google_play_connection", connection.id, %{name: connection.name})

        {:ok,
         {"Google-Play-Verbindung „#{connection.name}“ gelöscht.",
          "Google Play connection “#{connection.name}” deleted."}}
      end
    end
  end

  @doc "Maps an app to a Google Play connection and package name."
  def save_google_app(%Actor{} = actor, params), do: admin_only(actor, fn -> do_save_google_app(actor, params) end)

  defp do_save_google_app(actor, params) do
    tenant_id = actor.tenant_id
    app = Records.get_app(tenant_id, str(params, "appId"))
    connection_id = blank(str(params, "googleConnectionId"))
    package = blank(str(params, "packageName"))
    enabled = yes?(params, "enabled")

    with :ok <- fail_if(is_nil(app), {"Die App wurde nicht gefunden.", "The app was not found."}),
         :ok <-
           fail_if(
             is_nil(app.connection_id) and (is_nil(connection_id) or is_nil(package)),
             {"Android-Apps ohne App Store brauchen eine Google-Play-Verbindung und einen Package-Namen.",
              "Android apps without an App Store listing need a Google Play connection and a package name."},
             {"Zum Pausieren „Google-Play-Reviews abfragen“ deaktivieren.",
              "To pause, turn off “Fetch Google Play reviews”."}
           ),
         :ok <-
           fail_if(
             package != nil and not Regex.match?(MetriOwl.Reviews.StoreLinks.google_package_name_pattern(), package),
             {"Der Package-Name ist ungültig.", "The package name is invalid."},
             {"Format: com.example.app", "Format: com.example.app"}
           ),
         :ok <-
           fail_if(
             enabled and (is_nil(connection_id) or is_nil(package)),
             {"Für aktiviertes Google Play sind Verbindung und Package-Name erforderlich.",
              "Enabling Google Play requires a connection and a package name."}
           ),
         :ok <- assign_google_app(actor, app, connection_id, package, enabled) do
      audit(actor, "app.google_play_updated", "app", app.id, %{
        connectionId: connection_id,
        packageName: package,
        enabled: enabled
      })

      {:ok, {"Google-Play-Zuordnung gespeichert.", "Google Play assignment saved."}}
    end
  end

  # Under the same `android-app:<tenant>` lock as `AndroidApps.create/2` and `AndroidApps.import_discovered/3`, so
  # two admins (or an import running meanwhile) cannot give one package name to two apps. The unique index
  # `apps_google_package_name_unique` is the last line of defence; its violation gets the same message.
  defp assign_google_app(actor, app, connection_id, package, enabled) do
    tenant_id = actor.tenant_id

    result =
      MetriOwl.KeyLock.with_lock("android-app:#{tenant_id}", fn ->
        with :ok <- available(tenant_id, package, app.id),
             :ok <-
               fail_if(
                 connection_id != nil and is_nil(GooglePlay.get_connection(tenant_id, connection_id)),
                 {"Die ausgewählte Google-Play-Verbindung existiert nicht mehr.",
                  "The selected Google Play connection no longer exists."}
               ) do
          app
          |> Ash.Changeset.for_update(
            :update,
            Map.merge(
              %{google_play_connection_id: connection_id, google_package_name: package, google_play_enabled: enabled},
              polling_reset(app, connection_id, package)
            )
          )
          |> Ash.update(Tenancy.opts(actor, return_notifications?: true))
        end
      end)

    case result do
      # Notifications of a write inside the lock transaction are sent once it has committed.
      {:ok, _app, notifications} ->
        Ash.Notifier.notify(notifications)
        :ok

      {:error, {_de, _en}, _detail} = error ->
        error

      {:error, error} ->
        write_error(error, package)
    end
  end

  # Another package name is another Google Play app: its first poll is a baseline again (imported without
  # notifications, like for a new app). A stale fetch error of the previous mapping is dropped when the account or
  # the package name changes; the next poll reports the new state.
  defp polling_reset(app, connection_id, package) do
    package_changed? = normalize_package(app.google_package_name) != normalize_package(package)

    cond do
      package_changed? -> %{google_last_polled_at: nil, google_last_error: nil}
      app.google_play_connection_id != connection_id -> %{google_last_error: nil}
      true -> %{}
    end
  end

  defp normalize_package(nil), do: nil
  defp normalize_package(package), do: package |> String.trim() |> String.downcase() |> blank()

  defp write_error(%{errors: errors}, package) when is_list(errors) do
    if Enum.any?(errors, &match?(%{field: :google_package_name}, &1)),
      do: taken(package),
      else:
        {:error,
         {"Die Google-Play-Zuordnung konnte nicht gespeichert werden.",
          "The Google Play assignment could not be saved."}, nil}
  end

  defp write_error(_error, package), do: write_error(%{errors: []}, package)

  defp taken(package) do
    {:error,
     {"Der Package-Name #{package} ist bereits einer anderen App zugeordnet.",
      "The package name #{package} is already assigned to another app."}, nil}
  end

  defp available(_tenant_id, nil, _app_id), do: :ok

  defp available(tenant_id, package, app_id) do
    case AndroidApps.assert_package_available(tenant_id, package, app_id) do
      :ok -> :ok
      {:error, %UserError{de: de, en: en}} -> {:error, {de, en}, nil}
    end
  end

  def test_google(%Actor{} = actor, params), do: admin_only(actor, fn -> do_test_google(actor, params) end)

  defp do_test_google(actor, params) do
    case GooglePlay.test_connection(actor.tenant_id, str(params, "googleConnectionId"), str(params, "packageName")) do
      {:ok, _} ->
        {:ok, {"Google-Play-Verbindung erfolgreich getestet.", "Google Play connection tested successfully."}}

      {:error, reason} ->
        {message, detail} = FriendlyError.explain(reason, :google_play)
        {:error, message, detail}
    end
  end

  defp audit(actor, event, type, id, detail) do
    MetriOwl.Audit.log(actor.tenant_id, event,
      entity_type: type,
      entity_id: id,
      user_id: actor.user_id,
      actor: Records.actor_label(actor),
      detail: detail
    )
  end
end
