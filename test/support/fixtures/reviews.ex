defmodule ReviewRelay.ReviewsFixtures do
  @moduledoc "Test data helpers of the Reviews area (labels, drafts, connections, access rows, raw lookups)."

  require Ash.Query

  alias ReviewRelay.Fixtures
  alias ReviewRelay.Tenancy

  def sys(tenant), do: Tenancy.system_opts(tenant.id)

  @doc "A label (`ReviewLabel :create` accepts name/slug/description; `enabled: false` goes through `:update`)."
  def label_fixture(tenant, attrs \\ %{}) do
    n = Fixtures.unique()
    attrs = Map.merge(%{name: "Label #{n}", slug: "label-#{n}"}, Map.new(attrs))
    {enabled, create_attrs} = Map.pop(attrs, :enabled, true)
    label = Fixtures.create!(tenant, ReviewRelay.AI.ReviewLabel, create_attrs)

    if enabled,
      do: label,
      else: label |> Ash.Changeset.for_update(:update, %{enabled: false}) |> Ash.update!(sys(tenant))
  end

  def draft_fixture(tenant, review, attrs \\ %{}) do
    Fixtures.create!(
      tenant,
      ReviewRelay.Reviews.ReviewDraft,
      Map.merge(
        %{review_id: review.id, body: "Danke für dein Feedback!", status: "draft", version_number: 1, source: "ai_web"},
        Map.new(attrs)
      )
    )
  end

  def grant_app(tenant, user, app) do
    Fixtures.create!(tenant, ReviewRelay.Accounts.UserAppAccess, %{user_id: user.id, app_id: app.id})
  end

  def asc_connection_fixture(tenant, attrs \\ %{}) do
    Fixtures.create!(
      tenant,
      ReviewRelay.Reviews.AppStoreConnection,
      Map.merge(
        %{
          name: "ASC",
          key_type: "team",
          issuer_id: "issuer",
          key_id: "KEY123",
          private_key_encrypted: ReviewRelay.Crypto.encrypt_secret(tenant.id, ec_private_key_pem()),
          enabled: true
        },
        Map.new(attrs)
      )
    )
  end

  def google_connection_fixture(tenant, attrs \\ %{}) do
    account = %{
      "type" => "service_account",
      "client_email" => "svc@example.test",
      "private_key" => rsa_private_key_pem()
    }

    Fixtures.create!(
      tenant,
      ReviewRelay.Reviews.GooglePlayConnection,
      Map.merge(
        %{
          name: "GP",
          service_account_encrypted: ReviewRelay.Crypto.encrypt_secret(tenant.id, Jason.encode!(account)),
          enabled: true
        },
        Map.new(attrs)
      )
    )
  end

  @doc "App Store app with an enabled App Store Connect connection (store calls are stubbed with `stub_apple_publish/2`)."
  def apple_app_fixture(tenant, attrs \\ %{}) do
    connection = asc_connection_fixture(tenant)

    ReviewRelay.Fixtures.app_fixture(
      tenant,
      Map.merge(%{connection_id: connection.id, apple_id: "#{System.unique_integer([:positive])}"}, Map.new(attrs))
    )
  end

  @doc """
  Stubs App Store Connect `POST /v1/customerReviewResponses` (the real publish path): answers 201 with response id
  `apple-resp-1` and the given store `state`, sends `{:apple_publish, body}` to `test_pid`. Other requests get 404.
  """
  def stub_apple_publish(state \\ "PUBLISHED", test_pid \\ self()) do
    Req.Test.stub(ReviewRelay.ExternalHTTP, fn conn ->
      if conn.method == "POST" and conn.request_path == "/v1/customerReviewResponses" do
        {:ok, body, conn} = Plug.Conn.read_body(conn)
        send(test_pid, {:apple_publish, Jason.decode!(body)})

        conn
        |> Plug.Conn.put_status(201)
        |> Req.Test.json(%{data: %{id: "apple-resp-1", type: "customerReviewResponses", attributes: %{state: state}}})
      else
        Plug.Conn.send_resp(conn, 404, "")
      end
    end)
  end

  def ec_private_key_pem do
    JOSE.JWK.generate_key({:ec, "P-256"}) |> JOSE.JWK.to_pem() |> elem(1)
  end

  def rsa_private_key_pem do
    JOSE.JWK.generate_key({:rsa, 2048}) |> JOSE.JWK.to_pem() |> elem(1)
  end

  def reload(tenant, record), do: Ash.get!(record.__struct__, record.id, sys(tenant))

  def audit_exists?(tenant, event, entity_id, extra \\ []) do
    ReviewRelay.Accounts.AuditLog
    |> Ash.Query.filter(event == ^event and entity_id == ^entity_id)
    |> then(fn q ->
      case extra[:user_id] do
        nil -> q
        user_id -> Ash.Query.filter(q, user_id == ^user_id)
      end
    end)
    |> Ash.exists?(sys(tenant))
  end

  def all(tenant, resource), do: Ash.read!(resource, sys(tenant))

  @doc """
  Stubs `ReviewRelay.ExternalHTTP` for the Google Play app discovery: the OAuth token endpoint (each token request
  sends `{:google_token_scope, scope}` to the test process) and `apps:search`. `search` gets the `pageToken`
  (nil on the first page) and returns `{status, body_map}`. Other hosts answer 404 and send `{:unexpected, url}`.
  """
  def stub_google_discovery(search) when is_function(search, 1) do
    test_pid = self()

    Req.Test.stub(ReviewRelay.ExternalHTTP, fn conn ->
      cond do
        conn.host == "oauth2.googleapis.com" and conn.request_path == "/token" ->
          {:ok, body, conn} = Plug.Conn.read_body(conn)
          assertion = URI.decode_query(body)["assertion"]
          send(test_pid, {:google_token_scope, JOSE.JWT.peek_payload(assertion).fields["scope"]})
          Req.Test.json(conn, %{access_token: "tok-#{System.unique_integer([:positive])}", expires_in: 3600})

        conn.host == "playdeveloperreporting.googleapis.com" and conn.request_path == "/v1beta1/apps:search" ->
          query = URI.decode_query(conn.query_string)
          send(test_pid, {:apps_search, query, Plug.Conn.get_req_header(conn, "authorization")})
          {status, body} = search.(query["pageToken"])

          conn
          |> Plug.Conn.put_resp_content_type("application/json")
          |> Plug.Conn.send_resp(status, Jason.encode!(body))

        true ->
          send(test_pid, {:unexpected, "#{conn.host}#{conn.request_path}"})
          Plug.Conn.send_resp(conn, 404, "")
      end
    end)
  end

  @doc "One App resource of the Reporting API."
  def play_app(package, name), do: %{name: "apps/#{package}", packageName: package, displayName: name}
