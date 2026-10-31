defmodule ReviewRelay.Fixtures.AI do
  @moduledoc "Test helpers of the AI area: OpenAI settings, prices, budget and a stubbed Responses API."

  import ReviewRelay.Fixtures, only: [create!: 3]

  alias ReviewRelay.AI.{AIModelPrice, AIPrivacySetting, Budget, OpenaiSetting}
  alias ReviewRelay.Tenancy

  @api_key "sk-test-0123456789abcdefghij"

  def api_key, do: @api_key

  @doc "Stores OpenAI settings (encrypted test key) for the tenant."
  def configure_openai(tenant, attrs \\ %{}) do
    {:ok, encrypted} = encrypt(tenant.id, @api_key)

    create!(
      tenant,
      OpenaiSetting,
      Map.merge(
        %{id: 1, api_key_encrypted: encrypted, model: "gpt-5.6-luna", system_prompt: "Test prompt"},
        Map.new(attrs)
      )
    )
  end

  defp encrypt(tenant_id, value) do
    case ReviewRelay.Crypto.encrypt_secret(tenant_id, value) do
      {:ok, encrypted} -> {:ok, encrypted}
      encrypted when is_binary(encrypted) -> {:ok, encrypted}
    end
  end

  @doc "Sets a model price (USD per 1M tokens)."
  def price(tenant, model, input, output) do
    :ok = Budget.upsert_price_row(model, input * 1.0, output * 1.0, Tenancy.system_opts(tenant.id))
  end

  @doc "Sets the monthly budget as the system."
  def budget(tenant, limit, warning \\ 80) do
    :ok = Budget.set_monthly_budget(limit, warning, Tenancy.system_opts(tenant.id))
  end

  @doc "Privacy settings row with the given flags (defaults: all on)."
  def privacy(tenant, attrs \\ %{}) do
    opts = Tenancy.system_opts(tenant.id)

    case Ash.get(AIPrivacySetting, 1, Keyword.put(opts, :not_found_error?, false)) do
      {:ok, %AIPrivacySetting{} = row} ->
        row |> Ash.Changeset.for_update(:update, Map.new(attrs)) |> Ash.update!(opts)

      _ ->
        create!(tenant, AIPrivacySetting, Map.merge(%{id: 1}, Map.new(attrs)))
    end
  end

  @doc "Audit rows of an event in the tenant (oldest first)."
  def audit_events(tenant, event) do
    require Ash.Query

    ReviewRelay.Accounts.AuditLog
    |> Ash.Query.filter(event == ^event)
    |> Ash.Query.sort(created_at: :asc)
    |> Ash.read!(Tenancy.system_opts(tenant.id))
  end

  def model_price(tenant, model) do
    Ash.get!(AIModelPrice, model, Tenancy.system_opts(tenant.id, not_found_error?: false))
  end

  @doc """
  Stubs the Responses API. `responder` is a text, or a function `(request_map) -> text | {status, body}`.
  Every request (decoded JSON body plus `:path` and `:authorization`) is sent to the test process as
  `{:openai_request, map}`.
  """
  def stub_openai(responder, usage \\ %{"input_tokens" => 100, "output_tokens" => 50, "total_tokens" => 150}) do
    test = self()

    Req.Test.stub(ReviewRelay.ExternalHTTP, fn conn ->
      {:ok, raw, conn} = Plug.Conn.read_body(conn)
      body = if raw == "", do: %{}, else: Jason.decode!(raw)

      request =
        body
        |> Map.put(:path, conn.request_path)
        |> Map.put(:authorization, conn |> Plug.Conn.get_req_header("authorization") |> List.first())

      send(test, {:openai_request, request})

      case if(is_function(responder), do: responder.(request), else: responder) do
        {status, payload} when is_integer(status) ->
          conn
          |> Plug.Conn.put_resp_content_type("application/json")
          |> Plug.Conn.send_resp(status, Jason.encode!(payload))

        text when is_binary(text) ->
          Req.Test.json(conn, response(text, usage))
      end
    end)
  end

  @doc "A Responses API payload with one output_text."
  def response(text, usage \\ %{"input_tokens" => 100, "output_tokens" => 50, "total_tokens" => 150}) do
    %{
      "id" => "resp_test",
      "output" => [
        %{"type" => "message", "content" => [%{"type" => "output_text", "text" => text}]}
      ],
      "usage" => usage
    }
  end
end
