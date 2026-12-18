defmodule MetriOwl.Reviews.StoreAPIOperations do
  @moduledoc """
  API operations of apps and store accounts (REST `/api/v1/apps…` and `/api/v1/stores…`, MCP), see
  `MetriOwl.Public.Operations`.

  Reading apps (`apps:read`) is open to every role and follows the actor's app access: name, store identifiers,
  platforms and sync state. App settings, store accounts (key ids, issuer ids, never keys or service accounts) and
  every change need `apps:manage` and the admin role. The functions call the same domain functions as the pages
  `/apps` and `/stores` (`AppSettings`, `Connections`, `AndroidApps`, `AppMerge`, `Poller`); those check the admin
  role themselves as well.
  """

  alias MetriOwl.Actor
  alias MetriOwl.Public.Operation

  alias MetriOwl.Reviews.{
    AndroidApps,
    App,
    AppMerge,
    AppSettings,
    AppStoreConnection,
    Connections,
    GooglePlayConnection,
    Poller,
    ReleaseNotes,
    Repositories
  }

  alias MetriOwl.UserError

  @read ["apps:read"]
  @manage ["apps:manage"]

  @id %{type: "string", minLength: 1, maxLength: 100}
  @text %{type: "string", maxLength: 20_000}
  @short %{type: "string", maxLength: 300}

  @app_settings %{
    enabled: %{type: "boolean", description: "Fetch and process reviews of this app"},
    telegramTargetId: %{type: "string", maxLength: 100, description: "Telegram target, null for the default"},
    modelOverride: %{type: "string", maxLength: 120, description: "OpenAI model for this app, null for the default"},
    aiPrompt: Map.put(@text, :description, "Additional instructions for AI drafts"),
    supportEmail: %{type: "string", maxLength: 300},
    supportUrl: %{type: "string", maxLength: 2000},
    tone: @short,
    addressing: @short,
    knownIssues: @text,
    allowedClaims: @text,
    forbiddenClaims: @text,
    responseMaxChars: %{type: "integer", minimum: 100, maximum: 4000, description: "null for no additional limit"},
    requiresAdminApproval: %{type: "boolean"},
    autoClassifyReviews: %{type: "boolean"},
    githubRepo: %{
      type: "string",
      maxLength: 200,
      description:
        "owner/repository of the default GitHub repository; another one of the app's repositories becomes the default, a new one is added as the default, empty removes the default"
    },
    githubToken: %{
      type: "string",
      maxLength: 1000,
      writeOnly: true,
      description: "Replaces the stored GitHub token of the default repository"
    },
    clearGithubToken: %{type: "boolean", description: "Removes the stored GitHub token of the default repository"},
    slaEnabled: %{type: "boolean"},
    slaLowHours: %{type: "integer", minimum: 1, maximum: 720},
    slaNormalHours: %{type: "integer", minimum: 1, maximum: 720}
  }

  @repository %{
    repo: %{type: "string", maxLength: 200, description: "owner/repository or a GitHub URL"},
    role: %{type: "string", enum: ~w(app server database website other)},
    label: %{type: "string", maxLength: 60},
    token: %{type: "string", maxLength: 1000, writeOnly: true, description: "Personal Access Token for this repository"},
    isDefault: %{type: "boolean", description: "Makes this the default repository of the app"}
  }

  @service_account %{
    type: ["object", "string"],
    writeOnly: true,
    description: "Google Cloud service account key file (JSON object or its text); never returned"
  }

  def operations do
    app_operations() ++ store_operations()
  end

  defp app_operations do
    [
      Operation.new(
        name: "apps_app_list",
        method: :get,
        path: "/v1/apps",
        permissions: @read,
        summary: "List the apps the caller may see, with store identifiers, platforms and sync state",
        description:
          "Apps the caller may see, with bundle id, package name, platforms and the sync state of App Store and " <>
            "Google Play. With apps:manage (admin) the answer also has the store account ids and the app settings.",
        paginated?: true,
        input: %{
          type: "object",
          properties: %{
            platform: %{type: "string", enum: ["ios", "android"]},
            enabled: %{type: "boolean"}
          },
          additionalProperties: false
        },
        run: &__MODULE__.list_apps/2
      ),
      Operation.new(
        name: "apps_app_get",
        method: :get,
        path: "/v1/apps/:id",
        permissions: @read,
        summary: "Get one app with store identifiers and sync state (settings with apps:manage)",
        input: %{type: "object", properties: %{id: @id}, required: ["id"], additionalProperties: false},
        run: &__MODULE__.get_app/2
      ),
      Operation.new(
        name: "apps_version_list",
        method: :get,
        path: "/v1/apps/:id/versions",
        permissions: @read,
        summary: "List the release notes of an app's versions (latest 30, or one version)",
        paginated?: true,
        input: %{
          type: "object",
          properties: %{id: @id, version: %{type: "string", maxLength: 100}},
          required: ["id"],
          additionalProperties: false
        },
        run: &__MODULE__.list_versions/2
      ),
      Operation.new(
        name: "apps_app_update",
        method: :patch,
        path: "/v1/apps/:id",
        permissions: @manage,
        min_role: "admin",
        read_only?: false,
        idempotent?: true,
        summary: "Change the settings of an app (only the fields sent; null clears a field)",
        input: %{
          type: "object",
          properties: Map.put(@app_settings, :id, @id),
          required: ["id"],
          additionalProperties: false
        },
        run: &__MODULE__.update_app/2
      ),
      Operation.new(
        name: "apps_repository_add",
        method: :post,
        path: "/v1/apps/:id/repositories",
        permissions: @manage,
        min_role: "admin",
        read_only?: false,
        summary: "Add a GitHub repository to an app (the first one becomes the default)",
        input: %{
          type: "object",
          properties: Map.merge(@repository, %{id: @id}),
          required: ["id", "repo"],
          additionalProperties: false
        },
        run: &__MODULE__.add_repository/2
      ),
      Operation.new(
        name: "apps_repository_update",
        method: :patch,
        path: "/v1/apps/:id/repositories/:repository_id",
        permissions: @manage,
        min_role: "admin",
        read_only?: false,
        idempotent?: true,
        summary: "Change a GitHub repository of an app (only the fields sent; isDefault true makes it the default)",
        input: %{
          type: "object",
          properties:
            Map.merge(@repository, %{
              id: @id,
              repository_id: @id,
              clearToken: %{type: "boolean", description: "Removes the stored token"}
            }),
          required: ["id", "repository_id"],
          additionalProperties: false
        },
        run: &__MODULE__.update_repository/2
      ),
      Operation.new(
        name: "apps_repository_remove",
        method: :delete,
        path: "/v1/apps/:id/repositories/:repository_id",
        permissions: @manage,
        min_role: "admin",
        read_only?: false,
        destructive?: true,
        summary: "Remove a GitHub repository from an app (the next one becomes the default)",
        input: %{
          type: "object",
          properties: %{id: @id, repository_id: @id},
          required: ["id", "repository_id"],
          additionalProperties: false
        },
        run: &__MODULE__.remove_repository/2
      ),
      Operation.new(
        name: "apps_google_play_update",
        method: :patch,
        path: "/v1/apps/:id/google-play",
        permissions: @manage,
        min_role: "admin",
        read_only?: false,
        idempotent?: true,
        summary: "Assign an app to a Google Play account and package name, or turn Google Play polling on or off",
        input: %{
          type: "object",
          properties: %{
            id: @id,
            googleConnectionId: %{type: "string", maxLength: 100, description: "null removes the assignment"},
            packageName: %{type: "string", maxLength: 150, description: "e.g. com.example.app"},
            enabled: %{type: "boolean", description: "Fetch Google Play reviews"}
          },
          required: ["id"],
          additionalProperties: false
        },
        run: &__MODULE__.update_google_play/2
      ),
      Operation.new(
        name: "apps_google_play_test",
        method: :post,
        path: "/v1/apps/:id/google-play/test",
        permissions: @manage,
        min_role: "admin",
        read_only?: false,
        idempotent?: true,
        summary: "Test Google Play access for an app (stored or given account and package name)",
        input: %{
          type: "object",
          properties: %{
            id: @id,
            googleConnectionId: %{type: "string", maxLength: 100},
            packageName: %{type: "string", maxLength: 150}
          },
          required: ["id"],
          additionalProperties: false
        },
        run: &__MODULE__.test_google_play/2
      ),
      Operation.new(
        name: "apps_app_merge",
        method: :post,
        path: "/v1/apps/:id/merge",
        permissions: @manage,
        min_role: "admin",
        read_only?: false,
        destructive?: true,
        summary: "Merge an Android-only app into another app (the Android-only app is removed)",
        description:
          "Merges the Android-only app `id` into `targetId` (typically the iOS app of the same product): reviews " <>
            "and data of every area move to the target, which takes over the Google Play mapping. The source app is " <>
            "deleted.",
        input: %{
          type: "object",
          properties: %{id: @id, targetId: @id},
          required: ["id", "targetId"],
          additionalProperties: false
        },
        run: &__MODULE__.merge_app/2
      ),
      Operation.new(
        name: "apps_android_create",
        method: :post,
        path: "/v1/apps/android",
        permissions: @manage,
        min_role: "admin",
        read_only?: false,
        summary: "Add an Android-only app (Google Play account and package name)",
        input: %{
          type: "object",
          properties: %{
            name: %{type: "string", minLength: 1, maxLength: 100},
            packageName: %{type: "string", minLength: 1, maxLength: 150},
            googleConnectionId: @id
          },
          required: ["name", "packageName", "googleConnectionId"],
          additionalProperties: false
        },
        run: &__MODULE__.create_android/2
      )
    ]
  end

  defp store_operations do
    [
      Operation.new(
        name: "stores_account_list",
        method: :get,
        path: "/v1/stores/accounts",
        permissions: @manage,
        min_role: "admin",
        summary: "List the App Store Connect and Google Play accounts (without keys)",
        paginated?: true,
        input: %{
          type: "object",
          properties: %{store: %{type: "string", enum: ["apple", "google"]}},
          additionalProperties: false
        },
        run: &__MODULE__.list_accounts/2
      ),
      Operation.new(
        name: "stores_apple_connection_get",
        method: :get,
        path: "/v1/stores/apple/:id",
        permissions: @manage,
        min_role: "admin",
        summary: "Get an App Store Connect account (key id and issuer id, never the key)",
        input: %{type: "object", properties: %{id: @id}, required: ["id"], additionalProperties: false},
        run: &__MODULE__.get_apple/2
      ),
      Operation.new(
        name: "stores_apple_connection_create",
        method: :post,
        path: "/v1/stores/apple",
        permissions: @manage,
        min_role: "admin",
        read_only?: false,
        summary: "Connect an App Store Connect account (.p8 key), test it and fetch its apps",
        description:
          "Stores an App Store Connect API key encrypted and tests it. A key Apple refuses is not stored (422). " <>
            "When Apple cannot be reached the account is kept with `test.ok: false`. With `syncApps` (default " <>
            "true) the apps of the account are fetched right away, like in the web interface.",
        input: %{
          type: "object",
          properties: %{
            name: %{type: "string", minLength: 1, maxLength: 100},
            keyType: %{type: "string", enum: ["team", "individual"], description: "default team"},
            issuerId: %{type: "string", maxLength: 200, description: "required for team keys"},
            keyId: %{type: "string", minLength: 1, maxLength: 200},
            privateKey: %{
              type: "string",
              maxLength: 64 * 1024,
              writeOnly: true,
              description: "Contents of the .p8 file (PEM); never returned"
            },
            syncApps: %{type: "boolean", description: "Fetch the apps after a successful test (default true)"}
          },
          required: ["name", "keyId", "privateKey"],
          additionalProperties: false
        },
        run: &__MODULE__.create_apple/2
      ),
      Operation.new(
        name: "stores_apple_connection_update",
        method: :patch,
        path: "/v1/stores/apple/:id",
        permissions: @manage,
        min_role: "admin",
        read_only?: false,
        idempotent?: true,
        summary: "Change an App Store Connect account (name, key, enabled); changed credentials are tested",
        input: %{
          type: "object",
          properties: %{
            id: @id,
            name: %{type: "string", minLength: 1, maxLength: 100},
            keyType: %{type: "string", enum: ["team", "individual"]},
            issuerId: %{type: "string", maxLength: 200},
            keyId: %{type: "string", minLength: 1, maxLength: 200},
            privateKey: %{type: "string", maxLength: 64 * 1024, writeOnly: true, description: "Replaces the key"},
            enabled: %{type: "boolean", description: "false pauses polling of its apps"}
          },
          required: ["id"],
          additionalProperties: false
        },
        run: &__MODULE__.update_apple/2
      ),
      Operation.new(
        name: "stores_apple_connection_test",
        method: :post,
        path: "/v1/stores/apple/:id/test",
        permissions: @manage,
        min_role: "admin",
        read_only?: false,
        idempotent?: true,
        summary: "Test an App Store Connect account again",
        input: %{type: "object", properties: %{id: @id}, required: ["id"], additionalProperties: false},
        run: &__MODULE__.test_apple/2
      ),
      Operation.new(
        name: "stores_apple_connection_sync",
        method: :post,
        path: "/v1/stores/apple/:id/sync",
        permissions: @manage,
        min_role: "admin",
        read_only?: false,
        idempotent?: true,
        summary: "Fetch the apps of an App Store Connect account",
        input: %{type: "object", properties: %{id: @id}, required: ["id"], additionalProperties: false},
        run: &__MODULE__.sync_apple/2
      ),
      Operation.new(
        name: "stores_apple_connection_delete",
        method: :delete,
        path: "/v1/stores/apple/:id",
        permissions: @manage,
        min_role: "admin",
        read_only?: false,
        destructive?: true,
        summary: "Delete an App Store Connect account that no app uses any more",
        input: %{type: "object", properties: %{id: @id}, required: ["id"], additionalProperties: false},
        run: &__MODULE__.delete_apple/2
      ),
      Operation.new(
        name: "stores_google_connection_get",
        method: :get,
        path: "/v1/stores/google/:id",
        permissions: @manage,
        min_role: "admin",
        summary: "Get a Google Play account (never the service account key)",
        input: %{type: "object", properties: %{id: @id}, required: ["id"], additionalProperties: false},
        run: &__MODULE__.get_google/2
      ),
      Operation.new(
        name: "stores_google_connection_create",
        method: :post,
        path: "/v1/stores/google",
        permissions: @manage,
        min_role: "admin",
        read_only?: false,
        summary: "Connect a Google Play account with a service account key file",
        input: %{
          type: "object",
          properties: %{
            name: %{type: "string", minLength: 1, maxLength: 100},
            serviceAccountJson: @service_account,
            enabled: %{type: "boolean", description: "default true"}
          },
          required: ["name", "serviceAccountJson"],
          additionalProperties: false
        },
        run: &__MODULE__.create_google/2
      ),
      Operation.new(
        name: "stores_google_connection_update",
        method: :patch,
        path: "/v1/stores/google/:id",
        permissions: @manage,
        min_role: "admin",
        read_only?: false,
        idempotent?: true,
        summary: "Change a Google Play account (name, enabled, replace the service account key)",
        input: %{
          type: "object",
          properties: %{
            id: @id,
            name: %{type: "string", minLength: 1, maxLength: 100},
            serviceAccountJson: Map.put(@service_account, :description, "Replaces the stored key; never returned"),
            enabled: %{type: "boolean"}
          },
          required: ["id"],
          additionalProperties: false
        },
        run: &__MODULE__.update_google/2
      ),
      Operation.new(
        name: "stores_google_connection_delete",
        method: :delete,
        path: "/v1/stores/google/:id",
        permissions: @manage,
        min_role: "admin",
        read_only?: false,
        destructive?: true,
        summary: "Delete a Google Play account that no app uses any more",
        input: %{type: "object", properties: %{id: @id}, required: ["id"], additionalProperties: false},
        run: &__MODULE__.delete_google/2
      ),
      Operation.new(
        name: "stores_google_app_list",
        method: :get,
        path: "/v1/stores/google/:id/apps",
        permissions: @manage,
        min_role: "admin",
        summary: "List the apps a Google Play account can access and what importing each would do",
        description:
          "Asks Google Play (Play Developer Reporting API) for the apps of the service account. `status` is " <>
            "`new` (an Android-only app would be added), `map` (an existing app with this bundle id gets the " <>
            "package name) or `taken` (another app already uses it).",
        paginated?: true,
        input: %{type: "object", properties: %{id: @id}, required: ["id"], additionalProperties: false},
        run: &__MODULE__.discover_google_apps/2
      ),
      Operation.new(
        name: "stores_google_app_import",
        method: :post,
        path: "/v1/stores/google/:id/apps/import",
        permissions: @manage,
        min_role: "admin",
        read_only?: false,
        summary: "Add or map selected apps of a Google Play account",
        input: %{
          type: "object",
          properties: %{
            id: @id,
            packageNames: %{type: "array", items: %{type: "string", maxLength: 150}, maxItems: 5000}
          },
          required: ["id", "packageNames"],
          additionalProperties: false
        },
        run: &__MODULE__.import_google_apps/2
      ),
      Operation.new(
        name: "stores_duplicate_app_list",
        method: :get,
        path: "/v1/stores/duplicate-apps",
        permissions: @manage,
        min_role: "admin",
        summary: "List App Store apps imported more than once (same Apple id under several keys)",
        run: &__MODULE__.list_duplicates/2
      ),
      Operation.new(
        name: "stores_duplicate_app_merge",
        method: :post,
        path: "/v1/stores/duplicate-apps/merge",
        permissions: @manage,
        min_role: "admin",
        read_only?: false,
        destructive?: true,
        summary: "Merge every group of duplicate App Store apps into one app each",
        run: &__MODULE__.merge_duplicates/2
      ),
      Operation.new(
        name: "stores_poll_start",
        method: :post,
        path: "/v1/stores/poll",
        permissions: @manage,
        min_role: "admin",
        read_only?: false,
        summary: "Start fetching reviews from all stores now (runs in the background)",
        run: &__MODULE__.start_poll/2
      )
    ]
  end

  # ------------------------------------------------------------------------------------------------- apps

  @doc false
  def list_apps(%Actor{} = actor, input) do
    manage? = manage?(actor)

    apps =
      actor
      |> AppSettings.apps()
      |> Enum.filter(fn app ->
        (is_nil(input["platform"]) or input["platform"] in platforms(app)) and
          (is_nil(input["enabled"]) or app.enabled == input["enabled"])
      end)
      |> with_repositories(actor)

    {:ok, Enum.map(apps, &app_view(&1, manage?))}
  end

  @doc false
  def get_app(%Actor{} = actor, %{"id" => id}) do
    with {:ok, app} <- fetch_app(actor, id) do
      if manage?(actor) do
        apps = AppSettings.apps(actor)

        {:ok,
         app
         |> app_view(true)
         |> Map.put(:merge, %{
           candidates: Enum.map(AppMerge.candidates(apps, app), &app_ref/1),
           suggested_target_id: with(%App{id: id} <- AppMerge.suggested_target(apps, app), do: id)
         })}
      else
        {:ok, app_view(app, false)}
      end
    end
  end

  @doc false
  def list_versions(%Actor{} = actor, %{"id" => id} = input) do
    with {:ok, app} <- fetch_app(actor, id) do
      {:ok,
       actor.tenant_id
       |> ReleaseNotes.for_app(app.id, input["version"])
       |> Enum.map(fn note ->
         %{
           version: note.version,
           version_code: note.version_code,
           platform: note.platform,
           source: note.source,
           locale: note.locale,
           notes: note.notes,
           released_at: note.released_at
         }
       end)}
    end
  end

  @github_keys ["githubRepo", "githubToken", "clearGithubToken"]
  @setting_keys (@app_settings |> Map.keys() |> Enum.map(&Atom.to_string/1)) -- @github_keys

  @doc false
  def update_app(%Actor{} = actor, %{"id" => id} = input) do
    with {:ok, app} <- fetch_app(actor, id),
         :ok <- admin_only(actor),
         :ok <- update_github(actor, app, input) do
      params =
        app
        |> current_settings()
        |> Map.merge(Map.take(input, @setting_keys))
        |> form_params()
        |> Map.put("appId", app.id)

      with {:ok, _text} <- domain(AppSettings.update_app(actor, params)),
           {:ok, app} <- fetch_app(actor, app.id),
           do: {:ok, app_view(app, true)}
    end
  end

  defp admin_only(actor) do
    if Actor.admin?(actor),
      do: :ok,
      else: {:error, UserError.new("Nur Admins dürfen Apps verwalten.", "Only admins may manage apps.")}
  end

  # `githubRepo`, `githubToken`, `clearGithubToken` of the settings act on the default repository.
  defp update_github(actor, app, input) do
    token = to_string(input["githubToken"] || "")

    cond do
      Map.has_key?(input, "githubRepo") ->
        actor
        |> Repositories.set_default_repo(app.id, input["githubRepo"], token)
        |> then(&clear_token(actor, app, input, &1))

      token != "" or input["clearGithubToken"] == true ->
        case Repositories.default(actor, app.id) do
          nil ->
            {:error, Repositories.no_repository()}

          entry ->
            repo_result(
              Repositories.update(actor, entry.id, %{"token" => token, "clearToken" => input["clearGithubToken"]})
            )
        end

      true ->
        :ok
    end
  end

  defp clear_token(actor, app, %{"clearGithubToken" => true}, {:ok, _}) do
    case Repositories.default(actor, app.id) do
      nil -> :ok
      entry -> repo_result(Repositories.update(actor, entry.id, %{"clearToken" => true}))
    end
  end

  defp clear_token(_actor, _app, _input, result), do: repo_result(result)

  defp repo_result({:ok, _}), do: :ok
  defp repo_result({:error, %UserError{}} = error), do: error

  @doc false
  def add_repository(%Actor{} = actor, %{"id" => id} = input) do
    with {:ok, app} <- fetch_app(actor, id),
         {:ok, _entry} <- Repositories.add(actor, app.id, input),
         {:ok, app} <- fetch_app(actor, app.id),
         do: {:created, app_view(app, true)}
  end

  @doc false
  def update_repository(%Actor{} = actor, %{"id" => id, "repository_id" => repository_id} = input) do
    with {:ok, app} <- fetch_app(actor, id),
         {:ok, entry} <- repository_of(app, repository_id),
         {:ok, _entry} <- Repositories.update(actor, entry.id, Map.drop(input, ["id", "repository_id"])),
         {:ok, app} <- fetch_app(actor, app.id),
         do: {:ok, app_view(app, true)}
  end

  @doc false
  def remove_repository(%Actor{} = actor, %{"id" => id, "repository_id" => repository_id}) do
    with {:ok, app} <- fetch_app(actor, id),
         {:ok, entry} <- repository_of(app, repository_id),
         {:ok, _entry} <- Repositories.remove(actor, entry.id),
         {:ok, app} <- fetch_app(actor, app.id),
         do: {:ok, app_view(app, true)}
  end

  defp repository_of(app, repository_id) do
    case Enum.find(repositories(app), &(&1.id == repository_id)) do
      nil -> {:error, :not_found}
      entry -> {:ok, entry}
    end
  end

  defp repositories(%App{repositories: repositories}) when is_list(repositories),
    do: Enum.sort_by(repositories, &{not &1.is_default, &1.position, &1.created_at})

  defp repositories(_app), do: []

  defp current_settings(app) do
    %{
      "enabled" => app.enabled,
      "telegramTargetId" => app.telegram_target_id,
      "modelOverride" => app.model_override,
      "aiPrompt" => app.ai_prompt,
      "supportEmail" => app.support_email,
      "supportUrl" => app.support_url,
      "tone" => app.tone,
      "addressing" => app.addressing,
      "knownIssues" => app.known_issues,
      "allowedClaims" => app.allowed_claims,
      "forbiddenClaims" => app.forbidden_claims,
      "responseMaxChars" => app.response_max_chars,
      "requiresAdminApproval" => app.requires_admin_approval,
      "autoClassifyReviews" => app.auto_classify_reviews,
      "slaEnabled" => app.sla_enabled,
      "slaLowHours" => app.sla_low_hours,
      "slaNormalHours" => app.sla_normal_hours
    }
  end

  @doc false
  def update_google_play(%Actor{} = actor, %{"id" => id} = input) do
    with {:ok, app} <- fetch_app(actor, id) do
      params =
        %{
          "googleConnectionId" => app.google_play_connection_id,
          "packageName" => app.google_package_name,
          "enabled" => app.google_play_enabled
        }
        |> Map.merge(Map.take(input, ["googleConnectionId", "packageName", "enabled"]))
        |> form_params()
        |> Map.put("appId", app.id)

      with {:ok, _text} <- domain(AppSettings.save_google_app(actor, params)),
           {:ok, app} <- fetch_app(actor, app.id),
           do: {:ok, app_view(app, true)}
    end
  end

  @doc false
  def test_google_play(%Actor{} = actor, %{"id" => id} = input) do
    with {:ok, app} <- fetch_app(actor, id) do
      params = %{
        "appId" => app.id,
        "googleConnectionId" => input["googleConnectionId"] || app.google_play_connection_id || "",
        "packageName" => input["packageName"] || app.google_package_name || ""
      }

      with {:ok, text} <- domain(AppSettings.test_google(actor, params)), do: {:ok, %{ok: true, message: text}}
    end
  end

  @doc false
  def merge_app(%Actor{} = actor, %{"id" => id, "targetId" => target_id}) do
    with {:ok, source} <- fetch_app(actor, id),
         {:ok, target} <- fetch_app(actor, target_id),
         {:ok, text} <- domain(AppMerge.merge(actor, source.id, target.id)),
         {:ok, merged} <- fetch_app(actor, target.id) do
      {:ok, %{message: text, app: app_view(merged, true)}}
    end
  end

  @doc false
  def create_android(%Actor{} = actor, input) do
    case AndroidApps.create(actor, input) do
      {:ok, app} -> {:created, app |> with_repositories(actor) |> app_view(true)}
      {:error, %UserError{} = error} -> {:error, error}
    end
  end

  # ------------------------------------------------------------------------------------------------- stores

  @doc false
  def list_accounts(%Actor{} = actor, input) do
    apps = AppSettings.apps(actor)

    apple =
      if input["store"] in [nil, "apple"],
        do: Enum.map(Connections.list(actor), &apple_view(&1, apps)),
        else: []

    google =
      if input["store"] in [nil, "google"],
        do: Enum.map(AppSettings.google_connections(actor), &google_view(&1, apps)),
        else: []

    {:ok, apple ++ google}
  end

  @doc false
  def get_apple(%Actor{} = actor, %{"id" => id}) do
    with {:ok, connection} <- fetch_apple(actor, id), do: {:ok, apple_view(connection, AppSettings.apps(actor))}
  end

  @doc false
  def create_apple(%Actor{} = actor, input) do
    params = form_params(Map.take(input, ["name", "keyType", "issuerId", "keyId", "privateKey"]))

    case Connections.create_connection(actor, params) do
      {:ok, text, id} ->
        sync =
          if input["syncApps"] == false,
            do: nil,
            else: actor |> Connections.sync(id) |> outcome()

        {:created, %{connection: apple_view_by_id(actor, id), test: %{ok: true, message: tr(text)}, sync: sync}}

      {:error, text, detail, id} ->
        {:created, %{connection: apple_view_by_id(actor, id), test: %{ok: false, message: tr(text, detail)}, sync: nil}}

      other ->
        domain(other)
    end
  end

  @doc false
  def update_apple(%Actor{} = actor, %{"id" => id} = input) do
    with {:ok, connection} <- fetch_apple(actor, id) do
      params =
        %{
          "name" => connection.name,
          "keyType" => connection.key_type,
          "issuerId" => connection.issuer_id,
          "keyId" => connection.key_id,
          "enabled" => connection.enabled
        }
        |> Map.merge(Map.take(input, ["name", "keyType", "issuerId", "keyId", "privateKey", "enabled"]))
        |> form_params()
        |> Map.put("connectionId", connection.id)

      with {:ok, text} <- domain(Connections.update(actor, params)),
           do: {:ok, %{message: text, connection: apple_view_by_id(actor, connection.id)}}
    end
  end

  @doc false
  def test_apple(%Actor{} = actor, %{"id" => id}) do
    with {:ok, connection} <- fetch_apple(actor, id),
         {:ok, text} <- domain(Connections.test(actor, connection.id)),
         do: {:ok, %{ok: true, message: text}}
  end

  @doc false
  def sync_apple(%Actor{} = actor, %{"id" => id}) do
    with {:ok, connection} <- fetch_apple(actor, id),
         {:ok, text} <- domain(Connections.sync(actor, connection.id)) do
      apps = actor |> AppSettings.apps() |> Enum.filter(&(&1.connection_id == connection.id))
      {:ok, %{message: text, apps: Enum.map(apps, &app_ref/1)}}
    end
  end

  @doc false
  def delete_apple(%Actor{} = actor, %{"id" => id}) do
    with {:ok, connection} <- fetch_apple(actor, id),
         {:ok, text} <- domain(Connections.delete(actor, connection.id)),
         do: {:ok, %{deleted: true, id: connection.id, message: text}}
  end

  @doc false
  def get_google(%Actor{} = actor, %{"id" => id}) do
    with {:ok, connection} <- fetch_google(actor, id), do: {:ok, google_view(connection, AppSettings.apps(actor))}
  end

  @doc false
  def create_google(%Actor{} = actor, input) do
    params = %{
      "name" => input["name"],
      "serviceAccountJson" => service_account(input["serviceAccountJson"]),
      "enabled" => if(input["enabled"] == false, do: "0", else: "1")
    }

    case AppSettings.create_google_connection(actor, params) do
      {:ok, _text, id} -> {:created, google_view_by_id(actor, id)}
      other -> domain(other)
    end
  end

  @doc false
  def update_google(%Actor{} = actor, %{"id" => id} = input) do
    with {:ok, connection} <- fetch_google(actor, id) do
      params = %{
        "connectionId" => connection.id,
        "name" => Map.get(input, "name") || connection.name,
        "serviceAccountJson" => service_account(input["serviceAccountJson"]),
        "enabled" => if(Map.get(input, "enabled", connection.enabled), do: "1", else: "0")
      }

      with {:ok, text} <- domain(AppSettings.save_google_connection(actor, params)),
           do: {:ok, %{message: text, connection: google_view_by_id(actor, connection.id)}}
    end
  end

  @doc false
  def delete_google(%Actor{} = actor, %{"id" => id}) do
    with {:ok, connection} <- fetch_google(actor, id),
         {:ok, text} <- domain(AppSettings.delete_google_connection(actor, connection.id)),
         do: {:ok, %{deleted: true, id: connection.id, message: text}}
  end

  @doc false
  def discover_google_apps(%Actor{} = actor, %{"id" => id}) do
    with {:ok, connection} <- fetch_google(actor, id),
         {:ok, planned} <- AndroidApps.discover(actor, connection.id) do
      {:ok, Enum.map(planned, &discovered_view/1)}
    end
  end

  defp discovered_view(%{package_name: package, display_name: name, status: status}) do
    {state, app} =
      case status do
        :new -> {"new", nil}
        {:map, app} -> {"map", app}
        {:taken, app} -> {"taken", app}
      end

    %{package_name: package, display_name: name, status: state, app: app && app_ref(app)}
  end

  @doc false
  def import_google_apps(%Actor{} = actor, %{"id" => id} = input) do
    with {:ok, connection} <- fetch_google(actor, id),
         do: AndroidApps.import_discovered(actor, connection.id, input["packageNames"] || [])
  end

  @doc false
  def list_duplicates(%Actor{} = actor, _input) do
    groups =
      actor
      |> AppSettings.apps()
      |> AppMerge.duplicate_groups()
      |> Enum.map(fn [first | _] = group -> %{apple_id: first.apple_id, apps: Enum.map(group, &app_ref/1)} end)

    {:ok, groups}
  end

  @doc false
  def merge_duplicates(%Actor{} = actor, _input) do
    with {:ok, text} <- domain(AppMerge.merge_duplicates(actor, sales_connection_ids(actor))),
         do: {:ok, %{message: text}}
  end

  # The copy under an account with sales data stays (like `/stores`), so sales and statistics keep working.
  defp sales_connection_ids(actor) do
    for %{store: store, connection_id: id} <- MetriOwl.Sales.Sources.list(actor),
        store != "google_play",
        is_binary(id),
        uniq: true,
        do: id
  end

  @doc false
  def start_poll(%Actor{} = actor, _input) do
    case Poller.request_poll(actor) do
      {:ok, result} -> {:accepted, result}
      {:error, %UserError{} = error} -> {:error, error}
    end
  end

  # ------------------------------------------------------------------------------------------------- helpers

  # App settings and account details only for admins with an effective `apps:manage`.
  defp manage?(actor), do: Actor.admin?(actor) and Actor.permitted?(actor, "apps:manage")

  defp fetch_app(actor, id) do
    case AppSettings.app(actor, id) do
      %App{} = app -> {:ok, with_repositories(app, actor)}
      nil -> {:error, :not_found}
    end
  end

  # The repositories come with a system read: the view shows only whether a token is stored, never the token.
  defp with_repositories(app_or_apps, actor),
    do: Ash.load!(app_or_apps, :repositories, MetriOwl.Tenancy.system_opts(actor.tenant_id))

  defp fetch_apple(actor, id) do
    case Connections.fetch(actor, id) do
      %AppStoreConnection{} = connection -> {:ok, connection}
      _ -> {:error, :not_found}
    end
  end

  defp fetch_google(actor, id) do
    case AppSettings.google_connection(actor, id) do
      %GooglePlayConnection{} = connection -> {:ok, connection}
      nil -> {:error, :not_found}
    end
  end

  defp platforms(app) do
    ios? = present?(app.apple_id) or present?(app.connection_id)
    android? = present?(app.google_package_name)
    for {platform, true} <- [{"ios", ios?}, {"android", android?}], do: platform
  end

  defp app_ref(app), do: %{id: app.id, name: app.name, bundle_id: app.bundle_id, package_name: app.google_package_name}

  defp app_view(app, manage?) do
    view = %{
      id: app.id,
      name: app.name,
      bundle_id: app.bundle_id,
      apple_id: app.apple_id,
      package_name: app.google_package_name,
      primary_locale: app.primary_locale,
      enabled: app.enabled,
      platforms: platforms(app),
      android_only: AppMerge.android_only?(app),
      github_repo: default_repo(app),
      github_repositories: Enum.map(repositories(app), &Repositories.json/1),
      sync: %{
        app_store: %{
          linked: present?(app.connection_id),
          last_polled_at: app.last_polled_at,
          last_error: app.last_error
        },
        google_play: %{
          linked: present?(app.google_play_connection_id),
          enabled: app.google_play_enabled,
          last_polled_at: app.google_last_polled_at,
          last_error: app.google_last_error
        }
      }
    }

    if manage?,
      do:
        Map.merge(view, %{
          connection_id: app.connection_id,
          google_play_connection_id: app.google_play_connection_id,
          settings: settings_view(app)
        }),
      else: view
  end

  defp default_repo(app), do: Enum.find_value(repositories(app), &(&1.is_default && &1.repo))

  defp settings_view(app) do
    %{
      telegram_target_id: app.telegram_target_id,
      model_override: app.model_override,
      ai_prompt: app.ai_prompt,
      support_email: app.support_email,
      support_url: app.support_url,
      tone: app.tone,
      addressing: app.addressing,
      known_issues: app.known_issues,
      allowed_claims: app.allowed_claims,
      forbidden_claims: app.forbidden_claims,
      response_max_chars: app.response_max_chars,
      requires_admin_approval: app.requires_admin_approval,
      auto_classify_reviews: app.auto_classify_reviews,
      github_repo: default_repo(app),
      github_token_configured: Enum.any?(repositories(app), &(&1.is_default and &1.token_encrypted not in [nil, ""])),
      sla_enabled: app.sla_enabled,
      sla_low_hours: app.sla_low_hours,
      sla_normal_hours: app.sla_normal_hours
    }
  end

  defp apple_view(connection, apps) do
    own = Enum.filter(apps, &(&1.connection_id == connection.id))

    %{
      id: connection.id,
      store: "apple",
      name: connection.name,
      key_type: connection.key_type,
      issuer_id: connection.issuer_id,
      key_id: connection.key_id,
      private_key_configured: true,
      enabled: connection.enabled,
      last_error: connection.last_error,
      apps: Enum.map(own, &app_ref/1)
    }
  end

  defp apple_view_by_id(actor, id) do
    case Connections.fetch(actor, id) do
      %AppStoreConnection{} = connection -> apple_view(connection, AppSettings.apps(actor))
      _ -> %{id: id}
    end
  end

  defp google_view(connection, apps) do
    own = Enum.filter(apps, &(&1.google_play_connection_id == connection.id))

    %{
      id: connection.id,
      store: "google",
      name: connection.name,
      service_account_configured: true,
      enabled: connection.enabled,
      last_error: connection.last_error,
      apps: Enum.map(own, &app_ref/1)
    }
  end

  defp google_view_by_id(actor, id) do
    case AppSettings.google_connection(actor, id) do
      %GooglePlayConnection{} = connection -> google_view(connection, AppSettings.apps(actor))
      nil -> %{id: id}
    end
  end

  defp service_account(nil), do: ""
  defp service_account(json) when is_map(json), do: Jason.encode!(json)
  defp service_account(text) when is_binary(text), do: text

  # The domain functions take the web form's parameters: text, "1" for a checked box.
  defp form_params(map) do
    Map.new(map, fn
      {key, true} -> {key, "1"}
      {key, false} -> {key, "0"}
      {key, nil} -> {key, ""}
      {key, value} when is_integer(value) -> {key, Integer.to_string(value)}
      {key, value} -> {key, value}
    end)
  end

  # Domain results `{:ok, {de, en}}` / `{:error, {de, en}, detail}` → operation results; the message and its detail
  # line together are the error text.
  defp domain({:ok, {_de, _en} = text}), do: {:ok, tr(text)}
  defp domain({:ok, text, _id}), do: {:ok, tr(text)}
  defp domain({:error, {de, en}, nil}), do: {:error, UserError.new(de, en)}
  defp domain({:error, {de, en}, {dde, den}}), do: {:error, UserError.new("#{de} #{dde}", "#{en} #{den}")}
  defp domain({:error, text, detail, _id}), do: domain({:error, text, detail})
  defp domain({:error, %UserError{}} = error), do: error

  defp outcome(result) do
    case domain(result) do
      {:ok, message} -> %{ok: true, message: message}
      {:error, %UserError{} = error} -> %{ok: false, message: %{de: error.de, en: error.en}}
    end
  end

  defp tr({de, en}), do: %{de: de, en: en}
  defp tr({de, en}, nil), do: %{de: de, en: en}
  defp tr({de, en}, {dde, den}), do: %{de: "#{de} #{dde}", en: "#{en} #{den}"}

  defp present?(value), do: is_binary(value) and value != ""
end
