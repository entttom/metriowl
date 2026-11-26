defmodule ReviewRelay.Sales.DashboardLayout do
  @moduledoc """
  The blocks of the `/sales` page (`scope :sales`) and of the personal overview `/` (`scope :home`) and their
  arrangement (pure, no database).

  A layout is a list of blocks in display order:

      %{id: "apps", width: "half", collapsed: false, hidden: false, settings: %{"view" => "table", "sort" => "revenue", "top" => 10}}

  * `id` – one of `blocks/1` of the scope, or a chart block `chart-<key>` (`chart?/1`), which can exist several
    times, is added with `add_chart/3` and removed with `remove/2`. Unknown ids are dropped; fixed blocks missing from
    a stored layout are appended at the end (visible), so a block added in a later release shows up on every saved
    dashboard.
  * `width` – `"full"` or `"half"` (two half blocks share a row on wide screens).
  * `collapsed` – only the title bar is shown and the block loads no data until it is opened.
  * `hidden` – not shown at all (and not loaded); it can be added again in the customise mode.
  * `settings` – presentation of the block (`settings_spec/1`), never a data filter: the app list (`apps`) has
    `view` (`cards`/`table`), `sort` and `top`; the product table (`products`) has `sort` and `top`; a chart block
    has the settings of `ReviewRelay.Sales.Charts.settings_spec/0`.
  * At most `max_visible/0` blocks are visible at once (adding a chart or showing a hidden block beyond that fails).

  `normalize/1` makes any (stored, client supplied) value valid and never raises.
  """

  @blocks ~w(kpis stores series apps breakdown subscriptions products combined status)
  @home_blocks ~w(kpis earnings goal next incidents top_apps health backup)
  @widths ~w(full half)
  @max_visible 12

  @settings %{
    "apps" => %{
      "view" => {~w(cards table), "cards"},
      "sort" => {~w(downloads revenue change name), "downloads"},
      "top" => {[0, 5, 10, 20], 0}
    },
    "products" => %{
      "sort" => {~w(downloads units revenue name), "downloads"},
      "top" => {[5, 10, 20, 50], 50}
    }
  }

  @type block :: %{
          id: String.t(),
          width: String.t(),
          collapsed: boolean(),
          hidden: boolean(),
          settings: %{String.t() => String.t() | integer()}
        }
  @type t :: [block()]

  @doc "All fixed block ids of a scope (`:sales` default, `:home`) in the default order."
  @spec blocks(:sales | :home) :: [String.t()]
  def blocks(scope \\ :sales)
  def blocks(:home), do: @home_blocks
  def blocks(_sales), do: @blocks

  @doc "Most visible blocks per layout."
  def max_visible, do: @max_visible

  @doc "True for the id of a chart block (`chart-` and 1 to 16 lower-case letters or digits)."
  @spec chart?(term()) :: boolean()
  def chart?("chart-" <> key), do: key =~ ~r/^[a-z0-9]{1,16}$/
  def chart?(_), do: false

  @doc "Allowed widths."
  @spec widths() :: [String.t()]
  def widths, do: @widths

  @doc "`%{setting => {allowed values, default}}` of a block (`%{}` for blocks without settings)."
  @spec settings_spec(String.t()) :: %{String.t() => {list(), term()}}
  def settings_spec(block) do
    if chart?(block), do: ReviewRelay.Sales.Charts.settings_spec(), else: Map.get(@settings, block, %{})
  end

  @doc "The default layout of a scope: every block visible in the default order (`/sales`: full width)."
  @spec default(:sales | :home) :: t()
  def default(scope \\ :sales)

  def default(:home) do
    arrange(
      @home_blocks,
      %{
        "earnings" => %{width: "half"},
        "goal" => %{width: "half"},
        "next" => %{width: "half"},
        "incidents" => %{width: "half"},
        "top_apps" => %{width: "half"}
      },
      :home
    )
  end

  def default(_sales), do: Enum.map(@blocks, &block/1)

  @doc """
  Built-in starting points for a new dashboard: `{key, layout, filter params}`. `"overview"` is the default page,
  `"revenue"` puts money first, `"downloads"` downloads and reach.
  """
  @spec presets() :: [%{key: String.t(), layout: t(), filters: map()}]
  def presets do
    [
      %{key: "overview", layout: default(), filters: %{}},
      %{
        key: "revenue",
        layout:
          arrange(
            ~w(kpis series stores apps products subscriptions combined status breakdown),
            %{
              "apps" => %{width: "half", settings: %{"view" => "table", "sort" => "revenue", "top" => 10}},
              "products" => %{width: "half", settings: %{"sort" => "revenue", "top" => 10}},
              "breakdown" => %{hidden: true},
              "combined" => %{hidden: true}
            }
          ),
        filters: %{}
      },
      %{
        key: "downloads",
        layout:
          arrange(
            ~w(kpis series apps breakdown combined stores subscriptions products status),
            %{
              "apps" => %{settings: %{"sort" => "downloads"}},
              "subscriptions" => %{hidden: true},
              "products" => %{hidden: true},
              "status" => %{collapsed: true}
            }
          ),
        filters: %{"kind" => "app"}
      },
      %{
        key: "earnings",
        layout:
          arrange(
            ~w(kpis chart-earnings apps products series stores subscriptions combined status breakdown),
            %{
              "chart-earnings" => %{
                settings: %{
                  "metric" => "earnings",
                  "split" => "app",
                  "display" => "bars",
                  "granularity" => "day",
                  "top" => 5
                }
              },
              "apps" => %{width: "half", settings: %{"view" => "table", "sort" => "revenue", "top" => 10}},
              "products" => %{width: "half", settings: %{"sort" => "revenue", "top" => 10}},
              "series" => %{collapsed: true},
              "breakdown" => %{hidden: true},
              "combined" => %{hidden: true}
            }
          ),
        filters: %{}
      }
    ]
  end

  @doc """
  Built-in starting points of the overview: `"all"` (everything, the default), `"support"` (reviews and issues, no
  money) and `"revenue"` (earnings, goal, top apps and an earnings chart first).
  """
  @spec home_presets() :: [%{key: String.t(), layout: t(), filters: map()}]
  def home_presets do
    [
      %{key: "all", layout: default(:home), filters: %{}},
      %{
        key: "support",
        layout:
          arrange(
            ~w(kpis next incidents health backup earnings goal top_apps),
            %{
              "next" => %{width: "half"},
              "incidents" => %{width: "half"},
              "earnings" => %{hidden: true},
              "goal" => %{hidden: true},
              "top_apps" => %{hidden: true}
            },
            :home
          ),
        filters: %{}
      },
      %{
        key: "revenue",
        layout:
          arrange(
            ~w(earnings goal chart-earnings top_apps kpis next incidents health backup),
            %{
              "earnings" => %{width: "half"},
              "goal" => %{width: "half"},
              "chart-earnings" => %{
                settings: %{
                  "metric" => "earnings",
                  "split" => "app",
                  "display" => "bars",
                  "granularity" => "day",
                  "period" => 30
                }
              },
              "top_apps" => %{width: "half"},
              "kpis" => %{collapsed: true},
              "next" => %{width: "half", collapsed: true},
              "incidents" => %{width: "half", collapsed: true}
            },
            :home
          ),
        filters: %{}
      }
    ]
  end

  @doc "The built-in overview preset with `key`, or `nil`."
  @spec home_preset(String.t()) :: map() | nil
  def home_preset(key), do: Enum.find(home_presets(), &(&1.key == key))

  @doc "The built-in preset with `key`, or `nil`."
  @spec preset(String.t()) :: map() | nil
  def preset(key), do: Enum.find(presets(), &(&1.key == key))

  @doc """
  A valid layout from a decoded JSON list (string or atom keys) or a JSON string. Invalid entries are dropped,
  duplicates keep their first position, missing blocks are appended.
  """
  @spec normalize(term(), :sales | :home) :: t()
  def normalize(json, scope \\ :sales)

  def normalize(json, scope) when is_binary(json) do
    case Jason.decode(json) do
      {:ok, list} -> normalize(list, scope)
      _ -> default(scope)
    end
  end

  def normalize(list, scope) when is_list(list) do
    fixed = blocks(scope)

    known =
      list
      |> Enum.map(&entry/1)
      |> Enum.reject(&is_nil/1)
      |> Enum.filter(&(&1.id in fixed or chart?(&1.id)))
      |> Enum.uniq_by(& &1.id)

    present = MapSet.new(known, & &1.id)
    known ++ (fixed |> Enum.reject(&MapSet.member?(present, &1)) |> Enum.map(&block/1))
  end

  def normalize(_, scope), do: default(scope)

  @doc "The layout as JSON for storage."
  @spec encode(t(), :sales | :home) :: String.t()
  def encode(layout, scope \\ :sales), do: layout |> normalize(scope) |> Jason.encode!()

  @doc "Number of visible (not hidden) blocks among `available` ids (chart blocks always count)."
  @spec visible_count(t(), [String.t()] | nil) :: non_neg_integer()
  def visible_count(layout, available \\ nil) do
    Enum.count(layout, &(not &1.hidden and (is_nil(available) or &1.id in available or chart?(&1.id))))
  end

  @doc """
  Adds a chart block with `settings` after the visible blocks: `{:ok, layout, id}`, or `{:error, :limit}` when
  `max_visible/0` blocks are visible already. `available` as in `visible_count/2`.
  """
  @spec add_chart(t(), map(), [String.t()] | nil) :: {:ok, t(), String.t()} | {:error, :limit}
  def add_chart(layout, settings, available \\ nil) do
    if visible_count(layout, available) >= @max_visible do
      {:error, :limit}
    else
      id = new_chart_id(layout)
      chart = %{id: id, width: "full", collapsed: false, hidden: false, settings: settings(id, settings || %{})}
      {visible, hidden} = Enum.split_with(layout, &(not &1.hidden))
      {:ok, visible ++ [chart] ++ hidden, id}
    end
  end

  @doc "Removes a chart block (fixed blocks can only be hidden)."
  @spec remove(t(), String.t()) :: t()
  def remove(layout, id) do
    if chart?(id), do: Enum.reject(layout, &(&1.id == id)), else: layout
  end

  defp new_chart_id(layout) do
    taken = MapSet.new(layout, & &1.id)

    Stream.repeatedly(fn ->
      "chart-" <> (6 |> :crypto.strong_rand_bytes() |> Base.encode32(case: :lower, padding: false) |> binary_part(0, 8))
    end)
    |> Enum.find(&(not MapSet.member?(taken, &1)))
  end

  @doc "The block with `id` of a layout (a default block if it is missing)."
  @spec get(t(), String.t()) :: block()
  def get(layout, id), do: Enum.find(layout, &(&1.id == id)) || block(id)

  @doc "Ids of the blocks that are shown and open (their data is loaded)."
  @spec open_ids(t()) :: MapSet.t(String.t())
  def open_ids(layout) do
    layout |> Enum.reject(&(&1.hidden or &1.collapsed)) |> MapSet.new(& &1.id)
  end

  @doc "Changes one block (`changes`: `:width`, `:collapsed`, `:hidden`, `:settings` – merged); unknown ids: unchanged."
  @spec update(t(), String.t(), map()) :: t()
  def update(layout, id, changes) when is_map(changes) do
    Enum.map(layout, fn
      %{id: ^id} = block ->
        settings = Map.merge(block.settings, Map.get(changes, :settings, %{}))

        block
        |> Map.merge(Map.take(changes, [:width, :collapsed, :hidden]))
        |> Map.put(:settings, settings)
        |> entry()

      block ->
        block
    end)
  end

  @doc """
  Moves a block one step `:up` or `:down` among the visible blocks (hidden ones keep their place). `available` limits
  the blocks that are shown at all (e.g. the store comparison only exists with Google Play).
  """
  @spec move(t(), String.t(), :up | :down, [String.t()]) :: t()
  def move(layout, id, direction, available \\ @blocks) when direction in [:up, :down] do
    visible = layout |> Enum.reject(&(&1.hidden or (&1.id not in available and not chart?(&1.id)))) |> Enum.map(& &1.id)
    index = Enum.find_index(visible, &(&1 == id))
    target = index && if(direction == :up, do: index - 1, else: index + 1)

    if is_nil(index) or target < 0 or target >= length(visible) do
      layout
    else
      other = Enum.at(visible, target)
      swap(layout, id, other)
    end
  end

  @doc """
  Puts the visible blocks in the order of `ids` (the result of a drag and drop); ids that are not visible blocks are
  ignored, visible blocks missing from `ids` keep their relative order after the given ones, hidden blocks follow.
  """
  @spec reorder(t(), [String.t()]) :: t()
  def reorder(layout, ids) when is_list(ids) do
    {visible, hidden} = Enum.split_with(layout, &(not &1.hidden))
    by_id = Map.new(visible, &{&1.id, &1})
    ordered = ids |> Enum.filter(&is_binary/1) |> Enum.uniq() |> Enum.map(&Map.get(by_id, &1)) |> Enum.reject(&is_nil/1)
    placed = MapSet.new(ordered, & &1.id)
    ordered ++ Enum.reject(visible, &MapSet.member?(placed, &1.id)) ++ hidden
  end

  def reorder(layout, _ids), do: layout

  @doc "A setting of a block (its default when unset)."
  @spec setting(block(), String.t()) :: term()
  def setting(%{id: id, settings: settings}, key) do
    case settings_spec(id) do
      %{^key => {_allowed, default}} -> Map.get(settings, key, default)
      _ -> nil
    end
  end

  # ------------------------------------------------------------------------------------------------ internals

  defp swap(layout, a, b) do
    Enum.map(layout, fn
      %{id: ^a} -> Enum.find(layout, &(&1.id == b))
      %{id: ^b} -> Enum.find(layout, &(&1.id == a))
      block -> block
    end)
  end

  defp arrange(order, overrides, scope \\ :sales) do
    order
    |> Enum.map(fn id ->
      changes = Map.get(overrides, id, %{})
      settings = Map.get(changes, :settings, %{})
      id |> block() |> Map.merge(Map.drop(changes, [:settings])) |> Map.put(:settings, settings)
    end)
    |> normalize(scope)
  end

  defp block(id), do: %{id: id, width: "full", collapsed: false, hidden: false, settings: %{}}

  defp entry(map) when is_map(map) do
    id = field(map, :id)

    if is_binary(id) and (id in @blocks or id in @home_blocks or chart?(id)) do
      %{
        id: id,
        width: if(field(map, :width) in @widths, do: field(map, :width), else: "full"),
        collapsed: field(map, :collapsed) == true,
        hidden: field(map, :hidden) == true,
        settings: settings(id, field(map, :settings))
      }
    end
  end

  defp entry(_), do: nil

  defp settings(id, value) when is_map(value) do
    id
    |> settings_spec()
    |> Enum.reduce(%{}, fn {key, {allowed, _default}}, acc ->
      case coerce(Map.get(value, key), allowed) do
        nil -> acc
        parsed -> Map.put(acc, key, parsed)
      end
    end)
  end

  defp settings(_id, _value), do: %{}

  defp coerce(value, allowed) when is_binary(value) do
    cond do
      value in allowed ->
        value

      Enum.all?(allowed, &is_integer/1) ->
        case Integer.parse(value) do
          {int, ""} -> if(int in allowed, do: int)
          _ -> nil
        end

      true ->
        nil
    end
  end

  defp coerce(value, allowed) when is_integer(value), do: if(value in allowed, do: value)
  defp coerce(_value, _allowed), do: nil

  defp field(map, key), do: Map.get(map, key, Map.get(map, Atom.to_string(key)))
end
