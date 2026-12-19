defmodule MetriOwl.Support.Push do
  @moduledoc """
  Push notifications to the users of the apps (area `support`, group 8 of `add-in-app-support`) over APNs and FCM.
  Push is optional: support and announcements work completely without it, and without a credential of the app or a
  token of the installation nothing is attempted and no error is produced.

  ## Tokens (app endpoints `PUT|DELETE /api/v0/support/push-token`)

  `put_token/3` stores the token of an installation (`provider` `apns` or `fcm`, `environment` `production` or
  `sandbox`, encrypted with `MetriOwl.Crypto.encrypt_secret/2`); at most one token per installation, a new one replaces
  the old. `announcements: true|false` records whether the user allowed pushes for announcements.
  `delete_token/2` removes the token and the opt-in. Blocked installations get the same answers as everybody else.

  ## What is sent

  * **A reply of the team** (`enqueue_reply/3`, called after the reply was saved): a push with the title "New reply",
    a short preview and the id of the conversation (`conversation_id`), in the language of the device (German for
    `de…`, else English). The badge (APNs) resp. `unread` (FCM data) is the number of unread replies of the
    installation, the same number `GET /state` reports. Internal notes, hidden content and blocked installations
    never produce a push.
  * **An announcement** (`enqueue_announcement/2`, called when it is published) only when its `push` option is on and
    only to installations that allowed push for announcements, match the audience and have not seen it yet. Once per
    announcement (`push_sent_at`); a start in the future delays the fan-out until then. Blocked installations get
    announcements like all others.

  ## Delivery

  Jobs of `MetriOwl.Workers.SupportPush` in the queue `delivery` (`tenant_id` in the args, the tenant is checked first,
  at most 5 attempts with backoff). Provider answers: success; an invalid token (APNs `410` / `BadDeviceToken`, FCM
  `UNREGISTERED`) removes the token, and nothing is sent to that installation any more; a refused credential sets the
  warning at the credential (`MetriOwl.Support.PushCredentials.mark_rejected/3`, visible in the settings) and is not
  repeated; busy or unreachable providers are retried. Nothing of a provider's answer, no token and no secret appears
  in logs, errors or the audit log.
  """

  require Ash.Query
  require Logger

  use Gettext, backend: MetriOwlWeb.Gettext

  alias MetriOwl.{Crypto, Tenancy}
  alias MetriOwl.Insights.SQL

  alias MetriOwl.Support.{
    Announcement,
    Announcements,
    Conversation,
    Message,
    PushCredentials,
    PushToken,
    State,
    SupportInstallation
  }

  alias MetriOwl.Support.Push.{APNs, FCM}
  alias MetriOwl.Workers.SupportPush

  @providers ~w(apns fcm)
  @environments ~w(production sandbox)
  @apns_token ~r/^[0-9A-Fa-f]{32,200}$/
  @fcm_token ~r/^[A-Za-z0-9_:\-.]{20,4096}$/
  @preview 140
  @batch 500

  # ------------------------------------------------------------------------------------------------ tokens

  @doc """
  Stores the push token of an installation. `params` (string keys): `provider`, `token`, `environment`
  (default `production`), optional `announcements`. `{:ok, 200, body}` or `{:error, :invalid_push_token}`.
  """
  @spec put_token(String.t(), SupportInstallation.t(), map()) :: {:ok, 200, map()} | {:error, :invalid_push_token}
  def put_token(tenant_id, %SupportInstallation{} = installation, params) when is_map(params) do
    with {:ok, provider} <- provider(params["provider"]),
         {:ok, token} <- token(provider, params["token"]),
         {:ok, environment} <- environment(provider, params["environment"]) do
      store(tenant_id, installation, provider, environment, token)
      opt_in = set_opt_in(tenant_id, installation, params)
      {:ok, 200, %{provider: provider, environment: environment, announcements: opt_in}}
    end
  end

  defp provider(value) when value in @providers, do: {:ok, value}
  defp provider(_), do: {:error, :invalid_push_token}

  defp token("apns", value) when is_binary(value) do
    trimmed = String.trim(value)
    if Regex.match?(@apns_token, trimmed), do: {:ok, String.downcase(trimmed)}, else: {:error, :invalid_push_token}
  end

  defp token("fcm", value) when is_binary(value) do
    trimmed = String.trim(value)
    if Regex.match?(@fcm_token, trimmed), do: {:ok, trimmed}, else: {:error, :invalid_push_token}
  end

  defp token(_provider, _value), do: {:error, :invalid_push_token}

  defp environment("fcm", _value), do: {:ok, "production"}
  defp environment(_provider, value) when value in [nil, ""], do: {:ok, "production"}
  defp environment(_provider, value) when value in @environments, do: {:ok, value}
  defp environment(_provider, _value), do: {:error, :invalid_push_token}

  defp store(tenant_id, installation, provider, environment, token) do
    opts = Tenancy.system_opts(tenant_id)

    attrs = %{
      provider: provider,
      environment: environment,
      token_encrypted: Crypto.encrypt_secret(tenant_id, token)
    }

    case token_row(tenant_id, installation.id) do
      nil ->
        case Ash.create(
               PushToken,
               Map.merge(attrs, %{app_id: installation.app_id, installation_ref: installation.id}),
               opts
             ) do
          {:ok, _} -> :ok
          # Two registrations at once: the other one won, replace it.
          {:error, _} -> replace(tenant_id, installation.id, attrs)
        end

      row ->
        row |> Ash.Changeset.for_update(:update, attrs, opts) |> Ash.update!()
        :ok
    end
  end

  defp replace(tenant_id, installation_ref, attrs) do
    case token_row(tenant_id, installation_ref) do
      nil -> :ok
      row -> row |> Ash.Changeset.for_update(:update, attrs, Tenancy.system_opts(tenant_id)) |> Ash.update!()
    end

    :ok
  end

  defp set_opt_in(tenant_id, installation, params) do
    if Map.has_key?(params, "announcements") do
      value = params["announcements"] in [true, "true", "1", 1, "on"]

      if value != installation.announcement_push_opt_in do
        installation
        |> Ash.Changeset.for_update(:update, %{announcement_push_opt_in: value}, Tenancy.system_opts(tenant_id))
        |> Ash.update!()
      end

      value
    else
      installation.announcement_push_opt_in
    end
  end

  @doc "Removes the push token of an installation and its opt-in for announcements."
  @spec delete_token(String.t(), SupportInstallation.t()) :: :ok
  def delete_token(tenant_id, %SupportInstallation{} = installation) do
    case token_row(tenant_id, installation.id) do
      nil -> :ok
      row -> Ash.destroy!(row, Tenancy.system_opts(tenant_id))
    end

    if installation.announcement_push_opt_in do
      installation
      |> Ash.Changeset.for_update(:update, %{announcement_push_opt_in: false}, Tenancy.system_opts(tenant_id))
      |> Ash.update!()
    end

    :ok
  end

  defp token_row(tenant_id, installation_ref) do
    PushToken
    |> Ash.Query.filter(installation_ref == ^installation_ref)
    |> Ash.read_one!(Tenancy.system_opts(tenant_id))
  end

  # ------------------------------------------------------------------------------------------------ enqueue

  @doc """
  Queues the push for a reply of the team (after it was saved). Does nothing for GitHub conversations (no app user to
  reach), internal notes, hidden content,
  blocked installations, apps without a credential for the token's provider and installations without a token.
  """
  @spec enqueue_reply(String.t(), Conversation.t(), Message.t()) :: :ok
  def enqueue_reply(tenant_id, %Conversation{} = conversation, %Message{} = message) do
    if message.internal or message.hidden or conversation.hidden or message.author_kind == "user" or
         conversation.channel != "in_app" do
      :ok
    else
      case reachable(tenant_id, conversation.installation_ref, conversation.app_id) do
        {:ok, _installation, _token} ->
          insert(SupportPush.new(%{tenant_id: tenant_id, kind: "reply", message_id: message.id}))

        _ ->
          :ok
      end
    end
  rescue
    exception ->
      Logger.error("[support] push enqueue failed: #{inspect(exception.__struct__)}")
      :ok
  end

  @doc """
  Queues the push of an announcement when it has the push option, was not sent yet and is published. A future start
  delays the job until then.
  """
  @spec enqueue_announcement(String.t(), Announcement.t()) :: :ok
  def enqueue_announcement(tenant_id, %Announcement{push: true, status: "published", push_sent_at: nil} = announcement) do
    job = %{tenant_id: tenant_id, kind: "announcement", announcement_id: announcement.id}

    job =
      case announcement.starts_at do
        %DateTime{} = at ->
          if DateTime.compare(at, DateTime.utc_now()) == :gt,
            do: SupportPush.new(job, scheduled_at: at),
            else: SupportPush.new(job)

        _ ->
          SupportPush.new(job)
      end

    insert(job)
  rescue
    exception ->
      Logger.error("[support] push enqueue failed: #{inspect(exception.__struct__)}")
      :ok
  end

  def enqueue_announcement(_tenant_id, _announcement), do: :ok

  defp insert(changeset) do
    case Oban.insert(changeset) do
      {:ok, _job} -> :ok
      {:error, _} -> :ok
    end
  end

  # The installation (not blocked for replies is checked by the caller), its token and a credential of its provider.
  defp reachable(tenant_id, installation_ref, app_id) do
    with %SupportInstallation{} = installation <- installation(tenant_id, installation_ref),
         true <- installation.app_id == app_id,
         %PushToken{} = token <- token_row(tenant_id, installation_ref),
         true <- PushCredentials.configured?(tenant_id, app_id, token.provider) do
      {:ok, installation, token}
    else
      _ -> :none
    end
  end

  defp installation(tenant_id, id) do
    SupportInstallation |> Ash.Query.filter(id == ^id) |> Ash.read_one!(Tenancy.system_opts(tenant_id))
  end

  # ------------------------------------------------------------------------------------------------ deliver: reply

  @doc "Job `reply`: sends the push of a team message. `:ok` or `{:error, :retry}`."
  @spec deliver_reply(String.t(), String.t()) :: :ok | {:error, :retry}
  def deliver_reply(tenant_id, message_id) do
    with %Message{internal: false, hidden: false} = message <- hidden_read(Message, tenant_id, message_id),
         true <- message.author_kind != "user",
         %Conversation{hidden: false} = conversation <- hidden_read(Conversation, tenant_id, message.conversation_id),
         {:ok, installation, token} <- reachable(tenant_id, conversation.installation_ref, conversation.app_id),
         true <- is_nil(installation.blocked_at) do
      notification =
        in_locale(installation, fn ->
          %{
            title: dgettext("support", "New reply"),
            body: reply_preview(message.body),
            data: %{"type" => "reply", "conversation_id" => conversation.id},
            badge: State.unread_count(tenant_id, installation.id)
          }
        end)

      send_notification(tenant_id, installation, token, notification)
    else
      _ -> :ok
    end
  end

  defp hidden_read(resource, tenant_id, id) do
    resource
    |> Ash.Query.for_read(:read, %{include_hidden: true}, Tenancy.system_opts(tenant_id))
    |> Ash.Query.filter(id == ^id)
    |> Ash.read_one!()
  end

  defp reply_preview(body) do
    text = body |> to_string() |> String.replace(~r/\s+/, " ") |> String.trim()
    if text == "", do: dgettext("support", "Sent you an image."), else: String.slice(text, 0, @preview)
  end

  # ------------------------------------------------------------------------------------------------ deliver: announcements

  @doc """
  Job `announcement`: fans the push of an announcement out to one job per installation. Claims the announcement with
  `push_sent_at` first, so it is sent once even if the job runs twice. `:ok`, `{:snooze, seconds}` (start not reached).
  """
  @spec fan_out_announcement(String.t(), String.t()) :: :ok | {:snooze, pos_integer()}
  def fan_out_announcement(tenant_id, announcement_id) do
    now = DateTime.utc_now()

    case announcement(tenant_id, announcement_id) do
      %Announcement{push: true, status: "published", push_sent_at: nil} = announcement ->
        cond do
          announcement.starts_at && DateTime.compare(announcement.starts_at, now) == :gt ->
            {:snooze, max(DateTime.diff(announcement.starts_at, now) + 1, 5)}

          announcement.ends_at && DateTime.compare(announcement.ends_at, now) != :gt ->
            :ok

          claim(tenant_id, announcement.id, now) ->
            fan_out(tenant_id, announcement, "")
            :ok

          true ->
            :ok
        end

      _ ->
        :ok
    end
  end

  defp claim(tenant_id, id, now) do
    SQL.run(tenant_id, fn ->
      MetriOwl.Repo.query!(
        "UPDATE support_announcements SET push_sent_at = $2 WHERE id = $1 AND push_sent_at IS NULL RETURNING id",
        [id, now]
      )
      |> SQL.rows()
      |> Kernel.!=([])
    end)
  end

  defp fan_out(tenant_id, announcement, after_id) do
    rows =
      SQL.run(tenant_id, fn ->
        MetriOwl.Repo.query!(
          """
          SELECT i.id, i.app_id, i.installation_id, i.platform, i.locale FROM support_installations i
          JOIN support_push_tokens t ON t.installation_ref = i.id
          WHERE i.app_id = $1 AND i.announcement_push_opt_in AND i.id > $2
            AND NOT EXISTS (
              SELECT 1 FROM support_announcement_receipts r
              WHERE r.announcement_id = $3 AND r.installation_ref = i.id AND r.shown_at IS NOT NULL
            )
          ORDER BY i.id LIMIT $4
          """,
          [announcement.app_id, after_id, announcement.id, @batch]
        )
        |> SQL.rows()
      end)

    jobs =
      for row <- rows,
          installation = %{
            app_id: row["app_id"],
            installation_id: row["installation_id"],
            platform: row["platform"],
            locale: row["locale"]
          },
          Announcements.matches?(tenant_id, installation, announcement) do
        SupportPush.new(%{
          tenant_id: tenant_id,
          kind: "announcement_to",
          announcement_id: announcement.id,
          installation_ref: row["id"]
        })
      end

    if jobs != [], do: Oban.insert_all(jobs)

    case List.last(rows) do
      last when length(rows) == @batch -> fan_out(tenant_id, announcement, last["id"])
      _ -> :ok
    end
  end

  @doc "Job `announcement_to`: sends the push of an announcement to one installation. `:ok` or `{:error, :retry}`."
  @spec deliver_announcement(String.t(), String.t(), String.t()) :: :ok | {:error, :retry}
  def deliver_announcement(tenant_id, announcement_id, installation_ref) do
    now = DateTime.utc_now()

    with %Announcement{status: "published", push: true} = announcement <- announcement(tenant_id, announcement_id),
         true <- in_window?(announcement, now),
         %SupportInstallation{announcement_push_opt_in: true} = installation <-
           installation(tenant_id, installation_ref),
         true <- installation.app_id == announcement.app_id,
         false <- shown?(tenant_id, announcement.id, installation.id),
         %PushToken{} = token <- token_row(tenant_id, installation.id),
         true <- PushCredentials.configured?(tenant_id, announcement.app_id, token.provider) do
      language = Announcements.language(nil, installation)
      {_used, entry} = Announcements.text_for(announcement, language)

      notification = %{
        title: entry["title"],
        body: plain(entry["body"]),
        data: %{"type" => "announcement", "announcement_id" => announcement.id},
        badge: nil
      }

      send_notification(tenant_id, installation, token, notification)
    else
      _ -> :ok
    end
  end

  defp in_window?(announcement, now) do
    (is_nil(announcement.starts_at) or DateTime.compare(announcement.starts_at, now) != :gt) and
      (is_nil(announcement.ends_at) or DateTime.compare(announcement.ends_at, now) == :gt)
  end

  defp shown?(tenant_id, announcement_id, installation_ref) do
    SQL.run(tenant_id, fn ->
      MetriOwl.Repo.query!(
        "SELECT 1 FROM support_announcement_receipts WHERE announcement_id = $1 AND installation_ref = $2 AND shown_at IS NOT NULL",
        [announcement_id, installation_ref]
      )
      |> SQL.rows()
      |> Kernel.!=([])
    end)
  end

  defp announcement(tenant_id, id) do
    Announcement |> Ash.Query.filter(id == ^id) |> Ash.read_one!(Tenancy.system_opts(tenant_id))
  end

  # Markdown to a short plain preview.
  defp plain(markdown) do
    markdown
    |> to_string()
    |> String.replace(~r/!?\[([^\]]*)\]\([^)]*\)/, "\\1")
    |> String.replace(~r/[*_`#>~]+/, "")
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
    |> String.slice(0, @preview)
  end

  # ------------------------------------------------------------------------------------------------ sending

  defp in_locale(installation, fun) do
    Gettext.with_locale(MetriOwlWeb.Gettext, locale(installation), fun)
  end

  defp locale(%{locale: locale}) when is_binary(locale) do
    if locale |> String.trim() |> String.downcase() |> String.starts_with?("de"), do: "de", else: "en"
  end

  defp locale(_), do: "en"

  # Sends through the client of the token's provider and acts on the answer.
  defp send_notification(tenant_id, installation, token, notification) do
    with {:ok, credential} <- PushCredentials.runtime(tenant_id, installation.app_id, token.provider),
         plain when is_binary(plain) <- Crypto.decrypt_secret_or_nil(tenant_id, token.token_encrypted) do
      outcome =
        case token.provider do
          "apns" -> APNs.deliver(credential, plain, token.environment, notification)
          "fcm" -> FCM.deliver(credential, plain, notification)
        end

      handle(outcome, tenant_id, installation, token)
    else
      :none -> :ok
      nil -> drop_token(tenant_id, token)
    end
  end

  defp handle(:ok, tenant_id, installation, token) do
    PushCredentials.mark_verified(tenant_id, installation.app_id, token.provider)
    :ok
  end

  defp handle(:unregistered, tenant_id, _installation, token), do: drop_token(tenant_id, token)

  defp handle(:rejected, tenant_id, installation, token) do
    PushCredentials.mark_rejected(tenant_id, installation.app_id, token.provider)
    :ok
  end

  defp handle({:retry, _reason}, _tenant_id, _installation, _token), do: {:error, :retry}
  defp handle(:failed, _tenant_id, _installation, _token), do: :ok

  defp drop_token(tenant_id, token) do
    Ash.destroy!(token, Tenancy.system_opts(tenant_id))
    :ok
  rescue
    _ -> :ok
  end
end
