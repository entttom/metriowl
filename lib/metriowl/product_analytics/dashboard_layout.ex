defmodule MetriOwl.ProductAnalytics.DashboardLayout do
  @moduledoc """
  Personal layout of the product analytics overview (like Aptabase's dashboard widgets): which blocks are shown, in
  which order and width, which are collapsed, and the events of the comparison chart. Stored per user in
  `pa_dashboard_layouts` (`MetriOwl.ProductAnalytics.DashboardLayoutRecord`, owner-only policy).

  A block is `%{id, width ("full" | "half"), collapsed, hidden, settings}`. Unknown ids are dropped, missing blocks are
  appended with their defaults, so new blocks appear for everyone after an update. The rendering reuses the block
  frame of the sales area (`MetriOwlWeb.SalesLive.Board`), which only needs these fields.
  """

  alias MetriOwl.{Actor, Tenancy}
  alias MetriOwl.ProductAnalytics.DashboardLayoutRecord

  require Ash.Query

  @blocks [
    {"kpis", "full"},
    {"windows", "full"},
    {"trend", "full"},
    {"compare", "full"},
    {"activity", "full"},
    {"countries", "half"},
    {"os", "half"},
    {"versions", "half"},
    {"devices", "half"},
    {"builds", "half"},
    {"platforms", "half"},
    {"browsers", "half"},
    {"regions", "half"}
  ]
  @ids Enum.map(@blocks, &elem(&1, 0))
  @widths ~w(full half)
  @max_events 8

  @doc "Block ids in default order."
  def ids, do: @ids

  @doc "Default layout."
  def default, do: Enum.map(@blocks, fn {id, width} -> block(id, width) end)

  defp block(id, width),
    do: %{
      id: id,
      width: width,
      collapsed: false,
      hidden: false,
      settings: if(id == "compare", do: %{"events" => []}, else: %{})
    }

  @doc "Normalises decoded JSON (a list of maps) to a complete layout."
  def normalize(list) when is_list(list) do
    known =
      list
      |> Enum.filter(&(is_map(&1) and &1["id"] in @ids))
      |> Enum.uniq_by(& &1["id"])
      |> Enum.map(fn m ->
        default = Enum.find(default(), &(&1.id == m["id"]))

        %{
          default
          | width: if(m["width"] in @widths, do: m["width"], else: default.width),
            collapsed: m["collapsed"] == true,
            hidden: m["hidden"] == true,
            settings: settings(m["id"], m["settings"])
        }
      end)

    known ++ Enum.reject(default(), fn b -> Enum.any?(known, &(&1.id == b.id)) end)
  end

  def normalize(_), do: default()

  defp settings("compare", %{"events" => events}) when is_list(events) do
    %{
      "events" =>
        events |> Enum.filter(&(is_binary(&1) and byte_size(&1) in 1..60)) |> Enum.uniq() |> Enum.take(@max_events)
    }
  end

  defp settings("compare", _), do: %{"events" => []}
  defp settings(_id, _), do: %{}

  @doc "Moves a block one place up or down."
  def move(layout, id, dir) do
    index = Enum.find_index(layout, &(&1.id == id))
    target = if dir == "up", do: index && index - 1, else: index && index + 1

    if is_integer(index) and target >= 0 and target < length(layout) do
      a = Enum.at(layout, index)
      b = Enum.at(layout, target)
      layout |> List.replace_at(index, b) |> List.replace_at(target, a)
    else
      layout
    end
  end

  @doc "Puts the blocks in the order of `ids` (from drag and drop); blocks not listed keep their relative order at the end."
  def reorder(layout, ids) when is_list(ids) do
    ordered = Enum.flat_map(ids, fn id -> Enum.filter(layout, &(&1.id == id)) end)
    ordered ++ Enum.reject(layout, &(&1 in ordered))
  end

  @doc "Changes one block with `fun`."
  def update(layout, id, fun), do: Enum.map(layout, &if(&1.id == id, do: fun.(&1), else: &1))

  @doc "Sets the events of the comparison chart."
  def put_events(layout, events),
    do: update(layout, "compare", &%{&1 | settings: settings("compare", %{"events" => events})})

  @doc "Events of the comparison chart."
  def events(layout), do: get_in(Enum.find(layout, &(&1.id == "compare")) || %{}, [:settings, "events"]) || []

  @doc "Visible blocks."
  def visible(layout), do: Enum.reject(layout, & &1.hidden)

  # ------------------------------------------------------------------------------------------------ storage

  @doc "The layout of the actor's user, also through an API token of that user (the default without a stored one)."
  def get(%Actor{kind: kind, user_id: user_id} = actor) when kind in [:user, :api_token] and is_binary(user_id) do
    case record(actor) do
      %DashboardLayoutRecord{layout_json: json} ->
        case Jason.decode(json) do
          {:ok, list} -> normalize(list)
          _ -> default()
        end

      _ ->
        default()
    end
  end

  def get(_actor), do: default()

  @doc "Stores the layout of the actor's user (also through an API token of that user). Returns the normalised layout."
  def save(%Actor{kind: kind, user_id: user_id} = actor, layout)
      when kind in [:user, :api_token] and is_binary(user_id) do
    layout = layout |> Enum.map(&Map.new(&1, fn {k, v} -> {to_string(k), v} end)) |> normalize()
    json = Jason.encode!(Enum.map(layout, &Map.take(&1, [:id, :width, :collapsed, :hidden, :settings])))
    opts = Tenancy.opts(actor)

    case record(actor) do
      %DashboardLayoutRecord{} = row ->
        row |> Ash.Changeset.for_update(:update, %{layout_json: json}) |> Ash.update!(opts)

      nil ->
        DashboardLayoutRecord
        |> Ash.Changeset.for_create(:create, %{user_id: user_id, scope: "overview", layout_json: json})
        |> Ash.create!(opts)
    end

    layout
  end

  def save(_actor, layout), do: layout

  defp record(%Actor{user_id: user_id} = actor) do
    DashboardLayoutRecord
    |> Ash.Query.filter(user_id == ^user_id and scope == "overview")
    |> Ash.read_one!(Tenancy.opts(actor))
  rescue
    _ -> nil
  end
end
