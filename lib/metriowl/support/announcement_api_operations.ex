defmodule MetriOwl.Support.AnnouncementAPIOperations do
  @moduledoc """
  API operations of the support area for announcements, support settings and push credentials (REST
  `/api/v1/support/…` and MCP, see `MetriOwl.Public.Operations`; the conversations are in
  `MetriOwl.Support.APIOperations`).

  | Permission | Operations |
  |---|---|
  | `support:read` | list and read announcements with their counts, read the support settings of an app |
  | `support:manage` (admin) | create, change, publish, pause, finish, delete announcements; change the settings; read, save, remove and test the push credentials |

  * Announcement images are uploads of the web form; the API creates announcements without an image (an existing image
    stays when one is changed).
  * Push credentials: the secret parts (`private_key` of APNs, `service_account` of FCM) are write-only. No answer
    carries them, the audit log neither; saving without a secret keeps the stored one.
  """

  alias MetriOwl.{Actor, UserError}
  alias MetriOwl.Public.Operation
  alias MetriOwl.Support.{Announcements, APIShapes, Inbox, PushCredentials, Settings}

  @read ["support:read"]
  @manage ["support:manage"]
  @providers ["apns", "fcm"]

  defp id, do: %{type: "string", description: "Announcement id"}
  defp app_id, do: %{type: "string", description: "App id"}

  defp read(opts), do: Operation.new(Keyword.merge([permissions: @read], opts))

  defp manage(opts) do
    Operation.new(Keyword.merge([permissions: @manage, min_role: "admin", read_only?: false], opts))
  end

  def operations, do: announcements() ++ settings() ++ push()

  # ------------------------------------------------------------------------------------------------ announcements

  defp announcement_properties do
    %{
      translations: %{
        type: "object",
        description:
          ~s|Texts by language code (`en` is required): `{"en": {"title", "body", "cta_label"}, "de": {...}}`. | <>
            "Title up to 120, text up to 2000 characters; `cta_label` (up to 40) is optional per language."
      },
      cta_label: %{type: ["string", "null"], maxLength: 40, description: "Button label (fallback of every language)"},
      cta_url: %{
        type: ["string", "null"],
        maxLength: 2000,
        description: "Button target: an https:// address or a deep link of the app (scheme://…)"
      },
      starts_at: %{type: ["string", "null"], description: "UTC, ISO 8601"},
      ends_at: %{type: ["string", "null"], description: "UTC, ISO 8601, after starts_at"},
      push: %{type: "boolean", description: "Also send a push to installations that opted in"},
      targeting: %{
        type: "object",
        description:
          "Audience: `platforms`, `min_version`, `max_version`, `languages`, `countries` and `flag`; empty means " <>
            "every installation of the app. Apps without an installation id never get an announcement restricted " <>
            "by `countries` or `flag`",
        properties: %{
          platforms: %{type: "array", items: %{type: "string"}, maxItems: 50},
          min_version: %{type: ["string", "null"]},
          max_version: %{type: ["string", "null"]},
          languages: %{type: "array", items: %{type: "string"}, maxItems: 50},
          countries: %{type: "array", items: %{type: "string"}, maxItems: 50},
          flag: %{type: ["string", "null"]}
        }
      }
    }
  end

  defp announcements do
    [
      read(
        name: "support_announcements_list",
        method: :get,
        path: "/v1/support/announcements",
        summary: "List the announcements of an app with how many installations saw, dismissed and clicked them",
        description:
          "Newest first. The counts are installations (each installation counts once per kind), also of blocked " <>
            "installations. Apps without an installation id add their reports as plain sums.",
        paginated?: true,
        input: %{type: "object", properties: %{app_id: app_id()}, required: ["app_id"]},
        run: &__MODULE__.announcements_list/2
      ),
      read(
        name: "support_announcement_get",
        method: :get,
        path: "/v1/support/announcements/:id",
        summary: "One announcement with its counts",
        input: %{type: "object", properties: %{id: id()}, required: ["id"]},
        run: &__MODULE__.announcement_get/2
      ),
      manage(
        name: "support_announcement_create",
        method: :post,
        path: "/v1/support/announcements",
        summary: "Create an announcement as a draft (delivered to nobody until published)",
        input: %{
          type: "object",
          properties: Map.put(announcement_properties(), :app_id, app_id()),
          required: ["app_id", "translations"]
        },
        run: &__MODULE__.announcement_create/2
      ),
      manage(
        name: "support_announcement_update",
        method: :patch,
        path: "/v1/support/announcements/:id",
        idempotent?: true,
        summary: "Change an announcement that is not ended (fields left out keep their value)",
        description:
          "`translations` and `targeting` replace the stored value as a whole when sent. An ended announcement " <>
            "cannot be changed.",
        input: %{type: "object", properties: Map.put(announcement_properties(), :id, id()), required: ["id"]},
        run: &__MODULE__.announcement_update/2
      ),
      manage(
        name: "support_announcement_publish",
        method: :post,
        path: "/v1/support/announcements/:id/publish",
        summary: "Publish a draft or paused announcement: matching installations see it at the next app start",
        description: "With `push` set, installations that opted in also get a push. Only for drafts and paused ones.",
        input: %{type: "object", properties: %{id: id()}, required: ["id"]},
        run: &__MODULE__.announcement_publish/2
      ),
      manage(
        name: "support_announcement_pause",
        method: :post,
        path: "/v1/support/announcements/:id/pause",
        idempotent?: true,
        summary: "Pause a published announcement: it is not delivered from the next request on",
        input: %{type: "object", properties: %{id: id()}, required: ["id"]},
        run: &__MODULE__.announcement_pause/2
      ),
      manage(
        name: "support_announcement_finish",
        method: :post,
        path: "/v1/support/announcements/:id/finish",
        idempotent?: true,
        summary: "End a published or paused announcement for good",
        input: %{type: "object", properties: %{id: id()}, required: ["id"]},
        run: &__MODULE__.announcement_finish/2
      ),
      manage(
        name: "support_announcement_delete",
        method: :delete,
        path: "/v1/support/announcements/:id",
        destructive?: true,
        summary: "Delete an announcement with its receipts and image for good",
        input: %{type: "object", properties: %{id: id()}, required: ["id"]},
        run: &__MODULE__.announcement_delete/2
      )
    ]
  end

  # ------------------------------------------------------------------------------------------------ settings

  defp settings do
    [
      read(
        name: "support_settings_get",
        method: :get,
        path: "/v1/support/settings",
        summary: "Support settings of an app: response time, away text, SDK switches, retention and used storage",
        input: %{type: "object", properties: %{app_id: app_id()}, required: ["app_id"]},
        run: &__MODULE__.settings_get/2
      ),
      manage(
        name: "support_settings_update",
        method: :patch,
        path: "/v1/support/settings",
        idempotent?: true,
        summary: "Change the support settings of an app (fields left out keep their value)",
        description:
          "`retention_days` is a workspace value (7 to 3650 days): conversations older than that are deleted.",
        input: %{
          type: "object",
          properties: %{
            app_id: app_id(),
            expected_response: %{
              type: "string",
              enum: [""] ++ Settings.expected_responses(),
              description: "Expected response time shown in the app; empty for no statement"
            },
            away_text: %{
              type: "object",
              description: "Text shown while the team is away: `{\"de\": \"…\", \"en\": \"…\"}`, up to 500 characters"
            },
            shake_enabled: %{type: "boolean"},
            screenshot_enabled: %{type: "boolean"},
            crash_prompt_enabled: %{type: "boolean"},
            retention_days: %{type: "integer", minimum: 7, maximum: 3650}
          },
          required: ["app_id"]
        },
        run: &__MODULE__.settings_update/2
      )
    ]
  end

  # ------------------------------------------------------------------------------------------------ push

  defp push do
    provider = %{type: "string", enum: @providers, description: "apns (iOS, macOS) or fcm (Android)"}

    [
      manage(
        name: "support_push_settings_get",
        method: :get,
        path: "/v1/support/push-settings",
        read_only?: true,
        summary: "Push setup of an app: which providers are set up (never the secrets)",
        description:
          "APNs: key id, team id, bundle id and environment; FCM: project id. `lastError` is `rejected` after the " <>
            "provider refused the credentials; `verifiedAt` is the last successful use.",
        input: %{type: "object", properties: %{app_id: app_id()}, required: ["app_id"]},
        run: &__MODULE__.push_settings_get/2
      ),
      manage(
        name: "support_push_credential_save",
        method: :put,
        path: "/v1/support/push-settings/:provider",
        idempotent?: true,
        summary: "Save the push credentials of a provider for an app",
        description:
          "APNs needs `key_id`, `team_id` (10 characters each), `bundle_id`, `environment` (production or " <>
            "sandbox) and the `.p8` key as `private_key`; FCM needs the service account JSON as `service_account`. " <>
            "Without a secret the stored one is kept. The secrets are never returned.",
        input: %{
          type: "object",
          properties: %{
            provider: provider,
            app_id: app_id(),
            key_id: %{type: "string", maxLength: 10},
            team_id: %{type: "string", maxLength: 10},
            bundle_id: %{type: "string", maxLength: 155},
            environment: %{type: "string", enum: ["production", "sandbox"]},
            private_key: %{type: "string", maxLength: 20_000, writeOnly: true, description: "APNs .p8 key (PEM)"},
            service_account: %{
              type: "string",
              maxLength: 20_000,
              writeOnly: true,
              description: "FCM service account (JSON text)"
            }
          },
          required: ["provider", "app_id"]
        },
        run: &__MODULE__.push_credential_save/2
      ),
      manage(
        name: "support_push_credential_delete",
        method: :delete,
        path: "/v1/support/push-settings/:provider",
        destructive?: true,
        idempotent?: true,
        summary: "Remove the push credentials of a provider (nothing is sent through it any more)",
        input: %{
          type: "object",
          properties: %{provider: provider, app_id: app_id()},
          required: ["provider", "app_id"]
        },
        run: &__MODULE__.push_credential_delete/2
      ),
      manage(
        name: "support_push_credential_test",
        method: :post,
        path: "/v1/support/push-settings/:provider/test",
        summary: "Ask the provider whether it accepts the saved credentials",
        description: "Sends a harmless check to Apple or Google (no push reaches a user).",
        input: %{
          type: "object",
          properties: %{provider: provider, app_id: app_id()},
          required: ["provider", "app_id"]
        },
        run: &__MODULE__.push_credential_test/2
      )
    ]
  end

  # ------------------------------------------------------------------------------------------------ announcements

  @doc false
  def announcements_list(%Actor{} = actor, %{"app_id" => app_id}) do
    with :ok <- app(actor, app_id),
         do: {:ok, actor |> Announcements.list(app_id) |> Enum.map(&APIShapes.announcement/1)}
  end

  @doc false
  def announcement_get(%Actor{} = actor, %{"id" => id}) do
    with {:ok, announcement} <- announcement(actor, id), do: {:ok, APIShapes.announcement(announcement)}
  end

  @doc false
  def announcement_create(%Actor{} = actor, %{"app_id" => app_id} = input) do
    with :ok <- app(actor, app_id),
         {:ok, announcement} <- Announcements.create(actor, app_id, Map.delete(input, "app_id")) do
      {:created, announcement |> reload(actor) |> APIShapes.announcement()}
    end
  end

  @doc false
  def announcement_update(%Actor{} = actor, %{"id" => id} = input) do
    with {:ok, current} <- announcement(actor, id),
         {:ok, updated} <- Announcements.update(actor, id, merged(current, input)) do
      {:ok, updated |> reload(actor) |> APIShapes.announcement()}
    end
  end

  # What the form would post for the stored announcement, with the sent fields on top.
  defp merged(current, input) do
    %{
      "translations" => current.translations,
      "cta_label" => current.cta_label,
      "cta_url" => current.cta_url,
      "starts_at" => current.starts_at,
      "ends_at" => current.ends_at,
      "push" => current.push,
      "targeting" => current.targeting
    }
    |> Map.merge(Map.take(input, ~w(translations cta_label cta_url starts_at ends_at push targeting)))
  end

  @doc false
  def announcement_publish(%Actor{} = actor, %{"id" => id}), do: transition(actor, id, &Announcements.publish/2)

  @doc false
  def announcement_pause(%Actor{} = actor, %{"id" => id}), do: transition(actor, id, &Announcements.pause/2)

  @doc false
  def announcement_finish(%Actor{} = actor, %{"id" => id}), do: transition(actor, id, &Announcements.finish/2)

  defp transition(actor, id, fun) do
    with {:ok, _} <- announcement(actor, id),
         {:ok, updated} <- fun.(actor, id) do
      {:ok, updated |> reload(actor) |> APIShapes.announcement()}
    end
  end

  @doc false
  def announcement_delete(%Actor{} = actor, %{"id" => id}) do
    with {:ok, _} <- announcement(actor, id), :ok <- Announcements.delete(actor, id), do: {:ok, %{deleted: true}}
  end

  # The counts come from aggregates: read the announcement again after a change.
  defp reload(announcement, actor) do
    case Announcements.get(actor, announcement.id) do
      {:ok, loaded} -> loaded
      _ -> announcement
    end
  end

  # ------------------------------------------------------------------------------------------------ settings

  @doc false
  def settings_get(%Actor{} = actor, %{"app_id" => app_id}) do
    with :ok <- app(actor, app_id), do: {:ok, settings_view(actor, app_id)}
  end

  @doc false
  def settings_update(%Actor{} = actor, %{"app_id" => app_id} = input) do
    with :ok <- app(actor, app_id),
         {:ok, current} <- Settings.get(actor, app_id),
         :ok <- Settings.update(actor, app_id, settings_params(current, input)) do
      {:ok, settings_view(actor, app_id)}
    end
  end

  # The domain function replaces what it is given, so the stored values fill the gaps.
  defp settings_params(current, input) do
    away = if is_map(input["away_text"]), do: input["away_text"], else: %{}
    stored = current.away_text

    base = %{
      "expected_response" => Map.get(input, "expected_response", current.expected_response),
      "away_text_de" => Map.get(away, "de", stored["de"] || ""),
      "away_text_en" => Map.get(away, "en", stored["en"] || ""),
      "shake_enabled" => Map.get(input, "shake_enabled", current.shake_enabled),
      "screenshot_enabled" => Map.get(input, "screenshot_enabled", current.screenshot_enabled),
      "crash_prompt_enabled" => Map.get(input, "crash_prompt_enabled", current.crash_prompt_enabled)
    }

    if input["retention_days"], do: Map.put(base, "retention_days", input["retention_days"]), else: base
  end

  defp settings_view(actor, app_id) do
    {:ok, current} = Settings.get(actor, app_id)

    %{
      app_id: app_id,
      expected_response: current.expected_response,
      expected_response_options: Settings.expected_responses(),
      away_text: %{de: current.away_text["de"] || "", en: current.away_text["en"] || ""},
      shake_enabled: current.shake_enabled,
      screenshot_enabled: current.screenshot_enabled,
      crash_prompt_enabled: current.crash_prompt_enabled,
      retention_days: Settings.retention_days(actor.tenant_id),
      storage_bytes: Settings.storage_bytes(actor, app_id),
      updated_at: current.updated_at
    }
  end

  # ------------------------------------------------------------------------------------------------ push

  @doc false
  def push_settings_get(%Actor{} = actor, %{"app_id" => app_id}) do
    with :ok <- app(actor, app_id), do: {:ok, push_view(actor, app_id)}
  end

  @doc false
  def push_credential_save(%Actor{} = actor, %{"app_id" => app_id, "provider" => provider} = input) do
    params = Map.take(input, ~w(key_id team_id bundle_id environment private_key service_account))

    with :ok <- app(actor, app_id),
         :ok <- PushCredentials.save(actor, app_id, provider, params) do
      {:ok, push_view(actor, app_id)}
    end
  end

  @doc false
  def push_credential_delete(%Actor{} = actor, %{"app_id" => app_id, "provider" => provider}) do
    with :ok <- app(actor, app_id),
         :ok <- PushCredentials.remove(actor, app_id, provider) do
      {:ok, push_view(actor, app_id)}
    end
  end

  @doc false
  def push_credential_test(%Actor{} = actor, %{"app_id" => app_id, "provider" => provider}) do
    with :ok <- app(actor, app_id),
         :ok <- PushCredentials.test(actor, app_id, provider) do
      {:ok, %{provider: provider, accepted: true}}
    end
  end

  # Public fields only: the secret of a credential never leaves `PushCredentials`.
  defp push_view(actor, app_id) do
    credentials = PushCredentials.list(actor, app_id)

    %{
      app_id: app_id,
      apns: provider_view(credentials["apns"], ~w(key_id team_id bundle_id environment)),
      fcm: provider_view(credentials["fcm"], ~w(project_id))
    }
  end

  defp provider_view(nil, _fields), do: %{configured: false}

  defp provider_view(view, fields) do
    view.config
    |> Map.take(fields)
    |> Map.merge(%{configured: true, last_error: view.last_error, verified_at: view.verified_at})
  end

  # ------------------------------------------------------------------------------------------------ helpers

  defp app(actor, app_id) do
    if Actor.can_access_app?(actor, app_id) and Enum.any?(Inbox.apps(actor), &(&1.id == app_id)),
      do: :ok,
      else: {:error, :not_found}
  end

  defp announcement(actor, id) do
    case Announcements.get(actor, id) do
      {:ok, announcement} -> {:ok, announcement}
      {:error, %UserError{}} -> {:error, :not_found}
    end
  end
end
