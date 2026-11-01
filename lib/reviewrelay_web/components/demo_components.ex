defmodule ReviewRelayWeb.DemoComponents do
  @moduledoc """
  Components of the public demo (demo mode only, `ReviewRelay.DemoMode`).

    * `start_form/1` – "Start your own demo" (posts to `/api/demo/start`; the `DemoStart` hook adds the referrer)
    * `banner/1` – top of every tenant page inside a sandbox: lifetime, role switch, reset; its `DemoHeartbeat`
      hook reports the visible time for the statistics (`ReviewRelay.DemoMode.Stats`)
    * `store_preview/1` – a simulated publish (`ReviewRelay.DemoMode.simulated_response?/1`) as it would look in the
      store: review card with the developer response
  """
  use ReviewRelayWeb, :html

  alias ReviewRelay.DemoMode.Sandbox

  @utm_keys ~w(utm_source utm_medium utm_campaign)

  attr :id, :string, required: true
  attr :params, :map, default: %{}, doc: "page params; `utm_*` are passed on"
  attr :class, :string, default: "button fullWidth"

  def start_form(assigns) do
    assigns =
      assign(
        assigns,
        :utm,
        for(key <- @utm_keys, is_binary(assigns.params[key]), do: {key, String.slice(assigns.params[key], 0, 80)})
      )

    ~H"""
    <form action="/api/demo/start" method="post" id={@id} phx-hook="DemoStart" class="stack demoStartForm">
      <input type="hidden" name="ref" value="" data-demo-ref />
      <input :for={{key, value} <- @utm} type="hidden" name={key} value={value} />
      <button type="submit" class={@class}>{dgettext("demo", "Start your own demo")}</button>
    </form>
    """
  end

  attr :actor, :any, required: true
  attr :locale, :string, default: "de"

  def banner(assigns) do
    assigns = assign(assigns, :visit, visit(assigns.actor))

    ~H"""
    <div
      :if={@visit}
      class="demoBanner"
      id="demo-banner"
      phx-hook="DemoHeartbeat"
      role="region"
      aria-label={dgettext("demo", "Demo")}
    >
      <p class="demoBannerText">
        <strong>{dgettext("demo", "Your own demo")}</strong>
        <span>
          {dgettext(
            "demo",
            "Try anything: no store, email or AI provider is contacted and nothing costs money. Deleted %{when}",
            when: ReviewRelayWeb.Format.relative(@visit.expires_at, @locale)
          )}
        </span>
      </p>
      <form action="/api/demo/switch" method="post" class="demoRoles">
        <span class="demoRolesLabel">{dgettext("demo", "View as")}</span>
        <button
          :for={role <- Sandbox.roles()}
          type="submit"
          name="role"
          value={role}
          class={["demoRole", @actor.role == role && "active"]}
          aria-pressed={to_string(@actor.role == role)}
        >
          {role_label(role)}
        </button>
      </form>
      <form action="/api/demo/reset" method="post" class="demoReset">
        <button
          type="submit"
          class="button secondary sm"
          data-confirm={dgettext("demo", "Replace your demo with a fresh copy? Your changes are lost.")}
        >
          {dgettext("demo", "Reset")}
        </button>
      </form>
    </div>
    """
  end

  attr :review, :map, required: true
  attr :store, :string, required: true, doc: "store name (App Store, Google Play)"
  attr :locale, :string, default: "de"

  def store_preview(assigns) do
    rating = assigns.review.rating |> Kernel.||(0) |> max(0) |> min(5)

    assigns =
      assign(assigns,
        rating: rating,
        stars: String.duplicate("★", rating) <> String.duplicate("☆", 5 - rating),
        date: ReviewRelayWeb.Format.date(assigns.review.apple_created_at || assigns.review.created_at, assigns.locale)
      )

    ~H"""
    <div class="demoStore" id="demo-store-preview">
      <p class="demoStoreTag">{dgettext("demo", "Preview in %{store} · simulated", store: @store)}</p>
      <article class="demoStoreCard">
        <div class="demoStoreTop">
          <strong>{@review.title || @review.reviewer_nickname}</strong>
          <span>{@date}</span>
        </div>
        <div class="demoStoreMeta">
          <span class="demoStoreStars" aria-label={dgettext("demo", "%{count} of 5 stars", count: @rating)}>
            {@stars}
          </span>
          <span :if={@review.reviewer_nickname}>{@review.reviewer_nickname}</span>
        </div>
        <p :if={@review.body}>{@review.body}</p>
        <div class="demoStoreReply">
          <strong>{dgettext("demo", "Developer Response")}</strong>
          <p>{@review.published_response_body}</p>
        </div>
      </article>
      <p class="demoStoreNote">
        {dgettext("demo", "Demo: the response was not sent to %{store}. In a real workspace it appears there.",
          store: @store
        )}
      </p>
    </div>
    """
  end

  defp visit(%ReviewRelay.Actor{kind: :user, tenant_id: tenant_id}) do
    if ReviewRelay.DemoMode.enabled?(), do: Sandbox.active_visit(tenant_id)
  end

  defp visit(_actor), do: nil

  defp role_label("admin"), do: dgettext("demo", "Admin")
  defp role_label("editor"), do: dgettext("demo", "Editor")
  defp role_label(_), do: dgettext("demo", "Viewer")
end
