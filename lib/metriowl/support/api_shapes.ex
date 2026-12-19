defmodule MetriOwl.Support.APIShapes do
  @moduledoc """
  The JSON shapes of the support API operations (`MetriOwl.Support.APIOperations`,
  `MetriOwl.Support.AnnouncementAPIOperations`): plain maps with snake_case keys that
  `MetriOwl.Public.APIJSON` turns into the camelCase answer. Only listed fields leave: no secret hash, no stored file
  path, no flags of the shadow ban.

  Every conversation carries `channel` (`in_app` or `github`); GitHub conversations also `github` with repository,
  issue number, link, state on GitHub, labels and author (change `add-github-issues-inbox`), else `github: nil`.
  Messages carry `external_author`, the GitHub login of a comment.
  """

  alias MetriOwl.Support.{Announcement, Attachment, Conversation, Message, SupportInstallation}

  @doc "A conversation without messages; `unread` (for the acting member) when it was loaded."
  @spec conversation(Conversation.t()) :: map()
  def conversation(%Conversation{} = c) do
    c
    |> base_conversation()
    |> then(fn map -> if is_boolean(c.unread), do: Map.put(map, :unread, c.unread), else: map end)
  end

  defp base_conversation(c) do
    %{
      id: c.id,
      app_id: c.app_id,
      channel: c.channel,
      github: github(c),
      category: c.category,
      subject: c.subject,
      status: c.status,
      assignee_id: c.assignee_id,
      rating: c.rating,
      known_issue_id: c.known_issue_id,
      close_message_on_resolve: c.close_message_on_resolve,
      last_message_at: c.last_message_at,
      last_team_message_at: c.last_team_message_at,
      user_read_at: c.user_read_at,
      created_at: c.created_at,
      updated_at: c.updated_at
    }
  end

  defp github(%{channel: "github"} = c) do
    %{
      repository: c.github_repo,
      number: c.github_issue_number,
      url: "https://github.com/#{c.github_repo}/issues/#{c.github_issue_number}",
      state: c.github_state,
      labels: c.github_labels || [],
      author: c.github_author
    }
  end

  defp github(_), do: nil

  @doc "A row of `Inbox.list/3`."
  @spec list_row(map()) :: map()
  def list_row(row) do
    row.conversation
    |> conversation()
    |> Map.merge(%{
      app_name: row.app_name,
      installation: row.installation && installation(row.installation),
      preview: row.preview,
      last_author: row.last_author
    })
  end

  @doc "The result of `Inbox.get/2`."
  @spec detail(map()) :: map()
  def detail(detail) do
    detail.conversation
    |> conversation()
    |> Map.merge(%{
      app_name: detail.app_name,
      assignee: detail.assignee,
      installation: detail.installation && installation(detail.installation),
      messages: Enum.map(detail.messages, &message(&1.message, &1.attachments))
    })
  end

  @doc "A message with its images; the app state travels as JSON text so its keys stay as the app wrote them."
  @spec message(Message.t(), [Attachment.t()]) :: map()
  def message(%Message{} = m, attachments) do
    %{
      id: m.id,
      author_kind: m.author_kind,
      author_user_id: m.author_user_id,
      external_author: m.external_author,
      body: m.body,
      internal: m.internal,
      diagnostics: m.diagnostics || %{},
      app_state_json: if(m.app_state in [nil, %{}], do: nil, else: Jason.encode!(m.app_state)),
      attachments: Enum.map(attachments, &attachment/1),
      created_at: m.created_at
    }
  end

  defp attachment(%Attachment{} = a),
    do: %{id: a.id, content_type: a.content_type, bytes: a.bytes, width: a.width, height: a.height}

  @doc "An installation as the team knows it (no secret)."
  @spec installation(SupportInstallation.t()) :: map()
  def installation(%SupportInstallation{} = i) do
    %{
      id: i.id,
      installation_id: i.installation_id,
      app_id: i.app_id,
      platform: i.platform,
      locale: i.locale,
      blocked: not is_nil(i.blocked_at),
      blocked_at: i.blocked_at,
      last_seen_at: i.last_seen_at,
      created_at: i.created_at
    }
  end

  @doc "An entry of `Inbox.blocked/1`."
  @spec blocked(map()) :: map()
  def blocked(entry) do
    entry.installation
    |> installation()
    |> Map.merge(%{
      app_name: entry.app_name,
      blocked_by: entry.blocked_by,
      conversations:
        for %{conversation: conversation, messages: messages} <- entry.conversations do
          conversation
          |> conversation()
          |> Map.put(:messages, Enum.map(messages, &message(&1, [])))
        end
    })
  end

  @doc "An announcement; `counts` come from the aggregates when loaded."
  @spec announcement(Announcement.t()) :: map()
  def announcement(%Announcement{} = a) do
    %{
      id: a.id,
      app_id: a.app_id,
      status: a.status,
      translations: a.translations,
      cta_label: a.cta_label,
      cta_url: a.cta_url,
      has_image: is_binary(a.image_path),
      targeting: a.targeting,
      starts_at: a.starts_at,
      ends_at: a.ends_at,
      published_at: a.published_at,
      push: a.push,
      push_sent_at: a.push_sent_at,
      shown_count: count(a.shown_count),
      dismissed_count: count(a.dismissed_count),
      clicked_count: count(a.clicked_count),
      created_at: a.created_at,
      updated_at: a.updated_at
    }
  end

  defp count(n) when is_integer(n), do: n
  defp count(_), do: nil
end
