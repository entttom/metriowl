defmodule ReviewRelayWeb.ReviewComponents do
  @moduledoc """
  Review UI building blocks (`src/components/ReviewBits.tsx`, `ReviewWorkspaceHeader.tsx`) and helpers shared by the
  Reviews LiveViews.

  Texts use `tx(de, en)`: a macro that compiles to `dgettext("reviews", en)` (the English text is the msgid); the
  German text next to it is what `priv/gettext/de/LC_MESSAGES/reviews.po` contains, so both languages stay visible
  in the template like in the TSX source. Bindings work as in Gettext: `tx("%{n} offen", "%{n} open", n: 3)`.
  """
  use Phoenix.Component
  use Gettext, backend: ReviewRelayWeb.Gettext

  alias ReviewRelay.Reviews.Display
  alias ReviewRelayWeb.{Format, UILabels}

  @doc "Translated text: German in the source for reference, English msgid for `dgettext(\"reviews\", …)`."
  defmacro tx(_de, en, bindings \\ []) do
    quote do
      dgettext("reviews", unquote(en), unquote(bindings))
    end
  end

  @doc "Like `tx/3` with a Gettext context, for identical English texts that need a different German translation."
  defmacro txc(context, _de, en, bindings \\ []) do
    quote do
      dpgettext("reviews", unquote(context), unquote(en), unquote(bindings))
    end
  end

  @doc "Localized `{de, en}` pair (domain feedback)."
  def pair({de, en}, locale), do: ReviewRelayWeb.I18n.tr(locale, de, en)
  def pair(nil, _locale), do: nil

  # --------------------------------------------------------------------------------------------- bits

  attr :rating, :integer, required: true
  attr :size, :string, default: "sm"
  attr :locale, :string, default: "de"

  def stars(assigns) do
    value = assigns.rating |> round() |> max(0) |> min(5)

    assigns =
      assign(assigns,
        value: value,
        label: if(assigns.locale == "en", do: "#{value} of 5 stars", else: "#{value} von 5 Sternen")
      )

    ~H"""
    <span class={"rrStars rrStars-#{@size} rrStars-r#{@value}"} role="img" aria-label={@label} title={@label}>
      <span :for={index <- 1..5} aria-hidden="true" class={if index <= @value, do: "on", else: "off"}>★</span>
    </span>
    """
  end

  attr :value, :any, required: true
  attr :locale, :string, default: "de"
  attr :now, :any, required: true

  def rel_time(assigns) do
    ~H"""
    <%= if @value do %>
      <time datetime={iso(@value)} title={Format.date_time(@value, @locale)}>{Format.relative(@value, @locale, @now)}</time>
    <% else %>
      <span class="muted">—</span>
    <% end %>
    """
  end

  defp iso(%DateTime{} = dt), do: DateTime.to_iso8601(dt)
  defp iso(value), do: to_string(value)

  attr :status, :string, required: true
  attr :locale, :string, default: "de"

  def review_status(assigns) do
    ~H"""
    <span class={"badge #{Display.status_tone(@status)}"}>{UILabels.review_status_label(@status, @locale)}</span>
    """
  end

  attr :priority, :string, default: nil
  attr :route, :string, default: nil
  attr :locale, :string, default: "de"

  def priority_tag(assigns) do
    assigns =
      assign(assigns,
        title:
          [
            assigns.priority &&
              "#{if assigns.locale == "en", do: "Priority", else: "Priorität"}: #{UILabels.priority_label(assigns.priority, assigns.locale)}",
            assigns.route && "Route: #{UILabels.route_label(assigns.route, assigns.locale)}"
          ]
          |> Enum.reject(&is_nil/1)
          |> Enum.join(" · ")
      )

    ~H"""
    <span :if={@priority} class={"rrPriority rrPriority-#{@priority}"} title={@title}>
      <span class="rrPriorityBars" aria-hidden="true"><i></i><i></i><i></i></span>
      <span class={if @priority in ["urgent", "high"], do: "", else: "srOnly"}>{UILabels.priority_label(@priority, @locale)}</span>
    </span>
    """
  end

  attr :status, :string, required: true
  attr :sla_due_at, :any, default: nil
  attr :locale, :string, default: "de"
  attr :now, :any, required: true

  def sla_tag(assigns) do
    assigns =
      assign(
        assigns,
        :sla,
        Display.sla(%{status: assigns.status, sla_due_at: assigns.sla_due_at}, assigns.now, assigns.locale)
      )

    ~H"""
    <span
      :if={@sla && @sla_due_at}
      class={"rrSla rrSla-#{@sla.tone}"}
      title={"SLA · #{Format.date_time(@sla_due_at, @locale)}"}
    >
      <span aria-hidden="true" class="rrSlaIcon">◷</span>{@sla.label}
    </span>
    """
  end

  # --------------------------------------------------------------------------------------------- workspace header

  @groups %{
    "overview" => "respond",
    "quality" => "respond",
    "similar" => "context",
    "journey" => "context",
    "operations" => "context",
    "tools" => "actions",
    "handoff" => "actions"
  }

  attr :review, :map, required: true
  attr :app_name, :string, required: true
  attr :locale, :string, default: "de"
  attr :active, :string, required: true
  attr :now, :any, required: true
  attr :subtitle, :string, default: nil
  slot :side

  def workspace_header(assigns) do
    review = assigns.review
    locale = assigns.locale
    base = "/reviews/#{review.id}"
    group = Map.fetch!(@groups, assigns.active)

    headline =
      Display.headline(review.title) ||
        if(review.reviewer_nickname,
          do:
            ReviewRelayWeb.I18n.tr(
              locale,
              "Review von #{review.reviewer_nickname}",
              "Review by #{review.reviewer_nickname}"
            ),
          else: ReviewRelayWeb.I18n.tr(locale, "Review ohne Titel", "Untitled review")
        )

    t = fn de, en -> ReviewRelayWeb.I18n.tr(locale, de, en) end

    subnav =
      case group do
        "context" ->
          [
            %{key: "similar", href: "#{base}/similar", label: t.("Ähnliche Reviews", "Similar reviews")},
            %{key: "journey", href: "#{base}/journey", label: t.("Reviewer-Verlauf", "Reviewer history")},
            %{key: "operations", href: "#{base}/operations", label: t.("Tickets & Signale", "Tickets & signals")}
          ]

        "actions" ->
          [
            %{key: "tools", href: "#{base}/tools", label: t.("Einordnen & übergeben", "Classify & escalate")},
            %{key: "handoff", href: "#{base}/handoff", label: t.("Support-Link", "Support link")}
          ]

        _ ->
          []
      end

    assigns =
      assign(assigns,
        headline: headline,
        store: Display.review_store_name(review),
        date: review.apple_created_at || review.created_at,
        group: group,
        tabs: [
          %{key: "respond", href: base, label: t.("Antwort", "Response")},
          %{key: "context", href: "#{base}/similar", label: t.("Kontext", "Context")},
          %{key: "actions", href: "#{base}/tools", label: t.("Aktionen", "Actions")}
        ],
        subnav: subnav,
        subnav_label: if(group == "context", do: t.("Kontext", "Context"), else: t.("Aktionen", "Actions")),
        crumb_label: t.("Brotkrumen", "Breadcrumb"),
        back_label: t.("Zurück zur Liste", "Back to list"),
        tabs_label: t.("Review-Bereiche", "Review sections")
      )

    ~H"""
    <nav class="rdCrumbs" aria-label={@crumb_label}>
      <span id="rd-list-back" class="rdBackWrap" phx-hook="ReviewListBack" phx-update="ignore">
        <.link navigate="/reviews" class="pageBack rdBack">
          <ReviewRelayWeb.CoreComponents.icon name="arrowLeft" size={14} />{@back_label}<span
            class="rdBackDetail"
            data-list-label
            hidden
          ></span>
        </.link>
      </span>
      <span aria-hidden="true">/</span><span>{@app_name}</span>
      <%= if @subtitle do %>
        <span aria-hidden="true">/</span><span>{@subtitle}</span>
      <% end %>
    </nav>
    <div class="rdHeader">
      <div>
        <h1>{@headline}</h1>
        <div class="rdHeaderMeta">
          <.stars rating={@review.rating} locale={@locale} />
          <span>{@app_name}</span>
          <span>{@store}</span>
          <span :if={@review.app_version}>v{@review.app_version}</span>
          <span :if={@review.territory}>{@review.territory}</span>
          <span :if={@review.reviewer_nickname}>{@review.reviewer_nickname}</span>
          <span title={Format.date_time(@date, @locale)}><.rel_time value={@date} locale={@locale} now={@now} /></span>
        </div>
      </div>
      <div :if={@side != []} class="rdHeaderSide">{render_slot(@side)}</div>
    </div>
    <nav class="tabs uiTabs rdTabs" aria-label={@tabs_label}>
      <.link
        :for={item <- @tabs}
        navigate={item.href}
        class={["tab", item.key == @group && "active"]}
        aria-current={if item.key == @group, do: "page"}
      ><span>{item.label}</span></.link>
    </nav>
    <nav :if={@subnav != []} class="rdSubnav" aria-label={@subnav_label}>
      <.link :for={item <- @subnav} navigate={item.href} aria-current={if @active == item.key, do: "page"}>{item.label}</.link>
    </nav>
    """
  end

  @doc "Initials for avatars."
  def initials(name) do
    parts = name |> to_string() |> String.split(~r/\s+/u, trim: true)

    case parts do
      [first | [_ | _] = rest] -> String.first(first) <> String.first(List.last(rest))
      _ -> String.slice(to_string(name), 0, 2)
    end
    |> String.upcase()
  end
end
