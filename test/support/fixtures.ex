defmodule ReviewRelay.Fixtures do
  @moduledoc """
  Test data helpers. All functions take the tenant (`%ReviewRelay.Control.Tenant{}`) first and write as the system
  actor. Areas may add their own fixture modules under `test/support/fixtures/<area>.ex`.
  """

  alias ReviewRelay.Tenancy

  def unique, do: System.unique_integer([:positive])

  def create!(tenant, resource, attrs) do
    resource
    |> Ash.Changeset.for_create(:create, attrs)
    |> Ash.create!(Tenancy.system_opts(tenant.id))
  end

  def user_fixture(tenant, attrs \\ %{}) do
    n = unique()

    attrs =
      Map.merge(
        %{
          username: "user#{n}",
          display_name: "User #{n}",
          email: "user#{n}@example.test",
          password_hash: ReviewRelay.Auth.Passwords.hash(ReviewRelay.TestTenants.password()),
          role: "editor",
          access_all_apps: true,
          enabled: true
        },
        Map.new(attrs)
      )

    user = create!(tenant, ReviewRelay.Accounts.User, attrs)
    if user.email, do: {:ok, _} = ReviewRelay.LoginDirectory.upsert(tenant.id, user.id, user.email, user.enabled)
    user
  end

  def app_fixture(tenant, attrs \\ %{}) do
    n = unique()

    create!(
      tenant,
      ReviewRelay.Reviews.App,
      Map.merge(%{name: "App #{n}", bundle_id: "com.example.app#{n}", enabled: true}, Map.new(attrs))
    )
  end

  def review_fixture(tenant, app, attrs \\ %{}) do
    n = unique()

    create!(
      tenant,
      ReviewRelay.Reviews.Review,
      Map.merge(
        %{
          app_id: app.id,
          apple_review_id: "test-review-#{n}",
          rating: 2,
          title: "Title #{n}",
          body: "Body #{n}",
          reviewer_nickname: "reviewer#{n}",
          territory: "AUT",
          status: "new",
          source: "app_store"
        },
        Map.new(attrs)
      )
    )
  end

  @doc "Actor for a tenant user."
  def actor(tenant, user), do: ReviewRelay.Auth.Access.actor_for_user(tenant, user)

  @doc "Ash options for acting as a user in their tenant."
  def as(tenant, user), do: Tenancy.opts(actor(tenant, user))
end
