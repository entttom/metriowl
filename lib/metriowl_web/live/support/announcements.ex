defmodule MetriOwlWeb.SupportLive.Announcements do
  @moduledoc """
  `/support/announcements` – announcements of an app (`MetriOwl.Support.Announcements`). Members with access to the app see the list with its counts
  (installations that saw, dismissed and clicked each announcement; one installation counts once per kind). Tenant
  admins create and change announcements (title and text in English, German and any further language that is added to
  the form, optional image, optional button with an `https://` address or a deep link, audience, time window in UTC,
  optional push) and publish, pause, end and delete them. Everything the page does goes through the context module,
  which checks role and app access again and audits `support.announcement_<action>`. The app is chosen with `?app=`, the
  form is opened with `?edit=new` or `?edit=<id>`.
  """
  use MetriOwlWeb, :live_view

  alias MetriOwl.Actor
  alias MetriOwl.Support.{Announcements, Inbox, PushCredentials}
  alias MetriOwlWeb.Format
  alias MetriOwlWeb.SupportLive.AnnouncementLanguages, as: Languages

  # Languages with fields of their own; every other one is a block of the form (`translations[<code>][…]`).
  @fixed_languages ["en", "de"]
  @blank_text %{"title" => "", "body" => "", "cta_label" => ""}

  @impl true
  def mount(_params, _session, socket) do
    actor = socket.assigns.current_actor

    {:ok,
     socket
     |> assign(
       page_title: dgettext("support", "Announcements"),
       apps: Inbox.apps(actor),
       is_admin: Actor.admin?(actor),
       editing: nil,
       form: %{},
       new_language: "",
       push_ready: false
     )
     |> allow_upload(:image, accept: ~w(.jpg .jpeg .png), max_entries: 1, max_file_size: 8_000_000)}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    apps = socket.assigns.apps
    app = Enum.find(apps, &(&1.id == params["app"])) || List.first(apps)

    socket =
      socket
      |> assign(app: app, edit_param: params["edit"], new_language: "")
      |> load()
      |> open_editor(params["edit"])

    {:noreply, socket}
  end

  defp load(%{assigns: %{app: nil}} = socket), do: assign(socket, announcements: [])

  defp load(socket) do
    actor = socket.assigns.current_actor
    app_id = socket.assigns.app.id

    assign(socket,
      announcements: Announcements.list(actor, app_id),
      push_ready: push_ready?(actor, app_id)
    )
  end

  # Whether any push credential exists (only admins can see credentials; others get no hint).
  defp push_ready?(actor, app_id) do
    actor |> PushCredentials.list(app_id) |> Map.values() |> Enum.any?(&(&1 != nil))
  end

  defp open_editor(socket, "new") do
    if socket.assigns.is_admin and socket.assigns.app,
      do: assign(socket, editing: :new, form: blank_form()),
      else: assign(socket, editing: nil)
  end

  defp open_editor(socket, id) when is_binary(id) and id != "" do
    with true <- socket.assigns.is_admin,
         {:ok, announcement} <- Announcements.get(socket.assigns.current_actor, id),
         true <- announcement.status != "ended" do
      assign(socket, editing: announcement, form: form_of(announcement))
    else
      _ -> assign(socket, editing: nil)
    end
  end

  defp open_editor(socket, _), do: assign(socket, editing: nil)

  defp blank_form do
    %{
      "title_en" => "",
      "body_en" => "",
      "title_de" => "",
      "body_de" => "",
      "cta_label" => "",
      "cta_label_de" => "",
      "translations" => %{},
      "cta_url" => "",
      "starts_at" => "",
      "ends_at" => "",
      "push" => "false",
      "platforms" => "",
      "min_version" => "",
      "max_version" => "",
      "languages" => "",
      "countries" => "",
      "flag" => ""
    }
  end

  defp form_of(announcement) do
    texts = announcement.translations
    targeting = announcement.targeting

    %{
      "title_en" => get_in(texts, ["en", "title"]) || "",
      "body_en" => get_in(texts, ["en", "body"]) || "",
      "title_de" => get_in(texts, ["de", "title"]) || "",
      "body_de" => get_in(texts, ["de", "body"]) || "",
      # The API can give English a label of its own: the field shows what English devices get.
      "cta_label" => get_in(texts, ["en", "cta_label"]) || announcement.cta_label || "",
      "cta_label_de" => get_in(texts, ["de", "cta_label"]) || "",
      "translations" => further_texts(texts),
      "cta_url" => announcement.cta_url || "",
      "starts_at" => input_time(announcement.starts_at),
      "ends_at" => input_time(announcement.ends_at),
      "push" => to_string(announcement.push),
      "platforms" => Enum.join(targeting["platforms"] || [], ", "),
      "min_version" => targeting["min_version"] || "",
      "max_version" => targeting["max_version"] || "",
      "languages" => Enum.join(targeting["languages"] || [], ", "),
      "countries" => Enum.join(targeting["countries"] || [], ", "),
      "flag" => targeting["flag"] || ""
    }
  end

  defp further_texts(texts) do
    for {language, entry} <- texts, language not in @fixed_languages, into: %{} do
      {language, Map.merge(@blank_text, Map.take(entry, Map.keys(@blank_text)))}
    end
  end

  defp input_time(nil), do: ""
  defp input_time(%DateTime{} = at), do: Calendar.strftime(at, "%Y-%m-%dT%H:%M")

  # ------------------------------------------------------------------------------------------------ events

  @impl true
  def handle_event("choose_app", %{"app" => id}, socket),
    do: {:noreply, push_patch(socket, to: page_path(id, nil))}

  def handle_event("new", _params, socket),
    do: {:noreply, push_patch(socket, to: page_path(socket.assigns.app.id, "new"))}

  def handle_event("edit", %{"id" => id}, socket),
    do: {:noreply, push_patch(socket, to: page_path(socket.assigns.app.id, id))}

  def handle_event("cancel", _params, socket),
    do: {:noreply, push_patch(socket, to: page_path(socket.assigns.app.id, nil))}

  def handle_event("validate", params, socket) do
    {:noreply,
     assign(socket,
       form: merge_form(socket.assigns.form, params),
       new_language: params["new_language"] || ""
     )}
  end

  def handle_event("add_language", _params, socket) do
    %{form: form, new_language: language, editing: editing} = socket.assigns

    if editing != nil and Languages.offered?(language) do
      texts = Map.put_new(form["translations"], language, @blank_text)
      {:noreply, assign(socket, form: %{form | "translations" => texts}, new_language: "")}
    else
      {:noreply, socket}
    end
  end

  def handle_event("remove_language", %{"language" => language}, %{assigns: %{editing: editing}} = socket)
      when editing != nil do
    form = Map.update!(socket.assigns.form, "translations", &Map.delete(&1, language))
    {:noreply, assign(socket, form: form)}
  end

  def handle_event("remove_language", _params, socket), do: {:noreply, socket}

  def handle_event("cancel_upload", %{"ref" => ref}, socket), do: {:noreply, cancel_upload(socket, :image, ref)}

  def handle_event("save", params, socket) do
    form = merge_form(socket.assigns.form, params)
    actor = socket.assigns.current_actor

    image =
      case consume_uploaded_entries(socket, :image, fn %{path: path}, _entry -> {:ok, read_upload(path)} end) do
        [data | _] when is_binary(data) and data != "" -> %{data: data}
        _ -> nil
      end

    result =
      case socket.assigns.editing do
        :new -> Announcements.create(actor, socket.assigns.app.id, form, image)
        %{id: id} -> Announcements.update(actor, id, form, image)
        _ -> {:error, :no_form}
      end

    case result do
      {:ok, _announcement} ->
        {:noreply,
         socket
         |> put_flash(:info, dgettext("support", "Announcement saved."))
         |> push_patch(to: page_path(socket.assigns.app.id, nil))}

      {:error, error} ->
        {:noreply, socket |> assign(form: form) |> flash_error(error)}
    end
  end

  def handle_event("publish", %{"id" => id}, socket),
    do:
      transition(
        socket,
        Announcements.publish(socket.assigns.current_actor, id),
        dgettext("support", "Announcement published.")
      )

  def handle_event("pause", %{"id" => id}, socket),
    do:
      transition(
        socket,
        Announcements.pause(socket.assigns.current_actor, id),
        dgettext("support", "Announcement paused.")
      )

  def handle_event("finish", %{"id" => id}, socket),
    do:
      transition(
        socket,
        Announcements.finish(socket.assigns.current_actor, id),
        dgettext("support", "Announcement ended.")
      )

  def handle_event("delete", %{"id" => id}, socket) do
    case Announcements.delete(socket.assigns.current_actor, id) do
      :ok -> {:noreply, socket |> put_flash(:info, dgettext("support", "Announcement deleted.")) |> load()}
      {:error, error} -> {:noreply, flash_error(socket, error)}
    end
  end

  defp transition(socket, {:ok, _}, message), do: {:noreply, socket |> put_flash(:info, message) |> load()}
  defp transition(socket, {:error, error}, _message), do: {:noreply, flash_error(socket, error)}

  defp flash_error(socket, error),
    do: put_flash(socket, :error, error_text(error, socket.assigns.locale))

  defp error_text(:no_form, _locale), do: dgettext("support", "Open the form first.")
  defp error_text(error, locale), do: MetriOwlWeb.I18n.error_message(error, locale)

  defp merge_form(form, params) do
    keys = Map.keys(blank_form()) -- ["translations"]
    given = Map.take(params, keys)
    texts = merge_texts(form["translations"] || %{}, params["translations"])
    # An unchecked checkbox is not sent: the hidden field `push` = false comes first, a checked box overrides it.
    form |> Map.merge(given) |> Map.put("translations", texts)
  end

  # Only the languages the form has: a late change event must not bring back a removed one.
  defp merge_texts(texts, %{} = given) do
    Map.new(texts, fn {language, entry} ->
      case given[language] do
        %{} = sent -> {language, Map.merge(entry, Map.take(sent, Map.keys(@blank_text)))}
        _ -> {language, entry}
      end
    end)
  end

  defp merge_texts(texts, _), do: texts

  defp read_upload(path) do
    case :file.read_file(path) do
      {:ok, data} -> data
      _ -> ""
    end
  end

  defp page_path(app_id, nil), do: "/support/announcements?app=#{URI.encode_www_form(app_id)}"

  defp page_path(app_id, edit),
    do: "/support/announcements?app=#{URI.encode_www_form(app_id)}&edit=#{URI.encode_www_form(edit)}"

  # ------------------------------------------------------------------------------------------------ view helpers

  defp status_label("draft"), do: dgettext("support", "Draft")
  defp status_label("published"), do: dgettext("support", "Published")
  defp status_label("paused"), do: dgettext("support", "Paused")
  defp status_label("ended"), do: dgettext("support", "Ended")
  defp status_label(other), do: to_string(other)

  defp status_tone("published"), do: "good"
  defp status_tone("paused"), do: "warn"
  defp status_tone(_), do: "neutral"

  # The title in the language of the page, the English one as the fallback.
  defp title_of(announcement, locale) do
    {_language, entry} = MetriOwl.Support.Announcements.text_for(announcement, to_string(locale))
    if entry["title"] in [nil, ""], do: "–", else: entry["title"]
  end

  defp upload_error(:too_large), do: dgettext("support", "The image is larger than 8 MB.")
  defp upload_error(:too_many_files), do: dgettext("support", "Only one image per announcement.")
  defp upload_error(:not_accepted), do: dgettext("support", "Only JPEG and PNG images are accepted.")
  defp upload_error(_), do: dgettext("support", "The image could not be uploaded.")

  defp further_languages(form, locale), do: Languages.sorted(Map.keys(form["translations"]), locale)

  defp addable_languages(form, locale), do: Languages.addable(Map.keys(form["translations"]), locale)

  defp editing_id(%{id: id}), do: id
  defp editing_id(_), do: nil

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app
      flash={@flash}
      current_actor={@current_actor}
      nav_counts={@nav_counts}
      current_path={@current_path}
      locale={@locale}
      theme={@theme}
    >
      <div class="spPage">
        <.page_header
          title={dgettext("support", "Announcements")}
          description={
            dgettext(
              "support",
              "A message to the users of an app that each matching installation sees once at the next app start. Counts show how many installations saw it, closed it and tapped its button."
            )
          }
          back={%{href: "/support", label: dgettext("support", "Support")}}
        >
          <:actions :if={@is_admin and @app != nil and @editing == nil}>
            <button type="button" class="button primary" phx-click="new">
              {dgettext("support", "New announcement")}
            </button>
          </:actions>
        </.page_header>

        <.empty_state
          :if={@app == nil}
          icon="apps"
          title={dgettext("support", "No apps yet")}
          text={dgettext("support", "Add an app first; its announcements appear here.")}
        />

        <form :if={@app} id="announcement-app-choice" phx-change="choose_app" class="spFilters">
          <label class="admField">
            <span class="admLabel">{dgettext("support", "App")}</span>
            <select name="app">
              <option :for={app <- @apps} value={app.id} selected={app.id == @app.id}>{app.name}</option>
            </select>
          </label>
        </form>

        <form
          :if={@editing != nil}
          id="announcement-form"
          phx-change="validate"
          phx-submit="save"
          class="stack loose"
        >
          <.adm_section
            title={
              if @editing == :new,
                do: dgettext("support", "New announcement"),
                else: dgettext("support", "Edit announcement")
            }
            description={
              dgettext("support", "A new announcement is a draft. Nothing reaches the app until you publish it.")
            }
          >
            <div class="spFormGrid spPairs">
              <.field label={dgettext("support", "Title (English)")}>
                <input type="text" name="title_en" value={@form["title_en"]} maxlength="120" required />
              </.field>
              <.field label={dgettext("support", "Title (German)")} optional={dgettext("support", "optional")}>
                <input type="text" name="title_de" value={@form["title_de"]} maxlength="120" />
              </.field>
              <.field
                label={dgettext("support", "Text (English)")}
                hint={dgettext("support", "Markdown is supported. Also used for every language without its own text.")}
              >
                <textarea name="body_en" rows="5" maxlength="2000" required>{@form["body_en"]}</textarea>
              </.field>
              <.field label={dgettext("support", "Text (German)")} optional={dgettext("support", "optional")}>
                <textarea name="body_de" rows="5" maxlength="2000">{@form["body_de"]}</textarea>
              </.field>
            </div>

            <fieldset
              :for={{code, name} <- further_languages(@form, @locale)}
              id={"announcement-language-#{code}"}
              class="spLanguage"
            >
              <legend>{name}</legend>
              <div class="spFormGrid spPairs">
                <div class="spLanguageShort">
                  <.field label={dgettext("support", "Title (%{language})", language: name)}>
                    <input
                      type="text"
                      name={"translations[#{code}][title]"}
                      value={@form["translations"][code]["title"]}
                      maxlength="120"
                      lang={code}
                      dir="auto"
                    />
                  </.field>
                  <.field
                    label={dgettext("support", "Button label (%{language})", language: name)}
                    optional={dgettext("support", "optional")}
                    hint={dgettext("support", "Without a label of its own the app shows the English one.")}
                  >
                    <input
                      type="text"
                      name={"translations[#{code}][cta_label]"}
                      value={@form["translations"][code]["cta_label"]}
                      maxlength="40"
                      lang={code}
                      dir="auto"
                    />
                  </.field>
                </div>
                <.field label={dgettext("support", "Text (%{language})", language: name)}>
                  <textarea name={"translations[#{code}][body]"} rows="5" maxlength="2000" lang={code} dir="auto">{@form["translations"][code]["body"]}</textarea>
                </.field>
              </div>
              <button
                type="button"
                class="button ghost sm"
                phx-click="remove_language"
                phx-value-language={code}
              >
                {dgettext("support", "Remove %{language}", language: name)}
              </button>
            </fieldset>

            <div class="spAddLanguage">
              <.field label={dgettext("support", "Further language")}>
                <select name="new_language">
                  <option value="">{dgettext("support", "Choose a language")}</option>
                  <option
                    :for={{code, name} <- addable_languages(@form, @locale)}
                    value={code}
                    selected={code == @new_language}
                  >
                    {name}
                  </option>
                </select>
              </.field>
              <button type="button" class="button secondary" phx-click="add_language" disabled={@new_language == ""}>
                {dgettext("support", "Add language")}
              </button>
            </div>

            <div class="spUploads">
              <label class="admField">
                <span class="admLabel">{dgettext("support", "Image")}</span>
                <.live_file_input upload={@uploads.image} />
                <small class="fieldHint admHint">
                  {dgettext("support", "Optional. JPEG or PNG up to 8 MB; metadata is removed.")}
                </small>
              </label>
              <img
                :if={@editing != :new and @editing.image_path}
                class="spAnnImage"
                src={"/api/support/announcements/#{editing_id(@editing)}/image"}
                alt={dgettext("support", "Current image")}
              />
              <label :if={@editing != :new and @editing.image_path} class="admCheck">
                <input type="checkbox" name="remove_image" value="true" />
                <span><span class="admCheckLabel">{dgettext("support", "Remove the current image")}</span></span>
              </label>
              <ul :if={@uploads.image.entries != []} class="spUploadList">
                <li :for={entry <- @uploads.image.entries}>
                  <span>{entry.client_name}</span>
                  <button type="button" class="button ghost sm" phx-click="cancel_upload" phx-value-ref={entry.ref}>
                    {dgettext("support", "Remove")}
                  </button>
                  <small :for={err <- upload_errors(@uploads.image, entry)} class="fieldError admError">
                    {upload_error(err)}
                  </small>
                </li>
              </ul>
              <small :for={err <- upload_errors(@uploads.image)} class="fieldError admError">{upload_error(err)}</small>
            </div>
          </.adm_section>

          <.adm_section
            title={dgettext("support", "Button")}
            description={
              dgettext(
                "support",
                "Optional. The address must start with https:// or be a deep link of your app (for example myapp://offers)."
              )
            }
          >
            <div class="spFormGrid">
              <.field label={dgettext("support", "Label (English)")} optional={dgettext("support", "optional")}>
                <input type="text" name="cta_label" value={@form["cta_label"]} maxlength="40" />
              </.field>
              <.field
                label={dgettext("support", "Label (German)")}
                optional={dgettext("support", "optional")}
                hint={dgettext("support", "Without a German label the app shows the English one.")}
              >
                <input type="text" name="cta_label_de" value={@form["cta_label_de"]} maxlength="40" />
              </.field>
              <.field label={dgettext("support", "Address")} optional={dgettext("support", "optional")}>
                <input type="text" name="cta_url" value={@form["cta_url"]} maxlength="2000" placeholder="https://" />
              </.field>
            </div>
          </.adm_section>

          <.adm_section
            title={dgettext("support", "Audience")}
            description={
              dgettext(
                "support",
                "Leave everything empty to reach every installation of the app. Apps that load announcements without an installation ID know neither country nor feature flag and never show announcements restricted by them; they get no push either."
              )
            }
          >
            <div class="spFormGrid">
              <.field label={dgettext("support", "Platforms")} hint={dgettext("support", "For example ios, android")}>
                <input type="text" name="platforms" value={@form["platforms"]} />
              </.field>
              <.field
                label={dgettext("support", "Device languages")}
                hint={dgettext("support", "Two-letter codes, for example de, en")}
              >
                <input type="text" name="languages" value={@form["languages"]} />
              </.field>
              <.field label={dgettext("support", "From version")} hint={dgettext("support", "Inclusive, for example 2.0")}>
                <input type="text" name="min_version" value={@form["min_version"]} />
              </.field>
              <.field
                label={dgettext("support", "Up to version")}
                hint={dgettext("support", "Inclusive: 2.3 also covers 2.3.1")}
              >
                <input type="text" name="max_version" value={@form["max_version"]} />
              </.field>
              <.field label={dgettext("support", "Countries")} hint={dgettext("support", "ISO codes, for example AT, DE")}>
                <input type="text" name="countries" value={@form["countries"]} />
              </.field>
              <.field
                label={dgettext("support", "Feature flag")}
                hint={dgettext("support", "Only installations that report this feature as on")}
              >
                <input type="text" name="flag" value={@form["flag"]} />
              </.field>
            </div>
          </.adm_section>

          <.adm_section
            title={dgettext("support", "Schedule and push")}
            description={
              dgettext(
                "support",
                "Times are in UTC. Without a start it is delivered as soon as it is published, without an end until you end it."
              )
            }
          >
            <div class="spFormGrid">
              <.field label={dgettext("support", "Start (UTC)")} optional={dgettext("support", "optional")}>
                <input type="datetime-local" name="starts_at" value={@form["starts_at"]} />
              </.field>
              <.field label={dgettext("support", "End (UTC)")} optional={dgettext("support", "optional")}>
                <input type="datetime-local" name="ends_at" value={@form["ends_at"]} />
              </.field>
            </div>
            <input type="hidden" name="push" value="false" />
            <.check_field
              name="push"
              value="true"
              checked={@form["push"] == "true"}
              label={dgettext("support", "Also send a push notification")}
              description={
                if @push_ready,
                  do: dgettext("support", "Only installations that allowed push for announcements receive it, once."),
                  else:
                    dgettext(
                      "support",
                      "Only works once push credentials are saved in the support settings. Only installations that allowed push for announcements receive it, once."
                    )
              }
            />
          </.adm_section>

          <div class="spSend">
            <button type="submit" class="button primary">{dgettext("support", "Save announcement")}</button>
            <button type="button" class="button ghost" phx-click="cancel">{dgettext("support", "Cancel")}</button>
          </div>
        </form>

        <section :if={@app && @editing == nil} class="card flush" aria-label={dgettext("support", "Announcements")}>
          <ul :if={@announcements != []} class="spRows" id="announcements">
            <li :for={a <- @announcements} class="spRow spAnnRow" id={"announcement-#{a.id}"}>
              <div class="spRowMain">
                <div class="spRowTitle">
                  <span>{title_of(a, @locale)}</span>
                  <.status_pill tone={status_tone(a.status)}>{status_label(a.status)}</.status_pill>
                  <.status_pill :if={a.push} tone="info" dot={false}>{dgettext("support", "Push")}</.status_pill>
                </div>
                <div class="spRowMeta">
                  <span :if={a.published_at}>
                    {dgettext("support", "Published %{date}", date: Format.date_time(a.published_at, @locale))}
                  </span>
                  <span :if={a.starts_at}>
                    {dgettext("support", "Starts %{date}", date: Format.date_time(a.starts_at, @locale))}
                  </span>
                  <span :if={a.ends_at}>{dgettext("support", "Ends %{date}", date: Format.date_time(a.ends_at, @locale))}</span>
                  <span :if={a.targeting != %{}}>{dgettext("support", "Limited audience")}</span>
                </div>
                <dl class="spCounts" aria-label={dgettext("support", "Reach")}>
                  <div>
                    <dt>{dgettext("support", "Shown")}</dt>
                    <dd class="spShown">{a.shown_count}</dd>
                  </div>
                  <div>
                    <dt>{dgettext("support", "Closed")}</dt>
                    <dd class="spDismissed">{a.dismissed_count}</dd>
                  </div>
                  <div>
                    <dt>{dgettext("support", "Button tapped")}</dt>
                    <dd class="spClicked">{a.clicked_count}</dd>
                  </div>
                </dl>
              </div>
              <div :if={@is_admin} class="spAnnActions">
                <button
                  :if={a.status in ["draft", "paused"]}
                  type="button"
                  class="button primary sm"
                  phx-click="publish"
                  phx-value-id={a.id}
                >
                  {dgettext("support", "Publish")}
                </button>
                <button
                  :if={a.status == "published"}
                  type="button"
                  class="button secondary sm"
                  phx-click="pause"
                  phx-value-id={a.id}
                >
                  {dgettext("support", "Pause")}
                </button>
                <button
                  :if={a.status in ["published", "paused"]}
                  type="button"
                  class="button secondary sm"
                  phx-click="finish"
                  phx-value-id={a.id}
                  data-confirm={dgettext("support", "End this announcement for good? It cannot be published again.")}
                >
                  {dgettext("support", "End")}
                </button>
                <button :if={a.status != "ended"} type="button" class="button ghost sm" phx-click="edit" phx-value-id={a.id}>
                  {dgettext("support", "Edit")}
                </button>
                <button
                  type="button"
                  class="button ghost sm"
                  phx-click="delete"
                  phx-value-id={a.id}
                  data-confirm={dgettext("support", "Delete this announcement and its counts?")}
                >
                  {dgettext("support", "Delete")}
                </button>
              </div>
            </li>
          </ul>
          <.empty_state
            :if={@announcements == []}
            icon="mail"
            title={dgettext("support", "No announcements")}
            text={
              if @is_admin,
                do: dgettext("support", "Create an announcement to tell the users of this app something once."),
                else: dgettext("support", "Admins can create announcements for this app.")
            }
          />
        </section>
      </div>
    </Layouts.app>
    """
  end
end
