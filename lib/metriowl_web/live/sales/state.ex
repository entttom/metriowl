defmodule MetriOwlWeb.SalesLive.State do
  @moduledoc """
  URL state of the sales pages (the pattern of `Reviews.WorkQueue.parse_params/2` and `query_string/1`): the filters
  live in the query string, every change is a `push_patch`, `Sales.Filters.normalize_filters/2` makes any input valid
  and `Sales.Filters.to_params/1` serialises it back, so `parse(to_query(f)) == f` for every normalised filter map.

  Also: the apps an actor may select, and the `NotFound` check of app pages.
  """

  require Ash.Query

  alias MetriOwl.{Actor, Tenancy}
  alias MetriOwl.Reviews.App
  alias MetriOwl.Sales.{Access, Filters, Home}

  @form_keys ~w(from to granularity compare store country platform currency kind activity amounts)
  @presets [1, 7, 30, 90, 365]

  @doc "Preset lengths in days, in display order (1 = the last report day)."
  def presets, do: @presets

  @doc "Apps the actor may select (access-restricted by the Ash policy of `apps`), sorted by name."
  @spec accessible_apps(Actor.t()) :: [map()]
  def accessible_apps(%Actor{} = actor) do
    App |> Ash.Query.sort(name: :asc) |> Ash.read!(Tenancy.opts(actor))
  end

  @doc """
  The app of an app page for the actor, or `nil` (unknown, other tenant, restricted: indistinguishable on purpose).
  """
  @spec fetch_app(Actor.t(), String.t()) :: map() | nil
  def fetch_app(%Actor{} = actor, id) when is_binary(id) do
    App |> Ash.Query.filter(id == ^id) |> Ash.read_one!(Tenancy.opts(actor))
  rescue
    _ -> nil
  end

  def fetch_app(_actor, _id), do: nil

  @doc """
  Normalised filters from URL params. Apps are limited to the accessible ones (`opts[:apps]`: the list of accessible
  apps; otherwise the access scope of the actor decides); non-financial actors never carry a currency filter (it only
  restricts money). `opts[:app_id]` forces a single app (app pages).
  """
  @spec parse(map(), Actor.t(), keyword()) :: Filters.t()
  def parse(params, %Actor{} = actor, opts \\ []) do
    scope = Access.scope(actor)

    params =
      case opts[:app_id] do
        nil -> params
        id -> Map.put(params, "apps", id)
      end

    allowed =
      case opts[:apps] do
        apps when is_list(apps) -> Enum.map(apps, & &1.id)
        _ -> scope.app_ids
      end

    filters =
      Filters.normalize_filters(params,
        allowed_app_ids: allowed,
        today: opts[:today] || Filters.pacific_today(),
        last_day: fn -> Home.last_day(actor, Keyword.take(opts, [:today])) end
      )

    if scope.financial?,
      do: filters,
      else: %{filters | currency: nil, activity: if(filters.activity, do: "active"), amounts: nil}
  end

  @doc "Query params of the filters; `:drop` removes keys (e.g. `\"apps\"` on app pages)."
  @spec to_query(Filters.t(), keyword()) :: map()
  def to_query(filters, opts \\ []) do
    filters |> Filters.to_params() |> Map.drop(Keyword.get(opts, :drop, []))
  end

  @doc "`path?query` for filters plus extra params (extra values `nil`/`\"\"` are dropped)."
  @spec href(String.t(), Filters.t() | map(), map()) :: String.t()
  def href(path, filters_or_query, extra \\ %{}) do
    query = if Map.has_key?(filters_or_query, :from), do: to_query(filters_or_query), else: filters_or_query

    query =
      query
      |> Map.merge(Map.new(extra, fn {k, v} -> {to_string(k), v} end))
      |> Enum.reject(fn {_k, v} -> v in [nil, ""] end)
      |> Map.new()

    if query == %{}, do: path, else: path <> "?" <> URI.encode_query(query)
  end

  @doc """
  URL params for the preset button of `days` days (ends yesterday PT): a relative `period` (it rolls on, also in a
  saved dashboard) instead of `from`/`to`. The granularity is dropped so that the default for the new range applies.
  """
  @spec preset_query(Filters.t(), pos_integer(), keyword()) :: map()
  def preset_query(filters, days, opts \\ []) do
    filters
    |> to_query(opts)
    |> Map.drop(["from", "to", "granularity"])
    |> Map.put("period", Integer.to_string(days))
  end

  @doc """
  True when the filter range is the preset of `days` days (relative, or the same fixed dates; the last report day only
  relative, its date depends on the deliveries of the stores).
  """
  @spec preset_active?(Filters.t(), pos_integer(), keyword()) :: boolean()
  def preset_active?(filters, days, opts \\ [])
  def preset_active?(filters, 1, _opts), do: Map.get(filters, :period) == 1

  def preset_active?(filters, days, opts) do
    case Map.get(filters, :period) do
      nil -> Filters.preset_range(days, opts[:today] || Filters.pacific_today()) == {filters.from, filters.to}
      period -> period == days
    end
  end

  @doc """
  Query params for the submitted filter form. A changed `from`/`to` drops the explicit granularity (the default for
  the new range applies again) and the relative `period` (the range becomes fixed); `:apps` (default true) says whether the form carries the app selector.
  """
  @spec from_form(map(), Filters.t(), keyword()) :: map()
  def from_form(params, %{} = current, opts \\ []) do
    base = to_query(current, opts)
    submitted = params |> Map.take(@form_keys) |> Map.new(fn {k, v} -> {k, scalar(v)} end)

    apps =
      if Keyword.get(opts, :apps, true) do
        case params["apps"] do
          list when is_list(list) ->
            %{"apps" => list |> Enum.filter(&is_binary/1) |> Enum.reject(&(&1 == "")) |> Enum.join(",")}

          text when is_binary(text) ->
            %{"apps" => text}

          _ ->
            %{"apps" => ""}
        end
      else
        %{}
      end

    target = params |> Map.get("_target", []) |> List.wrap()

    merged =
      base
      |> Map.merge(submitted)
      |> Map.merge(apps)
      |> then(fn q ->
        if Enum.any?(target, &(&1 in ["from", "to"])), do: Map.drop(q, ["granularity", "period"]), else: q
      end)

    Map.reject(merged, fn {_k, v} -> v == "" end)
  end

  # Event payloads are client controlled: anything but a string, number or atom is treated as an empty field.
  defp scalar(value) when is_binary(value), do: String.trim(value)
  defp scalar(value) when is_number(value) or is_boolean(value), do: to_string(value)
  defp scalar(_value), do: ""

  @doc """
  Normalised query for a submitted filter form (`from_form/3`, then `parse/3`): what the patch URL carries, so that
  `"fr"` becomes `"FR"` and out-of-range dates are clamped before they reach the address bar.
  """
  @spec form_query(map(), Filters.t(), Actor.t(), keyword()) :: map()
  def form_query(params, %{} = current, %Actor{} = actor, opts \\ []) do
    params
    |> from_form(current, opts)
    |> parse(actor, opts)
    |> to_query(opts)
  end

  @doc "Admin or editor (may acknowledge insights, change ASO data)."
  @spec editor?(Actor.t()) :: boolean()
  def editor?(actor), do: Actor.editor?(actor)

  @doc "Today as Pacific report day."
  def today, do: Filters.pacific_today()
end
