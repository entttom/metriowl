defmodule MetriOwlWeb.SalesLive.Board do
  @moduledoc """
  The customisable parts of `/sales`: the dashboard bar (tabs of the personal dashboards, create/copy/rename/delete,
  team templates), the frame of every block (collapse, and in the customise mode drag handle, move, width, settings,
  hide) and the customise toolbar with the hidden blocks. Data lives in `MetriOwl.Sales.Dashboards`, the block
  model in `MetriOwl.Sales.DashboardLayout`; the events are handled by `MetriOwlWeb.SalesLive.Overview`.
  """
  use MetriOwlWeb, :html

  alias MetriOwl.Sales.DashboardLayout
  alias MetriOwlWeb.SalesLive.{ChartBlock, State}

  @doc "Title of a block (customise mode, collapsed bar, hidden list)."
  def block_title("kpis"), do: dgettext("sales", "Key figures")
  def block_title("stores"), do: dgettext("sales", "Stores")
  def block_title("series"), do: dgettext("sales", "Trend")
  def block_title("apps"), do: dgettext("sales", "Apps")
  def block_title("breakdown"), do: dgettext("sales", "Countries and platforms")
  def block_title("subscriptions"), do: dgettext("sales", "Subscriptions")
  def block_title("products"), do: dgettext("sales", "Products")
  def block_title("combined"), do: dgettext("sales", "Reviews and sales")
  def block_title("status"), do: dgettext("sales", "Data status")
  def block_title(other), do: other

  @doc "Title of a block of a layout (chart blocks are named after their settings)."
  def title_of(%{id: id, settings: settings}, titles \\ &block_title/1) do
    if DashboardLayout.chart?(id), do: ChartBlock.title(settings), else: titles.(id)
  end

  @doc "Label of a block setting value."
  def setting_label("view", "cards"), do: dgettext("sales", "Cards")
  def setting_label("view", "table"), do: dgettext("sales", "Table")
  def setting_label("sort", "downloads"), do: dgettext("sales", "Downloads")
  def setting_label("sort", "revenue"), do: dgettext("sales", "Revenue")
  def setting_label("sort", "change"), do: dgettext("sales", "Change")
  def setting_label("sort", "name"), do: dgettext("sales", "Name")
  def setting_label("sort", "units"), do: dgettext("sales", "Units sold")
  def setting_label("top", 0), do: dgettext("sales", "All")
  def setting_label("top", n) when is_integer(n), do: dgettext("sales", "Top %{count}", count: n)
  def setting_label(_key, value), do: to_string(value)

  @doc "Label of a block setting."
  def setting_name("view"), do: dgettext("sales", "Display")
  def setting_name("sort"), do: dgettext("sales", "Sort by")
  def setting_name("top"), do: dgettext("sales", "Show")
  def setting_name(other), do: other

  # ------------------------------------------------------------------------------------------------ dashboard bar

  attr :dashboards, :list, required: true
  attr :current, :map, default: nil
  attr :templates, :list, default: []
  attr :can_admin, :boolean, default: false
  attr :editing, :boolean, default: false
  attr :locale, :string, required: true

  @doc "Tabs of the personal dashboards plus the menus to create and manage them."
  def dashboard_bar(assigns) do
    ~H"""
    <div class="sxBoardBar" id="sales-dashboards">
      <nav class="sxBoardTabs" aria-label={dgettext("sales", "Dashboards")}>
        <.link
          :for={dashboard <- @dashboards}
          patch={State.href("/sales", %{"d" => dashboard.id})}
          class={["sxBoardTab", @current && @current.id == dashboard.id && "active"]}
          aria-current={if @current && @current.id == dashboard.id, do: "page"}
          data-dashboard={dashboard.id}
        >
          {dashboard.name}
        </.link>
        <details class="sxMenu" id="sales-dashboard-new" phx-mounted={JS.ignore_attributes(["open"])}>
          <summary class="button ghost sm" aria-label={dgettext("sales", "New dashboard")}>
            + <span class="sxHideSm">{dgettext("sales", "New dashboard")}</span>
          </summary>
          <div class="sxMenuPanel">
            <form id="sales-dashboard-create" phx-submit="dash_create" class="sxMenuForm">
              <label class="sxField">
                <span>{dgettext("sales", "Name")}</span>
                <input type="text" name="name" maxlength="60" autocomplete="off" />
              </label>
              <label class="sxField">
                <span>{dgettext("sales", "Start from")}</span>
                <select name="from">
                  <optgroup label={dgettext("sales", "Templates")}>
                    <option :for={preset <- DashboardLayout.presets()} value={"preset:" <> preset.key}>
                      {MetriOwl.Sales.Dashboards.preset_name(preset.key, @locale)}
                    </option>
                    <option value="blank">{dgettext("sales", "Default layout")}</option>
                  </optgroup>
                  <optgroup :if={@templates != []} label={dgettext("sales", "Team templates")}>
                    <option :for={template <- @templates} value={"template:" <> template.id}>
                      {template.name}
                    </option>
                  </optgroup>
                  <optgroup :if={@current} label={dgettext("sales", "Copy")}>
                    <option value={"copy:" <> @current.id}>
                      {dgettext("sales", "Copy of “%{name}”", name: @current.name)}
                    </option>
                  </optgroup>
                </select>
              </label>
              <button type="submit" class="button sm">{dgettext("sales", "Create dashboard")}</button>
            </form>
            <div :if={@can_admin and @templates != []} class="sxMenuSection">
              <p class="sxFieldLabel">{dgettext("sales", "Team templates")}</p>
              <ul class="sxPlainList">
                <li :for={template <- @templates} data-template={template.id}>
                  <span>{template.name}</span>
                  <button
                    type="button"
                    class="button ghost sm"
                    phx-click="template_delete"
                    phx-value-id={template.id}
                    data-confirm={dgettext("sales", "Delete the team template “%{name}”?", name: template.name)}
                  >
                    {dgettext("sales", "Delete")}
                  </button>
                </li>
              </ul>
            </div>
          </div>
        </details>
      </nav>
      <div :if={@current} class="sxBoardActions">
        <button
          type="button"
          class={["button sm", if(@editing, do: "", else: "secondary")]}
          phx-click="customize"
          aria-pressed={to_string(@editing)}
          id="sales-customize"
        >
          <.icon name={if @editing, do: "check", else: "settings"} />
          {if @editing, do: dgettext("sales", "Done"), else: dgettext("sales", "Customise")}
        </button>
        <details class="sxMenu sxMenuEnd" id="sales-dashboard-menu" phx-mounted={JS.ignore_attributes(["open"])}>
          <summary class="button ghost sm" aria-label={dgettext("sales", "Dashboard options")}>⋯</summary>
          <div class="sxMenuPanel">
            <form id="sales-dashboard-rename" phx-submit="dash_rename" class="sxMenuForm">
              <label class="sxField">
                <span>{dgettext("sales", "Name")}</span>
                <input type="text" name="name" value={@current.name} maxlength="60" autocomplete="off" required />
              </label>
              <button type="submit" class="button secondary sm">{dgettext("sales", "Rename")}</button>
            </form>
            <div class="sxMenuSection">
              <button type="button" class="button ghost sm" phx-click="dash_copy">
                <.icon name="copy" /> {dgettext("sales", "Duplicate")}
              </button>
              <button :if={@can_admin} type="button" class="button ghost sm" phx-click="dash_publish">
                <.icon name="templates" /> {dgettext("sales", "Publish as team template")}
              </button>
              <button
                :if={length(@dashboards) > 1}
                type="button"
                class="button ghost sm sxDanger"
                phx-click="dash_delete"
                data-confirm={dgettext("sales", "Delete the dashboard “%{name}”?", name: @current.name)}
              >
                <.icon name="close" /> {dgettext("sales", "Delete dashboard")}
              </button>
            </div>
          </div>
        </details>
      </div>
    </div>
    """
  end

  # ------------------------------------------------------------------------------------------------ customise toolbar

  attr :layout, :list, required: true
  attr :available, :list, required: true
  attr :titles, :any, default: &__MODULE__.block_title/1, doc: "block id -> title (fixed blocks)"
  attr :id, :string, default: "sales-customize-panel"
  attr :can_add_chart, :boolean, default: true

  attr :limited, :boolean,
    default: true,
    doc: "false for boards without charts: every fixed block may be visible (no `max_visible/0`)"

  @doc "Shown in the customise mode: what can be done, the hidden blocks to add again, add a chart, reset."
  def customize_panel(assigns) do
    hidden = Enum.filter(assigns.layout, &(&1.hidden and (&1.id in assigns.available or DashboardLayout.chart?(&1.id))))

    full? =
      assigns.limited and
        DashboardLayout.visible_count(assigns.layout, assigns.available) >= DashboardLayout.max_visible()

    assigns = assign(assigns, hidden: hidden, full?: full?)

    ~H"""
    <div class="sxCustomize" id={@id} role="region" aria-label={dgettext("sales", "Customise")}>
      <p class="sxCustomizeHint">
        {dgettext(
          "sales",
          "Drag blocks by their handle or use the arrows, choose half or full width, hide what you do not need. Changes are saved right away."
        )}
      </p>
      <div class="sxCustomizeRow">
        <span class="sxFieldLabel">{dgettext("sales", "Hidden blocks")}</span>
        <span :if={@hidden == []} class="muted">{dgettext("sales", "None")}</span>
        <button
          :for={block <- @hidden}
          type="button"
          class="button secondary sm"
          phx-click="block_show"
          phx-value-id={block.id}
          data-show-block={block.id}
          disabled={@full?}
        >
          + {title_of(block, @titles)}
        </button>
        <button
          :if={@can_add_chart}
          type="button"
          class="button sm"
          phx-click="chart_add"
          id={"#{@id}-add-chart"}
          disabled={@full?}
        >
          <.icon name="trend" /> {dgettext("sales", "Add chart")}
        </button>
        <span :if={@full?} class="muted">
          {dgettext("sales", "At most %{count} blocks can be shown at once.", count: DashboardLayout.max_visible())}
        </span>
        <button
          type="button"
          class="button ghost sm sxPushEnd"
          phx-click="layout_reset"
          data-confirm={dgettext("sales", "Reset the arrangement of this dashboard?")}
        >
          {dgettext("sales", "Reset arrangement")}
        </button>
      </div>
    </div>
    """
  end

  # ------------------------------------------------------------------------------------------------ block frame

  attr :block, :map, required: true
  attr :editing, :boolean, default: false
  attr :first, :boolean, default: false
  attr :last, :boolean, default: false
  attr :titles, :any, default: &__MODULE__.block_title/1, doc: "block id -> title (fixed blocks)"
  attr :id_prefix, :string, default: "sales-block"
  attr :financial, :boolean, default: false
  attr :amounts, :string, default: nil
  attr :home, :boolean, default: false, doc: "overview: chart blocks have a period setting"
  attr :pin, :boolean, default: false, doc: "chart blocks offer \"Pin to overview\""
  slot :inner_block, required: true

  @doc """
  Frame of one block: collapse button (always), and in the customise mode a toolbar with drag handle, arrows, width,
  settings and hide. A collapsed block renders only its title bar (its data is not loaded).
  """
  def block(assigns) do
    chart? = DashboardLayout.chart?(assigns.block.id)

    options =
      if chart?,
        do: ChartBlock.setting_options(assigns.block.settings, assigns.financial, assigns.amounts, assigns.home),
        else: assigns.block.id |> DashboardLayout.settings_spec() |> Map.new(fn {k, {allowed, _}} -> {k, allowed} end)

    assigns =
      assign(assigns,
        title: title_of(assigns.block, assigns.titles),
        chart?: chart?,
        options: options,
        current: Map.new(options, fn {key, _} -> {key, current_setting(assigns.block, key, chart?, assigns)} end)
      )

    ~H"""
    <div
      class={["sxBlock", @editing && "sxEditing"]}
      id={"#{@id_prefix}-#{@block.id}"}
      data-block={@block.id}
      data-width={@block.width}
      data-collapsed={to_string(@block.collapsed)}
    >
      <div :if={@editing} class="sxBlockBar">
        <span
          class="sxGrip"
          data-drag-handle
          role="button"
          tabindex="0"
          aria-label={dgettext("sales", "Move %{block} (arrow keys)", block: @title)}
          title={dgettext("sales", "Drag to move")}
        >
          <i></i><i></i><i></i><i></i><i></i><i></i>
        </span>
        <strong class="sxBlockName">
          {@title}
          <small :if={@block.collapsed} class="muted">{dgettext("sales", "collapsed")}</small>
        </strong>
        <div class="sxBlockTools">
          <button
            type="button"
            class="button ghost sm icon"
            phx-click="block_move"
            phx-value-id={@block.id}
            phx-value-dir="up"
            disabled={@first}
            aria-label={dgettext("sales", "Move up")}
          >
            <.icon name="chevronUp" />
          </button>
          <button
            type="button"
            class="button ghost sm icon"
            phx-click="block_move"
            phx-value-id={@block.id}
            phx-value-dir="down"
            disabled={@last}
            aria-label={dgettext("sales", "Move down")}
          >
            <.icon name="chevronDown" />
          </button>
          <div class="sxSegment" role="group" aria-label={dgettext("sales", "Width")}>
            <button
              :for={width <- DashboardLayout.widths()}
              type="button"
              class={["sxSegmentBtn", @block.width == width && "active"]}
              phx-click="block_width"
              phx-value-id={@block.id}
              phx-value-width={width}
              aria-pressed={to_string(@block.width == width)}
            >
              {if width == "full", do: dgettext("sales", "Full"), else: dgettext("sales", "Half")}
            </button>
          </div>
          <button
            :if={@chart? and @pin}
            type="button"
            class="button ghost sm"
            phx-click="chart_pin"
            phx-value-id={@block.id}
            data-pin-block={@block.id}
          >
            <.icon name="dashboard" /> {dgettext("sales", "Pin to overview")}
          </button>
          <button
            :if={!@chart?}
            type="button"
            class="button ghost sm"
            phx-click="block_hide"
            phx-value-id={@block.id}
            data-hide-block={@block.id}
          >
            {dgettext("sales", "Hide")}
          </button>
          <button
            :if={@chart?}
            type="button"
            class="button ghost sm sxDanger"
            phx-click="block_remove"
            phx-value-id={@block.id}
            data-remove-block={@block.id}
            data-confirm={dgettext("sales", "Remove this chart?")}
          >
            {dgettext("sales", "Remove")}
          </button>
        </div>
        <form
          :if={@options != %{}}
          class="sxBlockSettings"
          id={"#{@id_prefix}-settings-#{@block.id}"}
          phx-change="block_setting"
        >
          <input type="hidden" name="block" value={@block.id} />
          <label :for={{key, allowed} <- Enum.sort_by(@options, &setting_order/1)} class="sxField">
            <span>{if @chart?, do: ChartBlock.setting_name(key), else: setting_name(key)}</span>
            <select name={key}>
              <option :for={value <- allowed} value={value} selected={Map.get(@current, key) == value}>
                {if @chart?, do: ChartBlock.setting_label(key, value), else: setting_label(key, value)}
              </option>
            </select>
          </label>
        </form>
      </div>
      <button
        :if={!@editing}
        type="button"
        class={["sxBlockToggle", @block.collapsed && "sxBlockToggleBar"]}
        phx-click="block_toggle"
        phx-value-id={@block.id}
        aria-expanded={to_string(!@block.collapsed)}
        aria-controls={"sales-block-body-#{@block.id}"}
        aria-label={
          if @block.collapsed,
            do: dgettext("sales", "Show %{block}", block: @title),
            else: dgettext("sales", "Collapse %{block}", block: @title)
        }
      >
        <span :if={@block.collapsed} class="sxBlockName">{@title}</span>
        <.icon name={if @block.collapsed, do: "chevronDown", else: "chevronUp"} />
      </button>
      <div :if={!@block.collapsed} class="sxBlockBody" id={"sales-block-body-#{@block.id}"}>
        {render_slot(@inner_block)}
      </div>
    </div>
    """
  end

  # The effective value of a setting: for charts the normalised spec (a split the measure does not support shows
  # the one that is used).
  defp current_setting(block, key, true, assigns) do
    spec = MetriOwl.Sales.Charts.spec(block.settings, assigns.financial, assigns.amounts)

    case key do
      key when key in ~w(releases rating ones) ->
        if Map.fetch!(spec, String.to_existing_atom(key)), do: "on", else: "off"

      key ->
        Map.fetch!(spec, String.to_existing_atom(key))
    end
  end

  defp current_setting(block, key, false, _assigns), do: DashboardLayout.setting(block, key)

  @order ~w(view sort metric split display granularity period top compare values releases rating ones)

  defp setting_order({key, _}), do: Enum.find_index(@order, &(&1 == key)) || 99
end
