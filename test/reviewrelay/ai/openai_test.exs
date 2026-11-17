defmodule ReviewRelay.AI.OpenAITest do
  use ReviewRelay.DataCase, async: false

  import ReviewRelay.Fixtures.AI

  alias ReviewRelay.AI.{AIUsage, OpenAI}
  alias ReviewRelay.{Tenancy, UserError}

  setup do
    Application.put_env(:reviewrelay, :openai_retry_backoff_ms, 0)
    on_exit(fn -> Application.delete_env(:reviewrelay, :openai_retry_backoff_ms) end)
    %{tenant: TestTenants.a()}
  end

  test "respond is refused without settings", %{tenant: tenant} do
    refute OpenAI.configured?(tenant.id)

    assert {:error, %UserError{en: "OpenAI is not configured."}} =
             OpenAI.respond(tenant.id, "draft", %{instructions: "i", input: "x", max_output_tokens: 10})
  end

  test "respond posts to /v1/responses, joins output_text and records real usage", %{tenant: tenant} do
    configure_openai(tenant)
    price(tenant, "gpt-5.6-luna", 1.0, 2.0)

    stub_openai(fn _ ->
      {200,
       %{
         "output" => [
           %{"type" => "reasoning", "summary" => []},
           %{
             "type" => "message",
             "content" => [
               %{"type" => "output_text", "text" => "  Hallo"},
               %{"type" => "refusal", "refusal" => "x"},
               %{"type" => "output_text", "text" => " Welt  "}
             ]
           }
         ],
         "usage" => %{"input_tokens" => 1_000_000, "output_tokens" => 1_000_000, "total_tokens" => 2_000_000}
       }}
    end)

    assert {:ok, %{text: "Hallo Welt", model: "gpt-5.6-luna", usage: %{"input_tokens" => 1_000_000}}} =
             OpenAI.respond(tenant.id, "draft", %{instructions: "Be nice", input: "Review", max_output_tokens: 1200},
               app_id: nil
             )

    assert_received {:openai_request, request}
    assert request.path == "/v1/responses"
    assert request.authorization == "Bearer " <> api_key()

    assert Map.take(request, ["model", "instructions", "input", "max_output_tokens"]) == %{
             "model" => "gpt-5.6-luna",
             "instructions" => "Be nice",
             "input" => "Review",
             "max_output_tokens" => 1200
           }

    assert [usage] = Ash.read!(AIUsage, Tenancy.system_opts(tenant.id))
    assert usage.operation == "draft"
    assert_in_delta usage.estimated_cost_usd, 3.0, 0.0001
  end

  test "server errors are retried once; 401 maps to an API key error", %{tenant: tenant} do
    configure_openai(tenant)
    counter = :counters.new(1, [])

    stub_openai(fn _ ->
      :counters.add(counter, 1, 1)
      if :counters.get(counter, 1) == 1, do: {500, %{"error" => %{"message" => "boom"}}}, else: "ok"
    end)

    assert {:ok, %{text: "ok"}} = OpenAI.respond(tenant.id, "draft", %{instructions: "i", input: "x"})
    assert :counters.get(counter, 1) == 2
    assert_received {:openai_request, _}
    assert_received {:openai_request, _}

    stub_openai(fn _ -> {401, %{"error" => %{"message" => "Incorrect API key provided"}}} end)
    assert {:error, %UserError{de: de}} = OpenAI.respond(tenant.id, "draft", %{instructions: "i", input: "x"})
    assert de =~ "OpenAI hat den API-Key abgelehnt"
    # 401 is not retried
    assert_received {:openai_request, _}
    refute_received {:openai_request, _}

    stub_openai(fn _ -> {404, %{"error" => %{"message" => "The model `x` does not exist"}}} end)
    assert {:error, %UserError{en: en}} = OpenAI.respond(tenant.id, "draft", %{instructions: "i", input: "x"})
    assert en =~ "The configured OpenAI model is not available."
  end

  test "respond flags a response cut off at the output token limit (responses and chat completions)",
       %{tenant: tenant} do
    configure_openai(tenant)

    stub_openai(fn _ ->
      {200,
       "Hallo"
       |> response()
       |> Map.merge(%{"status" => "incomplete", "incomplete_details" => %{"reason" => "max_output_tokens"}})}
    end)

    assert {:ok, %{text: "Hallo", truncated: true} = result} =
             OpenAI.respond(tenant.id, "draft", %{instructions: "i", input: "x", max_output_tokens: 10})

    assert {:error, %UserError{de: "Die KI-Antwort wurde am Ausgabelimit abgeschnitten" <> _}} =
             OpenAI.complete(result)

    stub_openai(fn _ -> {200, Map.put(response("Hallo Welt"), "status", "completed")} end)
    assert {:ok, %{truncated: false} = result} = OpenAI.respond(tenant.id, "draft", %{instructions: "i", input: "x"})
    assert :ok = OpenAI.complete(result)

    assert ReviewRelay.AI.Transport.chat_truncated?(%{
             "choices" => [%{"message" => %{"content" => "Hal"}, "finish_reason" => "length"}]
           })

    refute ReviewRelay.AI.Transport.chat_truncated?(%{
             "choices" => [%{"message" => %{"content" => "Hallo"}, "finish_reason" => "stop"}]
           })
  end

  test "an exhausted budget blocks the call before any HTTP request", %{tenant: tenant} do
    configure_openai(tenant)
    budget(tenant, 0.01)
    price(tenant, "gpt-5.6-luna", 1_000_000, 1_000_000)
    stub_openai("never")

    assert {:error, %UserError{}} = OpenAI.respond(tenant.id, "draft", %{instructions: "i", input: "x"})
    refute_received {:openai_request, _}
  end

  test "app model override and the default system prompt", %{tenant: tenant} do
    configure_openai(tenant)
    stub_openai("ok")
    assert {:ok, %{model: "custom-model"}} = OpenAI.respond(tenant.id, "x", %{model: " custom-model ", input: "y"})
    assert {:ok, %{model: "gpt-5.6-luna"}} = OpenAI.respond(tenant.id, "x", %{model: "  ", input: "y"})
    assert OpenAI.default_system_prompt() =~ "Return only the final public response text"
    refute String.ends_with?(OpenAI.default_system_prompt(), "\n")
  end

  test "test_connection uses the tenant prompt, budget operation connection_test and audits", %{tenant: tenant} do
    configure_openai(tenant, %{system_prompt: "Custom prompt"})
    admin = TestTenants.admin(tenant)
    stub_openai("Danke für dein Feedback!")

    assert {:ok, %{model: "gpt-5.6-luna", text: "Danke für dein Feedback!"}} =
             OpenAI.test_connection(tenant.id, actor: actor(tenant, admin))

    assert_received {:openai_request, %{"instructions" => "Custom prompt", "max_output_tokens" => 500} = request}
    assert request["input"] =~ "Review title: Benachrichtigungen kommen zu spät"
    assert [%{operation: "connection_test"}] = Ash.read!(AIUsage, Tenancy.system_opts(tenant.id))
    assert [%{entity_type: "openai"}] = audit_events(tenant, "debug.openai_test_completed")

    assert {:ok,
            %ReviewRelay.AI.Feedback{
              message: %UserError{de: "OpenAI-Test erfolgreich."},
              detail: %UserError{en: detail}
            }} =
             OpenAI.test_connection_feedback(tenant.id, actor(tenant, admin))

    assert detail == "Model: gpt-5.6-luna · Response: Danke für dein Feedback!"

    stub_openai("   ")
    assert {:error, %UserError{en: "OpenAI returned an empty response."}} = OpenAI.test_connection(tenant.id)
  end

  test "transcribe validates size, refuses with an active limit and posts multipart", %{tenant: tenant} do
    configure_openai(tenant)
    assert {:error, %UserError{en: "No audio file was uploaded."}} = OpenAI.transcribe(tenant.id, "")

    assert {:error, %UserError{en: "Audio file exceeds the 25 MB debug upload limit."}} =
             OpenAI.transcribe(tenant.id, :binary.copy("a", 25 * 1024 * 1024 + 1))

    test = self()

    Req.Test.stub(ReviewRelay.ExternalHTTP, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(test, {:audio, conn.request_path, Plug.Conn.get_req_header(conn, "content-type"), body})
      Req.Test.json(conn, %{"text" => "  hallo welt "})
    end)

    assert {:ok, %{text: "hallo welt", model: "gpt-transcribe"}} =
             OpenAI.transcribe(tenant.id, "RIFFdata", filename: "a.wav", content_type: "audio/wav")

    assert_received {:audio, "/v1/audio/transcriptions", [content_type], body}
    assert content_type =~ "multipart/form-data"
    assert body =~ "gpt-transcribe"
    assert body =~ "RIFFdata"

    budget(tenant, 5)
    assert {:error, %UserError{en: en}} = OpenAI.transcribe(tenant.id, "RIFFdata")
    assert en =~ "Debug transcription is disabled while an OpenAI cost limit is active."
  end

  test "output_text helper" do
    assert OpenAI.output_text(%{"output_text" => " direct "}) == "direct"
    assert OpenAI.output_text(%{"output" => []}) == ""
    assert OpenAI.output_text(nil) == ""
  end
end
