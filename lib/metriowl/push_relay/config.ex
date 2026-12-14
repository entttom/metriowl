defmodule MetriOwl.PushRelay.Config do
  @moduledoc """
  Configuration of the push relay (`METRIOWL_ROLE=push_relay`), read from the application environment
  `config :metriowl, MetriOwl.PushRelay, …` (keyword list):

  | Key | Value |
  |---|---|
  | `address_keys` | `[{kid, key}]`, `key` 32 bytes (AES-256-GCM); the first one encrypts new addresses, all of them read |
  | `public_url` | the relay's public origin, e.g. `"https://push.metriowl.com"` (VAPID `aud`, address URLs) |
  | `apps` | allowed app identifiers (iOS bundle ids, Android package names) |
  | `apns` | `%{key_id, team_id, private_key}` or nil (iOS not set up: 503) |
  | `fcm` | `%{project_id, client_email, private_key}` or nil (Android not set up: 503) |
  | `limits` | `[address: n, ip: n, issue_ip: n, window_ms: ms]` (defaults 60, 1200, 60 per minute) |

  `config/runtime.exs` builds it from the environment with `from_env/1` (variables below) and stops the start with a
  clear message when it is incomplete; `MetriOwl.Application` checks it again with `validate!/0`. Tests set it with
  `Application.put_env(:metriowl, MetriOwl.PushRelay, …)`. Error messages name the variable, never its value.

  | Variable | Meaning |
  |---|---|
  | `METRIOWL_RELAY_ADDRESS_KEYS` | required: `kid:base64key`, several separated by commas; the first is current |
  | `METRIOWL_RELAY_PUBLIC_URL` | required: public origin of the relay (`https://…`, no path) |
  | `METRIOWL_RELAY_APP_IDS` | allowed app identifiers, comma separated (default `com.metriowl.app`) |
  | `METRIOWL_RELAY_APNS_KEY`, `METRIOWL_RELAY_APNS_KEY_ID`, `METRIOWL_RELAY_APNS_TEAM_ID` | APNs `.p8` key (PEM, `\\n` escapes or base64 of the PEM), key id, team id; all three or none |
  | `METRIOWL_RELAY_FCM_SERVICE_ACCOUNT` | FCM service account JSON (or base64 of it) |
  | `METRIOWL_RELAY_RATE_LIMIT_ADDRESS`, `METRIOWL_RELAY_RATE_LIMIT_IP`, `METRIOWL_RELAY_RATE_LIMIT_ISSUE_IP` | requests per minute per address, per sender address (push) and per client address (new addresses) |
  """

  @default_apps ["com.metriowl.app"]
  @default_limits [address: 60, ip: 1200, issue_ip: 60, window_ms: 60_000]
  @kid ~r/^[A-Za-z0-9_-]{1,16}$/
  @app_id ~r/^[A-Za-z0-9][A-Za-z0-9_-]*(\.[A-Za-z0-9_-]+)+$/
  @ten ~r/^[A-Za-z0-9]{10}$/

  @doc "The relay configuration from the application environment (empty when unset)."
  @spec get() :: keyword()
  def get, do: Application.get_env(:metriowl, MetriOwl.PushRelay, [])

  @doc "Address keys `[{kid, key}]`, the current one first."
  @spec address_keys() :: [{String.t(), binary()}]
  def address_keys, do: Keyword.get(get(), :address_keys) || []

  @doc "The relay's public origin without a trailing slash, or nil."
  @spec public_url() :: String.t() | nil
  def public_url do
    case Keyword.get(get(), :public_url) do
      url when is_binary(url) and url != "" -> String.trim_trailing(url, "/")
      _ -> nil
    end
  end

  @doc "The VAPID audience the relay accepts: the origin of `public_url/0` (scheme, host, port unless default)."
  @spec audience() :: String.t() | nil
  def audience do
    case public_url() && URI.parse(public_url()) do
      %URI{scheme: scheme, host: host, port: port} when is_binary(host) ->
        "#{scheme}://#{host}" <> if(port in [80, 443, nil], do: "", else: ":#{port}")

      _ ->
        nil
    end
  end

  @doc "Allowed app identifiers."
  @spec apps() :: [String.t()]
  def apps, do: Keyword.get(get(), :apps) || @default_apps

  @doc "The APNs credential (`%{key_id, team_id, private_key}`) or nil."
  @spec apns() :: map() | nil
  def apns, do: Keyword.get(get(), :apns)

  @doc "The FCM service account (`%{project_id, client_email, private_key}`) or nil."
  @spec fcm() :: map() | nil
  def fcm, do: Keyword.get(get(), :fcm)

  @doc "Rate limits with defaults."
  @spec limits() :: keyword()
  def limits, do: Keyword.merge(@default_limits, Keyword.get(get(), :limits) || [])

  @doc "Raises with a clear message when the relay cannot work (no address key or no public URL)."
  @spec validate!() :: :ok
  def validate! do
    cond do
      address_keys() == [] ->
        raise "push relay: METRIOWL_RELAY_ADDRESS_KEYS is missing (at least one kid:base64key with a 32-byte key)"

      public_url() == nil ->
        raise "push relay: METRIOWL_RELAY_PUBLIC_URL is missing (the relay's public https origin)"

      true ->
        :ok
    end
  end

  # ------------------------------------------------------------------------------------------------- from env

  @doc """
  Builds the configuration from environment variables (a map such as `System.get_env/0`). Returns `{:ok, keyword}`
  or `{:error, message}`; the message names the variable and never contains its value.
  """
  @spec from_env(%{optional(String.t()) => String.t()}) :: {:ok, keyword()} | {:error, String.t()}
  def from_env(env) do
    value = fn name -> blank_nil(Map.get(env, "METRIOWL_RELAY_" <> name)) end

    with {:ok, keys} <- address_keys_from(value.("ADDRESS_KEYS")),
         {:ok, url} <- public_url_from(value.("PUBLIC_URL")),
         {:ok, apps} <- apps_from(value.("APP_IDS")),
         {:ok, apns} <- apns_from(value.("APNS_KEY"), value.("APNS_KEY_ID"), value.("APNS_TEAM_ID")),
         {:ok, fcm} <- fcm_from(value.("FCM_SERVICE_ACCOUNT")),
         {:ok, limits} <- limits_from(value) do
      {:ok, [address_keys: keys, public_url: url, apps: apps, apns: apns, fcm: fcm, limits: limits]}
    end
  end

  defp address_keys_from(nil),
    do: {:error, "push relay: METRIOWL_RELAY_ADDRESS_KEYS is missing (at least one kid:base64key with a 32-byte key)"}

  defp address_keys_from(text) do
    entries = text |> String.split([",", "\n", " "], trim: true)

    keys =
      Enum.map(entries, fn entry ->
        with [kid, encoded] <- String.split(entry, ":", parts: 2),
             true <- Regex.match?(@kid, kid),
             {:ok, key} <- decode_any64(encoded),
             32 <- byte_size(key) do
          {kid, key}
        else
          _ -> :error
        end
      end)

    cond do
      keys == [] or :error in keys ->
        {:error,
         "push relay: METRIOWL_RELAY_ADDRESS_KEYS is invalid (expected kid:base64key, kid 1-16 characters A-Z a-z 0-9 _ -, " <>
           "key 32 bytes in base64)"}

      length(Enum.uniq_by(keys, &elem(&1, 0))) != length(keys) ->
        {:error, "push relay: METRIOWL_RELAY_ADDRESS_KEYS names a key id twice"}

      true ->
        {:ok, keys}
    end
  end

  defp public_url_from(nil),
    do: {:error, "push relay: METRIOWL_RELAY_PUBLIC_URL is missing (the relay's public https origin)"}

  defp public_url_from(url) do
    case URI.parse(String.trim(url)) do
      %URI{scheme: scheme, host: host, path: path, query: nil, fragment: nil}
      when is_binary(host) and host != "" and path in [nil, "", "/"] ->
        if scheme == "https" or (scheme == "http" and host in ["localhost", "127.0.0.1"]),
          do: {:ok, url |> String.trim() |> String.trim_trailing("/")},
          else: public_url_error()

      _ ->
        public_url_error()
    end
  end

  defp public_url_error,
    do: {:error, "push relay: METRIOWL_RELAY_PUBLIC_URL must be an https origin without a path"}

  defp apps_from(nil), do: {:ok, @default_apps}

  defp apps_from(text) do
    apps = text |> String.split([",", "\n", " "], trim: true) |> Enum.uniq()

    if apps != [] and Enum.all?(apps, &(byte_size(&1) <= 155 and Regex.match?(@app_id, &1))),
      do: {:ok, apps},
      else: {:error, "push relay: METRIOWL_RELAY_APP_IDS is invalid (comma separated bundle ids or package names)"}
  end

  defp apns_from(nil, nil, nil), do: {:ok, nil}

  defp apns_from(key, key_id, team_id) do
    with true <- is_binary(key_id) and Regex.match?(@ten, key_id),
         true <- is_binary(team_id) and Regex.match?(@ten, team_id),
         {:ok, pem} <- pem(key),
         :ec <- key_type(pem) do
      {:ok, %{key_id: key_id, team_id: team_id, private_key: pem}}
    else
      _ ->
        {:error,
         "push relay: METRIOWL_RELAY_APNS_KEY, METRIOWL_RELAY_APNS_KEY_ID and METRIOWL_RELAY_APNS_TEAM_ID must be set " <>
           "together (a .p8 EC key, a 10-character key id and team id)"}
    end
  end

  defp fcm_from(nil), do: {:ok, nil}

  defp fcm_from(text) do
    json = if String.starts_with?(String.trim_leading(text), "{"), do: text, else: decoded_or_nil(text)

    with true <- is_binary(json),
         {:ok, %{"project_id" => project, "client_email" => email, "private_key" => key}} <- Jason.decode(json),
         true <- is_binary(project) and project != "" and is_binary(email) and email != "",
         true <- is_binary(key),
         :rsa <- key_type(key) do
      {:ok, %{project_id: project, client_email: email, private_key: key}}
    else
      _ ->
        {:error,
         "push relay: METRIOWL_RELAY_FCM_SERVICE_ACCOUNT is invalid (the service account JSON with project_id, " <>
           "client_email and private_key)"}
    end
  end

  defp limits_from(value) do
    [address: "RATE_LIMIT_ADDRESS", ip: "RATE_LIMIT_IP", issue_ip: "RATE_LIMIT_ISSUE_IP"]
    |> Enum.reduce_while({:ok, @default_limits}, fn {key, name}, {:ok, acc} ->
      case value.(name) do
        nil ->
          {:cont, {:ok, acc}}

        text ->
          case Integer.parse(String.trim(text)) do
            {n, ""} when n > 0 -> {:cont, {:ok, Keyword.put(acc, key, n)}}
            _ -> {:halt, {:error, "push relay: METRIOWL_RELAY_#{name} must be a positive whole number"}}
          end
      end
    end)
  end

  # A PEM given with real line breaks, with "\n" escapes, or base64 encoded as a whole.
  defp pem(text) do
    text = String.replace(text, "\\n", "\n")

    cond do
      String.contains?(text, "-----BEGIN") -> {:ok, text}
      decoded = decoded_or_nil(text) -> if String.contains?(decoded, "-----BEGIN"), do: {:ok, decoded}, else: :error
      true -> :error
    end
  end

  defp key_type(pem) do
    case :public_key.pem_decode(pem) do
      [entry | _] ->
        # PKCS#8 ("PRIVATE KEY", as in Apple's .p8 and Google's service accounts) is unwrapped by pem_entry_decode.
        case :public_key.pem_entry_decode(entry) do
          record when is_tuple(record) and elem(record, 0) == :ECPrivateKey -> :ec
          record when is_tuple(record) and elem(record, 0) == :RSAPrivateKey -> :rsa
          _ -> :unknown
        end

      _ ->
        :unknown
    end
  rescue
    _ -> :unknown
  end

  defp decoded_or_nil(text) do
    case decode_any64(text) do
      {:ok, decoded} -> decoded
      :error -> nil
    end
  end

  defp decode_any64(text) do
    text = text |> String.trim() |> String.trim_trailing("=")

    with :error <- Base.url_decode64(text, padding: false) do
      Base.decode64(text, padding: false)
    end
  end

  defp blank_nil(nil), do: nil

  defp blank_nil(value) do
    case String.trim(value) do
      "" -> nil
      _ -> value
    end
  end
end
