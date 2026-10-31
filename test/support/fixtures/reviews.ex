defmodule Revadra.ReviewsFixtures do
  @moduledoc "Test data helpers of the Reviews area (labels, drafts, connections, access rows, raw lookups)."

  require Ash.Query

  alias Revadra.Fixtures
  alias Revadra.Tenancy

  def sys(tenant), do: Tenancy.system_opts(tenant.id)

  def label_fixture(tenant, attrs \\ %{}) do
    n = Fixtures.unique()

    Fixtures.create!(
      tenant,
      Revadra.AI.ReviewLabel,
      Map.merge(%{name: "Label #{n}", slug: "label-#{n}", enabled: true}, Map.new(attrs))
    )
  end

  def draft_fixture(tenant, review, attrs \\ %{}) do
    Fixtures.create!(
      tenant,
      Revadra.Reviews.ReviewDraft,
      Map.merge(
        %{review_id: review.id, body: "Danke für dein Feedback!", status: "draft", version_number: 1, source: "ai_web"},
        Map.new(attrs)
      )
    )
  end

  def grant_app(tenant, user, app) do
    Fixtures.create!(tenant, Revadra.Accounts.UserAppAccess, %{user_id: user.id, app_id: app.id})
  end

  def asc_connection_fixture(tenant, attrs \\ %{}) do
    Fixtures.create!(
      tenant,
      Revadra.Reviews.AppStoreConnection,
      Map.merge(
        %{
          name: "ASC",
          key_type: "team",
          issuer_id: "issuer",
          key_id: "KEY123",
          private_key_encrypted: Revadra.Crypto.encrypt_secret(tenant.id, ec_private_key_pem()),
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
      Revadra.Reviews.GooglePlayConnection,
      Map.merge(
        %{
          name: "GP",
          service_account_encrypted: Revadra.Crypto.encrypt_secret(tenant.id, Jason.encode!(account)),
          enabled: true
        },
        Map.new(attrs)
      )
    )
  end

  def ec_private_key_pem do
    JOSE.JWK.generate_key({:ec, "P-256"}) |> JOSE.JWK.to_pem() |> elem(1)
  end

  def rsa_private_key_pem do
    JOSE.JWK.generate_key({:rsa, 2048}) |> JOSE.JWK.to_pem() |> elem(1)
  end

  def reload(tenant, record), do: Ash.get!(record.__struct__, record.id, sys(tenant))

  def audit_exists?(tenant, event, entity_id, extra \\ []) do
    Revadra.Accounts.AuditLog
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
end
