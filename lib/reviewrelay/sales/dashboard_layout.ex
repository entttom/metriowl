defmodule ReviewRelay.Sales.DashboardLayout do
  @moduledoc """
  The blocks of the `/sales` page and their arrangement (pure, no database).

  A layout is a list of blocks in display order:

      %{id: "apps", width: "half", collapsed: false, hidden: false, settings: %{"view" => "table", "sort" => "revenue", "top" => 10}}

  * `id` – one of `blocks/0`. Unknown ids are dropped; blocks missing from a stored layout are appended at the end
    (visible), so a block added in a later release shows up on every saved dashboard.
  * `width` – `"full"` or `"half"` (two half blocks share a row on wide screens).
  * `collapsed` – only the title bar is shown and the block loads no data until it is opened.
  * `hidden` – not shown at all (and not loaded); it can be added again in the customise mode.
  * `settings` – presentation of the block (`settings_spec/1`), never a data filter: the app list (`apps`) has
    `view` (`cards`/`table`), `sort` and `top`; the product table (`products`) has `sort` and `top`.

  `normalize/1` makes any (stored, client supplied) value valid and never raises.
  """

  @blocks ~w(kpis stores series apps breakdown subscriptions products combined status)
  @widths ~w(full half)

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

  @doc "All block ids in the default order."
  @spec blocks() :: [String.t()]
  def blocks, do: @blocks

  @doc "Allowed widths."
  @spec widths() :: [String.t()]
  def widths, do: @widths

  @doc "`%{setting => {allowed values, default}}` of a block (`%{}` for blocks without settings)."
  @spec settings_spec(String.t()) :: %{String.t() => {list(), term()}}
  def settings_spec(block), do: Map.get(@settings, block, %{})

  @doc "The default layout: every block visible, full width, in the default order."
  @spec default() :: t()
  def default, do: Enum.map(@blocks, &block/1)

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
      }
    ]
  end

  @doc "The built-in preset with `key`, or `nil`."
  @spec preset(String.t()) :: map() | nil
  def preset(key), do: Enum.find(presets(), &(&1.key == key))

  @doc """
  A valid layout from a decoded JSON list (string or atom keys) or a JSON string. Invalid entries are dropped,
  duplicates keep their first position, missing blocks are appended.
  """
  @spec normalize(term()) :: t()
  def normalize(json) when is_binary(json) do
    case Jason.decode(json) do
      {:ok, list} -> normalize(list)
      _ -> default()
    end
  end

  def normalize(list) when is_list(list) do
    known =
      list
      |> Enum.map(&entry/1)
      |> Enum.reject(&is_nil/1)
      |> Enum.uniq_by(& &1.id)

    present = MapSet.new(known, & &1.id)
    known ++ (@blocks |> Enum.reject(&MapSet.member?(present, &1)) |> Enum.map(&block/1))
  end

  def normalize(_), do: default()

  @doc "The layout as JSON for storage."
  @spec encode(t()) :: String.t()
  def encode(layout), do: layout |> normalize() |> Jason.encode!()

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
    visible = layout |> Enum.reject(&(&1.hidden or &1.id not in available)) |> Enum.map(& &1.id)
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

  defp arrange(order, overrides) do
    order
    |> Enum.map(fn id ->
      changes = Map.get(overrides, id, %{})
      settings = Map.get(changes, :settings, %{})
      id |> block() |> Map.merge(Map.drop(changes, [:settings])) |> Map.put(:settings, settings)
    end)
    |> normalize()
  end

  defp block(id), do: %{id: id, width: "full", collapsed: false, hidden: false, settings: %{}}

  defp entry(map) when is_map(map) do
    id = field(map, :id)

    if id in @blocks do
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
