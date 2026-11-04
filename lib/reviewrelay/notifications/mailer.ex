defmodule ReviewRelay.Notifications.Mailer do
  @moduledoc """
  Per-tenant SMTP delivery (port of src/lib/email.ts) through Swoosh's SMTP adapter (gen_smtp).

  * The SMTP host is validated and resolved with `ReviewRelay.ExternalHTTP.resolve_external_network_target/2`; the
    connection goes to that **address** (no second DNS lookup → no DNS rebinding), while TLS uses the hostname for
    SNI and certificate verification (`verify_peer`, hostname check).
  * Without implicit TLS (`secure: false`, port 587/25) STARTTLS is mandatory (`tls: :always`), so a server or an
    attacker that omits STARTTLS cannot make us send the password in plain text.
  * Connect timeout 10 s; the whole SMTP dialogue (greeting, auth, data) is bounded by an overall deadline.
  * Errors are returned as bilingual `%ReviewRelay.UserError{}` (detail in `:detail`) and never contain secrets.

  The SMTP client is configurable for tests (`config :reviewrelay, :smtp_client, MyFake`, a module with
  `deliver(email, config)` and `verify(config)`).
  """

  require Logger
  alias ReviewRelay.Notifications.{Data, Feedback, SmtpSetting}
  alias ReviewRelay.UserError

  @connect_timeout 10_000
  @deadline 40_000

  @doc "The SMTP settings row (id 1) or nil."
  def settings(tenant_id), do: Data.get(SmtpSetting, tenant_id, 1)

  @doc "True when SMTP delivery is enabled for the tenant (hint on the personal settings page)."
  def enabled?(tenant_id), do: match?(%{enabled: true}, settings(tenant_id))

  @doc "Absolute link to a review (`base_url` of the SMTP settings), nil without a base URL."
  def review_url(tenant_id, review_id) do
    app_url(tenant_id, "/reviews/" <> URI.encode_www_form(review_id))
  end

  @doc "Absolute link to an in-app path (`/sales/reports/…`), nil without a base URL."
  def app_url(tenant_id, "/" <> _ = path) do
    case settings(tenant_id) do
      %{base_url: base} when is_binary(base) ->
        case base |> String.trim() |> String.replace(~r/\/$/, "") do
          "" -> nil
          trimmed -> trimmed <> path
        end

      _ ->
        nil
    end
  end

  @doc """
  gen_smtp options for a connection pinned to `address` (the validated IP) with TLS verified against `host`
  (`pinnedSmtpConnection` + `smtpTransportOptions`). A literal-IP host is verified against the IP.
  """
  def smtp_config(%{host: host, address: address, port: port, secure: secure} = input) do
    relay = address |> :inet.ntoa() |> to_string()
    tls_options = tls_options(host)

    [
      relay: relay,
      port: port,
      ssl: secure == true,
      tls: if(secure == true, do: :never, else: :always),
      tls_options: tls_options,
      sockopts: if(secure == true, do: tls_options, else: []),
      auth: if(present?(input[:username]), do: :always, else: :never),
      username: if(present?(input[:username]), do: input[:username]),
      password: if(present?(input[:username]), do: input[:password] || ""),
      hostname: "reviewrelay.local",
      retries: 0,
      no_mx_lookups: true,
      timeout: @connect_timeout
    ]
    |> Enum.reject(fn {_k, v} -> is_nil(v) end)
  end

  defp tls_options(host) do
    base = [
      verify: :verify_peer,
      cacerts: :public_key.cacerts_get(),
      depth: 4,
      versions: [:"tlsv1.2", :"tlsv1.3"],
      customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]
    ]

    case :inet.parse_strict_address(String.to_charlist(host)) do
      {:ok, _ip} -> base
      _ -> [{:server_name_indication, String.to_charlist(host)} | base]
    end
  end

  @doc "Connects and authenticates without sending (`verifySmtp`)."
  def verify(tenant_id) do
    with :ok <- outbound_allowed(),
         {:ok, settings, config} <- transport(tenant_id) do
      _ = settings
      bounded(fn -> client().verify(config) end)
    end
  end

  @doc """
  Sends one email (`%{to, subject, text, html}`). From is `{from_name || "ReviewRelay", from_email}`, the subject is
  cut to 500 characters. Returns `:ok` or `{:error, %{message: UserError, detail: UserError | nil}}`.
  """
  def deliver(tenant_id, %{to: to, subject: subject} = message) do
    with :ok <- outbound_allowed(),
         {:ok, settings, config} <- transport(tenant_id) do
      email =
        Swoosh.Email.new()
        |> Swoosh.Email.from({blank_default(settings.from_name, "ReviewRelay"), settings.from_email})
        |> Swoosh.Email.to(to)
        |> Swoosh.Email.subject(String.slice(subject, 0, 500))
        |> Swoosh.Email.text_body(message[:text])
        |> then(&if(message[:html], do: Swoosh.Email.html_body(&1, message[:html]), else: &1))

      bounded(fn -> client().deliver(email, config) end)
    end
  end

  @doc "Error text (German, message + detail) for storing on a notification row."
  def error_text(%{message: message, detail: detail}) do
    [message.de, detail && detail.de] |> Enum.reject(&is_nil/1) |> Enum.join(" ") |> String.slice(0, 1000)
  end

  defp transport(tenant_id) do
    case settings(tenant_id) do
      %{enabled: true} = settings ->
        if present?(settings.host) and is_integer(settings.port) and present?(settings.from_email) do
          with {:ok, target} <-
                 settings.host
                 |> ReviewRelay.ExternalHTTP.resolve_external_network_target("SMTP-Server")
                 |> wrap_error() do
            password = ReviewRelay.Crypto.decrypt_secret_or_nil(tenant_id, settings.password_encrypted)

            {:ok, settings,
             smtp_config(%{
               host: target.host,
               address: target.address,
               port: settings.port,
               secure: settings.secure,
               username: settings.username,
               password: password
             })}
          end
        else
          {:error, Feedback.friendly("SMTP ist unvollständig konfiguriert.", :smtp)}
        end

      _ ->
        {:error, Feedback.friendly("SMTP ist nicht aktiviert.", :smtp)}
    end
  end

  # Demo mode (`ReviewRelay.DemoMode`): no email leaves the server.
  defp outbound_allowed do
    if ReviewRelay.DemoMode.outbound_allowed?(),
      do: :ok,
      else: {:error, %{message: ReviewRelay.DemoMode.outbound_error(), detail: nil}}
  end

  defp wrap_error({:error, %UserError{} = error}), do: {:error, %{message: error, detail: nil}}
  defp wrap_error(other), do: other

  # gen_smtp only bounds the connect; the greeting/socket reads wait up to 20 minutes. One overall deadline keeps a
  # stalled server from blocking the delivery pass (greeting 10 s + dialogue 20 s in the Node.js version).
  defp bounded(fun) do
    task = Task.async(fn -> safe(fun) end)

    case Task.yield(task, @deadline) || Task.shutdown(task, :brutal_kill) do
      {:ok, :ok} ->
        :ok

      {:ok, {:error, reason}} ->
        Logger.warning("[email] SMTP operation failed: #{inspect(redact(reason))}")
        {:error, Feedback.friendly(reason, :smtp)}

      nil ->
        {:error, Feedback.friendly("timeout", :smtp)}
    end
  end

  defp safe(fun) do
    case fun.() do
      :ok -> :ok
      {:ok, _} -> :ok
      {:error, reason} -> {:error, reason}
      {:error, type, reason} -> {:error, {type, reason}}
      other -> {:error, other}
    end
  rescue
    error -> {:error, error}
  catch
    kind, reason -> {:error, {kind, reason}}
  end

  defp redact(reason), do: Feedback.raw_message(reason) |> String.slice(0, 300)

  defp client, do: Application.get_env(:reviewrelay, :smtp_client, __MODULE__.SwooshClient)

  defp present?(value), do: is_binary(value) and String.trim(value) != ""

  defp blank_default(value, default), do: if(present?(value), do: value, else: default)

  defmodule SwooshClient do
    @moduledoc "Production SMTP client: Swoosh's SMTP adapter for sending, gen_smtp `open/1` for verification."

    alias Swoosh.Adapters.SMTP

    def deliver(email, config) do
      case SMTP.deliver(email, config) do
        {:ok, _} -> :ok
        {:error, reason} -> {:error, reason}
      end
    end

    def verify(config) do
      case :gen_smtp_client.open(SMTP.gen_smtp_config(config)) do
        {:ok, socket} ->
          :gen_smtp_client.close(socket)
          :ok

        {:error, type, reason} ->
          {:error, {type, reason}}

        {:error, reason} ->
          {:error, reason}
      end
    end
  end
end
