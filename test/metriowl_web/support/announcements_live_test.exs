defmodule MetriOwlWeb.Support.AnnouncementsLiveTest do
  # Tasks 7.2 and 7.4: management page of announcements (draft, texts, image, button, audience, schedule, life cycle,
  # counts, roles), in both themes and languages.
  use MetriOwlWeb.ConnCase, async: false

  import MetriOwl.ReviewsFixtures, only: [audit_exists?: 3]
  import MetriOwl.SupportFixtures

  alias MetriOwl.Support.{Announcements, Storage}

  setup %{conn: conn} do
    tenant = TestTenants.a()
    app = app_fixture(tenant, %{name: "Alpha App"})
    on_exit(fn -> File.rm_rf(Storage.root(tenant.id)) end)

    users = %{
      admin: user_fixture(tenant, %{role: "admin"}),
      editor: user_fixture(tenant, %{role: "editor"}),
      viewer: user_fixture(tenant, %{role: "viewer"})
    }

    %{conn: conn, tenant: tenant, app: app, users: users}
  end

  defp login(ctx, role, opts \\ []) do
    conn = log_in_user(ctx.conn, ctx.tenant, ctx.users[role])
    conn = put_req_cookie(conn, "metriowl_locale", Keyword.get(opts, :locale, "en"))
    put_req_cookie(conn, "metriowl_theme", Keyword.get(opts, :theme, "light"))
  end

  defp admin(ctx), do: actor(ctx.tenant, ctx.users.admin)
  defp page(ctx), do: "/support/announcements?app=#{ctx.app.id}"

  defp all(ctx), do: Announcements.list(admin(ctx), ctx.app.id)

  defp form_params(extra \\ %{}), do: Map.merge(%{"title_en" => "Big news", "body_en" => "It is **here**"}, extra)

  defp create_draft(ctx, view, extra \\ %{}) do
    view |> element("button[phx-click=new]") |> render_click()
    view |> form("#announcement-form", form_params(extra)) |> render_submit()
  end

  for theme <- ["light", "dark"], locale <- ["de", "en"] do
    test "renders (#{theme}, #{locale})", ctx do
      theme = unquote(theme)
      locale = unquote(locale)
      announcement_fixture(ctx.tenant, ctx.app, %{translations: %{"en" => %{"title" => "Shown title", "body" => "x"}}})

      assert {:ok, view, html} = live(login(ctx, :admin, theme: theme, locale: locale), page(ctx))
      assert html =~ ~s(data-theme="#{theme}")
      assert html =~ ~s(lang="#{locale}")
      assert html =~ if(locale == "en", do: "Announcements", else: "Ankündigungen")
      assert html =~ "Shown title"

      html = view |> element("button[phx-click=new]") |> render_click()
      assert html =~ if(locale == "en", do: "New announcement", else: "Neue Ankündigung")
    end
  end

  test "a new announcement is saved as a draft with both languages and does not reach the app", ctx do
    {:ok, view, _} = live(login(ctx, :admin), page(ctx))
    html = create_draft(ctx, view, %{"title_de" => "Große Neuigkeit", "body_de" => "Es ist **da**"})
    assert html =~ "Announcement saved"
    assert html =~ "Draft"

    assert [%{status: "draft", translations: texts}] = all(ctx)
    assert texts["de"]["title"] == "Große Neuigkeit"
    assert texts["en"]["title"] == "Big news"

    installation = installation_fixture(ctx.tenant, ctx.app)
    assert Announcements.next_due(%{tenant_id: ctx.tenant.id, installation: installation}) == nil
  end

  test "buttons accept https and deep links, refuse http and javascript with a message", ctx do
    {:ok, view, _} = live(login(ctx, :admin), page(ctx))
    view |> element("button[phx-click=new]") |> render_click()

    for bad <- ["http://example.com", "javascript:alert(1)"] do
      html =
        view
        |> form("#announcement-form", form_params(%{"cta_label" => "Open", "cta_url" => bad}))
        |> render_submit()

      assert html =~ "https://"
      assert all(ctx) == []
    end

    html =
      view
      |> form("#announcement-form", form_params(%{"cta_label" => "Open", "cta_url" => "myapp://offers"}))
      |> render_submit()

    assert html =~ "Announcement saved"
    assert [%{cta_url: "myapp://offers"}] = all(ctx)
  end

  test "audience and schedule are stored; wrong versions give an error", ctx do
    {:ok, view, _} = live(login(ctx, :admin), page(ctx))
    view |> element("button[phx-click=new]") |> render_click()

    html =
      view
      |> form("#announcement-form", form_params(%{"max_version" => "banana"}))
      |> render_submit()

    assert html =~ ~r/version/i
    assert all(ctx) == []

    view
    |> form(
      "#announcement-form",
      form_params(%{
        "platforms" => "ios",
        "max_version" => "2.3",
        "countries" => "AT",
        "starts_at" => "2031-03-01T08:00",
        "ends_at" => "2031-03-09T08:00"
      })
    )
    |> render_submit()

    assert [a] = all(ctx)
    assert a.targeting == %{"platforms" => ["ios"], "max_version" => "2.3", "countries" => ["AT"]}
    assert a.starts_at == ~U[2031-03-01 08:00:00.000000Z]

    {:ok, _view, html} = live(login(ctx, :admin), page(ctx))
    assert html =~ "Limited audience"
  end

  test "an image can be uploaded and is stored without metadata", ctx do
    {:ok, view, _} = live(login(ctx, :admin), page(ctx))
    view |> element("button[phx-click=new]") |> render_click()

    upload =
      file_input(view, "#announcement-form", :image, [
        %{name: "pic.jpg", content: jpeg_fixture(), type: "image/jpeg"}
      ])

    render_upload(upload, "pic.jpg")
    view |> form("#announcement-form", form_params()) |> render_submit()

    assert [%{image_path: path}] = all(ctx)
    assert {:ok, data} = Storage.read(ctx.tenant.id, path)
    refute data =~ "secret"
  end

  test "publish, pause, end and delete work, are audited, and ended ones cannot be published again", ctx do
    {:ok, view, _} = live(login(ctx, :admin), page(ctx))
    create_draft(ctx, view)
    [a] = all(ctx)

    html = view |> element("button[phx-click=publish][phx-value-id='#{a.id}']") |> render_click()
    assert html =~ "Announcement published"
    assert [%{status: "published"}] = all(ctx)

    html = view |> element("button[phx-click=pause][phx-value-id='#{a.id}']") |> render_click()
    assert html =~ "Announcement paused"
    assert [%{status: "paused"}] = all(ctx)

    view |> element("button[phx-click=publish][phx-value-id='#{a.id}']") |> render_click()
    html = view |> element("button[phx-click=finish][phx-value-id='#{a.id}']") |> render_click()
    assert html =~ "Announcement ended"
    assert [%{status: "ended"}] = all(ctx)
    refute has_element?(view, "button[phx-click=publish][phx-value-id='#{a.id}']")
    refute has_element?(view, "button[phx-click=edit][phx-value-id='#{a.id}']")

    html = view |> element("button[phx-click=delete][phx-value-id='#{a.id}']") |> render_click()
    assert html =~ "Announcement deleted"
    assert all(ctx) == []

    for event <- ~w(created published paused ended deleted) do
      assert audit_exists?(ctx.tenant, "support.announcement_#{event}", a.id), "no audit entry for #{event}"
    end
  end

  test "an announcement can be edited while it is a draft", ctx do
    {:ok, view, _} = live(login(ctx, :admin), page(ctx))
    create_draft(ctx, view)
    [a] = all(ctx)

    view |> element("button[phx-click=edit][phx-value-id='#{a.id}']") |> render_click()
    assert_patch(view)
    view |> form("#announcement-form", form_params(%{"title_en" => "Renamed"})) |> render_submit()
    assert [%{translations: %{"en" => %{"title" => "Renamed"}}}] = all(ctx)
  end

  describe "further languages" do
    defp choose_language(view, code) do
      view |> form("#announcement-form") |> render_change(%{"new_language" => code})
      view |> element("button[phx-click=add_language]") |> render_click()
    end

    test "a language can be added, is saved with its button label and reaches the app", ctx do
      {:ok, view, _} = live(login(ctx, :admin), page(ctx))
      view |> element("button[phx-click=new]") |> render_click()
      assert has_element?(view, "button[phx-click=add_language][disabled]")

      # What was typed before the language is added stays.
      view |> form("#announcement-form", form_params()) |> render_change()
      choose_language(view, "fr")
      assert has_element?(view, "#announcement-language-fr legend", "French")
      assert has_element?(view, "input[name=title_en][value='Big news']")
      refute has_element?(view, "select[name=new_language] option[value=fr]")

      html =
        view
        |> form(
          "#announcement-form",
          form_params(%{
            "cta_label" => "Open",
            "cta_url" => "myapp://offers",
            "translations" => %{"fr" => %{"title" => "Nouveau", "body" => "Voilà", "cta_label" => "Ouvrir"}}
          })
        )
        |> render_submit()

      assert html =~ "Announcement saved"
      assert [a] = all(ctx)
      assert a.translations["fr"] == %{"title" => "Nouveau", "body" => "Voilà", "cta_label" => "Ouvrir"}
      assert %{language: "fr", title: "Nouveau", cta: %{label: "Ouvrir"}} = Announcements.state_json(a, "fr")
    end

    test "saving keeps the languages the API stored, also one the form does not offer", ctx do
      a =
        announcement_fixture(ctx.tenant, ctx.app, %{
          translations: %{
            "en" => %{"title" => "Hello", "body" => "Text"},
            "es" => %{"title" => "Hola", "body" => "Texto", "cta_label" => "Abrir"},
            "gsw" => %{"title" => "Grüezi", "body" => "Täxt"}
          }
        })

      {:ok, view, _} = live(login(ctx, :admin), page(ctx) <> "&edit=#{a.id}")
      assert has_element?(view, "#announcement-language-es legend", "Spanish")
      assert has_element?(view, "#announcement-language-gsw legend", "GSW")

      view |> form("#announcement-form", form_params(%{"title_en" => "Renamed"})) |> render_submit()
      assert [%{translations: texts}] = all(ctx)
      assert texts["en"]["title"] == "Renamed"
      assert texts["es"] == %{"title" => "Hola", "body" => "Texto", "cta_label" => "Abrir"}
      assert texts["gsw"] == %{"title" => "Grüezi", "body" => "Täxt"}
    end

    test "a removed language is gone after saving; a late change event does not bring it back", ctx do
      a =
        announcement_fixture(ctx.tenant, ctx.app, %{
          translations: %{
            "en" => %{"title" => "Hello", "body" => "Text"},
            "fr" => %{"title" => "Salut", "body" => "Texte"}
          }
        })

      {:ok, view, _} = live(login(ctx, :admin), page(ctx) <> "&edit=#{a.id}")
      view |> element("button[phx-click=remove_language][phx-value-language=fr]") |> render_click()
      render_change(view, "validate", %{"translations" => %{"fr" => %{"title" => "Salut", "body" => "Texte"}}})
      refute has_element?(view, "#announcement-language-fr")
      assert has_element?(view, "select[name=new_language] option[value=fr]")

      view |> form("#announcement-form") |> render_submit()
      assert [%{translations: texts}] = all(ctx)
      assert Map.keys(texts) == ["en"]
    end

    test "a language needs title and text; unknown codes and wrong shapes are ignored", ctx do
      {:ok, view, _} = live(login(ctx, :admin, locale: "de"), page(ctx))
      view |> element("button[phx-click=new]") |> render_click()

      for code <- ["xx", "en", "de", "<script>"] do
        render_change(view, "validate", %{"new_language" => code, "translations" => "x"})
        render_click(view, "add_language", %{})
        refute has_element?(view, "fieldset.spLanguage")
      end

      choose_language(view, "it")
      assert has_element?(view, "#announcement-language-it legend", "Italienisch")

      html =
        view
        |> form("#announcement-form", form_params(%{"translations" => %{"it" => %{"title" => "Ciao"}}}))
        |> render_submit()

      assert html =~ "Titel und"
      assert has_element?(view, "input[name='translations[it][title]'][value=Ciao]")
      assert all(ctx) == []
    end
  end

  test "counts of shown, closed and tapped announcements are shown once per installation", ctx do
    a = announcement_fixture(ctx.tenant, ctx.app)
    one = installation_fixture(ctx.tenant, ctx.app)
    two = installation_fixture(ctx.tenant, ctx.app)

    for kind <- ~w(shown shown clicked clicked), do: Announcements.receipt(ctx.tenant.id, one, a.id, kind)
    Announcements.receipt(ctx.tenant.id, two, a.id, "shown")
    Announcements.receipt(ctx.tenant.id, two, a.id, "dismissed")

    {:ok, _view, html} = live(login(ctx, :viewer), page(ctx))
    counts = Regex.scan(~r/<dd[^>]*>\s*(\d+)\s*<\/dd>/, html) |> Enum.map(&List.last/1)
    assert Enum.take(counts, 3) == ["2", "1", "1"]
  end

  test "only admins manage; editors and viewers read the list without any button", ctx do
    announcement_fixture(ctx.tenant, ctx.app, %{translations: %{"en" => %{"title" => "Listed", "body" => "x"}}})

    for role <- [:editor, :viewer] do
      {:ok, view, html} = live(login(ctx, role), page(ctx))
      assert html =~ "Listed"
      refute has_element?(view, "button[phx-click=new]")
      refute has_element?(view, "button[phx-click=publish]")
      refute has_element?(view, "button[phx-click=delete]")
    end

    # forged events of a viewer change nothing
    {:ok, view, _} = live(login(ctx, :viewer), page(ctx))
    [a] = all(ctx)
    render_click(view, "delete", %{"id" => a.id})
    render_click(view, "publish", %{"id" => a.id})
    assert [%{status: "published"}] = all(ctx)
  end

  test "another tenant's announcements and apps never show", ctx do
    b = TestTenants.b()
    app_b = app_fixture(b, %{name: "Beta App"})
    announcement_fixture(b, app_b, %{translations: %{"en" => %{"title" => "Foreign title", "body" => "x"}}})

    {:ok, _view, html} = live(login(ctx, :admin), page(ctx))
    refute html =~ "Foreign title"
    refute html =~ "Beta App"

    {:ok, _view, html} = live(login(ctx, :admin), "/support/announcements?app=#{app_b.id}")
    refute html =~ "Foreign title"
  end

  test "the team preview image is served to members only, with safe headers", ctx do
    {:ok, a} = Announcements.create(admin(ctx), ctx.app.id, form_params(), %{data: jpeg_fixture()})
    path = "/api/support/announcements/#{a.id}/image"

    conn = get(login(ctx, :viewer), path)
    assert conn.status == 200
    assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
    assert hd(get_resp_header(conn, "content-security-policy")) =~ "default-src 'none'"

    assert get(ctx.conn, path).status in [401, 302]

    b = TestTenants.b()
    foreign = user_fixture(b, %{role: "admin"})
    assert get(log_in_user(ctx.conn, b, foreign), path).status == 404

    {:ok, plain} = Announcements.create(admin(ctx), ctx.app.id, form_params())
    assert get(login(ctx, :viewer), "/api/support/announcements/#{plain.id}/image").status == 404
  end
end
