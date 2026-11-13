defmodule ReviewRelayWeb.NotificationsComponents do
  @moduledoc """
  UI pieces of the Notifications pages (ports of `Pill`/`Disclosure` from src/components/insights/Charts.tsx,
  src/components/NotificationMatrix.tsx, src/components/PushControls.tsx and the settings `EmptyState`).
  """
  use Phoenix.Component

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

  @doc "Settings empty state – same markup as `CoreComponents.empty_state/1`, with the text wrapped in a paragraph."
  attr :title, :string, required: true
  slot :inner_block

  def adm_empty(assigns) do
    ~H"""
    <div class="emptyState">
      <h3>{@title}</h3>
      <p :if={@inner_block != []}>{render_slot(@inner_block)}</p>
    </div>
    """
  end

  @doc """
  Event × channel matrix with checkboxes `matrix_<event>_<channel>=1` and one "disable all" button per channel
  column (JS hook `NotificationMatrix`). With `groups` the rows are shown in titled groups (urgency classes).
  """
  attr :id, :string, default: "notification-matrix"
  attr :events, :list, required: true, doc: "[{value, label}]"
  attr :groups, :list, default: nil, doc: "[{title, description, [{value, label}]}]; default: one untitled group"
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
        <tbody :for={{title, description, events} <- @groups || [{nil, nil, @events}]}>
          <tr :if={title} class="ixMatrixGroup">
            <th scope="rowgroup" colspan={length(@channels) + 1}>
              <span>{title}</span>
              <small :if={description}>{description}</small>
            </th>
          </tr>
          <tr :for={{event, event_label} <- events}>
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
