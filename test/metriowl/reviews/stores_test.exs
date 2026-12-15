defmodule MetriOwl.Reviews.StoresTest do
  @moduledoc """
  Ports of review-regression-test.ts (stale draft guard + publish reconciliation ~l.426, Android-only apps ~l.540),
  security-test.ts (Google token_uri ~l.126), db-test.ts (Android-only unique index ~l.106) and App Store polling.
  """
  use MetriOwl.DataCase, async: false

  import MetriOwl.ReviewsFixtures

  alias MetriOwl.Reviews.{AndroidApps, AppStore, Collaboration, GooglePlay, Poller, Publishing, StoreLinks}

  setup do
    tenant = TestTenants.a()
    {:ok, tenant: tenant, admin: TestTenants.admin(tenant)}
  end

  defp minutes_ago(n), do: DateTime.add(DateTime.utc_now(), -n * 60, :second)

  defp json(conn, status, body) do
    conn |> Plug.Conn.put_resp_content_type("application/json") |> Plug.Conn.send_resp(status, Jason.encode!(body))
  end

  describe "review pipeline round 2 (review-regression-test.ts ~l.426)" do
    test "stale draft guard: a draft written before a reviewer edit is reported stale", %{tenant: tenant} do
      app = app_fixture(tenant)
      review = review_fixture(tenant, app)
      draft = draft_fixture(tenant, review, %{created_at: minutes_ago(30), updated_at: minutes_ago(30)})
      assert Collaboration.draft_stale_reason(tenant.id, review, draft) == nil

      create!(tenant, MetriOwl.Reviews.ReviewRevision, %{
        review_id: review.id,
        previous_rating: 1,
        new_rating: 2,
        changed_fields: ~s(["rating"]),
        detected_at: minutes_ago(10)
      })

      assert Collaboration.draft_stale_reason(tenant.id, review, draft) == :review_edited
    end

    test "stale draft guard: another submitted response supersedes the draft", %{tenant: tenant} do
      app = app_fixture(tenant)
      review = review_fixture(tenant, app)
      draft = draft_fixture(tenant, review, %{created_at: minutes_ago(30), updated_at: minutes_ago(30)})
      draft_fixture(tenant, review, %{status: "submitted", version_number: 2})
      assert Collaboration.draft_stale_reason(tenant.id, review, draft) == :newer_draft_submitted
    end

    test "publish reconciliation: a store response whose local write failed is reconciled", %{tenant: tenant} do
      app = app_fixture(tenant)

      review =
        review_fixture(tenant, app, %{
          source: "google_play",
          external_review_id: "pl-gp-22",
          published_response_body: "Danke für dein Feedback!"
        })

      draft = draft_fixture(tenant, review, %{body: "Danke für dein Feedback!", created_at: minutes_ago(20)})

      create!(tenant, MetriOwl.Reviews.ReviewPublishAttempt, %{
        review_id: review.id,
        draft_id: draft.id,
        actor: "test",
        created_at: minutes_ago(15)
      })

      assert Publishing.reconcile_attempts(tenant.id) == 1
      assert reload(tenant, review).status == "published"
      assert reload(tenant, draft).status == "submitted"
      assert audit_exists?(tenant, "review.publish_reconciled", review.id)
      assert all(tenant, MetriOwl.Reviews.ReviewPublishAttempt) == []
    end
  end

  describe "Google token_uri (security-test.ts ~l.126)" do
    test "token_uri from the uploaded service account is never a request target" do
      base = %{
        "client_email" => "svc@example.test",
        "private_key" => "-----BEGIN PRIVATE KEY-----\nx\n-----END PRIVATE KEY-----"
      }

      assert {:ok, %{token_uri: "https://oauth2.googleapis.com/token"}} =
               GooglePlay.validate_service_account(
                 Jason.encode!(Map.put(base, "token_uri", "https://oauth2.googleapis.com/token"))
               )

      assert {:ok, %{token_uri: "https://oauth2.googleapis.com/token"}} = GooglePlay.validate_service_account(base)

      for uri <- [
            "https://attacker.example/token",
            "http://oauth2.googleapis.com/token",
            "https://oauth2.googleapis.com.attacker.example/token",
            "https://169.254.169.254/token",
            "https://oauth2.googleapis.com/token?x=1",
            42
          ] do
        assert {:error, %MetriOwl.UserError{de: de, en: en}} =
                 GooglePlay.validate_service_account(Map.put(base, "token_uri", uri))

        assert de =~ "token_uri" and en =~ "token_uri"
      end
    end
  end

  describe "Android-only apps (review-regression-test.ts ~l.540, db-test.ts ~l.106)" do
    test "validated/unique/audited creation · Google Play import · Apple poll/version/release-note paths skipped",
         %{tenant: tenant, admin: admin} do
      gp = google_connection_fixture(tenant)
      actor = actor(tenant, admin)
      test_pid = self()

      Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
        url = "#{conn.scheme}://#{conn.host}#{conn.request_path}"

        cond do
          url == "https://oauth2.googleapis.com/token" ->
            json(conn, 200, %{access_token: "regression-token", expires_in: 3600})

          String.starts_with?(
            url,
            "https://androidpublisher.googleapis.com/androidpublisher/v3/applications/com.example.androidonly/reviews"
          ) ->
            json(conn, 200, %{reviews: Process.get(:google_reviews) || :persistent_term.get({__MODULE__, :reviews}, [])})

          String.contains?(url, "appstoreconnect.apple.com") ->
            send(test_pid, {:apple_call, url})
            Plug.Conn.send_resp(conn, 500, "unexpected")

          true ->
            Plug.Conn.send_resp(conn, 404, "")
        end
      end)

      rejects = fn input ->
        assert {:error, %MetriOwl.UserError{}} = AndroidApps.create(actor, input)
      end

      rejects.(%{"name" => "Bad", "packageName" => "not-a-package", "googleConnectionId" => gp.id})
      rejects.(%{"name" => "Bad", "packageName" => "com.1bad.app", "googleConnectionId" => gp.id})
      rejects.(%{"name" => "Bad", "packageName" => "com.example.other", "googleConnectionId" => "missing"})
      rejects.(%{"name" => " ", "packageName" => "com.example.other", "googleConnectionId" => gp.id})

      assert {:ok, created} =
               AndroidApps.create(actor, %{
                 "name" => "Android Only",
                 "packageName" => "com.example.androidonly",
                 "googleConnectionId" => gp.id
               })

      rejects.(%{"name" => "Duplicate", "packageName" => "COM.example.AndroidOnly", "googleConnectionId" => gp.id})

      app = reload(tenant, created)
      assert is_nil(app.connection_id) and is_nil(app.apple_id) and app.enabled and app.google_play_enabled
      assert app.google_package_name == "com.example.androidonly"
      assert audit_exists?(tenant, "app.android_created", app.id)
      refute AppStore.app_store_app?(app)

      assert StoreLinks.store_url_for_app(app) ==
               "https://play.google.com/store/apps/details?id=com.example.androidonly"

      :persistent_term.put({__MODULE__, :reviews}, [
        %{
          "reviewId" => "gr-1",
          "authorName" => "Ana",
          "comments" => [
            %{
              "userComment" => %{
                "text" => "Läuft super",
                "starRating" => 5,
                "lastModified" => %{"seconds" => 1_767_225_600},
                "reviewerLanguage" => "de"
              }
            }
          ]
        }
      ])

      assert {:ok, %{created: 1}} = GooglePlay.poll_app(tenant.id, app)

      :persistent_term.put({__MODULE__, :reviews}, [
        %{
          "reviewId" => "gr-2",
          "authorName" => "Ben",
          "comments" => [
            %{
              "userComment" => %{
                "text" => "Crash beim Start",
                "starRating" => 1,
                "lastModified" => %{"seconds" => "1767312000"},
                "appVersionName" => "2.0.1",
                "androidOsVersion" => 34,
                "deviceMetadata" => %{"manufacturer" => "Google", "productName" => "Pixel 8"}
              }
            }
          ]
        }
        | :persistent_term.get({__MODULE__, :reviews})
      ])

      assert {:ok, %{created: 1}} = GooglePlay.poll_app(tenant.id, reload(tenant, app))
      :persistent_term.erase({__MODULE__, :reviews})

      imported =
        tenant
        |> all(MetriOwl.Reviews.Review)
        |> Enum.filter(&(&1.app_id == app.id))
        |> Enum.sort_by(& &1.external_review_id)

      assert [first, second] = imported
      assert first.status == "imported" and second.status == "new"
      assert Enum.all?(imported, &(&1.source == "google_play"))
      assert second.platform == "ANDROID" and second.app_version == "2.0.1"
      assert second.device == "Google Pixel 8 · Android 14" and is_nil(first.device)

      assert {:ok, _} = Poller.poll_tenant(tenant.id)
      assert {:ok, 0} = AppStore.sync_release_notes(tenant.id, app)
      assert {:ok, %{attempted: 0}} = AppStore.map_review_versions(tenant.id, app)
      after_poll = reload(tenant, app)
      refute_received {:apple_call, _}

      assert is_nil(after_poll.last_error) and is_nil(after_poll.last_polled_at) and
               is_nil(after_poll.google_last_error)
    end

    test "Android-only apps have no App Store pair; the App Store pair stays unique", %{tenant: tenant} do
      app_fixture(tenant, %{
        connection_id: nil,
        apple_id: nil,
        google_package_name: "com.example.one",
        google_play_enabled: true
      })

      app_fixture(tenant, %{
        connection_id: nil,
        apple_id: nil,
        google_package_name: "com.example.two",
        google_play_enabled: true
      })

      conn = asc_connection_fixture(tenant)
      app_fixture(tenant, %{connection_id: conn.id, apple_id: "123"})

      assert_raise Ash.Error.Invalid, fn ->
        app_fixture(tenant, %{connection_id: conn.id, apple_id: "123"})
      end
    end
  end

  describe "App Store polling" do
    test "baseline imports without notifications, later polls create new reviews and detect reviewer edits",
         %{tenant: tenant} do
      conn = asc_connection_fixture(tenant)
      app = app_fixture(tenant, %{connection_id: conn.id, apple_id: "app-1", sla_enabled: true, sla_low_hours: 4})
      test_pid = self()

      Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
        [_, token] = conn |> Plug.Conn.get_req_header("authorization") |> hd() |> String.split(" ")
        send(test_pid, {:token, token})

        case conn.request_path do
          "/v1/apps/app-1/customerReviews" ->
            json(conn, 200, %{data: :persistent_term.get({__MODULE__, :apple}, [])})

          "/v1/apps/app-1/appStoreVersions" ->
            json(conn, 200, %{data: []})

          _ ->
            json(conn, 404, %{errors: [%{detail: "not found"}]})
        end
      end)

      item = fn id, rating, body ->
        %{
          "id" => id,
          "attributes" => %{"rating" => rating, "body" => body, "createdDate" => "2026-03-01T09:00:00-08:00"}
        }
      end

      :persistent_term.put({__MODULE__, :apple}, [item.("a-1", 4, "Gut")])
      assert {:ok, 1} = Poller.poll_app_store_app(tenant.id, app)
      assert_received {:token, token}
      {:ok, claims} = token |> JOSE.JWT.peek_payload() |> then(&{:ok, &1.fields})
      assert claims["aud"] == "appstoreconnect-v1" and claims["iss"] == "issuer"
      assert %{"kid" => "KEY123", "alg" => "ES256"} = JOSE.JWS.peek_protected(token) |> Jason.decode!()

      [baseline] = all(tenant, MetriOwl.Reviews.Review)
      assert baseline.status == "imported"
      assert DateTime.to_iso8601(baseline.apple_created_at) =~ "2026-03-01T17:00:00"

      :persistent_term.put({__MODULE__, :apple}, [item.("a-2", 1, "Kaputt"), item.("a-1", 2, "Doch nicht gut")])
      assert {:ok, 1} = Poller.poll_app_store_app(tenant.id, reload(tenant, app))
      :persistent_term.erase({__MODULE__, :apple})

      edited = reload(tenant, baseline)
      assert edited.status == "new" and edited.rating == 2 and edited.body == "Doch nicht gut"
      assert edited.sla_due_at
      assert [revision] = all(tenant, MetriOwl.Reviews.ReviewRevision)
      assert Jason.decode!(revision.changed_fields) == ["rating", "body"]
      assert audit_exists?(tenant, "review.updated_by_reviewer", baseline.id)
      assert Enum.any?(all(tenant, MetriOwl.Reviews.Review), &(&1.apple_review_id == "a-2" and &1.status == "new"))
    end

    test "pagination links to another host are refused", %{tenant: tenant} do
      conn = asc_connection_fixture(tenant)

      assert {:error, "App Store Connect returned a link to an unexpected host"} =
               AppStore.request(tenant.id, conn, "https://evil.example/v1/apps")
    end
  end

  describe "release notes and version mapping" do
    test "App Store whatsNew and Google production notes are upserted per (app, source, version, locale)", %{
      tenant: tenant
    } do
      conn = asc_connection_fixture(tenant)
      gp = google_connection_fixture(tenant)

      app =
        app_fixture(tenant, %{
          connection_id: conn.id,
          apple_id: "rn-1",
          google_play_connection_id: gp.id,
          google_package_name: "com.example.rn",
          google_play_enabled: true
        })

      Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
        cond do
          conn.host == "oauth2.googleapis.com" ->
            json(conn, 200, %{access_token: "tok", expires_in: 3600})

          conn.request_path == "/v1/apps/rn-1/appStoreVersions" ->
            json(conn, 200, %{
              data: [
                %{id: "v1", attributes: %{versionString: "1.2", platform: "IOS", createdDate: "2026-01-01T00:00:00Z"}}
              ]
            })

          conn.request_path == "/v1/appStoreVersions/v1/appStoreVersionLocalizations" ->
            json(conn, 200, %{
              data: [
                %{attributes: %{locale: "de-DE", whatsNew: " Fehler behoben "}},
                %{attributes: %{locale: "en-US", whatsNew: ""}}
              ]
            })

          String.ends_with?(conn.request_path, "/tracks/production/releases") ->
            json(conn, 200, %{
              releases: [%{name: "2.0", versionCodes: ["20"], releaseNotes: [%{language: "de-DE", text: "Neu"}]}]
            })

          true ->
            Plug.Conn.send_resp(conn, 404, "")
        end
      end)

      assert {:ok, %{app_store: 1, google_play: 1, failed: 0}} = Poller.sync_release_notes(tenant.id)
      assert {:ok, %{app_store: 1, google_play: 1}} = Poller.sync_release_notes(tenant.id)
      notes = all(tenant, MetriOwl.Reviews.ReleaseNote)
      assert length(notes) == 2
      assert Enum.any?(notes, &(&1.source == "app_store" and &1.notes == "Fehler behoben" and &1.locale == "de-DE"))
      assert Enum.any?(notes, &(&1.source == "google_play" and &1.version == "2.0" and &1.version_code == "20"))
      assert MetriOwl.Reviews.ReleaseNotes.context(tenant.id, app.id) =~ "Official release notes"
    end

    test "reviews without version are mapped through appStoreVersions linkages", %{tenant: tenant} do
      conn = asc_connection_fixture(tenant)
      app = app_fixture(tenant, %{connection_id: conn.id, apple_id: "map-1"})
      review = review_fixture(tenant, app, %{apple_review_id: "apple-r1"})

      Req.Test.stub(MetriOwl.ExternalHTTP, fn conn ->
        case conn.request_path do
          "/v1/apps/map-1/appStoreVersions" ->
            json(conn, 200, %{
              data: [
                %{
                  id: "ver-1",
                  attributes: %{versionString: "3.1", platform: "IOS", createdDate: "2026-02-01T00:00:00Z"}
                }
              ]
            })

          "/v1/appStoreVersions/ver-1/relationships/customerReviews" ->
            json(conn, 200, %{data: [%{type: "customerReviews", id: "apple-r1"}]})

          _ ->
            Plug.Conn.send_resp(conn, 404, "")
        end
      end)

      assert {:ok, %{attempted: 1, mapped: 1}} = AppStore.map_review_versions(tenant.id, app)
      mapped = reload(tenant, review)
      assert mapped.app_version == "3.1" and mapped.platform == "IOS" and mapped.app_store_version_id == "ver-1"
      assert {:ok, %{attempted: 0}} = AppStore.map_review_versions(tenant.id, app)
    end
  end

  describe "policies" do
    test "drafts and notes of inaccessible apps are filtered for restricted users; tenant B is never reachable", %{
      tenant: tenant
    } do
      visible = app_fixture(tenant)
      hidden = app_fixture(tenant)
      user = user_fixture(tenant, %{access_all_apps: false})
      grant_app(tenant, user, visible)
      draft_fixture(tenant, review_fixture(tenant, visible))
      draft_fixture(tenant, review_fixture(tenant, hidden))
      opts = MetriOwl.Tenancy.opts(actor(tenant, user))
      assert [_] = Ash.read!(MetriOwl.Reviews.ReviewDraft, opts)
      assert [_] = Ash.read!(MetriOwl.Reviews.Review, opts)
      assert [_] = Ash.read!(MetriOwl.Reviews.App, opts)

      other = TestTenants.b()
      draft_fixture(other, review_fixture(other, app_fixture(other)))
      cross = Keyword.put(opts, :tenant, MetriOwl.Tenancy.prefix(other.id))

      assert match?({:ok, []}, Ash.read(MetriOwl.Reviews.ReviewDraft, cross)) or
               match?({:error, _}, Ash.read(MetriOwl.Reviews.ReviewDraft, cross))
    end
  end
end
