defmodule MetriOwl.Settings.IntegrationAPIOperations do
  @moduledoc """
  API operations for the workspace's integrations (`integrations:manage`, admins; REST `/api/v1/webhooks…`,
  `/api/v1/channels…`, `/api/v1/integrations/…` and MCP, see `MetriOwl.Public.Operations`): outgoing webhooks and
  Slack/Teams channels (through `MetriOwl.Auth.Integrations`), the GitHub App (check and remove; registering it is
  only possible in the web) and the ticket and signal sources of `MetriOwl.Settings.SourceAPIOperations`.

  The caller's own GitHub account (`me_github_connection_get` / `_delete`, permission `support:read`, every role):
  the connection under which replies in GitHub conversations of the support inbox are posted (change
  `add-github-issues-inbox`). Connecting is only possible in the browser (`/security`); tokens never leave.

  Secrets are write-only (webhook URLs and secrets, channel webhooks and signing secrets, tokens). The only secret
  in an answer is the signing key of a new webhook (`signingKey`, shown once, like the web shows the new secret).
  Writes that need a step-up in the web call `MetriOwl.Auth.StepUp.verify/3`, which lets a confirmed credential
  with a `manage` permission pass.
  """

  alias MetriOwl.{Actor, UserError}
  alias MetriOwl.Auth.{Integrations, StepUp}
  alias MetriOwl.Public.Operation
  alias MetriOwl.Settings.{GithubApp, GithubUserAuth, SourceAPIOperations}

  @manage ["integrations:manage"]
  @id %{id: %{type: "string"}}

  def operations,
    do:
      webhook_operations() ++
        channel_operations() ++ github_operations() ++ me_github_operations() ++ SourceAPIOperations.operations()

  @doc "Operation with the defaults of this area (`integrations:manage`, admin)."
  def op(opts), do: Operation.new(Keyword.merge([permissions: @manage, min_role: "admin"], opts))

  @doc "Closed object schema."
  def object(properties, required \\ []),
    do: %{type: "object", properties: properties, required: required, additionalProperties: false}

  defp webhook_operations do
    webhook_input = %{
      appId: %{type: ["string", "null"], description: "Only events of this app (null: all apps)"},
      name: %{type: "string", maxLength: 200},
      url: %{type: "string", writeOnly: true, maxLength: 2000, description: "Public http(s) URL (write-only)"},
      events: %{
        type: "array",
        items: %{type: "string", enum: Integrations.webhook_events() ++ ["*"]},
        maxItems: 20,
        description: "Events to send (`*` for all)"
      },
      enabled: %{type: "boolean"},
      secret: %{
        type: "string",
        writeOnly: true,
        maxLength: 500,
        description: "Signing secret (write-only; generated when missing on create, kept when missing on update)"
      }
    }

    [
      op(
        name: "integrations_webhooks_list",
        method: :get,
        path: "/v1/webhooks",
        summary: "List the outgoing webhooks (URLs and secrets are never returned)",
        paginated?: true,
        run: &__MODULE__.webhooks_list/2
      ),
      op(
        name: "integrations_webhook_get",
        method: :get,
        path: "/v1/webhooks/:id",
        summary: "Read one outgoing webhook",
        input: object(@id, ["id"]),
        run: &__MODULE__.webhook_get/2
      ),
      op(
        name: "integrations_webhook_create",
        method: :post,
        path: "/v1/webhooks",
        read_only?: false,
        summary: "Add an outgoing webhook; the answer shows its signing key once",
        input: object(webhook_input, ["name", "url", "events"]),
        run: &__MODULE__.webhook_create/2
      ),
      op(
        name: "integrations_webhook_update",
        method: :put,
        path: "/v1/webhooks/:id",
        read_only?: false,
        idempotent?: true,
        summary: "Change an outgoing webhook (name, URL and events are always sent; the secret is kept unless sent)",
        input: object(Map.merge(@id, webhook_input), ["id", "name", "url", "events"]),
        run: &__MODULE__.webhook_update/2
      ),
      op(
        name: "integrations_webhook_delete",
        method: :delete,
        path: "/v1/webhooks/:id",
        read_only?: false,
        destructive?: true,
        summary: "Delete an outgoing webhook",
        input: object(@id, ["id"]),
        run: &__MODULE__.webhook_delete/2
      )
    ]
  end

  defp channel_operations do
    channel_input = %{
      appId: %{type: ["string", "null"], description: "Only reviews of this app (null: all apps)"},
      kind: %{type: "string", enum: ["slack", "teams"]},
      name: %{type: "string", maxLength: 200},
      webhook: %{type: "string", writeOnly: true, maxLength: 2000, description: "Incoming webhook URL (write-only)"},
      signingSecret: %{
        type: "string",
        writeOnly: true,
        maxLength: 500,
        description: "Slack signing secret for buttons (write-only; kept when missing)"
      },
      enabled: %{type: "boolean"}
    }

    [
      op(
        name: "integrations_channels_list",
        method: :get,
        path: "/v1/channels",
        summary: "List the Slack and Teams channels (webhooks and secrets are never returned)",
        paginated?: true,
        run: &__MODULE__.channels_list/2
      ),
      op(
        name: "integrations_channel_create",
        method: :post,
        path: "/v1/channels",
        read_only?: false,
        summary: "Add a Slack or Teams channel for new reviews",
        input: object(channel_input, ["name", "webhook"]),
        run: &__MODULE__.channel_create/2
      ),
      op(
        name: "integrations_channel_update",
        method: :put,
        path: "/v1/channels/:id",
        read_only?: false,
        idempotent?: true,
        summary: "Change a Slack or Teams channel (name and webhook are always sent)",
        input: object(Map.merge(@id, channel_input), ["id", "name", "webhook"]),
        run: &__MODULE__.channel_update/2
      ),
      op(
        name: "integrations_channel_delete",
        method: :delete,
        path: "/v1/channels/:id",
        read_only?: false,
        destructive?: true,
        summary: "Delete a Slack or Teams channel and its user links",
        input: object(@id, ["id"]),
        run: &__MODULE__.channel_delete/2
      ),
      op(
        name: "integrations_channel_user_link",
        method: :post,
        path: "/v1/channels/:id/links",
        read_only?: false,
        idempotent?: true,
        summary: "Link a Slack or Teams user id to a MetriOwl user (replaces an earlier link of that id)",
        input:
          object(
            Map.merge(@id, %{externalUserId: %{type: "string", maxLength: 200}, userId: %{type: "string"}}),
            ["id", "externalUserId", "userId"]
          ),
        run: &__MODULE__.channel_link/2
      ),
      op(
        name: "integrations_channels_test_send",
        method: :post,
        path: "/v1/channels/test-review",
        read_only?: false,
        summary: "Post a review to the matching Slack and Teams channels as a test",
        input: object(%{reviewId: %{type: "string"}}, ["reviewId"]),
        run: &__MODULE__.channels_test/2
      )
    ]
  end

  defp github_operations do
    [
      op(
        name: "integrations_github_app_get",
        method: :get,
        path: "/v1/integrations/github",
        summary: "Read the GitHub App connection (without its private key)",
        run: &__MODULE__.github_get/2
      ),
      op(
        name: "integrations_github_repositories_list",
        method: :get,
        path: "/v1/integrations/github/repositories",
        summary: "List the repositories the GitHub App can access",
        paginated?: true,
        run: &__MODULE__.github_repositories/2
      ),
      op(
        name: "integrations_github_repository_verify",
        method: :post,
        path: "/v1/integrations/github/verify",
        read_only?: false,
        idempotent?: true,
        summary: "Check that the GitHub App can access a repository (owner/repository)",
        input: object(%{repo: %{type: "string", maxLength: 200}}, ["repo"]),
        run: &__MODULE__.github_verify/2
      ),
      op(
        name: "integrations_github_app_remove",
        method: :delete,
        path: "/v1/integrations/github",
        read_only?: false,
        destructive?: true,
        summary: "Remove the GitHub App credentials from MetriOwl (registering an app is only possible in the web)",
        run: &__MODULE__.github_remove/2
      )
    ]
  end

  defp me_github_operations do
    [
      Operation.new(
        name: "me_github_connection_get",
        method: :get,
        path: "/v1/me/github-connection",
        permissions: ["support:read"],
        summary: "The caller's own GitHub account used for replies in GitHub conversations of the support inbox",
        description:
          "`connected: false` without a connection. Connecting is only possible in the browser (Security → GitHub " <>
            "account); the tokens are never returned.",
        run: &__MODULE__.me_github_get/2
      ),
      Operation.new(
        name: "me_github_connection_delete",
        method: :delete,
        path: "/v1/me/github-connection",
        permissions: ["support:read"],
        read_only?: false,
        destructive?: true,
        idempotent?: true,
        summary: "Disconnect the caller's own GitHub account (replies on GitHub need a new connection afterwards)",
        run: &__MODULE__.me_github_delete/2
      )
    ]
  end

  @doc false
  def me_github_get(%Actor{tenant_id: tenant_id, user_id: user_id}, _input) do
    case GithubUserAuth.connection(tenant_id, user_id) do
      nil ->
        {:ok, %{connected: false}}

      connection ->
        {:ok,
         %{
           connected: true,
           login: connection.github_login,
           github_user_id: connection.github_user_id,
           connected_at: connection.connected_at
         }}
    end
  end

  @doc false
  def me_github_delete(%Actor{} = actor, _input) do
    :ok = GithubUserAuth.disconnect(actor)
    {:ok, %{connected: false}}
  end

  # ------------------------------------------------------------------------------------------- webhooks

  @doc false
  def webhooks_list(%Actor{} = actor, _input), do: {:ok, actor |> Integrations.list_webhooks() |> Enum.map(&webhook/1)}

  @doc false
  def webhook_get(%Actor{} = actor, %{"id" => id}) do
    case find_webhook(actor, id) do
      nil -> {:error, :not_found}
      row -> {:ok, webhook(row)}
    end
  end

  @doc false
  def webhook_create(%Actor{} = actor, input) do
    with :ok <- step_up(actor),
         {:ok, %{id: id, secret: secret}} <- Integrations.save_webhook(actor, webhook_params(input, nil)) do
      # The signing key is shown once, like the web shows the new secret once.
      {:created, actor |> find_webhook(id) |> webhook() |> Map.put(:signing_key, secret)}
    end
  end

  @doc false
  def webhook_update(%Actor{} = actor, %{"id" => id} = input) do
    with %{} = current <- find_webhook(actor, id) || {:error, :not_found},
         :ok <- step_up(actor),
         {:ok, _} <- Integrations.save_webhook(actor, webhook_params(input, current)) do
      {:ok, actor |> find_webhook(id) |> webhook() |> Map.put(:signing_key_changed, present?(input["secret"]))}
    end
  end

  @doc false
  def webhook_delete(%Actor{} = actor, %{"id" => id}) do
    with %{} <- find_webhook(actor, id) || {:error, :not_found},
         :ok <- Integrations.delete_webhook(actor, id) do
      {:ok, %{id: id, deleted: true}}
    end
  end

  defp webhook_params(input, current) do
    %{
      id: current && current.id,
      app_id: keep(input, "appId", current && current.app_id),
      name: input["name"],
      url: input["url"],
      events: input["events"] || [],
      enabled: keep(input, "enabled", if(current, do: current.enabled, else: true)) != false,
      secret: input["secret"]
    }
  end

  defp find_webhook(actor, id), do: actor |> Integrations.list_webhooks() |> Enum.find(&(&1.id == id))

  defp webhook(row) do
    events =
      case Jason.decode(row.events_json || "[]") do
        {:ok, list} when is_list(list) -> list
        _ -> []
      end

    %{
      id: row.id,
      app_id: row.app_id,
      name: row.name,
      events: events,
      enabled: row.enabled,
      secret_configured: true,
      failure_count: row.failure_count,
      last_error: row.last_error,
      last_delivery_at: row.last_delivery_at,
      created_at: row.created_at,
      updated_at: row.updated_at
    }
  end

  # ------------------------------------------------------------------------------------------- channels

  @doc false
  def channels_list(%Actor{} = actor, _input), do: {:ok, actor |> Integrations.list_channels() |> Enum.map(&channel/1)}

  @doc false
  def channel_create(%Actor{} = actor, input) do
    with :ok <- step_up(actor),
         {:ok, id} <- Integrations.save_channel(actor, channel_params(input, nil)) do
      {:created, actor |> find_channel(id) |> channel()}
    end
  end

  @doc false
  def channel_update(%Actor{} = actor, %{"id" => id} = input) do
    with %{channel: current} <- find_channel(actor, id) || {:error, :not_found},
         :ok <- step_up(actor),
         {:ok, _} <- Integrations.save_channel(actor, channel_params(input, current)) do
      {:ok, actor |> find_channel(id) |> channel()}
    end
  end

  @doc false
  def channel_delete(%Actor{} = actor, %{"id" => id}) do
    with %{} <- find_channel(actor, id) || {:error, :not_found},
         :ok <- Integrations.delete_channel(actor, id) do
      {:ok, %{id: id, deleted: true}}
    end
  end

  @doc false
  def channel_link(%Actor{} = actor, %{"id" => id} = input) do
    with %{} <- find_channel(actor, id) || {:error, :not_found},
         :ok <- step_up(actor),
         :ok <- Integrations.link_user(actor, id, input["externalUserId"], input["userId"]) do
      {:ok, actor |> find_channel(id) |> channel()}
    end
  end

  @doc false
  def channels_test(%Actor{} = actor, %{"reviewId" => review_id}) do
    case Integrations.send_test_review(actor, review_id) do
      {:ok, %{sent: sent, failed: failed}} -> {:ok, %{sent: sent, failed: failed}}
      {:error, %UserError{}} = error -> error
      _ -> {:error, failed_error()}
    end
  end

  defp channel_params(input, current) do
    %{
      id: current && current.id,
      app_id: keep(input, "appId", current && current.app_id),
      kind: input["kind"] || (current && current.kind) || "slack",
      name: input["name"],
      webhook: input["webhook"],
      signing_secret: input["signingSecret"],
      enabled: keep(input, "enabled", if(current, do: current.enabled, else: true)) != false
    }
  end

  defp find_channel(actor, id), do: actor |> Integrations.list_channels() |> Enum.find(&(&1.channel.id == id))

  defp channel(%{channel: c, app_name: app_name, user_links: links}) do
    %{
      id: c.id,
      app_id: c.app_id,
      app_name: app_name,
      kind: c.kind,
      name: c.name,
      enabled: c.enabled,
      signing_secret_configured: c.signing_secret_encrypted not in [nil, ""],
      user_links: links,
      created_at: c.created_at,
      updated_at: c.updated_at
    }
  end

  # ------------------------------------------------------------------------------------------- GitHub App

  @doc false
  def github_get(%Actor{tenant_id: tenant_id}, _input) do
    case GithubApp.get_config(tenant_id) do
      nil ->
        {:ok, %{configured: false}}

      config ->
        {:ok,
         %{
           configured: true,
           app_id: config.app_id,
           client_id: config.client_id,
           slug: config.slug,
           name: config.name,
           owner_login: config.owner_login,
           install_url: GithubApp.install_url(config),
           created_at: config.created_at,
           updated_at: config.updated_at
         }}
    end
  end

  @doc false
  def github_repositories(%Actor{tenant_id: tenant_id}, _input) do
    with {:ok, repos} <- GithubApp.list_repositories(tenant_id) do
      {:ok, Enum.map(repos, &%{full_name: &1.full_name, owner: &1.owner, name: &1.name, private: &1.private?})}
    end
  end

  @doc false
  def github_verify(%Actor{tenant_id: tenant_id}, %{"repo" => repo}) do
    repo = String.trim(repo)

    if GithubApp.valid_repo?(repo) do
      with {:ok, %{full_name: name, private?: private?}} <- GithubApp.verify_repo(tenant_id, repo) do
        {:ok, %{full_name: name, private: private?, access: true}}
      end
    else
      {:error, {:validation, %{"repo" => "must be owner/repository"}}}
    end
  end

  @doc false
  def github_remove(%Actor{tenant_id: tenant_id} = actor, _input) do
    :ok = GithubApp.remove_config(tenant_id, actor)
    {:ok, %{configured: false}}
  end

  # ------------------------------------------------------------------------------------------- helpers

  @doc """
  Step-up of the web pages for an API call: `StepUp.verify/3` lets a confirmed credential with a manage permission
  pass. `:ok` or an error result of an operation.
  """
  def step_up(actor) do
    case StepUp.verify(actor, %{}, nil) do
      :ok -> :ok
      {:error, %UserError{} = error} -> {:error, {:forbidden, error}}
      {:error, _} -> {:error, :forbidden}
    end
  end

  @doc "The sent value of `key` (also when null), otherwise `current`."
  def keep(input, key, current) do
    case Map.fetch(input, key) do
      {:ok, value} -> value
      :error -> current
    end
  end

  defp present?(value), do: is_binary(value) and String.trim(value) != ""

  defp failed_error, do: UserError.new("Die Aktion ist fehlgeschlagen.", "The action failed.")
end
