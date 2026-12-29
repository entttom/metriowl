defmodule MetriOwl.Sales.APISupport do
  @moduledoc """
  Shared helpers of the sales API operations (`MetriOwl.Sales.APIOperations`, `MetriOwl.Sales.DashboardAPIOperations`):
  the filter parameters of the sales pages as JSON Schema and their normalisation (the rules of
  `MetriOwlWeb.SalesLive.State.parse/3`), the money guard of the answers, offset paging and app lookups.

  ## Money

  The read models (`Sales.Metrics`, `Combined`, `Charts`, `Insights`, `Reports`, …) already omit money for actors
  without financial access (`Sales.Access.financial?/1`, for API credentials the effective permission
  `sales:financial`). `scrub/2` is a second net over every answer: for those actors it drops every key that names an
  amount (`money_keys/0`), at any depth.
  """

  require Ash.Query

  alias MetriOwl.{Actor, Tenancy}
  alias MetriOwl.Public.Executor
  alias MetriOwl.Reviews.App
  alias MetriOwl.Sales.{Access, Filters, Home}

  @money_keys ~w(proceeds revenue refund_proceeds customer_billing customer_total customer_price developer_proceeds
    earnings refunds payouts returns leftover mrr amount goal achieved forecast partner_share extended_partner_share
    charges charge_refunds finance price)a

  @doc "Keys that hold amounts (removed from answers for actors without financial access)."
  def money_keys, do: @money_keys

  @doc "JSON Schema properties of the sales filters (the query parameters of `/sales`)."
  def filter_props do
    %{
      period: %{
        type: "integer",
        enum: Filters.periods(),
        description: "Last n days up to yesterday (wins over from/to); 1 = the last day every store has delivered"
      },
      from: %{type: "string", format: "date", description: "First report day (Pacific time)"},
      to: %{type: "string", format: "date", description: "Last report day, at most yesterday"},
      granularity: %{type: "string", enum: Enum.map(Filters.granularities(), &Atom.to_string/1)},
      compare: %{type: "string", enum: ["previous_period", "previous_year", "none"]},
      apps: %{type: "array", items: %{type: "string"}, maxItems: 200, description: "App ids (default: all accessible)"},
      store: %{type: "string", enum: Filters.stores()},
      country: %{type: "string", maxLength: 2, description: "Two-letter country code"},
      platform: %{type: "string", enum: ~w(ios macos tvos visionos android other)},
      currency: %{type: "string", maxLength: 3, description: "Restricts money to one currency (financial access)"},
      kind: %{type: "string", enum: Filters.kinds()},
      activity: %{type: "string", enum: Filters.activities()},
      amounts: %{type: "string", enum: Filters.amounts(), description: "Money mode (financial access)"}
    }
  end

  @filter_keys ~w(period from to granularity compare apps store country platform currency kind activity amounts)

  @doc "The filter keys of `filter_props/0`."
  def filter_keys, do: @filter_keys

  @doc "Input schema of a filtered read: the filters plus `extra` properties."
  def filter_input(extra \\ %{}) do
    %{type: "object", properties: Map.merge(filter_props(), extra), additionalProperties: false}
  end

  @doc """
  Normalised filters for the actor (like the pages): apps limited to the accessible ones, and for actors without
  financial access no currency filter, no money mode and no revenue activity. `app_id` forces one app.
  """
  @spec filters(Actor.t(), map(), keyword()) :: Filters.t()
  def filters(%Actor{} = actor, input, opts \\ []) do
    scope = Access.scope(actor)

    params =
      input
      |> Map.take(@filter_keys)
      |> then(fn params ->
        case opts[:app_id] do
          nil -> params
          id -> Map.put(params, "apps", [id])
        end
      end)

    filters =
      Filters.normalize_filters(params, allowed_app_ids: scope.app_ids, last_day: fn -> Home.last_day(actor) end)

    if scope.financial?,
      do: filters,
      else: %{filters | currency: nil, activity: if(filters.activity, do: "active"), amounts: nil}
  end

  @doc "Filters as they are echoed in answers (URL form, see `Sales.Filters.to_params/1`)."
  def filter_params(filters), do: Filters.to_params(filters)

  @doc "True when the actor may see amounts."
  def financial?(actor), do: Access.financial?(actor)

  @doc """
  Makes an answer safe and JSON friendly: without financial access every money key is dropped (`money_keys/0`); a
  `key` field (series and tile ids, which the API JSON would treat as a secret) becomes `id`, and flags lose their
  question mark (`present?` → `present`).
  """
  def scrub(value, actor), do: value |> strip(financial?(actor)) |> rekey()

  defp strip(%Date{} = v, _), do: v
  defp strip(%DateTime{} = v, _), do: v
  defp strip(%NaiveDateTime{} = v, _), do: v
  defp strip(%Decimal{} = v, _), do: v
  defp strip(%{__struct__: _} = struct, financial?), do: struct |> Map.from_struct() |> strip(financial?)

  defp strip(map, financial?) when is_map(map) do
    map
    |> Enum.reject(fn {k, _} -> not financial? and money_key?(k) end)
    |> Map.new(fn {k, v} -> {k, strip(v, financial?)} end)
  end

  defp strip(list, financial?) when is_list(list), do: Enum.map(list, &strip(&1, financial?))
  defp strip(tuple, financial?) when is_tuple(tuple), do: tuple |> Tuple.to_list() |> strip(financial?)
  defp strip(value, _), do: value

  defp money_key?(key) when is_atom(key), do: key in @money_keys
  defp money_key?(key) when is_binary(key), do: key in Enum.map(@money_keys, &Atom.to_string/1)
  defp money_key?(_), do: false

  defp rekey(%{__struct__: _} = v), do: v

  defp rekey(map) when is_map(map) do
    map =
      case map do
        %{key: key} when not is_map_key(map, :id) -> map |> Map.delete(:key) |> Map.put(:id, key)
        %{"key" => key} when not is_map_key(map, "id") -> map |> Map.delete("key") |> Map.put("id", key)
        %{key: key} -> map |> Map.delete(:key) |> Map.put(:item_key, key)
        _ -> map
      end

    Map.new(map, fn {k, v} -> {flag(k), rekey(v)} end)
  end

  defp rekey(list) when is_list(list), do: Enum.map(list, &rekey/1)
  defp rekey(value), do: value

  defp flag(key) when is_atom(key) do
    text = Atom.to_string(key)
    if String.ends_with?(text, "?"), do: String.trim_trailing(text, "?"), else: key
  end

  defp flag(key), do: key

  @doc "The app with `id` when the actor may see it (unknown, other tenant and restricted look the same: `nil`)."
  @spec fetch_app(Actor.t(), term()) :: map() | nil
  def fetch_app(%Actor{} = actor, id) when is_binary(id) and id != "" do
    App |> Ash.Query.filter(id == ^id) |> Ash.read_one!(Tenancy.opts(actor))
  rescue
    _ -> nil
  end

  def fetch_app(_actor, _id), do: nil

  @doc """
  `{offset, limit}` of a self-paging operation: `input` carries `limit` and `cursor`, which the executor has already
  checked (an unreadable cursor never gets here; it would start at the beginning).
  """
  @spec paging(map(), String.t()) :: {non_neg_integer(), pos_integer()}
  def paging(input, name) do
    limit = input["limit"] || 50

    case input["cursor"] && Executor.decode_cursor(input["cursor"], name) do
      {:ok, offset} -> {offset, limit}
      _ -> {0, limit}
    end
  end

  @doc "Cursor of the page after `offset + count` when `more?`."
  def next_cursor(true, offset, count, name), do: Executor.encode_cursor(offset + count, name)
  def next_cursor(_more?, _offset, _count, _name), do: nil

  @doc ~S|`"en"` or `"de"` (default) from an input `locale`.|
  def locale(%{"locale" => "en"}), do: "en"
  def locale(_input), do: "de"

  @doc "Locale property of an input schema."
  def locale_prop, do: %{type: "string", enum: ["de", "en"], description: "Language of texts (default de)"}
end
