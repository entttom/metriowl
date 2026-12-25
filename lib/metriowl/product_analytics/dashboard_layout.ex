defmodule MetriOwl.ProductAnalytics.DashboardLayout do
  @moduledoc """
  Personal layout of the product analytics overview (like Aptabase's dashboard widgets): which blocks are shown, in
  which order and width, which are collapsed, and the events of the comparison chart. Stored per user in
  `pa_dashboard_layouts` (`MetriOwl.ProductAnalytics.DashboardLayoutRecord`, owner-only policy).

  A block is `%{id, width ("full" | "half"), collapsed, hidden, settings}`. Unknown ids are dropped, missing blocks are
  added with their defaults, so new blocks appear for everyone after an update.

  One layout serves both views of the overview: version and build numbers only mean something within one app, so the
  view of several apps shows the block `apps` (comparison of the apps) instead of `versions` and `builds`
  (`available/1`). Blocks of the other view keep their place. The rendering reuses the block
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
    {"apps", "full"},
    {"versions", "half"},
    {"devices", "half"},
    {"builds", "half"},
    {"platforms", "half"},
    {"browsers", "half"},
    {"regions", "half"}
  ]
  @ids Enum.map(@blocks, &elem(&1, 0))
  @one_app_only ~w(versions builds)
  @several_apps_only ~w(apps)
  @widths ~w(full half)
  @max_events 8

  @doc "Block ids in default order."
  def ids, do: @ids

  @doc "Block ids of the view of several apps (`mixed?`, see `Metrics.mixed?/2`) or of one app."
  def available(true), do: @ids -- @one_app_only
  def available(false), do: @ids -- @several_apps_only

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

    missing = Enum.reject(default(), fn b -> Enum.any?(known, &(&1.id == b.id)) end)
    place_apps(known, missing)
  end

  def normalize(_), do: default()

  # Layouts stored before the block `apps` existed get it where the versions are, which it replaces.
  defp place_apps(known, missing) do
    index = Enum.find_index(known, &(&1.id == "versions"))
    {apps, rest} = Enum.split_with(missing, &(&1.id == "apps"))
    if index && apps != [], do: List.insert_at(known, index, hd(apps)) ++ rest, else: known ++ missing
  end

  defp settings("compare", %{"events" => events}) when is_list(events) do
    %{
      "events" =>
        events |> Enum.filter(&(is_binary(&1) and byte_size(&1) in 1..60)) |> Enum.uniq() |> Enum.take(@max_events)
    }
  end

  defp settings("compare", _), do: %{"events" => []}
  defp settings(_id, _), do: %{}

  @doc "Moves a block one place up or down among the visible blocks of `available`."
  def move(layout, id, dir, available \\ @ids) do
    index = Enum.find_index(layout, &(&1.id == id))
    shown = for {b, i} <- Enum.with_index(layout), not b.hidden and b.id in available, do: i

    target =
      cond do
        is_nil(index) -> nil
        dir == "up" -> shown |> Enum.filter(&(&1 < index)) |> List.last()
        true -> Enum.find(shown, &(&1 > index))
      end

    if target do
      a = Enum.at(layout, index)
      b = Enum.at(layout, target)
      layout |> List.replace_at(index, b) |> List.replace_at(target, a)
    else
      layout
    end
  end

  @doc "Puts the blocks in the order of `ids` (from drag and drop); blocks not listed keep their place."
  def reorder(layout, ids) when is_list(ids) do
    ordered = ids |> Enum.uniq() |> Enum.flat_map(fn id -> Enum.filter(layout, &(&1.id == id)) end)
    listed = Enum.map(ordered, & &1.id)

    {layout, []} =
      Enum.map_reduce(layout, ordered, fn block, rest ->
        if block.id in listed, do: {hd(rest), tl(rest)}, else: {block, rest}
      end)

    layout
  end

  @doc "Changes one block with `fun`."
  def update(layout, id, fun), do: Enum.map(layout, &if(&1.id == id, do: fun.(&1), else: &1))

  @doc "Sets the events of the comparison chart."
  def put_events(layout, events),
    do: update(layout, "compare", &%{&1 | settings: settings("compare", %{"events" => events})})

  @doc "Events of the comparison chart."
  def events(layout), do: get_in(Enum.find(layout, &(&1.id == "compare")) || %{}, [:settings, "events"]) || []

  @doc "Visible blocks of `available` (default: of both views)."
  def visible(layout, available \\ @ids), do: Enum.filter(layout, &(not &1.hidden and &1.id in available))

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
