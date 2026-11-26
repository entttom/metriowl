defmodule MetriOwl.ProductAnalytics.Features do
  @moduledoc """
  Feature definitions (`pa_features`) and feature adoption.

  Two different figures, never mixed:

  * **Feature usage** – how often a feature was *used*: events named in `usage_events` (e.g. `absence_created`) in the
    range, and the distinct installations that sent them.
  * **Feature activation** – how many installations *currently have the feature enabled*, from the last known
    `feature_state` per installation (`FeatureState`). Never computed by counting activation events.

  Activation figures (all as of now; `max_age` = `feature_state_max_age_days`):

  * `reporting` – installations whose newest state is at most `max_age` old and contains the key
  * `enabled` – of those, the ones with the feature on; `share_reporting` = enabled ÷ reporting
  * `stale` – installations whose newest state contains the key but is older than `max_age` (not counted above)
  * `active_reporting` / `active_enabled` – the same restricted to installations active in the selected range;
    `share_active` = active_enabled ÷ active installations of the range (installations without a fresh state count
    as "unknown", so this share is a lower bound; `state_coverage` = active installations with a fresh state ÷ active
    installations)

  Keys reported in `feature_state` events but not defined yet are listed as `discovered` so admins can adopt them.
  Definitions are written by admins only and audited (`product_analytics.feature_*`).
  """

  import MetriOwl.ProductAnalytics.SQLMacros
  require Ash.Query

  alias MetriOwl.{Actor, Audit, Tenancy, UserError}
  alias MetriOwl.ProductAnalytics.{Config, Feature, Query, Retention}

  @ef MetriOwl.ProductAnalytics.SQLMacros.event_filter()
  @debug_i MetriOwl.ProductAnalytics.SQLMacros.debug_installation()
  @max_features 100
  @max_usage_events 20

  # ------------------------------------------------------------------------------------------------ definitions

  @doc "Definitions visible to the actor for an app (its own and the tenant-wide ones), by position and label."
  def list(%Actor{} = actor, app_id) do
    Feature
    |> Ash.Query.filter(is_nil(app_id) or app_id == ^app_id)
    |> Ash.Query.sort(position: :asc, label: :asc)
    |> Ash.read!(Tenancy.opts(actor))
  rescue
    _ -> []
  end

  @doc "All definitions of the tenant (settings page)."
  def list_all(%Actor{} = actor) do
    Feature |> Ash.Query.sort(position: :asc, label: :asc) |> Ash.read!(Tenancy.opts(actor))
  rescue
    _ -> []
  end

  @doc """
  Creates or updates a definition (admins). `attrs`: `id` (update), `app_id` (nil = all apps), `key`, `label`,
  `description`, `usage_events` (list or comma/newline separated text), `feature_request_id`, `position`.
  """
  def save(%Actor{} = actor, attrs) when is_map(attrs) do
    attrs = Map.new(attrs, fn {k, v} -> {to_string(k), v} end)

    with :ok <- Config.require_admin(actor),
         {:ok, existing} <- existing(actor, attrs["id"]),
         {:ok, app_id} <- app(actor, Map.get(attrs, "app_id", existing && existing.app_id)),
         {:ok, values} <- values(attrs, existing, app_id),
         :ok <- below_limit(actor, existing) do
      opts = Tenancy.opts(actor)

      result =
        if existing,
          do: existing |> Ash.Changeset.for_update(:update, values) |> Ash.update(opts),
          else: Feature |> Ash.Changeset.for_create(:create, values) |> Ash.create(opts)

      case result do
        {:ok, feature} ->
          Audit.log(
            actor.tenant_id,
            if(existing, do: "product_analytics.feature_updated", else: "product_analytics.feature_created"),
            entity_type: "product_analytics_feature",
            entity_id: feature.id,
            detail: %{key: feature.key, app_id: feature.app_id},
            actor: actor
          )

          {:ok, feature}

        {:error, %Ash.Error.Invalid{} = error} ->
          {:error, invalid(error)}

        {:error, _} ->
          {:error, UserError.new("Die Funktion konnte nicht gespeichert werden.", "The feature could not be saved.")}
      end
    end
  end

  @doc "Deletes a definition (admins). Reported states are kept."
  def delete(%Actor{} = actor, id) do
    with :ok <- Config.require_admin(actor),
         {:ok, %Feature{} = feature} <- existing(actor, id),
         :ok <- Ash.destroy(feature, Tenancy.opts(actor)) do
      Audit.log(actor.tenant_id, "product_analytics.feature_deleted",
        entity_type: "product_analytics_feature",
        entity_id: feature.id,
        detail: %{key: feature.key, app_id: feature.app_id},
        actor: actor
      )

      :ok
    else
      {:ok, nil} -> {:error, not_found()}
      {:error, %UserError{}} = error -> error
      _ -> {:error, not_found()}
    end
  end

  defp existing(_actor, id) when id in [nil, ""], do: {:ok, nil}

  defp existing(actor, id) when is_binary(id) do
    case Ash.get(Feature, id, Tenancy.opts(actor, not_found_error?: false)) do
      {:ok, %Feature{} = feature} -> {:ok, feature}
      _ -> {:error, not_found()}
    end
  end

  defp existing(_actor, _id), do: {:error, not_found()}

  defp app(_actor, value) when value in [nil, ""], do: {:ok, nil}

  defp app(actor, app_id) when is_binary(app_id) do
    if Query.accessible_app(actor, app_id),
      do: {:ok, app_id},
      else: {:error, UserError.new("App nicht gefunden.", "App not found.")}
  end

  defp values(attrs, existing, app_id) do
    key = attrs |> Map.get("key", existing && existing.key) |> to_string() |> String.trim() |> String.downcase()
    label = attrs |> Map.get("label", existing && existing.label) |> to_string() |> String.trim()
    events = usage_events(Map.get(attrs, "usage_events", existing && existing.usage_events))

    cond do
      not Regex.match?(~r/^[a-z0-9][a-z0-9_.-]{0,49}$/, key) ->
        {:error,
         UserError.new(
           "Schlüssel: 1–50 Zeichen a–z, 0–9, _ . - (wie im feature_state-Ereignis).",
           "Key: 1–50 characters a–z, 0–9, _ . - (as in the feature_state event)."
         )}

      label == "" or String.length(label) > 80 ->
        {:error, UserError.new("Bezeichnung: 1–80 Zeichen.", "Label: 1–80 characters.")}

      length(events) > @max_usage_events ->
        {:error, UserError.new("Höchstens 20 Nutzungsereignisse.", "At most 20 usage events.")}

      Enum.any?(events, &(String.length(&1) > 60)) ->
        {:error, UserError.new("Ereignisnamen: höchstens 60 Zeichen.", "Event names: at most 60 characters.")}

      true ->
        {:ok,
         %{
           app_id: app_id,
           key: key,
           label: label,
           description: blank(Map.get(attrs, "description", existing && existing.description), 500),
           usage_events: events,
           feature_request_id: blank(Map.get(attrs, "feature_request_id", existing && existing.feature_request_id), 64),
           position: integer(Map.get(attrs, "position", existing && existing.position)) || 0
         }}
    end
  end

  defp usage_events(list) when is_list(list),
    do: list |> Enum.map(&(&1 |> to_string() |> String.trim())) |> Enum.reject(&(&1 == "")) |> Enum.uniq()

  defp usage_events(text) when is_binary(text), do: text |> String.split(~r/[,\n]/) |> usage_events()
  defp usage_events(_), do: []

  defp blank(value, max) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      text -> String.slice(text, 0, max)
    end
  end

  defp blank(_value, _max), do: nil

  defp integer(n) when is_integer(n), do: n

  defp integer(text) when is_binary(text) do
    case Integer.parse(String.trim(text)) do
      {n, ""} -> n
      _ -> nil
    end
  end

  defp integer(_), do: nil

  defp below_limit(_actor, %Feature{}), do: :ok

  defp below_limit(actor, nil) do
    if Ash.count!(Feature, Tenancy.opts(actor)) < @max_features,
      do: :ok,
      else: {:error, UserError.new("Höchstens 100 Funktionen.", "At most 100 features.")}
  end

  defp invalid(error) do
    message = Exception.message(error)

    if String.contains?(message, "unique") or String.contains?(message, "already been taken"),
      do: duplicate(),
      else: UserError.new("Ungültige Angaben.", "Invalid values.")
  end

  defp duplicate,
    do: UserError.new("Diesen Schlüssel gibt es für diese App schon.", "This key already exists for this app.")

  defp not_found, do: UserError.new("Funktion nicht gefunden.", "Feature not found.")

  # ------------------------------------------------------------------------------------------------ adoption

  @doc """
  Adoption of the features of one app (`filters.app_id` required): `%{features: [row], discovered: [key], totals,
  max_age_days}`; `row` = definition fields plus the activation and usage figures described in the moduledoc.
  `nil` without an accessible app.
  """
  def adoption(actor, filters, opts \\ [])

  def adoption(actor, %{app_id: app_id} = filters, opts) when is_binary(app_id) do
    with %{} = ctx <- Query.ctx(actor, opts),
         [_] = scope <- Query.scope(ctx, app_id) do
      settings = Config.get(ctx.tenant_id)
      raw_from = Retention.raw_from(ctx.today, settings)
      from = Enum.max([filters.from, raw_from], Date)
      fresh = DateTime.utc_now() |> DateTime.add(-settings.feature_state_max_age_days * 86_400, :second)
      fresh = fresh |> DateTime.to_naive() |> NaiveDateTime.truncate(:second)
      definitions = list(actor, app_id)

      Query.run(ctx, fn ->
        discovered = discovered_keys(scope)
        keys = Enum.uniq(Enum.map(definitions, & &1.key) ++ discovered)
        params = filter_params(scope, filters, from, filters.to)
        stats = activation(params, keys, fresh)
        totals = totals(params, fresh)
        usage = usage(params, Enum.flat_map(definitions, & &1.usage_events))

        rows =
          Enum.map(definitions, fn feature ->
            stat = Map.get(stats, feature.key, %{})
            used = Enum.map(feature.usage_events, &Map.get(usage, &1, %{events: 0, installations: 0}))

            %{
              id: feature.id,
              key: feature.key,
              label: feature.label,
              description: feature.description,
              app_id: feature.app_id,
              usage_events: feature.usage_events,
              feature_request_id: feature.feature_request_id
            }
            |> Map.merge(adoption_row(stat, totals))
            |> Map.merge(%{
              usage_count: Enum.sum(Enum.map(used, & &1.events)),
              usage_installations: used |> Enum.map(& &1.installations) |> Enum.max(fn -> 0 end)
            })
          end)

        %{
          features: rows,
          discovered:
            (discovered -- Enum.map(definitions, & &1.key))
            |> Enum.map(&Map.merge(%{key: &1}, adoption_row(Map.get(stats, &1, %{}), totals))),
          totals: totals,
          max_age_days: settings.feature_state_max_age_days,
          partial: Date.compare(filters.from, raw_from) == :lt
        }
      end)
    else
      _ -> nil
    end
  end

  def adoption(_actor, _filters, _opts), do: nil

  defp adoption_row(stat, totals) do
    reporting = stat["reporting"] || 0
    enabled = stat["enabled"] || 0
    active_enabled = stat["active_enabled"] || 0

    %{
      reporting: reporting,
      enabled: enabled,
      stale: stat["stale"] || 0,
      active_reporting: stat["active_reporting"] || 0,
      active_enabled: active_enabled,
      share_reporting: if(reporting > 0, do: enabled / reporting),
      share_active: if(totals.active > 0, do: active_enabled / totals.active)
    }
  end

  defp discovered_keys(scope) do
    sql(
      """
      SELECT k.key, COUNT(*) AS n FROM pa_installations i CROSS JOIN LATERAL jsonb_object_keys(i.feature_state) AS k(key)
      WHERE i.app_id = ANY($1::text[]) AND i.feature_state_at IS NOT NULL
      GROUP BY 1 ORDER BY 2 DESC, 1 LIMIT 100
      """,
      [scope]
    )
    |> Enum.map(& &1["key"])
  end

  @active """
  WITH active AS (
    SELECT DISTINCT e.app_id, e.installation_id FROM pa_events e WHERE e.installation_id IS NOT NULL AND
  """

  defp activation(_params, [], _fresh), do: %{}

  defp activation(params, keys, fresh) do
    sql(
      @active <>
        @ef <>
        """
        )
        SELECT f.key,
          COUNT(*) FILTER (WHERE i.feature_state ? f.key AND i.feature_state_at >= $9::timestamp)::bigint AS reporting,
          COUNT(*) FILTER (WHERE i.feature_state -> f.key = 'true'::jsonb AND i.feature_state_at >= $9::timestamp)::bigint AS enabled,
          COUNT(*) FILTER (WHERE i.feature_state ? f.key AND i.feature_state_at < $9::timestamp)::bigint AS stale,
          COUNT(a.installation_id) FILTER (WHERE i.feature_state ? f.key AND i.feature_state_at >= $9::timestamp)::bigint AS active_reporting,
          COUNT(a.installation_id) FILTER (WHERE i.feature_state -> f.key = 'true'::jsonb AND i.feature_state_at >= $9::timestamp)::bigint AS active_enabled
        FROM unnest($8::text[]) AS f(key)
        CROSS JOIN pa_installations i
        LEFT JOIN active a ON a.app_id = i.app_id AND a.installation_id = i.installation_id
        WHERE i.app_id = ANY($1::text[]) AND i.feature_state_at IS NOT NULL
          AND ($4::text IS NULL OR i.platform = $4::text) AND ($5::text IS NULL OR i.current_version = $5::text)
          AND ($6::text IS NULL OR i.os_name = $6::text)
          AND #{@debug_i}
        GROUP BY f.key
        """,
      params ++ [keys, fresh]
    )
    |> Map.new(&{&1["key"], &1})
  end

  defp totals(params, fresh) do
    [row] =
      sql(
        @active <>
          @ef <>
          """
          )
          SELECT COUNT(*)::bigint AS active,
                 COUNT(*) FILTER (WHERE i.feature_state_at >= $8::timestamp)::bigint AS active_with_state
          FROM active a
          LEFT JOIN pa_installations i ON i.app_id = a.app_id AND i.installation_id = a.installation_id
          """,
        params ++ [fresh]
      )

    [known] =
      sql(
        """
        SELECT COUNT(*) FILTER (WHERE i.feature_state_at >= $5::timestamp)::bigint AS known_fresh,
               COUNT(*) FILTER (WHERE i.feature_state_at IS NOT NULL)::bigint AS known
        FROM pa_installations i
        WHERE i.app_id = ANY($1::text[]) AND ($2::text IS NULL OR i.platform = $2::text)
          AND ($3::text IS NULL OR i.current_version = $3::text)
          AND (($4::jsonb->>'debug') = 'include' OR i.is_debug = (($4::jsonb->>'debug') = 'only'))
        """,
        [Enum.at(params, 0), Enum.at(params, 3), Enum.at(params, 4), Enum.at(params, 6), fresh]
      )

    %{
      active: row["active"],
      active_with_state: row["active_with_state"],
      state_coverage: if(row["active"] > 0, do: row["active_with_state"] / row["active"]),
      known_with_state: known["known"],
      known_fresh: known["known_fresh"]
    }
  end

  defp usage(_params, []), do: %{}

  defp usage(params, names) do
    sql(
      """
      SELECT e.event_name AS name, COUNT(*)::bigint AS events,
             COUNT(DISTINCT (e.app_id || ':' || e.installation_id) COLLATE "C")::bigint AS installations
      FROM pa_events e WHERE e.event_name = ANY($8::text[]) AND
      """ <> @ef <> " GROUP BY 1",
      params ++ [Enum.uniq(names)]
    )
    |> Map.new(&{&1["name"], %{events: &1["events"], installations: &1["installations"]}})
  end

  @doc """
  Activation share per app version (current version of the installation, fresh states only), top 8 versions by
  installations: `[%{version, installations, features: %{key => %{reporting, enabled, share}}}]`.
  """
  def by_version(actor, filters, opts \\ [])

  def by_version(actor, %{app_id: app_id} = filters, opts) when is_binary(app_id) do
    with %{} = ctx <- Query.ctx(actor, opts),
         [_] = scope <- Query.scope(ctx, app_id) do
      settings = Config.get(ctx.tenant_id)
      fresh = DateTime.utc_now() |> DateTime.add(-settings.feature_state_max_age_days * 86_400, :second)
      fresh = fresh |> DateTime.to_naive() |> NaiveDateTime.truncate(:second)
      keys = actor |> list(app_id) |> Enum.map(& &1.key)

      Query.run(ctx, fn ->
        rows =
          sql(
            """
            SELECT i.current_version AS version, f.key,
                   COUNT(*) FILTER (WHERE i.feature_state ? f.key)::bigint AS reporting,
                   COUNT(*) FILTER (WHERE i.feature_state -> f.key = 'true'::jsonb)::bigint AS enabled
            FROM pa_installations i CROSS JOIN unnest($2::text[]) AS f(key)
            WHERE i.app_id = ANY($1::text[]) AND i.feature_state_at >= $3::timestamp
              AND ($4::text IS NULL OR i.platform = $4::text) AND ($5::text = 'include' OR i.is_debug = ($5::text = 'only'))
            GROUP BY 1, 2
            """,
            [scope, keys, fresh, filters.platform, MetriOwl.ProductAnalytics.Filters.debug_mode(filters)]
          )

        installs =
          sql(
            """
            SELECT i.current_version AS version, COUNT(*)::bigint AS n FROM pa_installations i
            WHERE i.app_id = ANY($1::text[]) AND i.feature_state_at >= $2::timestamp
              AND ($3::text IS NULL OR i.platform = $3::text) AND ($4::text = 'include' OR i.is_debug = ($4::text = 'only'))
            GROUP BY 1 ORDER BY 2 DESC LIMIT 8
            """,
            [scope, fresh, filters.platform, MetriOwl.ProductAnalytics.Filters.debug_mode(filters)]
          )

        by = Enum.group_by(rows, & &1["version"])

        Enum.map(installs, fn %{"version" => version, "n" => n} ->
          features =
            by
            |> Map.get(version, [])
            |> Map.new(fn r ->
              {r["key"],
               %{
                 reporting: r["reporting"],
                 enabled: r["enabled"],
                 share: if(r["reporting"] > 0, do: r["enabled"] / r["reporting"])
               }}
            end)

          %{version: version, installations: n, features: features}
        end)
      end)
    else
      _ -> []
    end
  end

  def by_version(_actor, _filters, _opts), do: []

  @doc """
  Daily history of the activation (`pa_feature_daily`, written by the maintenance job): `[%{date, key, reporting,
  enabled, share}]` for the range.
  """
  def trend(actor, filters, opts \\ [])

  # The daily snapshots exclude debug builds.
  def trend(_actor, %{debug_only: true}, _opts), do: []

  def trend(actor, %{app_id: app_id} = filters, opts) when is_binary(app_id) do
    with %{} = ctx <- Query.ctx(actor, opts),
         [_] = scope <- Query.scope(ctx, app_id) do
      Query.run(ctx, fn ->
        sql(
          """
          SELECT day, feature_key AS key, reporting, enabled FROM pa_feature_daily
          WHERE app_id = ANY($1::text[]) AND app_version = '*' AND day BETWEEN $2::date AND $3::date
          ORDER BY day, feature_key
          """,
          [scope, filters.from, filters.to]
        )
        |> Enum.map(fn r ->
          %{
            date: r["day"],
            key: r["key"],
            reporting: r["reporting"],
            enabled: r["enabled"],
            share: if(r["reporting"] > 0, do: r["enabled"] / r["reporting"])
          }
        end)
      end)
    else
      _ -> []
    end
  end

  def trend(_actor, _filters, _opts), do: []
end
