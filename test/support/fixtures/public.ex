defmodule ReviewRelay.PublicFixtures do
  @moduledoc """
  Test helpers of the Public area: real `api_tokens` rows plus an authenticator that implements the documented
  contract of `ReviewRelay.Auth.ApiTokens.authenticate/2` (port of `withApiAuth` in `src/lib/api-tokens.ts`), so the
  REST/MCP controllers are tested end to end before the Auth area lands. Contract modules of other areas are
  replaced per test with `put_contracts/1`.
  """
  import Plug.Conn

  alias ReviewRelay.Fixtures

  @doc "Creates an API token for `user` and returns the raw token (`rr_…`)."
  def api_token(tenant, user, scopes, attrs \\ %{}) do
    raw = "rr_" <> ReviewRelay.Crypto.random_token(32)

    Fixtures.create!(
      tenant,
      ReviewRelay.Accounts.ApiToken,
      Map.merge(
        %{
          user_id: user.id,
          name: "token #{Fixtures.unique()}",
          token_hash: ReviewRelay.Crypto.sha256_hex(raw),
          token_prefix: String.slice(raw, 0, 12),
          scopes_json: Jason.encode!(scopes),
          enabled: true
        },
        Map.new(attrs)
      )
    )

    raw
  end

  @doc "Request headers of the public API."
  def api_headers(conn, tenant, token) do
    conn
    |> put_req_header("authorization", "Bearer " <> token)
    |> put_req_header("x-reviewrelay-tenant", to_string(tenant.slug))
  end

  @doc "Replaces contract modules for the current test (restored on exit)."
  def put_contracts(map) do
    previous = Application.get_env(:reviewrelay, :public_contracts)
    Application.put_env(:reviewrelay, :public_contracts, Map.merge(%{api_authenticator: __MODULE__.TestApiAuth}, map))

    ExUnit.Callbacks.on_exit(fn ->
      if previous,
        do: Application.put_env(:reviewrelay, :public_contracts, previous),
        else: Application.delete_env(:reviewrelay, :public_contracts)
    end)
  end

  defmodule TestApiAuth do
    @moduledoc "Contract implementation of `ReviewRelay.Auth.ApiTokens.authenticate/2` for tests."
    require Ash.Query

    def authenticate(headers, scope) do
      with slug when slug != "" <- header(headers, "x-reviewrelay-tenant") |> String.trim() |> String.downcase(),
           {:ok, %{enabled: true} = tenant} <- ReviewRelay.Tenants.get_by_slug(slug),
           [_, raw] <- Regex.run(~r/^Bearer\s+(.+)$/i, header(headers, "authorization")),
           %{} = token <- find_token(tenant.id, raw),
           %{enabled: true} = user <- Ash.get!(ReviewRelay.Accounts.User, token.user_id, opts(tenant.id)),
           true <- is_nil(token.revoked_at),
           true <- is_nil(token.expires_at) or DateTime.compare(token.expires_at, DateTime.utc_now()) == :gt,
           {:ok, scopes} when is_list(scopes) <- Jason.decode(token.scopes_json),
           true <- scope in scopes do
        token |> Ash.Changeset.for_update(:update, %{last_used_at: DateTime.utc_now()}) |> Ash.update!(opts(tenant.id))

        actor =
          ReviewRelay.Auth.Access.actor_for_user(tenant, user, kind: :api_token, scopes: scopes, token_id: token.id)

        {:ok, actor}
      else
        _ -> :error
      end
    end

    defp find_token(tenant_id, raw) do
      hash = ReviewRelay.Crypto.sha256_hex(raw)

      ReviewRelay.Accounts.ApiToken
      |> Ash.Query.filter(token_hash == ^hash and enabled == true)
      |> Ash.read_one!(opts(tenant_id))
    end

    defp opts(tenant_id), do: ReviewRelay.Tenancy.system_opts(tenant_id)

    defp header(headers, name) do
      Enum.find_value(headers, "", fn {k, v} -> if String.downcase(k) == name, do: v end)
    end
  end

  defmodule FakeAnalyst do
    @moduledoc "Insights contract stand-in: returns the graph stored with `put_graph/1` unfiltered."
    def put_graph(graph), do: Process.put({__MODULE__, :graph}, graph)

    def graph(_tenant_id, _actor, _type, _id, _depth \\ 2) do
      case Process.get({__MODULE__, :graph}) do
        nil -> {:error, :not_found}
        graph -> {:ok, graph}
      end
    end

    def search_reviews(_tenant_id, _actor, query, limit \\ 50),
      do: {:ok, %{plan: %{query: query}, reviews: [], limit: limit}}

    def ask(_tenant_id, _actor, question), do: {:ok, %{answer: "answer to " <> question, evidence: [], caveats: []}}
    def score_draft_quality(_tenant_id, _review, _body), do: nil
  end
end
