defmodule ReviewRelayWeb.SalesLive.Board do
  @moduledoc """
  The customisable parts of `/sales`: the dashboard bar (tabs of the personal dashboards, create/copy/rename/delete,
  team templates), the frame of every block (collapse, and in the customise mode drag handle, move, width, settings,
  hide) and the customise toolbar with the hidden blocks. Data lives in `ReviewRelay.Sales.Dashboards`, the block
  model in `ReviewRelay.Sales.DashboardLayout`; the events are handled by `ReviewRelayWeb.SalesLive.Overview`.
  """
  use ReviewRelayWeb, :html

  alias ReviewRelay.Sales.DashboardLayout
  alias ReviewRelayWeb.SalesLive.State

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
                      {ReviewRelay.Sales.Dashboards.preset_name(preset.key, @locale)}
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

  @doc "Shown in the customise mode: what can be done, the hidden blocks to add again, reset."
  def customize_panel(assigns) do
    hidden = Enum.filter(assigns.layout, &(&1.hidden and &1.id in assigns.available))
    assigns = assign(assigns, hidden: hidden)

    ~H"""
    <div class="sxCustomize" id="sales-customize-panel" role="region" aria-label={dgettext("sales", "Customise")}>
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
        >
          + {block_title(block.id)}
        </button>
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
  slot :inner_block, required: true

  @doc """
  Frame of one block: collapse button (always), and in the customise mode a toolbar with drag handle, arrows, width,
  settings and hide. A collapsed block renders only its title bar (its data is not loaded).
  """
  def block(assigns) do
    assigns =
      assign(assigns,
        title: block_title(assigns.block.id),
        spec: DashboardLayout.settings_spec(assigns.block.id)
      )

    ~H"""
    <div
      class={["sxBlock", @editing && "sxEditing"]}
      id={"sales-block-#{@block.id}"}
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
            type="button"
            class="button ghost sm"
            phx-click="block_hide"
            phx-value-id={@block.id}
            data-hide-block={@block.id}
          >
            {dgettext("sales", "Hide")}
          </button>
        </div>
        <form
          :if={@spec != %{}}
          class="sxBlockSettings"
          id={"sales-block-settings-#{@block.id}"}
          phx-change="block_setting"
        >
          <input type="hidden" name="block" value={@block.id} />
          <label :for={{key, {allowed, _default}} <- Enum.sort_by(@spec, &setting_order/1)} class="sxField">
            <span>{setting_name(key)}</span>
            <select name={key}>
              <option
                :for={value <- allowed}
                value={value}
                selected={DashboardLayout.setting(@block, key) == value}
              >
                {setting_label(key, value)}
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

  defp setting_order({"view", _}), do: 0
  defp setting_order({"sort", _}), do: 1
  defp setting_order({"top", _}), do: 2
  defp setting_order(_), do: 3
end
