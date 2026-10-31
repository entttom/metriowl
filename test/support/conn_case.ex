defmodule ReviewRelayWeb.ConnCase do
  @moduledoc """
  This module defines the test case to be used by
  tests that require setting up a connection.

  Such tests rely on `Phoenix.ConnTest` and also
  import other functionality to make it easier
  to build common data structures and query the data layer.

  Finally, if the test case interacts with the database,
  we enable the SQL sandbox, so changes done to the database
  are reverted at the end of every test. If you are using
  PostgreSQL, you can even run database tests asynchronously
  by setting `use ReviewRelayWeb.ConnCase, async: true`, although
  this option is not recommended for other databases.
  """

  use ExUnit.CaseTemplate

  alias ReviewRelay.Auth.Session

  using do
    quote do
      # The default endpoint for testing
      @endpoint ReviewRelayWeb.Endpoint

      use ReviewRelayWeb, :verified_routes

      # Import conveniences for testing with connections
      import Plug.Conn
      import Phoenix.ConnTest
      import Phoenix.LiveViewTest
      import ReviewRelayWeb.ConnCase
      import ReviewRelay.Fixtures
      alias ReviewRelay.TestTenants
    end
  end

  setup tags do
    ReviewRelay.DataCase.setup_sandbox(tags)
    {:ok, conn: Phoenix.ConnTest.build_conn()}
  end

  @doc "Signs a tenant user in (session as created by the login flow)."
  def log_in_user(conn, tenant, user) do
    session = Session.new_tenant_session(tenant.id, user.id)

    conn
    |> Phoenix.ConnTest.init_test_session(%{})
    |> Plug.Conn.put_session("rr_session", session)
    |> Plug.Conn.put_session(:live_socket_id, Session.live_socket_id(session))
  end

  @doc """
  Opens the 10-minute step-up window for the tenant session of `conn` (as a successful inline confirmation would),
  for tests of actions behind `ReviewRelay.Auth.StepUp` (security review finding 4).
  """
  def with_step_up(conn) do
    %{"tenant_id" => tenant_id, "user_id" => user_id, "jti" => jti} = Plug.Conn.get_session(conn, "rr_session")

    :ok =
      ReviewRelay.Auth.StepUp.start_window(%ReviewRelay.Actor{
        kind: :user,
        tenant_id: tenant_id,
        user_id: user_id,
        session_jti: jti
      })

    conn
  end

  @doc "Signs a server administrator in."
  def log_in_server_admin(conn, admin) do
    session = Session.new_server_session(admin.id)

    conn
    |> Phoenix.ConnTest.init_test_session(%{})
    |> Plug.Conn.put_session("rr_session", session)
  end
end
