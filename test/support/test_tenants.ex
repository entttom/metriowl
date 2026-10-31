defmodule ReviewRelay.TestTenants do
  @moduledoc """
  Two fixed tenants (A and B) created once per test run, outside the SQL sandbox. Tests run inside sandbox
  transactions on top of them, so every test starts with two empty, migrated tenant schemas plus one admin each.
  Use them for cross-tenant tests: a user of A must never reach data of B.
  """

  @password "test-password-123456"

  def password, do: @password

  def ensure! do
    for {slug, name} <- [{"tenant-a", "Tenant A"}, {"tenant-b", "Tenant B"}] do
      case ReviewRelay.Tenants.get_by_slug(slug) do
        {:ok, %{}} ->
          :ok

        _ ->
          {:ok, _} =
            ReviewRelay.Tenants.create(%{
              name: name,
              slug: slug,
              admin_display_name: "Admin #{name}",
              admin_email: "admin@#{slug}.test",
              admin_password: @password,
              admin_password_confirm: @password
            })
      end
    end

    :ok
  end

  def a, do: get!("tenant-a")
  def b, do: get!("tenant-b")

  defp get!(slug) do
    {:ok, tenant} = ReviewRelay.Tenants.get_by_slug(slug)
    tenant
  end

  @doc "The admin user created with the tenant."
  def admin(tenant) do
    require Ash.Query

    ReviewRelay.Accounts.User
    |> Ash.Query.filter(role == "admin")
    |> Ash.Query.sort(created_at: :asc)
    |> Ash.Query.limit(1)
    |> Ash.read_one!(ReviewRelay.Tenancy.system_opts(tenant.id))
  end
end
