defmodule ReviewRelay.Telegram.Admin do
  @moduledoc """
  Telegram bots and target chats for admins (port of src/app/api/telegram/{bots,targets}/*/route.ts).

  * Bot tokens must look like `123456:ABC…` and are checked with `getMe` before they are stored (encrypted).
  * A new token of another bot account restarts polling from offset 0 (own update id sequence).
  * Bots and targets that already delivered reviews cannot be deleted (delivery history, `ON DELETE RESTRICT`);
    deleting a bot removes its targets, deleting a target lets its apps fall back to the default target.
  * Only one target is the default.

  Results are `{:ok, message, detail}` / `{:error, message, detail}` with bilingual `%ReviewRelay.UserError{}` texts.
  """

  import Ecto.Query, only: [from: 2]
  require Ash.Query

  alias ReviewRelay.{Actor, Tenancy, UserError}
  alias ReviewRelay.Notifications.{Feedback, TelegramBot, TelegramTarget}
  alias ReviewRelay.Telegram.API

  @token ~r/^\d+:[A-Za-z0-9_-]{20,}$/

  defp ok(de, en, detail \\ nil), do: {:ok, UserError.new(de, en), detail}
  defp err(de, en, detail \\ nil), do: {:error, UserError.new(de, en), detail}

  defp token_format_error,
    do:
      err(
        "Der Telegram-Bot-Token hat kein gültiges Format.",
        "The Telegram bot token does not have a valid format.",
        UserError.new(
          "Bitte den vollständigen Token direkt aus BotFather kopieren.",
          "Please copy the complete token directly from BotFather."
        )
      )

  defp failure(error, context) do
    %{message: message, detail: detail} =
      error |> ReviewRelay.Telegram.Handler.telegram_error() |> Feedback.friendly(context)

    {:error, message, detail}
  end

  defp database_error, do: err("Die Datenbankoperation ist fehlgeschlagen.", "The database operation failed.")

  # ------------------------------------------------------------------------------------------- bots

  @doc "Bots (newest first)."
  def bots(%Actor{} = actor),
    do: TelegramBot |> Ash.Query.sort(created_at: :desc) |> Ash.read!(Tenancy.opts(actor))

  @doc "Targets (newest first)."
  def targets(%Actor{} = actor),
    do: TelegramTarget |> Ash.Query.sort(created_at: :desc) |> Ash.read!(Tenancy.opts(actor))

  @doc "Number of review deliveries per target id."
  def deliveries_by_target(tenant_id) do
    ReviewRelay.Repo.all(
      from(d in "review_deliveries", group_by: d.target_id, select: {d.target_id, count(d.id)}),
      prefix: Tenancy.prefix(tenant_id)
    )
    |> Map.new()
  end

  @doc "Number of apps per assigned target id."
  def apps_by_target(tenant_id) do
    ReviewRelay.Repo.all(
      from(a in "apps",
        where: not is_nil(a.telegram_target_id),
        group_by: a.telegram_target_id,
        select: {a.telegram_target_id, count(a.id)}
      ),
      prefix: Tenancy.prefix(tenant_id)
    )
    |> Map.new()
  end

  def create_bot(%Actor{tenant_id: tenant_id} = actor, params) do
    name = params |> text("name")
    token = params |> text("token")

    cond do
      name == "" ->
        err("Bitte einen Namen für den Telegram-Bot eingeben.", "Please enter a name for the Telegram bot.")

      token == "" ->
        err("Der Telegram-Bot-Token fehlt.", "The Telegram bot token is missing.")

      not Regex.match?(@token, token) ->
        token_format_error()

      true ->
        case API.get_me(token) do
          {:ok, identity} ->
            username = blank_nil(identity["username"])

            TelegramBot
            |> Ash.Changeset.for_create(
              :register,
              %{name: name, username: username, enabled: true, token: token},
              Tenancy.opts(actor)
            )
            |> Ash.create()
            |> case do
              {:ok, bot} ->
                ReviewRelay.Audit.log(tenant_id, "telegram.bot_created",
                  entity_type: "telegram_bot",
                  entity_id: bot.id,
                  actor: actor
                )

                label = if username, do: "@#{username}", else: name

                ok(
                  "Telegram-Bot #{label} wurde erfolgreich verbunden.",
                  "Telegram bot #{label} was connected successfully."
                )

              {:error, _} ->
                database_error()
            end

          {:error, error} ->
            failure(error, :telegram)
        end
    end
  end

  def update_bot(%Actor{tenant_id: tenant_id} = actor, params) do
    name = params |> text("name") |> String.slice(0, 100)
    token = params |> text("token")
    enabled = param(params, "enabled") == "1"

    with {:bot, %TelegramBot{} = bot} <- {:bot, get(TelegramBot, actor, param(params, "botId"))},
         :ok <- if(name == "", do: :no_name, else: :ok),
         :ok <- if(token != "" and not Regex.match?(@token, token), do: :bad_token, else: :ok),
         {:ok, token_fields} <- token_fields(tenant_id, bot, token),
         {:ok, _} <-
           bot
           |> Ash.Changeset.for_update(
             :edit,
             Map.merge(%{name: name, enabled: enabled}, token_fields),
             Tenancy.opts(actor)
           )
           |> Ash.update() do
      ReviewRelay.Audit.log(tenant_id, "telegram.bot_updated",
        entity_type: "telegram_bot",
        entity_id: bot.id,
        actor: actor,
        detail: %{name: name, enabled: enabled, tokenReplaced: token != ""}
      )

      cond do
        token != "" ->
          ok(
            "Telegram-Bot „#{name}“ wurde mit neuem Token gespeichert.",
            "Telegram bot “#{name}” was saved with the new token."
          )

        not enabled and bot.enabled ->
          ok("Telegram-Bot „#{name}“ wurde deaktiviert.", "Telegram bot “#{name}” was disabled.")

        true ->
          ok("Telegram-Bot „#{name}“ wurde gespeichert.", "Telegram bot “#{name}” was saved.")
      end
    else
      {:bot, _} -> err("Der Telegram-Bot wurde nicht gefunden.", "The Telegram bot was not found.")
      :no_name -> err("Bitte einen Namen für den Telegram-Bot eingeben.", "Please enter a name for the Telegram bot.")
      :bad_token -> token_format_error()
      {:telegram, error} -> failure(error, :telegram)
      {:error, _} -> database_error()
    end
  end

  # Blank keeps the stored token. Another bot account has its own update_id sequence: polling starts from scratch.
  defp token_fields(_tenant_id, _bot, ""), do: {:ok, %{}}

  defp token_fields(tenant_id, bot, token) do
    case API.get_me(token) do
      {:ok, identity} ->
        previous =
          case ReviewRelay.Crypto.decrypt_secret(tenant_id, bot.token_encrypted) do
            {:ok, plain} -> plain |> String.split(":") |> hd()
            _ -> ""
          end

        same_account = previous == token |> String.split(":") |> hd()
        fields = %{token: token, username: blank_nil(identity["username"]), last_error: nil}

        {:ok,
         if(same_account,
           do: fields,
           else: Map.merge(fields, %{update_offset: 0, polling_last_ok_at: nil, webhook_configured_at: nil})
         )}

      {:error, error} ->
        {:telegram, error}
    end
  end

  def delete_bot(%Actor{tenant_id: tenant_id} = actor, params) do
    case get(TelegramBot, actor, param(params, "botId")) do
      nil ->
        err("Der Telegram-Bot wurde nicht gefunden.", "The Telegram bot was not found.")

      bot ->
        target_ids =
          TelegramTarget |> Ash.Query.filter(bot_id == ^bot.id) |> Ash.read!(Tenancy.opts(actor)) |> Enum.map(& &1.id)

        deliveries = tenant_id |> deliveries_by_target() |> Map.take(target_ids) |> Map.values() |> Enum.sum()

        if deliveries > 0 do
          err(
            "„#{bot.name}“ hat bereits #{deliveries} Review(s) zugestellt und kann nicht gelöscht werden.",
            "“#{bot.name}” has already delivered #{deliveries} review(s) and cannot be deleted.",
            UserError.new(
              "Deaktiviere den Bot stattdessen – der Zustellverlauf der Reviews bleibt so erhalten.",
              "Disable the bot instead – this keeps the reviews’ delivery history."
            )
          )
        else
          case Ash.destroy(bot, Tenancy.opts(actor, action: :remove)) do
            :ok ->
              count = length(target_ids)

              ReviewRelay.Audit.log(tenant_id, "telegram.bot_deleted",
                entity_type: "telegram_bot",
                entity_id: bot.id,
                actor: actor,
                detail: %{name: bot.name, username: bot.username, targetsDeleted: count}
              )

              suffix_de = if count > 0, do: " (inkl. #{count} Ziel(e))", else: ""
              suffix_en = if count > 0, do: " (including #{count} target(s))", else: ""

              ok(
                "Telegram-Bot „#{bot.name}“ wurde gelöscht#{suffix_de}.",
                "Telegram bot “#{bot.name}” was deleted#{suffix_en}."
              )

            {:error, _} ->
              database_error()
          end
        end
    end
  end

  # ------------------------------------------------------------------------------------------- targets

  # The TS update route has no "select a bot" / "chat ID is missing" messages: there a blank bot is "not found" and a
  # blank chat ID "invalid".
  defp target_fields(actor, params, mode \\ :create) do
    bot_id = param(params, "botId")
    name = params |> text("name") |> String.slice(0, 100)
    chat_id = text(params, "chatId")

    allowed =
      params
      |> param("allowedUserIds")
      |> to_string()
      |> String.split(",")
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))

    cond do
      mode == :create and bot_id in [nil, ""] ->
        err("Bitte einen Telegram-Bot auswählen.", "Please select a Telegram bot.")

      bot_id in [nil, ""] or is_nil(get(TelegramBot, actor, bot_id)) ->
        err("Der ausgewählte Telegram-Bot wurde nicht gefunden.", "The selected Telegram bot was not found.")

      name == "" ->
        err("Bitte einen Namen für das Telegram-Ziel eingeben.", "Please enter a name for the Telegram target.")

      mode == :create and chat_id == "" ->
        err("Die Telegram-Chat-ID fehlt.", "The Telegram chat ID is missing.")

      not Regex.match?(~r/^-?\d+$/, chat_id) ->
        err(
          "Die Telegram-Chat-ID ist ungültig.",
          "The Telegram chat ID is invalid.",
          UserError.new(
            "Chat-IDs bestehen nur aus Ziffern; Gruppen-IDs sind üblicherweise negativ.",
            "Chat IDs consist of digits only; group IDs are usually negative."
          )
        )

      Enum.any?(allowed, &(not Regex.match?(~r/^\d+$/, &1))) ->
        err(
          "Mindestens eine erlaubte Telegram-User-ID ist ungültig.",
          "At least one allowed Telegram user ID is invalid.",
          UserError.new(
            "Mehrere User-IDs bitte als durch Kommas getrennte Zahlen angeben.",
            "Please enter multiple user IDs as comma-separated numbers."
          )
        )

      true ->
        {:ok,
         %{
           bot_id: bot_id,
           name: name,
           chat_id: chat_id,
           allowed_user_ids: allowed |> Enum.uniq() |> Enum.join(",") |> blank_nil(),
           is_default: param(params, "isDefault") == "1"
         }}
    end
  end

  defp duplicate_target,
    do:
      err(
        "Dieses Telegram-Ziel ist bereits vorhanden.",
        "This Telegram target already exists.",
        UserError.new(
          "Für denselben Bot und dieselbe Chat-ID kann nur ein Ziel angelegt werden.",
          "Only one target can be created for the same bot and chat ID."
        )
      )

  defp duplicate?(actor, bot_id, chat_id, except_id) do
    TelegramTarget
    |> Ash.Query.filter(bot_id == ^bot_id and chat_id == ^chat_id)
    |> Ash.read!(Tenancy.opts(actor))
    |> Enum.any?(&(&1.id != except_id))
  end

  defp clear_default(actor, except_id) do
    TelegramTarget
    |> Ash.Query.filter(is_default == true)
    |> Ash.read!(Tenancy.opts(actor))
    |> Enum.reject(&(&1.id == except_id))
    |> Enum.each(fn target ->
      target
      |> Ash.Changeset.for_update(:edit, %{is_default: false})
      |> Ash.update!(Tenancy.opts(actor, return_notifications?: true))
    end)
  end

  def create_target(%Actor{tenant_id: tenant_id} = actor, params) do
    with {:ok, fields} <- target_fields(actor, params),
         false <- duplicate?(actor, fields.bot_id, fields.chat_id, nil) do
      safe_transaction(fn ->
        if fields.is_default, do: clear_default(actor, nil)

        {target, _notifications} =
          TelegramTarget
          |> Ash.Changeset.for_create(:register, Map.put(fields, :enabled, true))
          |> Ash.create!(Tenancy.opts(actor, return_notifications?: true))

        target
      end)
      |> case do
        {:ok, target} ->
          ReviewRelay.Audit.log(tenant_id, "telegram.target_created",
            entity_type: "telegram_target",
            entity_id: target.id,
            actor: actor
          )

          ok("Telegram-Ziel „#{fields.name}“ wurde gespeichert.", "Telegram target “#{fields.name}” was saved.")

        {:error, _} ->
          duplicate_target()
      end
    else
      true -> duplicate_target()
      error -> error
    end
  end

  def update_target(%Actor{tenant_id: tenant_id} = actor, params) do
    with {:target, %TelegramTarget{} = target} <- {:target, get(TelegramTarget, actor, param(params, "targetId"))},
         {:ok, fields} <- target_fields(actor, params, :update),
         false <- duplicate?(actor, fields.bot_id, fields.chat_id, target.id),
         enabled = param(params, "enabled") == "1",
         {:ok, _} <-
           safe_transaction(fn ->
             if fields.is_default, do: clear_default(actor, target.id)

             target
             |> Ash.Changeset.for_update(:edit, Map.put(fields, :enabled, enabled))
             |> Ash.update!(Tenancy.opts(actor, return_notifications?: true))
           end) do
      ReviewRelay.Audit.log(tenant_id, "telegram.target_updated",
        entity_type: "telegram_target",
        entity_id: target.id,
        actor: actor,
        detail: fields |> Map.put(:enabled, enabled) |> camelize()
      )

      detail =
        if target.is_default and not fields.is_default,
          do:
            UserError.new(
              "Es ist jetzt kein Standardziel mehr gesetzt. Apps ohne eigenes Ziel erhalten keine Telegram-Benachrichtigungen.",
              "No default target is set any more. Apps without their own target get no Telegram notifications."
            )

      ok("Telegram-Ziel „#{fields.name}“ wurde gespeichert.", "Telegram target “#{fields.name}” was saved.", detail)
    else
      {:target, _} -> err("Das Telegram-Ziel wurde nicht gefunden.", "The Telegram target was not found.")
      true -> duplicate_target()
      {:error, %UserError{}, _detail} = error -> error
      # a concurrent duplicate (unique index) or another write error: a message instead of a crashed page
      {:error, _} -> duplicate_target()
    end
  end

  # Repo.transaction that turns a raised write error into `{:error, exception}` (Ash.*! inside).
  defp safe_transaction(fun) do
    ReviewRelay.Repo.transaction(fun)
  rescue
    error -> {:error, error}
  end

  defp camelize(fields) do
    %{
      botId: fields.bot_id,
      name: fields.name,
      chatId: fields.chat_id,
      allowedUserIds: fields.allowed_user_ids,
      isDefault: fields.is_default,
      enabled: fields.enabled
    }
  end

  def delete_target(%Actor{tenant_id: tenant_id} = actor, params) do
    case get(TelegramTarget, actor, param(params, "targetId")) do
      nil ->
        err("Das Telegram-Ziel wurde nicht gefunden.", "The Telegram target was not found.")

      target ->
        deliveries = tenant_id |> deliveries_by_target() |> Map.get(target.id, 0)
        apps = tenant_id |> apps_by_target() |> Map.get(target.id, 0)

        cond do
          deliveries > 0 ->
            err(
              "„#{target.name}“ hat bereits #{deliveries} Review(s) erhalten und kann nicht gelöscht werden.",
              "“#{target.name}” has already received #{deliveries} review(s) and cannot be deleted.",
              UserError.new(
                "Deaktiviere das Ziel stattdessen – der Zustellverlauf der Reviews bleibt so erhalten.",
                "Disable the target instead – this keeps the reviews’ delivery history."
              )
            )

          Ash.destroy(target, Tenancy.opts(actor, action: :remove)) == :ok ->
            ReviewRelay.Audit.log(tenant_id, "telegram.target_deleted",
              entity_type: "telegram_target",
              entity_id: target.id,
              actor: actor,
              detail: %{name: target.name, chatId: target.chat_id, wasDefault: target.is_default, appsReset: apps}
            )

            detail =
              if apps > 0,
                do:
                  UserError.new(
                    "#{apps} App(s) nutzen jetzt das Standardziel.",
                    "#{apps} app(s) now use the default target."
                  )

            ok(
              "Telegram-Ziel „#{target.name}“ wurde gelöscht.",
              "Telegram target “#{target.name}” was deleted.",
              detail
            )

          true ->
            database_error()
        end
    end
  end

  @doc """
  Sends a test message to a target chat so admins can check bot, chat id and permissions without waiting for a
  review. `locale` ("de"/"en") is the language of the message. Disabled targets and bots are refused, because
  they would not receive reviews either.
  """
  def send_test_message(%Actor{tenant_id: tenant_id} = actor, params, locale \\ "de") do
    target = get(TelegramTarget, actor, param(params, "targetId"))
    bot = target && get(TelegramBot, actor, target.bot_id)

    cond do
      is_nil(target) ->
        err("Das Telegram-Ziel wurde nicht gefunden.", "The Telegram target was not found.")

      not target.enabled ->
        err(
          "„#{target.name}“ ist deaktiviert und erhält keine Nachrichten.",
          "“#{target.name}” is disabled and receives no messages.",
          UserError.new(
            "Aktiviere das Ziel und speichere es, dann teste erneut.",
            "Enable and save the target, then test again."
          )
        )

      is_nil(bot) ->
        err("Der Telegram-Bot dieses Ziels wurde nicht gefunden.", "The Telegram bot of this target was not found.")

      not bot.enabled ->
        err(
          "Der Telegram-Bot „#{bot.name}“ ist deaktiviert.",
          "The Telegram bot “#{bot.name}” is disabled.",
          UserError.new("Deaktivierte Bots senden keine Nachrichten.", "Disabled bots send no messages.")
        )

      true ->
        case API.send_message(tenant_id, bot, target.chat_id, test_message_text(target, locale)) do
          {:ok, _} ->
            ReviewRelay.Audit.log(tenant_id, "telegram.target_test_sent",
              entity_type: "telegram_target",
              entity_id: target.id,
              actor: actor,
              detail: %{name: target.name, chatId: target.chat_id, botId: bot.id}
            )

            ok(
              "Testnachricht an „#{target.name}“ wurde gesendet.",
              "Test message to “#{target.name}” was sent.",
              UserError.new(
                "Prüfe den Chat in Telegram. Kommt nichts an, stimmt meist die Chat-ID nicht oder der Bot ist nicht Mitglied.",
                "Check the chat in Telegram. If nothing arrives, the chat ID is usually wrong or the bot is not a member."
              )
            )

          {:error, error} ->
            failure(error, :telegram)
        end
    end
  end

  defp test_message_text(target, "en") do
    Enum.join(
      [
        "<b>✅ ReviewRelay test message</b>",
        "",
        "The target “#{API.escape(target.name)}” is set up correctly. New reviews are sent to this chat.",
        "",
        "Send /status to check whether you may act on reviews here."
      ],
      "\n"
    )
  end

  defp test_message_text(target, _locale) do
    Enum.join(
      [
        "<b>✅ ReviewRelay-Testnachricht</b>",
        "",
        "Das Ziel „#{API.escape(target.name)}“ ist richtig eingerichtet. Neue Bewertungen werden in diesen Chat gesendet.",
        "",
        "Sende /status, um zu prüfen, ob du hier Bewertungen bearbeiten darfst."
      ],
      "\n"
    )
  end

  # ------------------------------------------------------------------------------------------- helpers

  defp get(resource, %Actor{} = actor, id) when is_binary(id) and id != "" do
    case Ash.get(resource, id, Tenancy.opts(actor, not_found_error?: false)) do
      {:ok, record} -> record
      _ -> nil
    end
  end

  defp get(_resource, _actor, _id), do: nil

  defp param(params, key), do: Map.get(params, key)
  defp text(params, key), do: params |> param(key) |> to_string() |> String.trim()
  defp blank_nil(value) when value in [nil, ""], do: nil
  defp blank_nil(value), do: value
end
