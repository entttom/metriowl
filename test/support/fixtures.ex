defmodule MetriOwl.Fixtures do
  @moduledoc """
  Test data helpers. All functions take the tenant (`%MetriOwl.Control.Tenant{}`) first and write as the system
  actor. Areas may add their own fixture modules under `test/support/fixtures/<area>.ex`.
  """

  alias MetriOwl.Tenancy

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
          password_hash: MetriOwl.Auth.Passwords.hash(MetriOwl.TestTenants.password()),
          role: "editor",
          access_all_apps: true,
          enabled: true
        },
        Map.new(attrs)
      )

    user = create!(tenant, MetriOwl.Accounts.User, attrs)
    if user.email, do: {:ok, _} = MetriOwl.LoginDirectory.upsert(tenant.id, user.id, user.email, user.enabled)
    user
  end

  @doc """
  Creates an app. `github_repo` (and `github_token_encrypted`) in `attrs` become the app's default GitHub repository
  (`MetriOwl.Reviews.AppRepository`), like the data migration of change `add-multiple-github-repos` does.
  """
  def app_fixture(tenant, attrs \\ %{}) do
    n = unique()
    {repo, attrs} = Map.pop(Map.new(attrs), :github_repo)
    {token, attrs} = Map.pop(attrs, :github_token_encrypted)

    app =
      create!(
        tenant,
        MetriOwl.Reviews.App,
        Map.merge(%{name: "App #{n}", bundle_id: "com.example.app#{n}", enabled: true}, attrs)
      )

    if is_binary(repo) and repo != "",
      do: app_repository_fixture(tenant, app, %{repo: repo, token_encrypted: token, is_default: true})

    app
  end

  @doc "Adds a GitHub repository to an app (default role `app`, not the default unless `is_default: true`)."
  def app_repository_fixture(tenant, app, attrs) do
    create!(tenant, MetriOwl.Reviews.AppRepository, Map.merge(%{app_id: app.id, role: "app"}, Map.new(attrs)))
  end

  def review_fixture(tenant, app, attrs \\ %{}) do
    n = unique()

    create!(
      tenant,
      MetriOwl.Reviews.Review,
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
  def actor(tenant, user), do: MetriOwl.Auth.Access.actor_for_user(tenant, user)

  @doc "Ash options for acting as a user in their tenant."
  def as(tenant, user), do: Tenancy.opts(actor(tenant, user))
end