end

defmodule ReviewRelay.ReviewsFakes do
  @moduledoc """
  Stand-ins for contracts of other areas that are still stubs in the Reviews worktree. Tests install them with
  `ReviewRelay.ReviewsFakes.install/1` (they are resolved through `ReviewRelay.Reviews.Deps`).
  """

  defmodule Drafts do
    @moduledoc false
    def generate(_tenant_id, _review, opts),
      do: {:ok, %{body: "KI-Antwort: " <> (opts[:instruction] || "Danke!"), model: "fake"}}

    def translate_review(_tenant_id, _review, target), do: {:ok, %{title: nil, body: "Übersetzt", language: target}}
    def translate_review_to(_tenant_id, _review, target), do: {:ok, %{body: "Übersetzt", target_language: target}}
    def backtranslate_draft(_tenant_id, _draft, target), do: {:ok, %{body: "Back", target_language: target}}
    def classify(_tenant_id, _review), do: {:ok, Process.get(:fake_classify, [])}
    def store_draft_explanation(_tenant_id, _draft), do: :ok
  end

  defmodule OpenAI do
    @moduledoc false
    def respond(_tenant_id, "quality_gate", _params, _opts) do
      {:ok, %{text: Process.get(:fake_gate_json, ~s({"status":"pass","issues":[]})), model: "fake-model", usage: %{}}}
    end

    def configured?(_tenant_id), do: true
  end

  defmodule Notifications do
    @moduledoc false
    def notify_user(_tenant_id, user_id, type, opts) do
      send(self(), {:notify_user, user_id, type, opts})
      :ok
    end

    def notify_mentions(_tenant_id, _review, note, _author) do
      send(self(), {:notify_mentions, note.body})
      :ok
    end

    def notify_assignment(_tenant_id, review, assignee_id, _actor) do
      send(self(), {:notify_assignment, review.id, assignee_id})
      :ok
    end

    def notify_approval_required(_tenant_id, review, _draft, _user) do
      send(self(), {:approval_required, review.id})
      :ok
    end

    def notify_draft_ready(_tenant_id, review, _draft) do
      send(self(), {:draft_ready, review.id})
      :ok
    end
  end

  defmodule Delivery do
    @moduledoc false
    def notify_new_review(_tenant_id, review) do
      send(self(), {:new_review, review.id})
      :ok
    end
  end

  defmodule ApprovalRequired do
    @moduledoc false
    def decide(_tenant_id, _review, _draft, role),
      do: %{required: role != "admin", policy_id: nil, reason: "Testregel"}
  end

  def install(overrides \\ []) do
    defaults = [ai_drafts: Drafts, openai: OpenAI, notifications: Notifications, delivery: Delivery]
    Application.put_env(:reviewrelay, ReviewRelay.Reviews.Deps, Keyword.merge(defaults, overrides))
    ExUnit.Callbacks.on_exit(fn -> Application.delete_env(:reviewrelay, ReviewRelay.Reviews.Deps) end)
    :ok
  end
end
