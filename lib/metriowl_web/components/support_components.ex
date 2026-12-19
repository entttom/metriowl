defmodule MetriOwlWeb.SupportComponents do
  @moduledoc """
  Building blocks of the support pages (team inbox, conversation view, blocked installations, support settings).
  Styles in `assets/css/areas/support.css` (prefix `sp`). Texts are Gettext literals of the domain `support`
  (German in `priv/gettext/de/LC_MESSAGES/support.po`).
  """
  use MetriOwlWeb, :html

  alias MetriOwlWeb.Format

  # ------------------------------------------------------------------------------------------------ labels

  @doc "Label of a conversation status."
  def status_label("open"), do: dgettext("support", "Open")
  def status_label("waiting_for_user"), do: dgettext("support", "Waiting for the user")
  def status_label("resolved"), do: dgettext("support", "Resolved")
  def status_label(other), do: to_string(other)

  @doc "Tone of the status pill: open needs an answer."
  def status_tone("open"), do: "warn"
  def status_tone("waiting_for_user"), do: "info"
  def status_tone("resolved"), do: "good"
  def status_tone(_), do: "neutral"

  @doc "Label of a conversation category."
  def category_label("problem"), do: dgettext("support", "Problem")
  def category_label("bug"), do: dgettext("support", "Bug")
  def category_label("idea"), do: dgettext("support", "Idea")
  def category_label("question"), do: dgettext("support", "Question")
  def category_label(other), do: to_string(other)

  @doc "Label of a conversation channel."
  def channel_label("in_app"), do: dgettext("support", "In-app")
  def channel_label("github"), do: "GitHub"
  def channel_label(other), do: to_string(other)

  @doc "`owner/repo#number` of a GitHub conversation."
  def issue_ref(%{github_repo: repo, github_issue_number: number}) when is_binary(repo) and is_integer(number),
    do: "#{repo}##{number}"

  def issue_ref(_), do: ""

  @doc "Link to the issue on github.com, or nil."
  def issue_url(%{github_repo: repo, github_issue_number: number}) when is_binary(repo) and is_integer(number),
    do: "https://github.com/#{repo}/issues/#{number}"

  def issue_url(_), do: nil

  attr :class, :any, default: nil

  @doc "The GitHub mark of a conversation from a GitHub issue (inbox row, conversation head)."
  def github_mark(assigns) do
    ~H"""
    <span class={["spChannel", @class]} title={dgettext("support", "GitHub issue")}>
      <.icon name="github" size={14} /> GitHub
    </span>
    """
  end

  @doc "Label of a rating."
  def rating_label("helpful"), do: dgettext("support", "Helpful")
  def rating_label("not_helpful"), do: dgettext("support", "Not helpful")
  def rating_label(_), do: nil

  @doc "Label of a platform filter value."
  def platform_option("ios"), do: "iOS / iPadOS"
  def platform_option("macos"), do: "macOS"
  def platform_option("android"), do: "Android"
  def platform_option("web"), do: "Web"
  def platform_option(_), do: dgettext("support", "Other")

  # The platform of a diagnostic snapshot: the known ones by name, any other value as the app sent it.
  defp platform_name(platform) when platform in ~w(ios macos android web), do: platform_option(platform)
  defp platform_name(platform), do: platform

  @doc "A short, stable label for an installation id (the app's own id is long)."
  def short_id(nil), do: "–"
  def short_id(id), do: id |> to_string() |> String.slice(0, 8)

  @doc "Human readable size."
  def bytes(n) when is_integer(n) and n >= 1_000_000, do: "#{Float.round(n / 1_000_000, 1)} MB"
  def bytes(n) when is_integer(n) and n >= 1_000, do: "#{Float.round(n / 1_000, 1)} kB"
  def bytes(n) when is_integer(n), do: "#{n} B"
  def bytes(_), do: "0 B"

  # ------------------------------------------------------------------------------------------------ messages

  attr :entry, :map, required: true, doc: "%{message, attachments}"
  attr :locale, :string, default: "de"
  attr :hidden_images, :boolean, default: false, doc: "images of blocked installations (admin view)"
  attr :translation, :string, default: nil
  attr :can_translate, :boolean, default: false
  attr :translating, :boolean, default: false

  def message(assigns) do
    m = assigns.entry.message

    assigns =
      assign(assigns,
        message: m,
        kind: kind(m),
        author: author(m),
        attachments: assigns.entry.attachments
      )

    ~H"""
    <li class={["spMsg", "sp-#{@kind}"]} id={"message-#{@message.id}"}>
      <div class="spMsgHead">
        <strong>{@author}</strong>
        <time datetime={DateTime.to_iso8601(@message.created_at)} title={Format.date_time(@message.created_at, @locale)}>
          {Format.relative(@message.created_at, @locale)}
        </time>
      </div>
      <p :if={@message.body != ""} class="spBody">{@message.body}</p>
      <ul :if={@attachments != []} class="spImages" aria-label={dgettext("support", "Images")}>
        <li :for={attachment <- @attachments}>
          <a href={image_src(attachment, @hidden_images)} target="_blank" rel="noopener">
            <img
              src={image_src(attachment, @hidden_images)}
              alt={dgettext("support", "Image sent in the conversation")}
              width={attachment.width}
              height={attachment.height}
              loading="lazy"
            />
          </a>
        </li>
      </ul>
      <p :if={@translation} class="spTranslation" id={"translation-#{@message.id}"}>
        <span class="spTranslationLabel">{dgettext("support", "Translation")}</span>
        {@translation}
      </p>
      <button
        :if={@can_translate and @message.author_kind == "user" and @message.body != ""}
        type="button"
        class="button ghost sm spTranslate"
        phx-click="translate_message"
        phx-value-id={@message.id}
        disabled={@translating}
      >
        {dgettext("support", "Translate")}
      </button>
    </li>
    """
  end

  defp kind(%{internal: true}), do: "note"
  defp kind(%{author_kind: "user"}), do: "user"
  defp kind(%{author_kind: "system"}), do: "system"
  defp kind(_), do: "team"

  defp author(%{internal: true}), do: dgettext("support", "Internal note")
  defp author(%{author_kind: "user", external_author: login}) when is_binary(login) and login != "", do: "@" <> login

  defp author(%{author_kind: "team", external_author: login}) when is_binary(login) and login != "",
    do: dgettext("support", "Team (@%{login})", login: login)

  defp author(%{author_kind: "user"}), do: dgettext("support", "User")
  defp author(%{author_kind: "system"}), do: dgettext("support", "Automatic message")
  defp author(_), do: dgettext("support", "Team")

  defp image_src(attachment, true), do: "/api/support/attachments/#{attachment.id}?hidden=1"
  defp image_src(attachment, _), do: "/api/support/attachments/#{attachment.id}"

  # ------------------------------------------------------------------------------------------------ diagnostics

  attr :message, :any, default: nil, doc: "the user message whose diagnostic snapshot is shown"
  attr :installation, :any, default: nil
  attr :app_id, :string, required: true
  attr :locale, :string, default: "de"

  @doc "Diagnostic context of a message with links into the usage analytics."
  def diagnostics(assigns) do
    diagnostics = (assigns.message && assigns.message.diagnostics) || %{}
    state = (assigns.message && assigns.message.app_state) || %{}

    assigns =
      assign(assigns,
        d: diagnostics,
        state: state,
        full?: Map.has_key?(diagnostics, "app_build") or Map.has_key?(diagnostics, "recent_events"),
        events: List.wrap(diagnostics["recent_events"]),
        errors: List.wrap(diagnostics["recent_errors"]),
        features: diagnostics["feature_state"] || %{}
      )

    ~H"""
    <section class="spDiag" aria-label={dgettext("support", "Diagnostics")} id="support-diagnostics">
      <h2 class="spSideTitle">{dgettext("support", "Diagnostics")}</h2>
      <p :if={@d == %{}} class="muted">{dgettext("support", "The user sent no diagnostic data.")}</p>
      <dl :if={@d != %{}} class="spFacts">
        <div :if={@d["platform"] not in [nil, ""]}>
          <dt>{dgettext("support", "Platform")}</dt>
          <dd>{platform_name(@d["platform"])}</dd>
        </div>
        <div :if={@d["app_version"] not in [nil, ""]}>
          <dt>{dgettext("support", "App version")}</dt>
          <dd>{@d["app_version"]}{if @d["app_build"] not in [nil, ""], do: " (#{@d["app_build"]})"}</dd>
        </div>
        <div :if={@d["os_name"] not in [nil, ""]}>
          <dt>{dgettext("support", "System")}</dt>
          <dd>{@d["os_name"]} {@d["os_version"]}</dd>
        </div>
        <div :if={@d["device_model"] not in [nil, ""]}>
          <dt>{dgettext("support", "Device")}</dt>
          <dd>{@d["device_model"]}</dd>
        </div>
        <div :if={@d["is_debug"] == true}>
          <dt>{dgettext("support", "Build")}</dt>
          <dd>{dgettext("support", "Debug build")}</dd>
        </div>
      </dl>
      <p :if={@installation} class="spInstall">
        <span class="muted">{dgettext("support", "Installation")}</span>
        <code title={@installation.installation_id}>{short_id(@installation.installation_id)}</code>
      </p>

      <div :if={@features != %{} and map_size(@features) > 0}>
        <h3 class="spSideSub">{dgettext("support", "Feature state")}</h3>
        <ul class="spChips">
          <li :for={{key, on} <- Enum.sort(@features)}>
            <.status_pill tone={if on, do: "good", else: "neutral"} dot={false}>{key}</.status_pill>
          </li>
        </ul>
      </div>

      <div :if={@events != []}>
        <h3 class="spSideSub">{dgettext("support", "Latest events of the session")}</h3>
        <ol class="spEvents">
          <li :for={event <- @events}><code>{event["name"]}</code></li>
        </ol>
      </div>

      <div :if={@errors != []}>
        <h3 class="spSideSub">{dgettext("support", "Latest errors")}</h3>
        <ul class="spErrors">
          <li :for={error <- @errors}>
            <.link navigate={error_href(@app_id, error)} class="spErrorLink">
              <strong>{error["error_type"]}</strong>
              <span>{error["message"]}</span>
            </.link>
          </li>
        </ul>
      </div>

      <div :if={@state != %{} and map_size(@state) > 0}>
        <h3 class="spSideSub">{dgettext("support", "State of the app")}</h3>
        <pre class="spState">{Jason.encode!(@state, pretty: true)}</pre>
      </div>
      <p :if={@d["app_state_discarded"] == true} class="muted">
        {dgettext("support", "The app state was too large and was not stored.")}
      </p>

      <.link navigate={usage_href(@app_id)} class="button secondary sm spUsageLink">
        {dgettext("support", "Open in product analytics")}
      </.link>
    </section>
    """
  end

  defp usage_href(app_id), do: "/usage?" <> URI.encode_query(%{"app" => app_id})

  defp error_href(app_id, %{"id" => id}) when is_binary(id) and id != "",
    do: "/usage?" <> URI.encode_query(%{"tab" => "errors", "app" => app_id, "error" => id, "error_app" => app_id})

  defp error_href(app_id, _), do: "/usage?" <> URI.encode_query(%{"tab" => "errors", "app" => app_id})
end
