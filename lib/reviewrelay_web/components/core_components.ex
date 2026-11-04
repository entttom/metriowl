defmodule ReviewRelayWeb.CoreComponents do
  @moduledoc """
  UI building blocks ported from the Node.js version (`src/components/ui/*`, `src/components/NavIcons.tsx`,
  `src/app/settings/_components/ui.tsx`). They render the same markup and CSS classes, so the stylesheets in
  `assets/css` (copied from `src/app/styles`) apply unchanged. No Tailwind.

  Text: use `ReviewRelayWeb.I18n.tr/3` for German/English pairs coming from domain code and Gettext
  (`dgettext("<area>", "English text")`, German in `priv/gettext/de/LC_MESSAGES/<area>.po`) in templates.
  """
  use Phoenix.Component
  use Gettext, backend: ReviewRelayWeb.Gettext

  alias Phoenix.LiveView.JS

  @icon_names ~w(dashboard reviews inboxZero approvals notifications feedback analytics insights intelligence analyst automation advanced operations settings tenants runtime security logout chevronUp globe sun moon monitor check copy setup arrowRight key alert close wifiOff search issues apps users templates store play mail send github code lifebuoy database activity wrench arrowLeft chevronDown revenue trend tag)

  @doc "Inline icon (24×24, 1.75 stroke, currentColor). Decorative unless `label` is given."
  attr :name, :string, required: true
  attr :class, :any, default: nil
  attr :size, :integer, default: 16
  attr :label, :string, default: nil

  def icon(assigns) do
    ~H"""
    <svg
      class={@class}
      width={@size}
      height={@size}
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      stroke-width="1.75"
      stroke-linecap="round"
      stroke-linejoin="round"
      aria-hidden={if @label, do: nil, else: "true"}
      role={if @label, do: "img"}
      aria-label={@label}
      focusable="false"
    ><use href={"/icons.svg##{@name}"} /></svg>
    """
  end

  def icon_names, do: @icon_names

  @doc "One flash toast (FlashMessage.tsx). Success toasts dismiss themselves after 6 s."
  attr :flash, :map, required: true
  attr :kind, :atom, values: [:info, :error], required: true
  attr :locale, :string, default: "de"

  def flash(assigns) do
    assigns = assign(assigns, :message, Phoenix.Flash.get(assigns.flash, assigns.kind))

    ~H"""
    <div
      :if={@message}
      id={"flash-#{@kind}"}
      class={["flash", if(@kind == :error, do: "error", else: "success")]}
      role={if @kind == :error, do: "alert", else: "status"}
      aria-live={if @kind == :error, do: "assertive", else: "polite"}
      phx-hook="Flash"
      data-kind={@kind}
    >
      <div class="flashIcon" aria-hidden="true">
        <.icon name={if @kind == :error, do: "alert", else: "check"} size={14} />
      </div>
      <div class="flashText">
        <strong>{flash_title(@kind, @locale)}</strong>
        <span>{flash_text(@message)}</span>
        <small :if={flash_detail(@message)}>{flash_detail(@message)}</small>
      </div>
      <button
        class="flashClose"
        type="button"
        data-close
        phx-click={JS.push("lv:clear-flash", value: %{key: @kind}) |> JS.hide(to: "#flash-#{@kind}")}
        aria-label={if @locale == "en", do: "Dismiss message", else: "Hinweis schließen"}
      >
        <.icon name="close" size={14} />
      </button>
      <span :if={@kind != :error} class="flashProgress" style="animation-duration: 6000ms" aria-hidden="true"></span>
    </div>
    """
  end

  defp flash_title(:error, "en"), do: "Action failed"
  defp flash_title(:error, _), do: "Aktion fehlgeschlagen"
  defp flash_title(_, "en"), do: "Done"
  defp flash_title(_, _), do: "Erledigt"

  defp flash_text(%{message: message}), do: message
  defp flash_text(message), do: message
  defp flash_detail(%{detail: detail}), do: detail
  defp flash_detail(_), do: nil

  @doc "Page title row: optional back link or breadcrumbs, h1, description and actions."
  attr :title, :string, required: true
  attr :description, :string, default: nil
  attr :eyebrow, :string, default: nil

  attr :back, :map,
    default: nil,
    doc: "%{href: ..., label: ..., transition: \"back\"?} (transition: the page it leads to slides in from the left)"

  attr :breadcrumbs, :list, default: [], doc: "[%{label: ..., href: ...}]"
  attr :class, :any, default: nil
  slot :actions

  def page_header(assigns) do
    ~H"""
    <%!-- Subpage (back link slides the overview back in): once the header scrolls away, a slim bar with the same
         link stays at the top (StickyBack hook, components.css). --%>
    <div
      :if={@back && @back[:transition] == "back"}
      id="sticky-back"
      class="stickyBack"
      phx-hook="StickyBack"
      phx-mounted={JS.ignore_attributes(["data-shown"])}
    >
      <div class="stickyBackBar">
        <.link navigate={@back.href} class="stickyBackLink" data-nav-transition="back" data-scroll-back>
          <.icon name="arrowLeft" size={14} />{@back.label}
        </.link>
        <span class="stickyBackTitle" aria-hidden="true">{@title}</span>
      </div>
    </div>
    <header class={["header pageHeader", @class]}>
      <div class="pageHeaderText">
        <.link :if={@back} navigate={@back.href} class="pageBack" data-nav-transition={@back[:transition]}>
          <.icon name="arrowLeft" size={14} />{@back.label}
        </.link>
        <nav :if={!@back && @breadcrumbs != []} aria-label="Breadcrumb">
          <ol class="breadcrumbs">
            <li :for={{crumb, index} <- Enum.with_index(@breadcrumbs)}>
              <%= if crumb[:href] && index < length(@breadcrumbs) - 1 do %>
                <.link navigate={crumb.href}>{crumb.label}</.link>
              <% else %>
                <span aria-current={if index == length(@breadcrumbs) - 1, do: "page"}>{crumb.label}</span>
              <% end %>
            </li>
          </ol>
        </nav>
        <span :if={@eyebrow} class="overline pageEyebrow">{@eyebrow}</span>
        <h1>{@title}</h1>
        <p :if={@description}>{@description}</p>
      </div>
      <div :if={@actions != []} class="inline pageHeaderActions">{render_slot(@actions)}</div>
    </header>
    """
  end

  @doc "Collapsible card (`<details>`): title, description and status in the summary row."
  attr :title, :string, required: true
  attr :description, :string, default: nil
  attr :id, :string, default: nil
  attr :open, :boolean, default: false
  attr :tone, :string, default: nil
  attr :class, :any, default: nil
  slot :status
  slot :footer
  slot :inner_block

  def section(assigns) do
    ~H"""
    <details id={@id} class={["card flush uiSection", @tone == "danger" && "uiSectionDanger", @class]} open={@open}>
      <summary class="uiSectionSummary">
        <.icon name="chevronDown" class="uiSectionChevron" />
        <h2 class="uiSectionTitle">{@title}</h2>
        <span :if={@description} class="uiSectionDescription">{@description}</span>
        <span :if={@status != []} class="uiSectionStatus">{render_slot(@status)}</span>
      </summary>
      <div :if={@inner_block != []} class="uiSectionBody">{render_slot(@inner_block)}</div>
      <div :if={@footer != []} class="cardFooter uiSectionFooter">{render_slot(@footer)}</div>
    </details>
    """
  end

  @doc "Admin section card (settings/_components/ui.tsx `Section`)."
  attr :title, :string, required: true
  attr :description, :string, default: nil
  attr :id, :string, default: nil
  attr :tone, :string, default: nil
  attr :flush, :boolean, default: false
  slot :status
  slot :action
  slot :footer
  slot :inner_block

  def adm_section(assigns) do
    assigns =
      assign_new(assigns, :heading_id, fn -> "#{assigns.id || "s#{System.unique_integer([:positive])}"}-title" end)

    ~H"""
    <section class={["card flush admSection", @tone == "danger" && "admDanger"]} aria-labelledby={@heading_id} id={@id}>
      <div class="cardHeader admSectionHead">
        <div class="admSectionHeadText">
          <h2 id={@heading_id}>{@title}</h2>
          <p :if={@description}>{@description}</p>
        </div>
        <div :if={@status != [] or @action != []} class="admSectionAction">
          {render_slot(@status)}{render_slot(@action)}
        </div>
      </div>
      <div :if={@inner_block != []} class={["admSectionBody", @flush && "admFlush"]}>{render_slot(@inner_block)}</div>
      <div :if={@footer != []} class="cardFooter admSectionFoot">{render_slot(@footer)}</div>
    </section>
    """
  end

  @doc """
  Row of a settings list that opens the entry's own page (title, meta line, status, chevron). The page slides in
  from the right; its back link (`Layouts.settings back=…`) slides the list back in from the left.
  """
  attr :navigate, :string, required: true
  attr :id, :string, default: nil
  slot :title, required: true
  slot :meta
  slot :status

  def link_row(assigns) do
    ~H"""
    <.link navigate={@navigate} id={@id} class="admLinkRow" data-nav-transition="forward">
      <span class="admRowMain">
        <span class="admRowTitle">{render_slot(@title)}</span>
        <span :if={@meta != []} class="admRowMeta">{render_slot(@meta)}</span>
      </span>
      <span class="admSummaryEnd">
        {render_slot(@status)}
        <span class="admChevron admChevronNext" aria-hidden="true"></span>
      </span>
    </.link>
    """
  end

  @doc "Link tab bar for sibling views (`?tab=`)."
  attr :items, :list, required: true, doc: "[%{key, href, label, count?, count_label?}]"
  attr :current, :string, default: nil
  attr :label, :string, required: true
  attr :class, :any, default: nil

  def tabs(assigns) do
    ~H"""
    <nav class={["tabs uiTabs", @class]} aria-label={@label}>
      <.link
        :for={item <- @items}
        patch={item.href}
        class={["tab", item.key == @current && "active"]}
        aria-current={if item.key == @current, do: "page"}
      >
        <span>{item.label}</span>
        <span :if={item[:count] != nil} class="count">
          <span aria-hidden={if item[:count_label], do: "true"}>{if item.count > 999, do: "999+", else: item.count}</span>
          <span :if={item[:count_label]} class="srOnly">{item.count_label}</span>
        </span>
      </.link>
    </nav>
    """
  end

  @doc "Builds `path?tab=…` while keeping other query params."
  def tab_href(path, tab, params \\ %{}) do
    query =
      params
      |> Enum.reject(fn {k, v} -> v in [nil, ""] or to_string(k) == "tab" end)
      |> Enum.map(fn {k, v} -> {to_string(k), to_string(v)} end)
      |> then(&if(tab, do: &1 ++ [{"tab", tab}], else: &1))

    if query == [], do: path, else: path <> "?" <> URI.encode_query(query)
  end

  attr :label, :string, default: nil
  attr :class, :any, default: nil
  slot :inner_block, required: true

  def stat_grid(assigns) do
    ~H"""
    <div class={["statGrid", @class]} role={if @label, do: "group"} aria-label={@label}>{render_slot(@inner_block)}</div>
    """
  end

  @doc "KPI tile; `tone` good|warn|bad|accent; `href` makes the whole tile a link."
  attr :label, :string, required: true
  attr :value, :any, required: true
  attr :hint, :string, default: nil
  attr :tone, :string, default: "default"
  attr :href, :string, default: nil
  attr :icon, :string, default: nil
  attr :class, :any, default: nil

  def stat_tile(assigns) do
    assigns =
      assign(assigns, :classes, [
        "card statTile",
        case assigns.tone do
          "bad" -> "critical"
          "default" -> nil
          tone -> "tone" <> String.capitalize(tone)
        end,
        assigns.class
      ])

    ~H"""
    <%= if @href do %>
      <.link navigate={@href} class={@classes}>
        <span class="statLabel"><.icon :if={@icon} name={@icon} class="statIcon" />{@label}</span>
        <strong class="metric">{@value}</strong>
        <small :if={@hint}>{@hint}</small>
      </.link>
    <% else %>
      <div class={@classes}>
        <span class="statLabel"><.icon :if={@icon} name={@icon} class="statIcon" />{@label}</span>
        <strong class="metric">{@value}</strong>
        <small :if={@hint}>{@hint}</small>
      </div>
    <% end %>
    """
  end

  @doc "Small status pill; tone good|warn|bad|neutral|info|accent."
  attr :tone, :string, default: "neutral"
  attr :dot, :boolean, default: true
  attr :class, :any, default: nil
  slot :inner_block, required: true

  def status_pill(assigns) do
    ~H"""
    <span class={["badge", @dot && "dot", @tone != "neutral" && @tone, @class]}>{render_slot(@inner_block)}</span>
    """
  end

  attr :title, :string, required: true
  attr :text, :string, default: nil
  attr :icon, :string, default: nil
  attr :compact, :boolean, default: false
  attr :class, :any, default: nil
  slot :inner_block
  slot :action

  def empty_state(assigns) do
    ~H"""
    <div class={["emptyState", @compact && "compact", @class]}>
      <span :if={@icon} class="emptyIcon" aria-hidden="true"><.icon name={@icon} /></span>
      <h3>{@title}</h3>
      <p :if={@text}>{@text}</p>
      {render_slot(@inner_block)}
      <div :if={@action != []} class="inline">{render_slot(@action)}</div>
    </div>
    """
  end

  @doc "Label + control + hint + inline error (admField)."
  attr :label, :string, required: true
  attr :hint, :string, default: nil
  attr :error, :string, default: nil
  attr :optional, :string, default: nil
  attr :class, :any, default: nil
  slot :inner_block, required: true

  def field(assigns) do
    ~H"""
    <label class={["admField", @class]}>
      <span class="admLabel">{@label}<span :if={@optional} class="fieldOptional admOptional">{@optional}</span></span>
      {render_slot(@inner_block)}
      <small :if={@hint} class="fieldHint admHint">{@hint}</small>
      <small :if={@error} class="fieldError admError">{@error}</small>
    </label>
    """
  end

  attr :name, :string, required: true
  attr :label, :string, required: true
  attr :description, :string, default: nil
  attr :checked, :boolean, default: false
  attr :value, :string, default: "1"
  attr :disabled, :boolean, default: false

  def check_field(assigns) do
    ~H"""
    <label class="admCheck">
      <input type="checkbox" name={@name} value={@value} checked={@checked} disabled={@disabled} />
      <span>
        <span class="admCheckLabel">{@label}</span>
        <small :if={@description} class="fieldHint admHint">{@description}</small>
      </span>
    </label>
    """
  end

  @doc "Secret input that never echoes stored values; blank keeps the stored secret."
  attr :label, :string, required: true
  attr :name, :string, required: true
  attr :configured, :boolean, default: false
  attr :placeholder, :string, default: nil
  attr :hint, :string, default: nil
  attr :required, :boolean, default: false
  attr :multiline, :boolean, default: false
  attr :clear_name, :string, default: nil
  attr :clear_label, :string, default: nil
  attr :locale, :string, default: "de"

  def secret_field(assigns) do
    ~H"""
    <%= if !@configured do %>
      <.field label={@label} hint={@hint}>
        <textarea
          :if={@multiline}
          name={@name}
          placeholder={@placeholder}
          required={@required}
          autocomplete="off"
          spellcheck="false"
        ></textarea>
        <input
          :if={!@multiline}
          name={@name}
          type="password"
          placeholder={@placeholder}
          required={@required}
          autocomplete="new-password"
          spellcheck="false"
        />
      </.field>
    <% else %>
      <div class="admField admSecret">
        <span class="admLabel">{@label}</span>
        <div class="admSecretState">
          <span class="admSecretMask" aria-hidden="true">••••••••</span>
          <.status_pill tone="good">{ReviewRelayWeb.I18n.tr(@locale, "Konfiguriert", "Configured")}</.status_pill>
        </div>
        <details class="admSecretReplace">
          <summary>{ReviewRelayWeb.I18n.tr(@locale, "Ersetzen", "Replace")}</summary>
          <label class="admField">
            <span class="admLabel admVisuallyHidden">{ReviewRelayWeb.I18n.tr(@locale, "Neuer Wert", "New value")}</span>
            <textarea :if={@multiline} name={@name} placeholder={@placeholder} autocomplete="off" spellcheck="false"></textarea>
            <input
              :if={!@multiline}
              name={@name}
              type="password"
              placeholder={@placeholder}
              autocomplete="new-password"
              spellcheck="false"
            />
            <small class="fieldHint admHint">
              {ReviewRelayWeb.I18n.tr(
                @locale,
                "Leer lassen, um den gespeicherten Wert zu behalten.",
                "Leave blank to keep the stored value."
              )}
            </small>
          </label>
          <.check_field
            :if={@clear_name}
            name={@clear_name}
            label={@clear_label || ReviewRelayWeb.I18n.tr(@locale, "Gespeicherten Wert entfernen", "Remove stored value")}
          />
        </details>
        <small :if={@hint} class="fieldHint admHint">{@hint}</small>
      </div>
    <% end %>
    """
  end

  @doc "Key/value list for read-only facts."
  attr :items, :list, required: true, doc: "[{label, value}]"

  def fact_list(assigns) do
    ~H"""
    <dl class="kv">
      <div :for={{label, value} <- @items} style="display: contents">
        <dt>{label}</dt>
        <dd>{value}</dd>
      </div>
    </dl>
    """
  end

  attr :error, :string, default: nil
  attr :detail, :string, default: nil

  def inline_error(assigns) do
    ~H"""
    <div :if={@error} class="notice bad" role="alert">
      <strong>{@error}</strong>
      <p :if={@detail}>{@detail}</p>
    </div>
    """
  end

  @doc "Plain button (`.button`); variant secondary|ghost|danger."
  attr :type, :string, default: "submit"
  attr :variant, :string, default: nil
  attr :class, :any, default: nil
  attr :rest, :global, include: ~w(disabled form name value data-confirm phx-click phx-value-id)
  slot :inner_block, required: true

  def button(assigns) do
    ~H"""
    <button type={@type} class={["button", @variant, @class]} {@rest}>{render_slot(@inner_block)}</button>
    """
  end

  @doc "Translates an Ash/Ecto error tuple."
  def translate_error({msg, opts}) do
    if count = opts[:count] do
      Gettext.dngettext(ReviewRelayWeb.Gettext, "errors", msg, msg, count, opts)
    else
      Gettext.dgettext(ReviewRelayWeb.Gettext, "errors", msg, opts)
    end
  end

  def translate_errors(errors, field) when is_list(errors) do
    for {^field, {msg, opts}} <- errors, do: translate_error({msg, opts})
  end

  @doc "Unused placeholder kept for generators."
  def show(js \\ %JS{}, selector), do: JS.show(js, to: selector)
  def hide(js \\ %JS{}, selector), do: JS.hide(js, to: selector)
end
