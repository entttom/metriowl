defmodule MetriOwl.Notifications.DeliveryAPIOperations do
  @moduledoc """
  Admin API operations for the workspace's delivery channels (`notifications:manage`): SMTP (`/v1/delivery/smtp`),
  Web Push (`/v1/delivery/push`) and Telegram bots and targets (`/v1/telegram/…`). Contributed through
  `MetriOwl.Notifications.APIOperations.operations/0`.

  Secrets are write-only: the SMTP password and bot tokens can be set but are never returned (`passwordConfigured`,
  `tokenConfigured`), the private VAPID key never leaves the server. Writes that need a step-up in the web (SMTP,
  bots, targets) call `MetriOwl.Auth.StepUp.verify/3`, which lets a confirmed credential with a `manage` permission
  pass. Changes take the stored values for fields that are not sent, because the domain functions read full forms.
  """

  require Ash.Query

  alias MetriOwl.{Actor, Audit, Tenancy, UserError}
  alias MetriOwl.Auth.StepUp
  alias MetriOwl.Notifications.{APIOperations, Mailer, Notification, PushSubscription, SmtpSettings, WebPush}
  alias MetriOwl.Public.Operation
  alias MetriOwl.Telegram.Admin

  @manage ["notifications:manage"]

  def operations, do: smtp_operations() ++ push_operations() ++ bot_operations() ++ target_operations()

  defp op(opts), do: Operation.new(Keyword.merge([permissions: @manage, min_role: "admin"], opts))

  defp object(properties, required \\ []),
    do: %{type: "object", properties: properties, required: required, additionalProperties: false}

  @id %{id: %{type: "string"}}

  defp smtp_operations do
    [
      op(
        name: "notifications_smtp_get",
        method: :get,
        path: "/v1/delivery/smtp",
        summary: "Read the workspace's SMTP settings (the password is never returned)",
        run: &__MODULE__.smtp_get/2
      ),
      op(
        name: "notifications_smtp_update",
        method: :patch,
        path: "/v1/delivery/smtp",
        read_only?: false,
        idempotent?: true,
        summary: "Change the SMTP settings (fields not sent keep their value; the host must be public)",
        input:
          object(%{
            enabled: %{type: "boolean"},
            host: %{type: "string", maxLength: 255},
            port: %{type: "integer", minimum: 1, maximum: 65_535},
            secure: %{type: "boolean", description: "Implicit TLS (port 465); otherwise STARTTLS is required"},
            username: %{type: ["string", "null"], maxLength: 500},
            password: %{type: "string", writeOnly: true, maxLength: 1000, description: "New password (write-only)"},
            clearPassword: %{type: "boolean", description: "Remove the stored password"},
            fromName: %{type: "string", maxLength: 200},
            fromEmail: %{type: "string", format: "email", maxLength: 254},
            baseUrl: %{type: ["string", "null"], maxLength: 500, description: "MetriOwl base URL for links"}
          }),
        run: &__MODULE__.smtp_update/2
      ),
      op(
        name: "notifications_smtp_test",
        method: :post,
        path: "/v1/delivery/smtp/test",
        read_only?: false,
        summary: "Send a test email with the saved SMTP settings",
        input: object(%{to: %{type: "string", format: "email", description: "Recipient (default: the caller)"}}),
        run: &__MODULE__.smtp_test/2
      )
    ]
  end

  defp push_operations do
    [
      op(
        name: "notifications_push_settings_get",
        method: :get,
        path: "/v1/delivery/push",
        summary: "Read the workspace's Web Push settings (public VAPID key, number of subscribed browsers)",
        run: &__MODULE__.push_get/2
      ),
      op(
        name: "notifications_push_keys_generate",
        method: :post,
        path: "/v1/delivery/push/keys",
        read_only?: false,
        destructive?: true,
        summary: "Generate (rotate) the VAPID keys and enable Web Push; rotation removes all browser subscriptions",
        input:
          object(
            %{subject: %{type: "string", maxLength: 500, description: "mailto: address or https:// URL"}},
            ["subject"]
          ),
        run: &__MODULE__.push_generate/2
      ),
      op(
        name: "notifications_push_settings_update",
        method: :patch,
        path: "/v1/delivery/push",
        read_only?: false,
        idempotent?: true,
        summary: "Turn Web Push on or off (on needs generated keys)",
        input: object(%{enabled: %{type: "boolean"}}, ["enabled"]),
        run: &__MODULE__.push_toggle/2
      )
    ]
  end

  defp bot_operations do
    bot_input = %{
      name: %{type: "string", maxLength: 100},
      token: %{type: "string", writeOnly: true, maxLength: 200, description: "Bot token from BotFather (write-only)"},
      enabled: %{type: "boolean"}
    }

    [
      op(
        name: "notifications_telegram_bots_list",
        method: :get,
        path: "/v1/telegram/bots",
        summary: "List the Telegram bots (tokens are never returned)",
        paginated?: true,
        run: &__MODULE__.bots_list/2
      ),
      op(
        name: "notifications_telegram_bot_get",
        method: :get,
        path: "/v1/telegram/bots/:id",
        summary: "Read one Telegram bot",
        input: object(@id, ["id"]),
        run: &__MODULE__.bot_get/2
      ),
      op(
        name: "notifications_telegram_bot_create",
        method: :post,
        path: "/v1/telegram/bots",
        read_only?: false,
        summary: "Connect a Telegram bot (the token is checked with Telegram before it is stored)",
        input: object(Map.delete(bot_input, :enabled), ["name", "token"]),
        run: &__MODULE__.bot_create/2
      ),
      op(
        name: "notifications_telegram_bot_update",
        method: :patch,
        path: "/v1/telegram/bots/:id",
        read_only?: false,
        idempotent?: true,
        summary: "Rename, enable or disable a Telegram bot or replace its token",
        input: object(Map.merge(@id, bot_input), ["id"]),
        run: &__MODULE__.bot_update/2
      ),
      op(
        name: "notifications_telegram_bot_delete",
        method: :delete,
        path: "/v1/telegram/bots/:id",
        read_only?: false,
        destructive?: true,
        summary: "Delete a Telegram bot and its targets (not possible once it delivered reviews)",
        input: object(@id, ["id"]),
        run: &__MODULE__.bot_delete/2
      )
    ]
  end

  defp target_operations do
    target_input = %{
      botId: %{type: "string"},
      name: %{type: "string", maxLength: 100},
      chatId: %{type: "string", maxLength: 40, description: "Telegram chat id (digits, groups are negative)"},
      allowedUserIds: %{
        type: "array",
        items: %{type: "string"},
        maxItems: 200,
        description: "Telegram user ids that may act on reviews in this chat"
      },
      isDefault: %{type: "boolean", description: "Default target for apps without their own target"},
      enabled: %{type: "boolean"}
    }

    [
      op(
        name: "notifications_telegram_targets_list",
        method: :get,
        path: "/v1/telegram/targets",
        summary: "List the Telegram target chats",
        paginated?: true,
        run: &__MODULE__.targets_list/2
      ),
      op(
        name: "notifications_telegram_target_get",
        method: :get,
        path: "/v1/telegram/targets/:id",
        summary: "Read one Telegram target chat",
        input: object(@id, ["id"]),
        run: &__MODULE__.target_get/2
      ),
      op(
        name: "notifications_telegram_target_create",
        method: :post,
        path: "/v1/telegram/targets",
        read_only?: false,
        summary: "Add a Telegram target chat for a bot",
        input: object(Map.delete(target_input, :enabled), ["botId", "name", "chatId"]),
        run: &__MODULE__.target_create/2
      ),
      op(
        name: "notifications_telegram_target_update",
        method: :patch,
        path: "/v1/telegram/targets/:id",
        read_only?: false,
        idempotent?: true,
        summary: "Change a Telegram target chat (fields not sent keep their value)",
        input: object(Map.merge(@id, target_input), ["id"]),
        run: &__MODULE__.target_update/2
      ),
      op(
        name: "notifications_telegram_target_delete",
        method: :delete,
        path: "/v1/telegram/targets/:id",
        read_only?: false,
        destructive?: true,
        summary: "Delete a Telegram target chat (not possible once it received reviews)",
        input: object(@id, ["id"]),
        run: &__MODULE__.target_delete/2
      ),
      op(
        name: "notifications_telegram_target_test",
        method: :post,
        path: "/v1/telegram/targets/:id/test",
        read_only?: false,
        summary: "Send a test message to a Telegram target chat",
        input: object(Map.put(@id, :locale, %{type: "string", enum: ["de", "en"]}), ["id"]),
        run: &__MODULE__.target_test/2
      )
    ]
  end

  # ------------------------------------------------------------------------------------------- SMTP

  @doc false
  def smtp_get(%Actor{} = actor, _input), do: {:ok, smtp(actor)}

  defp smtp(%Actor{tenant_id: tenant_id} = actor) do
    failed = Notification |> Ash.Query.filter(email_status == "error") |> Ash.count!(Tenancy.opts(actor))

    case Mailer.settings(tenant_id) do
      nil ->
        %{configured: false, enabled: false, password_configured: false, failed_emails: failed}

      s ->
        %{
          configured: true,
          enabled: s.enabled,
          host: s.host,
          port: s.port,
          secure: s.secure,
          username: s.username,
          password_configured: s.password_encrypted not in [nil, ""],
          from_name: s.from_name,
          from_email: s.from_email,
          base_url: s.base_url,
          updated_at: s.updated_at,
          failed_emails: failed
        }
    end
  end

  @doc false
  def smtp_update(%Actor{} = actor, input) do
    current = Mailer.settings(actor.tenant_id)
    pick = fn key, field, default -> pick(input, key, current && Map.get(current, field), default) end

    params = %{
      "enabled" => bit(pick.("enabled", :enabled, false)),
      "host" => pick.("host", :host, ""),
      "port" => pick.("port", :port, 587),
      "secure" => bit(pick.("secure", :secure, false)),
      "username" => pick.("username", :username, ""),
      "password" => input["password"] || "",
      "clearPassword" => bit(input["clearPassword"]),
      "fromName" => pick.("fromName", :from_name, ""),
      "fromEmail" => pick.("fromEmail", :from_email, ""),
      "baseUrl" => pick.("baseUrl", :base_url, "")
    }

    with :ok <- step_up(actor) do
      case SmtpSettings.save(actor, params) do
        {:ok, _message, _detail} -> {:ok, smtp(actor)}
        {:error, message, detail} -> {:error, APIOperations.with_detail(message, detail)}
      end
    end
  end

  @doc false
  def smtp_test(%Actor{} = actor, input) do
    case SmtpSettings.test_email(actor, input["to"]) do
      {:ok, _message, _detail} -> {:ok, %{sent: true}}
      {:error, message, detail} -> {:error, APIOperations.with_detail(message, detail)}
    end
  end

  # ------------------------------------------------------------------------------------------- Web Push

  @doc false
  def push_get(%Actor{} = actor, _input), do: {:ok, push(actor)}

  defp push(%Actor{tenant_id: tenant_id} = actor) do
    subscriptions = Ash.count!(PushSubscription, Tenancy.opts(actor))

    case WebPush.settings(tenant_id) do
      nil ->
        %{configured: false, enabled: false, subscriptions: subscriptions}

      s ->
        %{
          configured: true,
          enabled: s.enabled,
          subject: s.subject,
          public_key: s.public_key,
          updated_at: s.updated_at,
          subscriptions: subscriptions
        }
    end
  end

  @doc false
  def push_generate(%Actor{} = actor, %{"subject" => subject}) do
    subject = String.trim(subject)

    case WebPush.generate(actor, subject) do
      {:ok, _public_key} ->
        # Same audit entry as the web page.
        Audit.log(actor.tenant_id, "push.settings_updated",
          entity_type: "web_push_settings",
          entity_id: "1",
          actor: actor,
          detail: %{action: "generate", subject: subject}
        )

        {:ok, push(actor)}

      {:error, %UserError{}} = error ->
        error

      {:error, _} ->
        {:error, database_error()}
    end
  end

  @doc false
  def push_toggle(%Actor{} = actor, %{"enabled" => enabled}) do
    case WebPush.set_enabled(actor, enabled) do
      :ok ->
        Audit.log(actor.tenant_id, "push.settings_updated",
          entity_type: "web_push_settings",
          entity_id: "1",
          actor: actor,
          detail: %{action: "toggle", enabled: enabled}
        )

        {:ok, push(actor)}

      {:error, %UserError{} = error} ->
        {:error,
         APIOperations.with_detail(
           error,
           UserError.new("Bitte zuerst VAPID-Schlüssel erzeugen.", "Please generate VAPID keys first.")
         )}

      {:error, _} ->
        {:error, database_error()}
    end
  end

  # ------------------------------------------------------------------------------------------- Telegram bots

  @doc false
  def bots_list(%Actor{} = actor, _input) do
    context = telegram_context(actor)
    {:ok, Enum.map(context.bots, &bot(&1, context))}
  end

  @doc false
  def bot_get(%Actor{} = actor, %{"id" => id}) do
    context = telegram_context(actor)

    case Enum.find(context.bots, &(&1.id == id)) do
      nil -> {:error, :not_found}
      found -> {:ok, bot(found, context)}
    end
  end

  @doc false
  def bot_create(%Actor{} = actor, input) do
    before = actor |> Admin.bots() |> MapSet.new(& &1.id)

    with :ok <- step_up(actor),
         {:ok, _message, _detail} <- Admin.create_bot(actor, %{"name" => input["name"], "token" => input["token"]}) do
      created(actor, before, &Admin.bots/1, &bot_get/2)
    else
      {:error, %UserError{} = message, detail} -> {:error, APIOperations.with_detail(message, detail)}
      error -> error
    end
  end

  @doc false
  def bot_update(%Actor{} = actor, %{"id" => id} = input) do
    with %{} = current <- Enum.find(Admin.bots(actor), &(&1.id == id)) || {:error, :not_found},
         :ok <- step_up(actor) do
      params = %{
        "botId" => id,
        "name" => input["name"] || current.name,
        "token" => input["token"] || "",
        "enabled" => bit(Map.get(input, "enabled", current.enabled))
      }

      actor |> Admin.update_bot(params) |> then_get(actor, id, &bot_get/2)
    end
  end

  @doc false
  def bot_delete(%Actor{} = actor, %{"id" => id}) do
    with %{} <- Enum.find(Admin.bots(actor), &(&1.id == id)) || {:error, :not_found} do
      actor |> Admin.delete_bot(%{"botId" => id}) |> deleted(id)
    end
  end

  # ------------------------------------------------------------------------------------------- Telegram targets

  @doc false
  def targets_list(%Actor{} = actor, _input) do
    context = telegram_context(actor)
    {:ok, Enum.map(context.targets, &target(&1, context))}
  end

  @doc false
  def target_get(%Actor{} = actor, %{"id" => id}) do
    context = telegram_context(actor)

    case Enum.find(context.targets, &(&1.id == id)) do
      nil -> {:error, :not_found}
      found -> {:ok, target(found, context)}
    end
  end

  @doc false
  def target_create(%Actor{} = actor, input) do
    before = actor |> Admin.targets() |> MapSet.new(& &1.id)

    params = %{
      "botId" => input["botId"],
      "name" => input["name"],
      "chatId" => input["chatId"],
      "allowedUserIds" => Enum.join(input["allowedUserIds"] || [], ","),
      "isDefault" => bit(input["isDefault"])
    }

    with :ok <- step_up(actor),
         {:ok, _message, _detail} <- Admin.create_target(actor, params) do
      created(actor, before, &Admin.targets/1, &target_get/2)
    else
      {:error, %UserError{} = message, detail} -> {:error, APIOperations.with_detail(message, detail)}
      error -> error
    end
  end

  @doc false
  def target_update(%Actor{} = actor, %{"id" => id} = input) do
    with %{} = current <- Enum.find(Admin.targets(actor), &(&1.id == id)) || {:error, :not_found},
         :ok <- step_up(actor) do
      allowed =
        case Map.fetch(input, "allowedUserIds") do
          {:ok, list} -> Enum.join(list || [], ",")
          :error -> current.allowed_user_ids || ""
        end

      params = %{
        "targetId" => id,
        "botId" => input["botId"] || current.bot_id,
        "name" => input["name"] || current.name,
        "chatId" => input["chatId"] || current.chat_id,
        "allowedUserIds" => allowed,
        "isDefault" => bit(Map.get(input, "isDefault", current.is_default)),
        "enabled" => bit(Map.get(input, "enabled", current.enabled))
      }

      actor |> Admin.update_target(params) |> then_get(actor, id, &target_get/2)
    end
  end

  @doc false
  def target_delete(%Actor{} = actor, %{"id" => id}) do
    with %{} <- Enum.find(Admin.targets(actor), &(&1.id == id)) || {:error, :not_found} do
      actor |> Admin.delete_target(%{"targetId" => id}) |> deleted(id)
    end
  end

  @doc false
  def target_test(%Actor{} = actor, %{"id" => id} = input) do
    with %{} <- Enum.find(Admin.targets(actor), &(&1.id == id)) || {:error, :not_found} do
      case Admin.send_test_message(actor, %{"targetId" => id}, input["locale"] || "de") do
        {:ok, _message, _detail} -> {:ok, %{sent: true}}
        {:error, message, detail} -> {:error, APIOperations.with_detail(message, detail)}
      end
    end
  end

  # ------------------------------------------------------------------------------------------- helpers

  defp telegram_context(%Actor{tenant_id: tenant_id} = actor) do
    targets = Admin.targets(actor)
    deliveries = Admin.deliveries_by_target(tenant_id)

    %{
      bots: Admin.bots(actor),
      targets: targets,
      deliveries: deliveries,
      apps: Admin.apps_by_target(tenant_id),
      targets_by_bot: Enum.frequencies_by(targets, & &1.bot_id),
      delivered_by_bot:
        Enum.reduce(targets, %{}, fn t, acc ->
          Map.update(acc, t.bot_id, deliveries[t.id] || 0, &(&1 + (deliveries[t.id] || 0)))
        end)
    }
  end

  defp bot(bot, context) do
    %{
      id: bot.id,
      name: bot.name,
      username: bot.username,
      enabled: bot.enabled,
      token_configured: bot.token_encrypted not in [nil, ""],
      polling_last_ok_at: bot.polling_last_ok_at,
      webhook_configured_at: bot.webhook_configured_at,
      last_error: bot.last_error,
      targets: Map.get(context.targets_by_bot, bot.id, 0),
      delivered_reviews: Map.get(context.delivered_by_bot, bot.id, 0),
      created_at: bot.created_at,
      updated_at: bot.updated_at
    }
  end

  defp target(target, context) do
    %{
      id: target.id,
      bot_id: target.bot_id,
      name: target.name,
      chat_id: target.chat_id,
      allowed_user_ids: String.split(target.allowed_user_ids || "", ",", trim: true),
      is_default: target.is_default,
      enabled: target.enabled,
      delivered_reviews: Map.get(context.deliveries, target.id, 0),
      apps: Map.get(context.apps, target.id, 0),
      created_at: target.created_at,
      updated_at: target.updated_at
    }
  end

  # The admin functions answer with a message only; the new row is the one that was not there before.
  defp created(actor, before, list, get) do
    case actor |> list.() |> Enum.reject(&MapSet.member?(before, &1.id)) |> List.first() do
      nil -> {:error, database_error()}
      row -> with {:ok, data} <- get.(actor, %{"id" => row.id}), do: {:created, data}
    end
  end

  defp then_get({:ok, _message, _detail}, actor, id, get), do: get.(actor, %{"id" => id})
  defp then_get({:error, message, detail}, _actor, _id, _get), do: {:error, APIOperations.with_detail(message, detail)}

  defp deleted({:ok, _message, _detail}, id), do: {:ok, %{id: id, deleted: true}}
  defp deleted({:error, message, detail}, _id), do: {:error, APIOperations.with_detail(message, detail)}

  # Step-up of the web page: a confirmed credential with a manage permission passes (`StepUp.verify/3`).
  defp step_up(actor) do
    case StepUp.verify(actor, %{}, nil) do
      :ok -> :ok
      {:error, %UserError{} = error} -> {:error, {:forbidden, error}}
      {:error, _} -> {:error, :forbidden}
    end
  end

  defp pick(input, key, current, default) do
    case Map.fetch(input, key) do
      {:ok, nil} -> default
      {:ok, value} -> value
      :error -> if is_nil(current), do: default, else: current
    end
  end

  defp bit(true), do: "1"
  defp bit(_), do: "0"

  defp database_error,
    do: UserError.new("Die Datenbankoperation ist fehlgeschlagen.", "The database operation failed.")
end
