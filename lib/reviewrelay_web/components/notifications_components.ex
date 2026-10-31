defmodule ReviewRelayWeb.NotificationsComponents do
  @moduledoc """
  UI pieces of the Notifications pages (ports of `Pill`/`Disclosure` from src/components/insights/Charts.tsx,
  src/components/NotificationMatrix.tsx, src/components/PushControls.tsx and the settings `EmptyState` /
  collapsible `Section` of src/app/settings/_components/ui.tsx). Same markup and CSS classes.
  """
  use Phoenix.Component
  import ReviewRelayWeb.CoreComponents, only: [icon: 1]

  @doc "Insights pill: `badge good|warn|bad` + `ixPill`."
  attr :tone, :string, default: "neutral"
  attr :title, :string, default: nil
  slot :inner_block, required: true

  def pill(assigns) do
    ~H"""
    <span class={[tone_class(@tone), "ixPill"]} title={@title}>{render_slot(@inner_block)}</span>
    """
  end

  defp tone_class("good"), do: "badge good"
  defp tone_class("warn"), do: "badge warn"
  defp tone_class("bad"), do: "badge bad"
  defp tone_class(_), do: "badge"

  @doc "Insights disclosure (`<details class=\"ixDisclosure\">`)."
  attr :summary, :string, required: true
  attr :class, :string, default: nil
  attr :open, :boolean, default: false
  slot :meta
  slot :inner_block, required: true

  def disclosure(assigns) do
    ~H"""
    <details class={["ixDisclosure", @class]} open={@open}>
      <summary>
        <span class="ixDisclosureTitle">{@summary}</span><span :if={@meta != []} class="ixDisclosureMeta">{render_slot(
          @meta
        )}</span>
      </summary>
      <div class="ixDisclosureBody">{render_slot(@inner_block)}</div>
    </details>
    """
  end

  @doc "Settings empty state (`emptyState admEmpty`)."
  attr :title, :string, required: true
  slot :inner_block

  def adm_empty(assigns) do
    ~H"""
    <div class="emptyState admEmpty">
      <strong>{@title}</strong>
      <p :if={@inner_block != []}>{render_slot(@inner_block)}</p>
    </div>
    """
  end

  @doc "Collapsible settings section (`Section collapsible` of the settings UI)."
  attr :id, :string, default: nil
  attr :title, :string, required: true
  attr :description, :string, default: nil
  attr :open, :boolean, default: false
  slot :status
  slot :footer
  slot :inner_block

  def adm_collapsible(assigns) do
    ~H"""
    <details id={@id} class="card flush uiSection admSection admCollapsible" open={@open}>
      <summary class="uiSectionSummary">
        <.icon name="chevronDown" class="uiSectionChevron" />
        <h2 class="uiSectionTitle">{@title}</h2>
        <span :if={@description} class="uiSectionDescription">{@description}</span>
        <span :if={@status != []} class="uiSectionStatus">{render_slot(@status)}</span>
      </summary>
      <div :if={@inner_block != []} class="uiSectionBody">
        <div class="admSectionBody">{render_slot(@inner_block)}</div>
      </div>
      <div :if={@footer != []} class="cardFooter uiSectionFooter">{render_slot(@footer)}</div>
    </details>
    """
  end

  @doc """
  Event × channel matrix with checkboxes `matrix_<event>_<channel>=1` and one "disable all" button per channel
  column (JS hook `NotificationMatrix`).
  """
  attr :id, :string, default: "notification-matrix"
  attr :events, :list, required: true, doc: "[{value, label}]"
  attr :channels, :list, required: true, doc: "[{value, label}]"
  attr :values, :map, required: true, doc: "%{\"event:channel\" => boolean}"
  attr :event_column_label, :string, required: true
  attr :disable_all_label, :string, required: true

  def notification_matrix(assigns) do
    ~H"""
    <div class="ixMatrixWrap" id={@id} phx-hook="NotificationMatrix" phx-update="ignore">
      <table class="ixMatrix">
        <thead>
          <tr>
            <th scope="col">{@event_column_label}</th>
            <th :for={{channel, label} <- @channels} scope="col">
              <div class="ixMatrixHeadCell">
                <span>{label}</span>
                <button
                  type="button"
                  class="ixMatrixClear"
                  data-matrix-clear={channel}
                  disabled={!Enum.any?(@events, fn {event, _} -> @values["#{event}:#{channel}"] end)}
                  aria-label={"#{@disable_all_label}: #{label}"}
                >
                  {@disable_all_label}
                </button>
              </div>
            </th>
          </tr>
        </thead>
        <tbody>
          <tr :for={{event, event_label} <- @events}>
            <th scope="row">{event_label}</th>
            <td :for={{channel, channel_label} <- @channels}>
              <input
                aria-label={"#{event_label}: #{channel_label}"}
                type="checkbox"
                name={"matrix_#{event}_#{channel}"}
                value="1"
                data-matrix-channel={channel}
                checked={@values["#{event}:#{channel}"] == true}
              />
            </td>
          </tr>
        </tbody>
      </table>
    </div>
    """
  end

  @doc "Container of the browser push controls (JS hook `PushControls`; texts come from data attributes)."
  attr :locale, :string, default: "de"

  def push_controls(assigns) do
    ~H"""
    <div
      id="push-controls"
      phx-hook="PushControls"
      phx-update="ignore"
      data-locale={@locale}
    >
      <p class="muted" role="status">
        {if @locale == "en", do: "Loading notification status …", else: "Benachrichtigungsstatus wird geladen …"}
      </p>
    </div>
    """
  end

  @doc "Star rating (`rrStars`)."
  attr :rating, :integer, required: true
  attr :locale, :string, default: "de"

  def stars(assigns) do
    value = assigns.rating |> Kernel.||(0) |> max(0) |> min(5)
    label = if assigns.locale == "en", do: "#{value} of 5 stars", else: "#{value} von 5 Sternen"
    assigns = assign(assigns, value: value, label: label)

    ~H"""
    <span class={"rrStars rrStars-sm rrStars-r#{@value}"} role="img" aria-label={@label} title={@label}>
      <span :for={index <- 1..5} aria-hidden="true" class={if index <= @value, do: "on", else: "off"}>★</span>
    </span>
    """
  end

  @closed ~w(published pending_publish ignored no_reply imported)

  @doc "SLA chip (`rrSla`) for open reviews with a due date."
  attr :status, :string, required: true
  attr :due, :any, default: nil
  attr :locale, :string, default: "de"
  attr :now, :any, required: true

  def sla_tag(assigns) do
    assigns = assign(assigns, :sla, sla(assigns.status, assigns.due, assigns.now, assigns.locale))

    ~H"""
    <span
      :if={@sla}
      class={"rrSla rrSla-#{elem(@sla, 0)}"}
      title={"SLA · #{ReviewRelayWeb.Format.date_time(@due, @locale)}"}
    >
      <span aria-hidden="true" class="rrSlaIcon">◷</span>{elem(@sla, 1)}
    </span>
    """
  end

  defp sla(_status, nil, _now, _locale), do: nil
  defp sla(status, _due, _now, _locale) when status in @closed, do: nil

  defp sla(_status, due, now, locale) do
    diff = DateTime.diff(due, now, :millisecond)
    span = ReviewRelayWeb.Format.duration(diff, locale)
    en = locale == "en"

    cond do
      diff <= 0 -> {"bad", if(en, do: "Overdue #{span}", else: "Überfällig seit #{span}")}
      diff <= 2 * 3_600_000 -> {"warn", if(en, do: "Due in #{span}", else: "Fällig in #{span}")}
      true -> {"neutral", if(en, do: "Due in #{span}", else: "Fällig in #{span}")}
    end
  end
end
