defmodule MetriOwlWeb.PushRelay.InstanceRoutesTest do
  # add-mobile-app-foundation, task 6.1, scenario "Normale Instanz": an instance does not offer the relay endpoints.
  use MetriOwlWeb.ConnCase, async: true

  test "the relay paths answer 404 on a normal instance", %{conn: conn} do
    conn = put_req_header(conn, "content-type", "application/octet-stream")

    for {method, path} <- [
          {:post, "/v1/addresses"},
          {:post, "/v1/push/v1.k1.abc"},
          {:get, "/v1/push/x"},
          {:get, "/health"}
        ] do
      assert dispatch(conn, @endpoint, method, path, "").status == 404, path
    end

    # the instance's own health check stays where it was
    assert json_response(get(conn, "/api/health"), 200)
  end
end
