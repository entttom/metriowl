defmodule MetriOwl.Settings.SourceAPIOperations do
  @moduledoc """
  API operations for the ticket and signal sources of `/settings/support` (`integrations:manage`, admins):
  support-ticket integrations (`/v1/integrations/support`), development-issue integrations (`/v1/integrations/issues`,
  GitHub, Jira, Linear), telemetry sources (`/v1/integrations/telemetry`) and service-status sources
  (`/v1/integrations/status`). Contributed through `MetriOwl.Settings.IntegrationAPIOperations.operations/0`.

  Same domain functions as the web page (`SupportTickets`, `IssueSync`, `MetriOwl.Public.Telemetry` through
  `MetriOwl.Settings.Contracts`, `ServiceStatus`). Endpoints, tokens and credentials are write-only (answers say
  `tokenConfigured`, `authConfigured`, …); the ingest secret of a generic telemetry source is shown once
  (`ingestKey`) when it is issued. Changing an existing entry needs the step-up of the web page, adding one does not.
  Changes keep the stored values for fields that are not sent.
  """

  alias MetriOwl.Actor
  alias MetriOwl.Public.Telemetry
  alias MetriOwl.Settings.{Contracts, IntegrationAPIOperations, IssueSync, ServiceStatus, SupportTickets}

  import IntegrationAPIOperations, only: [op: 1, object: 2, keep: 3, step_up: 1]

  @id %{id: %{type: "string"}}
  @app %{type: "string", description: "App id"}

  def operations,
    do: support_operations() ++ issue_operations() ++ telemetry_operations() ++ status_operations()

  defp crud(kind, label, path, input, required, runs) do
    [
      op(
        name: "integrations_#{kind}_list",
        method: :get,
        path: path,
        summary: "List the #{label}s (credentials are never returned)",
        paginated?: true,
        run: Keyword.fetch!(runs, :list)
      ),
      op(
        name: "integrations_#{kind}_create",
        method: :post,
        path: path,
        read_only?: false,
        summary: "Add a #{label}",
        input: object(input, required),
        run: Keyword.fetch!(runs, :create)
      ),
      op(
        name: "integrations_#{kind}_update",
        method: :patch,
        path: path <> "/:id",
        read_only?: false,
        idempotent?: true,
        summary: "Change a #{label} (fields not sent keep their value)",
        input: object(Map.merge(@id, input), ["id"]),
        run: Keyword.fetch!(runs, :update)
      ),
      op(
        name: "integrations_#{kind}_delete",
        method: :delete,
        path: path <> "/:id",
        read_only?: false,
        destructive?: true,
        summary: "Delete a #{label}",
        input: object(@id, ["id"]),
        run: Keyword.fetch!(runs, :delete)
      )
    ]
  end

  defp support_operations do
    input = %{
      appId: @app,
      name: %{type: "string", maxLength: 100},
      endpoint: %{type: "string", writeOnly: true, maxLength: 2000, description: "Ticket endpoint URL (write-only)"},
      token: %{type: "string", writeOnly: true, maxLength: 2000, description: "Bearer token (write-only)"},
      clearToken: %{type: "boolean"},
      statusUrlTemplate: %{
        type: "string",
        writeOnly: true,
        maxLength: 2000,
        description: "Status URL with {id} (write-only)"
      },
      clearStatusUrlTemplate: %{type: "boolean"},
      enabled: %{type: "boolean"}
    }

    crud("support", "support-ticket integration", "/v1/integrations/support", input, ["appId", "name", "endpoint"],
      list: &__MODULE__.support_list/2,
      create: &__MODULE__.support_create/2,
      update: &__MODULE__.support_update/2,
      delete: &__MODULE__.support_delete/2
    )
  end

  defp issue_operations do
    input = %{
      appId: @app,
      provider: %{type: "string", enum: ["github", "jira", "linear"], description: "Fixed once created"},
      name: %{type: "string", maxLength: 100},
      baseUrl: %{type: ["string", "null"], maxLength: 500, description: "Jira site URL"},
      repo: %{type: ["string", "null"], maxLength: 200, description: "GitHub owner/repository"},
      projectKey: %{type: ["string", "null"], maxLength: 100, description: "Jira project key"},
      teamId: %{type: ["string", "null"], maxLength: 100, description: "Linear team id"},
      token: %{type: "string", writeOnly: true, maxLength: 2000, description: "API token (write-only)"},
      enabled: %{type: "boolean"}
    }

    crud("issues", "development-issue integration", "/v1/integrations/issues", input, ["appId", "provider", "name"],
      list: &__MODULE__.issue_list/2,
      create: &__MODULE__.issue_create/2,
      update: &__MODULE__.issue_update/2,
      delete: &__MODULE__.issue_delete/2
    ) ++
      [
        op(
          name: "integrations_issues_sync",
          method: :post,
          path: "/v1/integrations/issues/sync",
          read_only?: false,
          summary: "Sync the states of linked issues now",
          run: &__MODULE__.issue_sync/2
        )
      ]
  end

  defp telemetry_operations do
    input = %{
      appId: @app,
      provider: %{type: "string", enum: Telemetry.providers(), description: "Fixed once created"},
      name: %{type: "string", maxLength: 100},
      baseUrl: %{type: ["string", "null"], maxLength: 500},
      projectKey: %{type: ["string", "null"], maxLength: 200},
      appKey: %{type: ["string", "null"], maxLength: 200},
      auth: %{type: "string", writeOnly: true, maxLength: 2000, description: "API token (write-only)"},
      clearAuth: %{type: "boolean"},
      rotateIngestSecret: %{type: "boolean", description: "Generic sources: issue a new ingest key"},
      enabled: %{type: "boolean"}
    }

    crud("telemetry", "telemetry source", "/v1/integrations/telemetry", input, ["appId", "provider", "name"],
      list: &__MODULE__.telemetry_list/2,
      create: &__MODULE__.telemetry_create/2,
      update: &__MODULE__.telemetry_update/2,
      delete: &__MODULE__.telemetry_delete/2
    ) ++
      [
        op(
          name: "integrations_telemetry_sync",
          method: :post,
          path: "/v1/integrations/telemetry/sync",
          read_only?: false,
          summary: "Pull the telemetry sources now and link signals to reviews",
          run: &__MODULE__.telemetry_sync/2
        )
      ]
  end

  defp status_operations do
    input = %{
      appId: %{type: ["string", "null"], description: "App id (null: all apps)"},
      name: %{type: "string", maxLength: 100},
      provider: %{type: "string", enum: ["generic", "statuspage", "apple", "google"]},
      url: %{type: "string", maxLength: 2000},
      auth: %{type: "string", writeOnly: true, maxLength: 2000, description: "Authorization header value (write-only)"},
      clearAuth: %{type: "boolean"},
      enabled: %{type: "boolean"}
    }

    crud("status", "service-status source", "/v1/integrations/status", input, ["name", "url"],
      list: &__MODULE__.status_list/2,
      create: &__MODULE__.status_create/2,
      update: &__MODULE__.status_update/2,
      delete: &__MODULE__.status_delete/2
    )
  end

  # ------------------------------------------------------------------------------------------- support

  @doc false
  def support_list(%Actor{tenant_id: tenant_id}, _input),
    do: {:ok, tenant_id |> SupportTickets.list() |> Enum.map(&support/1)}

  @doc false
  def support_create(%Actor{} = actor, input),
    do: actor |> save_support(input, nil) |> created(actor, &support_list/2)

  @doc false
  def support_update(%Actor{} = actor, %{"id" => id} = input) do
    with %{} = current <- find(actor, id, &support_list/2) || {:error, :not_found},
         :ok <- step_up(actor) do
      actor |> save_support(input, current) |> updated(actor, &support_list/2)
    end
  end

  defp save_support(actor, input, current) do
    SupportTickets.save(actor.tenant_id, actor, %{
      id: current && current.id,
      app_id: input["appId"] || (current && current.app_id),
      name: input["name"] || (current && current.name),
      endpoint: input["endpoint"],
      token: input["token"],
      clear_token: input["clearToken"] == true,
      status_url_template: input["statusUrlTemplate"],
      clear_status_url_template: input["clearStatusUrlTemplate"] == true,
      enabled: keep(input, "enabled", if(current, do: current.enabled, else: true)) != false
    })
  end

  @doc false
  def support_delete(%Actor{} = actor, %{"id" => id}),
    do: deleted(actor, id, &support_list/2, &SupportTickets.delete(actor.tenant_id, actor, &1))

  defp support(i) do
    %{
      id: i.id,
      app_id: i.app_id,
      name: i.name,
      enabled: i.enabled,
      token_configured: i.has_token,
      status_url_configured: i.has_status_url,
      ticket_count: i.ticket_count,
      created_at: i.created_at,
      updated_at: i.updated_at
    }
  end

  # ------------------------------------------------------------------------------------------- issues

  @doc false
  def issue_list(%Actor{tenant_id: tenant_id}, _input) do
    {:ok,
     tenant_id
     |> IssueSync.list()
     |> Enum.map(fn i ->
       %{
         id: i.id,
         app_id: i.app_id,
         provider: i.provider,
         name: i.name,
         base_url: i.base_url,
         repo: i.repo,
         project_key: i.project_key,
         team_id: i.team_id,
         enabled: i.enabled,
         token_configured: i.token_encrypted not in [nil, ""],
         links: IssueSync.link_count(tenant_id, i.id),
         created_at: i.created_at,
         updated_at: i.updated_at
       }
     end)}
  end

  @doc false
  def issue_create(%Actor{} = actor, input), do: actor |> save_issue(input, nil) |> created(actor, &issue_list/2)

  @doc false
  def issue_update(%Actor{} = actor, %{"id" => id} = input) do
    with %{} = current <- find(actor, id, &issue_list/2) || {:error, :not_found},
         :ok <- step_up(actor) do
      actor |> save_issue(input, current) |> updated(actor, &issue_list/2)
    end
  end

  defp save_issue(actor, input, current) do
    IssueSync.save(actor.tenant_id, actor, %{
      id: current && current.id,
      app_id: input["appId"] || (current && current.app_id),
      provider: input["provider"] || (current && current.provider),
      name: input["name"] || (current && current.name),
      base_url: keep(input, "baseUrl", current && current.base_url),
      repo: keep(input, "repo", current && current.repo),
      project_key: keep(input, "projectKey", current && current.project_key),
      team_id: keep(input, "teamId", current && current.team_id),
      token: input["token"],
      enabled: keep(input, "enabled", if(current, do: current.enabled, else: true)) != false
    })
  end

  @doc false
  def issue_delete(%Actor{} = actor, %{"id" => id}),
    do: deleted(actor, id, &issue_list/2, &IssueSync.delete(actor.tenant_id, actor, &1))

  @doc false
  def issue_sync(%Actor{tenant_id: tenant_id}, _input) do
    result = IssueSync.sync(tenant_id)
    {:ok, Map.take(result, [:checked, :changed, :failed])}
  end

  # ------------------------------------------------------------------------------------------- telemetry

  @doc false
  def telemetry_list(%Actor{} = actor, _input) do
    {:ok,
     actor
     |> Telemetry.list_integrations()
     |> Enum.map(fn i ->
       %{
         id: i.id,
         app_id: i.app_id,
         provider: i.provider,
         name: i.name,
         base_url: i.base_url,
         project_key: i.project_key,
         app_key: i.app_key,
         enabled: i.enabled,
         auth_configured: i.auth_encrypted not in [nil, ""],
         ingest_configured: i.ingest_secret_hash not in [nil, ""],
         ingest_endpoint: if(i.provider == "generic", do: ingest_endpoint(actor, i.id)),
         last_sync_at: i.last_sync_at,
         last_error: i.last_error,
         created_at: i.created_at,
         updated_at: i.updated_at
       }
     end)}
  end

  @doc false
  def telemetry_create(%Actor{} = actor, input) do
    with {:ok, %{id: id} = result} <- save_telemetry(actor, input, nil),
         {:created, data} <- created({:ok, id}, actor, &telemetry_list/2) do
      {:created, with_ingest_key(data, result)}
    end
  end

  @doc false
  def telemetry_update(%Actor{} = actor, %{"id" => id} = input) do
    with %{} = current <- find(actor, id, &telemetry_list/2) || {:error, :not_found},
         :ok <- step_up(actor),
         {:ok, result} <- save_telemetry(actor, input, current),
         {:ok, data} <- updated({:ok, id}, actor, &telemetry_list/2) do
      {:ok, with_ingest_key(data, result)}
    end
  end

  defp save_telemetry(actor, input, current) do
    Contracts.call(:telemetry_save, [
      actor.tenant_id,
      actor,
      %{
        id: current && current.id,
        app_id: input["appId"] || (current && current.app_id),
        provider: input["provider"] || (current && current.provider),
        name: input["name"] || (current && current.name),
        base_url: keep(input, "baseUrl", current && current.base_url),
        project_key: keep(input, "projectKey", current && current.project_key),
        app_key: keep(input, "appKey", current && current.app_key),
        auth: input["auth"],
        clear_auth: input["clearAuth"] == true,
        rotate_ingest_secret: input["rotateIngestSecret"] == true,
        enabled: keep(input, "enabled", if(current, do: current.enabled, else: true)) != false
      }
    ])
  end

  # A generic source shows its ingest key once, when it is issued (like the web page).
  defp with_ingest_key(data, %{ingest_secret: key}) when is_binary(key), do: Map.put(data, :ingest_key, key)
  defp with_ingest_key(data, _result), do: data

  defp ingest_endpoint(%Actor{tenant_slug: slug}, id), do: "/api/telemetry/ingest/#{slug}/#{id}"

  @doc false
  def telemetry_delete(%Actor{} = actor, %{"id" => id}),
    do: deleted(actor, id, &telemetry_list/2, &Telemetry.delete_integration(actor, &1))

  @doc false
  def telemetry_sync(%Actor{tenant_id: tenant_id}, _input) do
    with {:ok, result} <- Contracts.telemetry_sync(tenant_id) do
      {:ok, %{signals: result[:signals] || 0, linked: result[:linked] || 0, failed: result[:failed] || 0}}
    end
  end

  # ------------------------------------------------------------------------------------------- status

  @doc false
  def status_list(%Actor{tenant_id: tenant_id}, _input) do
    {:ok,
     tenant_id
     |> ServiceStatus.list()
     |> Enum.map(fn i ->
       %{
         id: i.id,
         app_id: i.app_id,
         name: i.name,
         provider: i.provider,
         url: i.url,
         enabled: i.enabled,
         auth_configured: i.auth_encrypted not in [nil, ""],
         created_at: i.created_at,
         updated_at: i.updated_at
       }
     end)}
  end

  @doc false
  def status_create(%Actor{} = actor, input), do: actor |> save_status(input, nil) |> created(actor, &status_list/2)

  @doc false
  def status_update(%Actor{} = actor, %{"id" => id} = input) do
    with %{} = current <- find(actor, id, &status_list/2) || {:error, :not_found},
         :ok <- step_up(actor) do
      actor |> save_status(input, current) |> updated(actor, &status_list/2)
    end
  end

  defp save_status(actor, input, current) do
    ServiceStatus.save(actor.tenant_id, actor, %{
      id: current && current.id,
      app_id: keep(input, "appId", current && current.app_id),
      name: input["name"] || (current && current.name),
      provider: input["provider"] || (current && current.provider) || "generic",
      url: input["url"] || (current && current.url),
      auth: input["auth"],
      clear_auth: input["clearAuth"] == true,
      enabled: keep(input, "enabled", if(current, do: current.enabled, else: true)) != false
    })
  end

  @doc false
  def status_delete(%Actor{} = actor, %{"id" => id}),
    do: deleted(actor, id, &status_list/2, &ServiceStatus.delete(actor.tenant_id, actor, &1))

  # ------------------------------------------------------------------------------------------- helpers

  defp find(actor, id, list) do
    {:ok, items} = list.(actor, %{})
    Enum.find(items, &(&1.id == id))
  end

  defp created({:ok, id}, actor, list) do
    case find(actor, id, list) do
      nil -> {:error, :not_found}
      item -> {:created, item}
    end
  end

  defp created(error, _actor, _list), do: error

  defp updated({:ok, id}, actor, list) do
    case find(actor, id, list) do
      nil -> {:error, :not_found}
      item -> {:ok, item}
    end
  end

  defp updated(error, _actor, _list), do: error

  defp deleted(actor, id, list, delete) do
    with %{} <- find(actor, id, list) || {:error, :not_found},
         {:ok, _name} <- delete.(id) do
      {:ok, %{id: id, deleted: true}}
    end
  end
end
