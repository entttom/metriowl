defmodule MetriOwl.Support.State do
  @moduledoc """
  `GET /api/v0/support/state`: what the SDK polls (at start, in the foreground and while the chat is open): the number
  of unread replies of the team, the conversations with new replies (short preview), the expected response time and
  the away text of the app in the device language, the SDK switches and the due announcement (at most one, see below).

  **ETag / 304:** the tag is a hash of a cheap aggregate (one indexed query per table: number of conversations of the
  installation, newest change, newest team message, newest read mark, newest change of the app settings) plus the
  language and the layout version. An unchanged state costs this aggregate and no JSON. Every change that matters
  (new team message, read mark, status or assignee change, settings) touches one of these timestamps, because the
  team side always updates the conversation row.

  **Announcements:** `announcements` holds at most one entry, the oldest published announcement inside its time window
  that matches the installation and that it has not reported as `shown` (`MetriOwl.Support.Announcements.next_due/2`;
  blocked installations get it too). The text is in the device language (`Accept-Language`, else the language the
  installation registered with), English as the fallback. The id and the last change of that announcement are part of
  the ETag, so a new, changed, paused, ended or reported announcement (and one that starts or ends by the clock, or whose
  audience the installation enters or leaves) changes the tag, while an unchanged state is still a 304.

  The limit `:state` of `MetriOwl.Support.RateLimit` (120 per hour per installation) counts 304 answers too. Blocked
  installations get the same answers (hidden conversations are counted like visible ones).
  """

  alias MetriOwl.Insights.SQL
  alias MetriOwl.Support.{Announcements, RateLimit, Settings}

  @layout 1
  @preview 140
  @listed 10

  @doc """
  The state of an installation. `ctx`: `%{tenant_id, installation}`; `opts`: `:if_none_match` (header value) and
  `:locale` (`"de"` or `"en"`) and `:language` (the `Accept-Language` header, for the language of announcements). Returns `{:ok, :not_modified, etag}`, `{:ok, json, etag}` or
  `{:error, :rate_limited, retry_after}`.
  """
  def fetch(ctx, opts \\ []) do
    locale = Keyword.get(opts, :locale, "en")
    language = Announcements.language(opts[:language], ctx.installation)

    with :ok <- rate(ctx) do
      announcement = Announcements.next_due(ctx, language: language)
      etag = etag(ctx, locale, language, announcement)

      if matches?(opts[:if_none_match], etag),
        do: {:ok, :not_modified, etag},
        else: {:ok, build(ctx, locale, language, announcement), etag}
    end
  end

  @doc """
  Number of unread replies of the team of an installation (the same count `GET /state` reports as `unread`; internal
  notes never count). Used for the badge of a push.
  """
  @spec unread_count(String.t(), String.t()) :: non_neg_integer()
  def unread_count(tenant_id, installation_ref) do
    SQL.run(tenant_id, fn ->
      MetriOwl.Repo.query!(
        """
        SELECT count(*) FROM support_conversations c
        JOIN support_messages m ON m.conversation_id = c.id
        WHERE c.installation_ref = $1 AND m.internal = false AND m.author_kind <> 'user'
          AND (c.user_read_at IS NULL OR m.created_at > c.user_read_at)
        """,
        [installation_ref]
      )
      |> SQL.scalar()
    end)
  end

  defp rate(ctx) do
    case RateLimit.check(:state, ctx.installation.id) do
      :ok -> :ok
      {:error, retry_after} -> {:error, :rate_limited, retry_after}
    end
  end

  # ------------------------------------------------------------------------------------------------ ETag

  defp etag(ctx, locale, language, announcement) do
    digest =
      [@layout, locale, language, announcement_part(announcement) | version_parts(ctx)]
      |> Enum.map_join("|", &to_string/1)
      |> then(&:crypto.hash(:sha256, &1))
      |> Base.url_encode64(padding: false)
      |> binary_part(0, 22)

    ~s("#{digest}")
  end

  defp announcement_part(nil), do: ""
  defp announcement_part(announcement), do: "#{announcement.id}@#{stamp(announcement.updated_at)}"

  defp version_parts(ctx) do
    installation = ctx.installation

    SQL.run(ctx.tenant_id, fn ->
      conversations =
        MetriOwl.Repo.query!(
          """
          SELECT count(*), max(updated_at), max(last_team_message_at), max(user_read_at)
          FROM support_conversations WHERE installation_ref = $1
          """,
          [installation.id]
        )

      settings =
        MetriOwl.Repo.query!("SELECT max(updated_at) FROM support_settings WHERE app_id = $1", [installation.app_id])

      [List.first(conversations.rows) || [], List.first(settings.rows) || []]
      |> List.flatten()
      |> Enum.map(&stamp/1)
    end)
  end

  defp stamp(%DateTime{} = at), do: DateTime.to_unix(at, :microsecond)
  defp stamp(%NaiveDateTime{} = at), do: at |> DateTime.from_naive!("Etc/UTC") |> stamp()
  defp stamp(nil), do: ""
  defp stamp(other), do: other

  defp matches?(header, etag) when is_binary(header) do
    header
    |> String.split(",")
    |> Enum.map(&(&1 |> String.trim() |> String.replace_prefix("W/", "")))
    |> Enum.any?(&(&1 == etag or &1 == "*"))
  end

  defp matches?(_header, _etag), do: false

  # ------------------------------------------------------------------------------------------------ body

  defp build(ctx, locale, language, announcement) do
    installation = ctx.installation
    settings = Settings.for_app(ctx.tenant_id, installation.app_id)
    unread = unread_rows(ctx)

    conversations =
      unread
      |> Enum.group_by(& &1["id"])
      |> Enum.map(fn {_id, [latest | _] = rows} ->
        %{
          id: latest["id"],
          subject: latest["subject"],
          category: latest["category"],
          status: latest["status"],
          unread: length(rows),
          preview: String.slice(latest["body"] || "", 0, @preview),
          last_team_message_at: iso(latest["created_at"])
        }
      end)
      |> Enum.sort_by(& &1.last_team_message_at, :desc)

    %{
      unread: length(unread),
      conversations: Enum.take(conversations, @listed),
      expected_response: settings.expected_response,
      expected_response_text: Settings.expected_response_text(settings.expected_response, locale),
      away_text: Settings.away_text(settings.away_text, locale),
      settings: %{
        shake_enabled: settings.shake_enabled,
        screenshot_enabled: settings.screenshot_enabled,
        crash_prompt_enabled: settings.crash_prompt_enabled
      },
      announcements: if(announcement, do: [Announcements.state_json(announcement, language)], else: [])
    }
  end

  # Team replies (never internal notes) after the read mark of their conversation, newest first.
  defp unread_rows(ctx) do
    SQL.run(ctx.tenant_id, fn ->
      MetriOwl.Repo.query!(
        """
        SELECT c.id, c.subject, c.category, c.status, m.body, m.created_at
        FROM support_conversations c
        JOIN support_messages m ON m.conversation_id = c.id
        WHERE c.installation_ref = $1 AND m.internal = false AND m.author_kind <> 'user'
          AND (c.user_read_at IS NULL OR m.created_at > c.user_read_at)
        ORDER BY m.created_at DESC
        LIMIT 500
        """,
        [ctx.installation.id]
      )
      |> SQL.rows()
    end)
  end

  defp iso(%DateTime{} = at), do: DateTime.to_iso8601(at)
  defp iso(%NaiveDateTime{} = at), do: at |> DateTime.from_naive!("Etc/UTC") |> DateTime.to_iso8601()
  defp iso(_), do: nil
end
