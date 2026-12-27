defmodule MetriOwl.Support.Announcements do
  @moduledoc """
  Announcements (area `support`, group 7 of `add-in-app-support`): messages of the team that every matching installation
  of an app sees exactly once at the next app start.

  ## Team side (actor, Ash policies, audit)

  Every function takes the `%MetriOwl.Actor{}`, goes through the policies of `MetriOwl.Support.Announcement` (members
  with access to the app read, tenant admins write) and answers `{:ok, ...}` or `{:error, %MetriOwl.UserError{}}`.

  * `create/3`, `update/4` – `params` with string keys: `title_en`, `body_en` (required), `title_de`, `body_de` (or a
    `translations` map `%{"fr" => %{"title" => .., "body" => ..}}` from the API), `cta_label`, `cta_url`,
    `starts_at`, `ends_at` (UTC; `YYYY-MM-DDTHH:MM` or ISO 8601), `push` (`true`/`false`), the audience
    (`platforms`, `min_version`, `max_version`, `languages`, `countries`, `flag`, see `MetriOwl.Support.Targeting`)
    and `remove_image`. An optional image (`%{data: binary}`, JPEG or PNG, cleaned of metadata) is stored below
    `support/<app>/announcements/`. A new announcement is a `draft` and is delivered to nobody.
  * `publish/2`, `pause/2`, `finish/2`, `delete/2` – the life cycle `draft → published ⇄ paused → ended`.
  * `list/2`, `get/2` – with the counts of installations that saw, dismissed and clicked each announcement.

  The button must lead to an `https://` address or to a deep link of the app (`myapp://…`); `http://`, `javascript:`,
  `data:` and similar schemes are refused. Audit events (ids only, never texts): `support.announcement_created`,
  `_updated`, `_published`, `_paused`, `_ended`, `_deleted`.

  ## App side (system, after the app key and installation secret were checked)

  * `next_due/3` – the oldest published announcement inside its time window that the installation has not seen and
    that matches its audience (`MetriOwl.Support.Targeting`; blocked installations are served like all others). It is
    part of `GET /state`: `MetriOwl.Support.State`.
  * `receipt/4` – `shown`, `dismissed` or `clicked`, each set once per installation in one atomic statement.
  * `image/2` – the image of an announcement of the installation's app.

  ## App side without an installation id (system, after the app key was checked)

  For apps that must not create an id: the app remembers itself what the user has seen, the server stores nothing about
  the device.

  * `anonymous_list/3` – the published announcements that match the platform, version and language of the request.
    Country and feature flag are unknown here, so an announcement restricted by them is never part of the list.
  * `anonymous_receipt/4` – raises the sum of `shown`, `dismissed` or `clicked` by one.
  * `anonymous_image/3` – the image of an announcement of the app.
  """

  require Ash.Query

  alias MetriOwl.{Actor, Audit, Tenancy, UserError}
  alias MetriOwl.Insights.SQL
  alias MetriOwl.ProductAnalytics.Signals
  alias MetriOwl.Support.{Announcement, Images, Push, Storage, Targeting}

  @max_title 120
  @max_body 2000
  @max_label 40
  @max_url 2000
  @kinds ~w(shown dismissed clicked)
  @unsafe_schemes ~w(http javascript data file vbscript blob about ftp ws wss)
  @scheme ~r/^([a-z][a-z0-9+.\-]{1,31}):\/\/\S+$/
  @candidates 20
  @anonymous_candidates 200
  @anonymous_listed 20

  @doc "The kinds of receipts."
  def kinds, do: @kinds

  # ------------------------------------------------------------------------------------------------ reading

  @doc "The announcements of an app, newest first, with their counts. `[]` for an app the actor cannot access."
  @spec list(Actor.t(), String.t()) :: [Announcement.t()]
  def list(%Actor{} = actor, app_id) do
    if Actor.can_access_app?(actor, app_id) do
      Announcement
      |> Ash.Query.filter(app_id == ^app_id)
      |> Ash.Query.sort(created_at: :desc)
      |> Ash.Query.load([:shown_count, :dismissed_count, :clicked_count])
      |> Ash.read!(Tenancy.opts(actor))
    else
      []
    end
  end

  @doc "One announcement with counts: `{:ok, announcement}` or `{:error, UserError}` (unknown or no access)."
  @spec get(Actor.t(), String.t()) :: {:ok, Announcement.t()} | {:error, UserError.t()}
  def get(%Actor{} = actor, id) when is_binary(id) do
    case Ash.get(Announcement, id, Tenancy.opts(actor, not_found_error?: false, load: counts())) do
      {:ok, %Announcement{} = announcement} -> {:ok, announcement}
      _ -> {:error, not_found()}
    end
  end

  def get(_actor, _id), do: {:error, not_found()}

  defp counts, do: [:shown_count, :dismissed_count, :clicked_count]

  # ------------------------------------------------------------------------------------------------ writing

  @doc "Creates a draft for an app. `image` is `nil` or `%{data: binary}`."
  @spec create(Actor.t(), String.t(), map(), map() | nil) :: {:ok, Announcement.t()} | {:error, UserError.t()}
  def create(%Actor{} = actor, app_id, params, image \\ nil) when is_map(params) do
    with :ok <- admin(actor),
         :ok <- access(actor, app_id),
         {:ok, attrs} <- attributes(params),
         {:ok, stored} <- store_image(actor, app_id, image) do
      attrs =
        attrs
        |> Map.merge(%{app_id: app_id, status: "draft", created_by_id: actor.user_id})
        |> put_image(stored)

      case Announcement |> Ash.Changeset.for_create(:create, attrs, Tenancy.opts(actor)) |> Ash.create() do
        {:ok, announcement} ->
          audit(actor, "support.announcement_created", announcement)
          {:ok, announcement}

        {:error, _} ->
          discard_image(actor, stored)
          {:error, save_failed()}
      end
    end
  end

  @doc "Changes an announcement that is not ended. `image`: `nil` keeps the image, `%{data: binary}` replaces it."
  @spec update(Actor.t(), String.t(), map(), map() | nil) :: {:ok, Announcement.t()} | {:error, UserError.t()}
  def update(%Actor{} = actor, id, params, image \\ nil) when is_map(params) do
    with :ok <- admin(actor),
         {:ok, announcement} <- get(actor, id),
         :ok <- editable(announcement),
         {:ok, attrs} <- attributes(params),
         {:ok, stored} <- store_image(actor, announcement.app_id, image) do
      attrs = attrs |> put_image(stored) |> maybe_remove_image(announcement, params, stored)

      case announcement |> Ash.Changeset.for_update(:update, attrs, Tenancy.opts(actor)) |> Ash.update() do
        {:ok, updated} ->
          if replaced?(announcement, updated), do: Storage.delete_files(actor.tenant_id, [announcement.image_path])
          audit(actor, "support.announcement_updated", updated)
          {:ok, updated}

        {:error, _} ->
          discard_image(actor, stored)
          {:error, save_failed()}
      end
    end
  end

  @doc "Publishes a draft or a paused announcement (the first publication sets `published_at`)."
  @spec publish(Actor.t(), String.t()) :: {:ok, Announcement.t()} | {:error, UserError.t()}
  def publish(%Actor{} = actor, id) do
    transition(actor, id, ["draft", "paused"], "published", "support.announcement_published", fn announcement ->
      %{published_at: announcement.published_at || DateTime.utc_now()}
    end)
    |> tap(fn
      {:ok, announcement} -> Push.enqueue_announcement(actor.tenant_id, announcement)
      _ -> :ok
    end)
  end

  @doc "Pauses a published announcement: it is not delivered from the next request on."
  @spec pause(Actor.t(), String.t()) :: {:ok, Announcement.t()} | {:error, UserError.t()}
  def pause(%Actor{} = actor, id),
    do: transition(actor, id, ["published"], "paused", "support.announcement_paused", fn _ -> %{} end)

  @doc "Ends a published or paused announcement for good."
  @spec finish(Actor.t(), String.t()) :: {:ok, Announcement.t()} | {:error, UserError.t()}
  def finish(%Actor{} = actor, id),
    do: transition(actor, id, ["published", "paused"], "ended", "support.announcement_ended", fn _ -> %{} end)

  @doc "Deletes an announcement with its receipts and its image."
  @spec delete(Actor.t(), String.t()) :: :ok | {:error, UserError.t()}
  def delete(%Actor{} = actor, id) do
    with :ok <- admin(actor),
         {:ok, announcement} <- get(actor, id),
         :ok <- Ash.destroy(announcement, Tenancy.opts(actor)) do
      if announcement.image_path, do: Storage.delete_files(actor.tenant_id, [announcement.image_path])
      audit(actor, "support.announcement_deleted", announcement)
      :ok
    else
      {:error, %UserError{}} = error -> error
      {:error, _} -> {:error, save_failed()}
    end
  end

  defp transition(actor, id, from, to, event, extra) do
    with :ok <- admin(actor),
         {:ok, announcement} <- get(actor, id),
         :ok <- allowed(announcement, from, to) do
      attrs = Map.put(extra.(announcement), :status, to)

      case announcement |> Ash.Changeset.for_update(:update, attrs, Tenancy.opts(actor)) |> Ash.update() do
        {:ok, updated} ->
          audit(actor, event, updated)
          {:ok, updated}

        {:error, _} ->
          {:error, save_failed()}
      end
    end
  end

  defp allowed(%{status: status}, from, _to) do
    if status in from,
      do: :ok,
      else:
        {:error,
         UserError.new(
           "Das ist im aktuellen Status der Ankündigung nicht möglich.",
           "That is not possible in the current status of the announcement."
         )}
  end

  defp editable(%{status: "ended"}),
    do:
      {:error,
       UserError.new(
         "Eine beendete Ankündigung kann nicht mehr geändert werden.",
         "An ended announcement cannot be changed."
       )}

  defp editable(_), do: :ok

  # ------------------------------------------------------------------------------------------------ attributes

  defp attributes(params) do
    params = Map.new(params, fn {key, value} -> {to_string(key), value} end)

    with {:ok, translations} <- translations(params),
         {:ok, cta} <- cta(params),
         {:ok, starts_at} <- datetime(params["starts_at"]),
         {:ok, ends_at} <- datetime(params["ends_at"]),
         :ok <- window(starts_at, ends_at),
         {:ok, targeting} <- targeting(params) do
      {:ok,
       %{
         translations: translations,
         cta_label: cta.label,
         cta_url: cta.url,
         starts_at: starts_at,
         ends_at: ends_at,
         push: truthy?(params["push"]),
         targeting: targeting
       }}
    end
  end

  defp translations(params) do
    nested = if is_map(params["translations"]), do: params["translations"], else: %{}

    flat =
      for lang <- ~w(en de),
          params["title_#{lang}"] != nil or params["body_#{lang}"] != nil,
          into: %{},
          do: {lang, flat_entry(params, lang)}

    texts =
      nested
      |> Map.new(fn {lang, value} -> {lang |> to_string() |> String.downcase(), value} end)
      |> Map.merge(flat)

    Enum.reduce_while(texts, {:ok, %{}}, fn {lang, value}, {:ok, acc} ->
      with true <- Regex.match?(~r/^[a-z]{2,3}$/, lang),
           {:ok, entry} <- text_entry(value) do
        {:cont, {:ok, if(entry, do: Map.put(acc, lang, entry), else: acc)}}
      else
        false -> {:halt, {:error, invalid_language()}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, %{"en" => %{"title" => _, "body" => _}} = result} -> {:ok, result}
      {:ok, _} -> {:error, english_required()}
      error -> error
    end
  end

  # The texts of one language from the flat form fields; the English button label is `cta_label` itself.
  defp flat_entry(params, "en"), do: %{"title" => params["title_en"], "body" => params["body_en"]}

  defp flat_entry(params, lang),
    do: %{
      "title" => params["title_#{lang}"],
      "body" => params["body_#{lang}"],
      "cta_label" => params["cta_label_#{lang}"]
    }

  # nil for a language without any text; both title and body are needed otherwise. An optional `cta_label` is the
  # button label in this language (the announcement's `cta_label` is the fallback).
  defp text_entry(%{} = value) do
    title = clean(value["title"] || value[:title])
    body = clean(value["body"] || value[:body])
    label = clean(value["cta_label"] || value[:cta_label])

    cond do
      title == "" and body == "" -> {:ok, nil}
      title == "" or body == "" -> {:error, title_and_body()}
      String.length(title) > @max_title -> {:error, too_long("Der Titel", "The title", @max_title)}
      String.length(body) > @max_body -> {:error, too_long("Der Text", "The text", @max_body)}
      String.length(label) > @max_label -> {:error, too_long("Die Beschriftung", "The label", @max_label)}
      label == "" -> {:ok, %{"title" => title, "body" => body}}
      true -> {:ok, %{"title" => title, "body" => body, "cta_label" => label}}
    end
  end

  defp text_entry(_), do: {:error, title_and_body()}

  defp cta(params) do
    label = clean(params["cta_label"])
    url = params["cta_url"] |> clean()

    cond do
      label == "" and url == "" -> {:ok, %{label: nil, url: nil}}
      label == "" or url == "" -> {:error, cta_incomplete()}
      String.length(label) > @max_label -> {:error, too_long("Die Beschriftung", "The label", @max_label)}
      true -> with :ok <- check_url(url), do: {:ok, %{label: label, url: url}}
    end
  end

  @doc """
  Checks the address of the button: `https://host/…` or a deep link `scheme://…` of the app. `http://`, `javascript:`,
  `data:`, `file:` and the like, addresses with spaces or control characters and over-long ones are refused.
  """
  @spec check_url(String.t()) :: :ok | {:error, UserError.t()}
  def check_url(url) when is_binary(url) do
    cond do
      String.length(url) > @max_url -> {:error, bad_url()}
      Regex.match?(~r/[\x00-\x20\x7f]/, url) -> {:error, bad_url()}
      true -> check_scheme(url)
    end
  end

  def check_url(_), do: {:error, bad_url()}

  defp check_scheme(url) do
    case Regex.run(@scheme, url) do
      [_, "https"] ->
        case URI.parse(url) do
          %URI{host: host} when is_binary(host) and host != "" -> :ok
          _ -> {:error, bad_url()}
        end

      [_, scheme] ->
        if scheme in @unsafe_schemes, do: {:error, bad_url()}, else: :ok

      _ ->
        {:error, bad_url()}
    end
  end

  defp datetime(value) when value in [nil, ""], do: {:ok, nil}
  defp datetime(%DateTime{} = value), do: {:ok, value}

  defp datetime(value) when is_binary(value) do
    value = String.trim(value)

    case DateTime.from_iso8601(value) do
      {:ok, at, _offset} ->
        {:ok, at}

      _ ->
        # `datetime-local` fields send `2026-12-24T09:00` (UTC for us).
        with {:ok, naive} <- NaiveDateTime.from_iso8601(if(String.length(value) == 16, do: value <> ":00", else: value)),
             {:ok, at} <- DateTime.from_naive(naive, "Etc/UTC") do
          {:ok, at}
        else
          _ -> {:error, UserError.new("Ungültiges Datum.", "Invalid date.")}
        end
    end
  end

  defp datetime(_), do: {:error, UserError.new("Ungültiges Datum.", "Invalid date.")}

  defp window(%DateTime{} = starts_at, %DateTime{} = ends_at) do
    if DateTime.compare(ends_at, starts_at) == :gt,
      do: :ok,
      else: {:error, UserError.new("Das Ende muss nach dem Start liegen.", "The end must be after the start.")}
  end

  defp window(_, _), do: :ok

  defp targeting(params) do
    input = if is_map(params["targeting"]), do: params["targeting"], else: params

    case Targeting.normalize(input) do
      {:ok, targeting} -> {:ok, targeting}
      {:error, reason} -> {:error, targeting_error(reason)}
    end
  end

  defp truthy?(value), do: value in [true, "true", "1", "on", 1]

  defp clean(value) when is_binary(value), do: value |> String.replace(<<0>>, "") |> String.trim()
  defp clean(_), do: ""

  # ------------------------------------------------------------------------------------------------ images

  defp store_image(_actor, _app_id, nil), do: {:ok, nil}

  defp store_image(actor, app_id, %{data: data}) when is_binary(data) do
    if byte_size(data) > MetriOwl.Support.RateLimit.max_image_bytes() do
      {:error, UserError.new("Ein Bild darf höchstens 8 MB groß sein.", "An image can be at most 8 MB.")}
    else
      with {:ok, image} <- Images.sanitize(data),
           relative = "support/#{app_id}/announcements/#{Ash.UUID.generate()}.#{image.extension}",
           :ok <- Storage.write(actor.tenant_id, relative, image.data) do
        {:ok, relative}
      else
        {:error, reason} when reason in [:unsupported, :invalid] ->
          {:error,
           UserError.new(
             "Nur gültige JPEG- und PNG-Bilder werden akzeptiert.",
             "Only valid JPEG and PNG images are accepted."
           )}

        _ ->
          {:error, UserError.new("Das Bild konnte nicht gespeichert werden.", "The image could not be stored.")}
      end
    end
  end

  defp store_image(_actor, _app_id, _other),
    do: {:error, UserError.new("Das Bild ist ungültig.", "The image is invalid.")}

  defp put_image(attrs, nil), do: attrs
  defp put_image(attrs, path), do: Map.put(attrs, :image_path, path)

  defp maybe_remove_image(attrs, announcement, params, nil) do
    if truthy?(params["remove_image"]) and announcement.image_path, do: Map.put(attrs, :image_path, nil), else: attrs
  end

  defp maybe_remove_image(attrs, _announcement, _params, _stored), do: attrs

  defp replaced?(%{image_path: old}, %{image_path: new}), do: is_binary(old) and old != new

  defp discard_image(_actor, nil), do: :ok
  defp discard_image(actor, path), do: Storage.delete_files(actor.tenant_id, [path])

  # ------------------------------------------------------------------------------------------------ app side

  @doc """
  The announcement that `GET /state` delivers to an installation, or `nil`. `ctx`: `%{tenant_id, installation}`.
  `opts`: `:language` (two-letter device language, default the language of the installation), `:now` (tests).
  `state_json/2` turns the result into the JSON of `GET /state`.
  """
  @spec next_due(map(), keyword()) :: Announcement.t() | nil
  def next_due(%{tenant_id: tenant_id, installation: installation}, opts \\ []) do
    now = Keyword.get(opts, :now, DateTime.utc_now())
    app_id = installation.app_id
    ref = installation.id

    candidates =
      Announcement
      |> Ash.Query.filter(
        app_id == ^app_id and status == "published" and (is_nil(starts_at) or starts_at <= ^now) and
          (is_nil(ends_at) or ends_at > ^now) and
          not exists(receipts, installation_ref == ^ref and not is_nil(shown_at))
      )
      |> Ash.Query.sort(published_at: :asc, id: :asc)
      |> Ash.Query.limit(@candidates)
      |> Ash.read!(Tenancy.system_opts(tenant_id))

    case candidates do
      [] ->
        nil

      list ->
        facts = facts(tenant_id, installation, list, Keyword.get(opts, :language))
        Enum.find(list, &Targeting.match?(&1.targeting, facts))
    end
  end

  @doc """
  True when the installation belongs to the audience of the announcement (`MetriOwl.Support.Targeting`). The installation
  is any map or struct with `app_id`, `installation_id`, `platform` and `locale`.
  """
  @spec matches?(String.t(), map(), Announcement.t(), String.t() | nil) :: boolean()
  def matches?(tenant_id, installation, %Announcement{} = announcement, language \\ nil) do
    Targeting.match?(announcement.targeting, facts(tenant_id, installation, [announcement], language))
  end

  # The usage facts are only read when a candidate restricts by them.
  defp facts(tenant_id, installation, candidates, language) do
    base = %{platform: String.downcase(installation.platform || ""), language: language(language, installation)}

    if Enum.any?(candidates, &Targeting.needs_usage_facts?(&1.targeting)) do
      case Signals.installation_targeting(tenant_id, installation.app_id, installation.installation_id) do
        nil ->
          base

        usage ->
          Map.merge(base, %{
            platform: if(usage.platform == "", do: base.platform, else: usage.platform),
            app_version: usage.app_version,
            country: usage.country,
            feature_state: usage.feature_state
          })
      end
    else
      base
    end
  end

  @doc """
  The device language (two letters, lower case) from an `Accept-Language` value or, without one, the locale the
  installation registered with; `"en"` when neither says anything.
  """
  @spec language(String.t() | nil, map() | nil) :: String.t()
  def language(header, installation) do
    [header, installation && installation.locale] |> Enum.find_value("en", &primary_tag/1)
  end

  defp primary_tag(value) when is_binary(value) do
    case Regex.run(~r/^\s*([A-Za-z]{2,3})(?:[-_;,\s]|$)/, value) do
      [_, code] -> String.downcase(code)
      _ -> nil
    end
  end

  defp primary_tag(_), do: nil

  @doc """
  The JSON of an announcement for the app in a device language (fallback English). `base` is the path the image is
  served below (with or without an installation).
  """
  @spec state_json(Announcement.t(), String.t(), String.t()) :: map()
  def state_json(%Announcement{} = announcement, language, base \\ "/api/v0/support/announcements") do
    {used, entry} = text_for(announcement, language)

    %{
      id: announcement.id,
      language: used,
      title: entry["title"],
      body: entry["body"],
      image_path: if(announcement.image_path, do: "#{base}/#{announcement.id}/image"),
      cta:
        if(announcement.cta_url, do: %{label: entry["cta_label"] || announcement.cta_label, url: announcement.cta_url}),
      published_at: iso(announcement.published_at)
    }
  end

  @doc "Title and text of an announcement in a language, English as the fallback: a tuple of the language and the entry."
  @spec text_for(Announcement.t(), String.t()) :: {String.t(), map()}
  def text_for(%Announcement{translations: translations}, language) do
    case translations[language] do
      %{"title" => title, "body" => body} = entry when title not in [nil, ""] and body not in [nil, ""] ->
        {language, entry}

      _ ->
        {"en", translations["en"] || %{"title" => "", "body" => ""}}
    end
  end

  @doc """
  Records what the installation did with an announcement of its app: `kind` is `shown`, `dismissed` or `clicked`. Each
  timestamp is set once (the first report wins); `dismissed` and `clicked` also set `shown`. A draft and an announcement
  of another app are `:not_found`; a paused or ended one still accepts receipts (the user may have it on screen).
  Returns `{:ok, recorded?}`: false when this kind was already recorded.
  """
  @spec receipt(String.t(), map(), String.t(), term()) :: {:ok, boolean()} | {:error, :not_found | :invalid_receipt}
  def receipt(tenant_id, installation, announcement_id, kind) do
    with true <- kind in @kinds || {:error, :invalid_receipt},
         true <- is_binary(announcement_id) || {:error, :not_found},
         %{} = announcement <- visible(tenant_id, installation.app_id, announcement_id) do
      {:ok, record(tenant_id, installation, announcement, kind)}
    else
      {:error, _} = error -> error
      _ -> {:error, :not_found}
    end
  end

  defp visible(tenant_id, app_id, id) do
    Announcement
    |> Ash.Query.filter(id == ^id and app_id == ^app_id and status != "draft")
    |> Ash.read_one!(Tenancy.system_opts(tenant_id))
  end

  # One statement: insert the pair or fill the columns that are still empty. `recorded` is true when the report set a
  # timestamp that was empty before.
  defp record(tenant_id, installation, announcement, kind) do
    SQL.run(tenant_id, fn ->
      result =
        MetriOwl.Repo.query!(
          """
          WITH old AS (
            SELECT shown_at, dismissed_at, clicked_at FROM support_announcement_receipts
            WHERE announcement_id = $1 AND installation_ref = $2
          ), up AS (
            INSERT INTO support_announcement_receipts AS r
              (id, app_id, announcement_id, installation_ref, shown_at, dismissed_at, clicked_at, created_at, updated_at)
            VALUES ($3, $4, $1, $2, $5::timestamp, CASE WHEN $6::text = 'dismissed' THEN $5::timestamp END,
                    CASE WHEN $6::text = 'clicked' THEN $5::timestamp END, $5::timestamp, $5::timestamp)
            ON CONFLICT (announcement_id, installation_ref) DO UPDATE SET
              shown_at = COALESCE(r.shown_at, EXCLUDED.shown_at),
              dismissed_at = COALESCE(r.dismissed_at, EXCLUDED.dismissed_at),
              clicked_at = COALESCE(r.clicked_at, EXCLUDED.clicked_at),
              updated_at = EXCLUDED.updated_at
            RETURNING 1
          )
          SELECT CASE $6::text
                   WHEN 'shown' THEN (SELECT shown_at IS NULL FROM old)
                   WHEN 'dismissed' THEN (SELECT dismissed_at IS NULL FROM old)
                   ELSE (SELECT clicked_at IS NULL FROM old)
                 END AS recorded,
                 EXISTS (SELECT 1 FROM old) AS existed
          FROM (SELECT 1) one, up
          """,
          [
            announcement.id,
            installation.id,
            Ash.UUID.generate(),
            installation.app_id,
            DateTime.utc_now(),
            kind
          ]
        )

      case result.rows do
        [[recorded, existed]] -> if existed, do: recorded == true, else: true
        _ -> false
      end
    end)
  end

  @doc "The stored image of an announcement of the installation's app: `{:ok, announcement, data}` or `{:error, :not_found}`."
  @spec image(map(), String.t()) :: {:ok, Announcement.t(), binary()} | {:error, :not_found}
  def image(%{tenant_id: tenant_id, installation: installation}, id),
    do: anonymous_image(tenant_id, installation.app_id, id)

  # ------------------------------------------------------------------------------------------------ without an id

  @doc """
  The announcements for an app that sends no installation id, oldest first (the newest #{@anonymous_listed} when there
  are more). `facts`: `:platform`, `:app_version` and `:language` as the request states them; nothing of it is stored.
  `opts`: `:now` (tests).
  """
  @spec anonymous_list(String.t(), String.t(), Targeting.facts(), keyword()) :: [Announcement.t()]
  def anonymous_list(tenant_id, app_id, facts, opts \\ []) do
    now = Keyword.get(opts, :now, DateTime.utc_now())
    facts = Map.take(facts, [:platform, :app_version, :language])

    Announcement
    |> Ash.Query.filter(
      app_id == ^app_id and status == "published" and (is_nil(starts_at) or starts_at <= ^now) and
        (is_nil(ends_at) or ends_at > ^now)
    )
    |> Ash.Query.sort(published_at: :desc, id: :desc)
    |> Ash.Query.limit(@anonymous_candidates)
    |> Ash.read!(Tenancy.system_opts(tenant_id))
    |> Enum.filter(&Targeting.match?(&1.targeting, facts))
    |> Enum.take(@anonymous_listed)
    |> Enum.reverse()
  end

  @doc """
  Counts one report of an app without an installation id. Only a sum is raised (not `updated_at`, so the state of other
  installations keeps its ETag). The app reports each kind once per device. `:not_found` as for `receipt/4`.
  """
  @spec anonymous_receipt(String.t(), String.t(), String.t(), term()) :: :ok | {:error, :not_found | :invalid_receipt}
  def anonymous_receipt(tenant_id, app_id, id, kind) when kind in @kinds do
    result =
      SQL.run(tenant_id, fn ->
        MetriOwl.Repo.query!(
          """
          UPDATE support_announcements SET
            anonymous_shown = anonymous_shown + ($3::text = 'shown')::int,
            anonymous_dismissed = anonymous_dismissed + ($3::text = 'dismissed')::int,
            anonymous_clicked = anonymous_clicked + ($3::text = 'clicked')::int
          WHERE id = $1 AND app_id = $2 AND status <> 'draft'
          """,
          [id, app_id, kind]
        )
      end)

    if result.num_rows == 1, do: :ok, else: {:error, :not_found}
  end

  def anonymous_receipt(_tenant_id, _app_id, _id, _kind), do: {:error, :invalid_receipt}

  @doc "The stored image of an announcement of an app: `{:ok, announcement, data}` or `{:error, :not_found}`."
  @spec anonymous_image(String.t(), String.t(), String.t()) ::
          {:ok, Announcement.t(), binary()} | {:error, :not_found}
  def anonymous_image(tenant_id, app_id, id) do
    with %Announcement{image_path: path} = announcement when is_binary(path) <- visible(tenant_id, app_id, id),
         {:ok, data} <- Storage.read(tenant_id, path) do
      {:ok, announcement, data}
    else
      _ -> {:error, :not_found}
    end
  end

  # ------------------------------------------------------------------------------------------------ helpers

  defp iso(%DateTime{} = at), do: DateTime.to_iso8601(at)
  defp iso(_), do: nil

  defp audit(actor, event, announcement) do
    Audit.log(actor.tenant_id, event,
      entity_type: "announcement",
      entity_id: announcement.id,
      actor: actor,
      detail: %{app_id: announcement.app_id, status: announcement.status}
    )
  end

  defp admin(actor) do
    if Actor.admin?(actor),
      do: :ok,
      else:
        {:error, UserError.new("Nur Admins dürfen Ankündigungen verwalten.", "Only admins can manage announcements.")}
  end

  defp access(actor, app_id) do
    if Actor.can_access_app?(actor, app_id),
      do: :ok,
      else: {:error, UserError.new("App nicht gefunden.", "App not found.")}
  end

  defp not_found, do: UserError.new("Ankündigung nicht gefunden.", "Announcement not found.")

  defp save_failed,
    do: UserError.new("Die Ankündigung konnte nicht gespeichert werden.", "The announcement could not be saved.")

  defp english_required,
    do: UserError.new("Titel und Text auf Englisch sind erforderlich.", "A title and a text in English are required.")

  defp title_and_body,
    do:
      UserError.new(
        "Pro Sprache sind Titel und Text zusammen erforderlich.",
        "Each language needs a title and a text together."
      )

  defp invalid_language,
    do: UserError.new("Ungültiger Sprachcode.", "Invalid language code.")

  defp too_long(de, en, max),
    do: UserError.new("#{de} darf höchstens #{max} Zeichen haben.", "#{en} can have at most #{max} characters.")

  defp cta_incomplete,
    do:
      UserError.new(
        "Beschriftung und Adresse der Schaltfläche gehören zusammen.",
        "The label and the address of the button belong together."
      )

  defp bad_url,
    do:
      UserError.new(
        "Die Schaltfläche braucht eine https://-Adresse oder einen Deep Link der App (z. B. meineapp://seite). http://, javascript: und ähnliche Adressen sind nicht erlaubt.",
        "The button needs an https:// address or a deep link of the app (e.g. myapp://page). http://, javascript: and similar addresses are not allowed."
      )

  defp targeting_error(:invalid_version),
    do: UserError.new("Ungültige Version. Beispiel: 2.3 oder 2.3.1.", "Invalid version. Example: 2.3 or 2.3.1.")

  defp targeting_error(:invalid_range),
    do:
      UserError.new(
        "Die kleinste Version darf nicht größer als die größte sein.",
        "The lowest version cannot be higher than the highest."
      )

  defp targeting_error(:invalid_flag),
    do: UserError.new("Ungültiger Feature-Flag-Schlüssel.", "Invalid feature flag key.")

  defp targeting_error(:too_many),
    do:
      UserError.new(
        "Zu viele Einträge in der Zielgruppe (höchstens 50 je Liste).",
        "Too many entries in the audience (at most 50 per list)."
      )

  defp targeting_error(_),
    do: UserError.new("Ungültige Angabe in der Zielgruppe.", "Invalid entry in the audience.")
end
