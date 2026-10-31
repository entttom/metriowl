defmodule ReviewRelay.Settings.ExternalBackup do
  @moduledoc """
  Automatic external backups (port of `src/lib/external-backup.ts`): the tenant schema is exported, encrypted
  (`RVBK1`, see `ReviewRelay.Settings.BackupFormat`) with the backup passphrase and uploaded to WebDAV or S3
  (Signature V4) through `ReviewRelay.ExternalHTTP.request/3` (SSRF guard, pinned connection).

  * Object names (rotation): `daily-<weekday 0..6>.rvbk`, `weekly-<week % 4>.rvbk`, `monthly-<month 0..11>.rvbk`.
  * Due rule: an automatic run is skipped while the last backup is younger than 23 h (`force` skips the check).
  * Weekly restore test: downloads the last backup, decrypts it, checks tenant id and key fingerprint and restores
    it into a scratch schema (row counts must match).
  """

  alias ReviewRelay.{Crypto, ExternalHTTP, Tenancy, UserError}
  alias ReviewRelay.Settings.{ExternalBackupSetting, RestoreDrills, TenantExport}

  @hour_ms 60 * 60 * 1000
  @empty_sha256 :crypto.hash(:sha256, "") |> Base.encode16(case: :lower)

  def get(tenant_id) do
    case Ash.get(ExternalBackupSetting, 1, Tenancy.system_opts(tenant_id, not_found_error?: false)) do
      {:ok, settings} -> settings
      _ -> nil
    end
  end

  @doc """
  Saves the settings. `input`: `enabled`, `provider`, `endpoint`, `bucket`, `region`, `prefix`, `username`,
  `password`, `access_key`, `secret_key`, `backup_passphrase`. Blank secrets keep the stored value.
  """
  def save(tenant_id, actor, input) do
    provider = blank(input[:provider]) || "webdav"
    enabled = input[:enabled] == true
    endpoint = blank(input[:endpoint])
    existing = get(tenant_id)

    with :ok <- check_provider(provider),
         :ok <- check_endpoint(enabled, provider, endpoint),
         :ok <- check_passphrase(enabled, existing, input[:backup_passphrase]) do
      enc = fn key -> if v = blank(input[key]), do: Crypto.encrypt_secret(tenant_id, v) end

      attrs =
        %{
          enabled: enabled,
          provider: provider,
          endpoint: endpoint,
          bucket: blank(input[:bucket]),
          region: blank(input[:region]),
          prefix: blank(input[:prefix]),
          updated_at: DateTime.utc_now()
        }
        |> put_secret(:username_encrypted, enc.(:username))
        |> put_secret(:password_encrypted, enc.(:password))
        |> put_secret(:access_key_encrypted, enc.(:access_key))
        |> put_secret(:secret_key_encrypted, enc.(:secret_key))
        |> put_secret(:backup_passphrase_encrypted, enc.(:backup_passphrase))

      opts = Tenancy.opts(actor)

      result =
        if existing,
          do: existing |> Ash.Changeset.for_update(:update, attrs) |> Ash.update(opts),
          else: ExternalBackupSetting |> Ash.Changeset.for_create(:create, Map.put(attrs, :id, 1)) |> Ash.create(opts)

      with {:ok, settings} <- result do
        ReviewRelay.Audit.log(tenant_id, "backup.external_settings_saved",
          entity_type: "external_backup",
          entity_id: "1",
          actor: actor,
          detail: %{enabled: enabled, provider: provider}
        )

        {:ok, settings}
      end
    end
  end

  defp put_secret(attrs, _key, nil), do: attrs
  defp put_secret(attrs, key, value), do: Map.put(attrs, key, value)

  defp check_provider(provider) when provider in ["webdav", "s3"], do: :ok

  defp check_provider(_),
    do: {:error, UserError.new("Unbekannter Backup-Anbieter.", "Unknown backup provider.")}

  defp check_endpoint(true, "webdav", nil),
    do: {:error, UserError.new("Bitte einen WebDAV-Endpunkt angeben.", "Please enter a WebDAV endpoint.")}

  defp check_endpoint(_enabled, provider, endpoint) when is_binary(endpoint) do
    label = if provider == "webdav", do: "WebDAV Endpoint", else: "S3 Endpoint"

    case ExternalHTTP.validate_external_http_url(endpoint, label) do
      {:ok, _} -> :ok
      error -> error
    end
  end

  defp check_endpoint(_, _, _), do: :ok

  defp check_passphrase(true, existing, passphrase) do
    if (existing && existing.backup_passphrase_encrypted) || blank(passphrase),
      do: :ok,
      else:
        {:error,
         UserError.new(
           "Bitte eine Backup-Passphrase festlegen.",
           "Please set a backup passphrase."
         )}
  end

  defp check_passphrase(_, _, _), do: :ok

  @doc "Object names for a backup at `now`."
  def retention_names(now \\ DateTime.utc_now()) do
    day = Date.day_of_week(DateTime.to_date(now)) - 1
    days = div(DateTime.to_unix(now), 86_400)
    week = rem(div(days, 7), 4)
    month = now.month - 1
    ["daily-#{day}.rvbk", "weekly-#{week}.rvbk", "monthly-#{month}.rvbk"]
  end

  @doc "Runs the backup when due (or always with `force`). Returns `{:ok, map}` or `{:error, %UserError{}}`."
  def run_backup(tenant_id, force \\ false, now \\ DateTime.utc_now()) do
    settings = get(tenant_id)

    cond do
      is_nil(settings) or not settings.enabled ->
        {:ok, %{skipped: true, reason: "disabled"}}

      (not force and settings.last_backup_at) &&
          DateTime.diff(now, settings.last_backup_at, :millisecond) < 23 * @hour_ms ->
        {:ok, %{skipped: true, reason: "not_due"}}

      true ->
        do_backup(tenant_id, settings, now)
    end
  end

  defp do_backup(tenant_id, settings, now) do
    with {:ok, passphrase} <- passphrase(tenant_id, settings),
         {:ok, bundle} <- TenantExport.encrypted_bundle(tenant_id, passphrase),
         names = retention_names(now),
         :ok <- upload_all(tenant_id, settings, names, bundle) do
      update(tenant_id, settings, %{last_backup_at: now, last_backup_name: hd(names), last_error: nil})
      {:ok, %{skipped: false, names: names, bytes: byte_size(bundle), format: "RVBK1"}}
    else
      {:error, error} -> fail(tenant_id, settings, error)
    end
  end

  defp upload_all(tenant_id, settings, names, bundle) do
    Enum.reduce_while(names, :ok, fn name, :ok ->
      case put_object(tenant_id, settings, name, bundle) do
        :ok -> {:cont, :ok}
        error -> {:halt, error}
      end
    end)
  end

  @doc "Weekly restore test of the last uploaded backup."
  def run_restore_test(tenant_id) do
    settings = get(tenant_id)

    if is_nil(settings) or not settings.enabled or is_nil(settings.last_backup_name) or
         is_nil(settings.backup_passphrase_encrypted) do
      {:ok, %{skipped: true}}
    else
      with {:ok, passphrase} <- passphrase(tenant_id, settings),
           {:ok, bundle} <- get_object(tenant_id, settings, settings.last_backup_name),
           {:ok, %{header: header, tables: tables}} <- TenantExport.open_bundle(bundle, passphrase),
           :ok <- same_tenant(header, tenant_id),
           {:ok, _} <- restore_check(header, tables) do
        update(tenant_id, settings, %{last_restore_test_at: DateTime.utc_now(), last_error: nil})

        {:ok,
         %{skipped: false, backup_name: settings.last_backup_name, created_at: header["createdAt"], format: "RVBK1"}}
      else
        {:error, error} -> fail(tenant_id, settings, error)
      end
    end
  end

  defp restore_check(header, tables) do
    case RestoreDrills.verify_parsed(header, tables) do
      {:ok, stats} ->
        {:ok, stats}

      {:error, message} ->
        {:error, UserError.new("Restore-Test fehlgeschlagen: " <> message, "Restore test failed: " <> message)}
    end
  end

  defp same_tenant(%{"tenantId" => tenant_id}, tenant_id), do: :ok

  defp same_tenant(_, _),
    do:
      {:error,
       UserError.new("Das Backup gehört zu einem anderen Mandanten.", "The backup belongs to a different tenant.")}

  defp passphrase(tenant_id, %{backup_passphrase_encrypted: enc}) when is_binary(enc) do
    case Crypto.decrypt_secret(tenant_id, enc) do
      {:ok, value} -> {:ok, value}
      _ -> {:error, UserError.new("Die Backup-Passphrase ist nicht lesbar.", "The backup passphrase cannot be read.")}
    end
  end

  defp passphrase(_, _),
    do: {:error, UserError.new("Bitte eine Backup-Passphrase festlegen.", "Please set a backup passphrase.")}

  defp fail(tenant_id, settings, error) do
    message =
      case error do
        %UserError{} = e -> e.en
        other -> inspect(other)
      end

    update(tenant_id, settings, %{last_error: String.slice(message, 0, 1500)})
    {:error, if(match?(%UserError{}, error), do: error, else: UserError.new(message, message))}
  end

  defp update(tenant_id, settings, attrs) do
    settings
    |> Ash.Changeset.for_update(:update, Map.put(attrs, :updated_at, DateTime.utc_now()))
    |> Ash.update!(Tenancy.system_opts(tenant_id))
  end

  # ------------------------------------------------------------------------------------------------- transport

  defp put_object(tenant_id, %{provider: "webdav"} = s, name, data) do
    with {:ok, url} <- webdav_url(s, name),
         {:ok, %{status: status} = response} <-
           ExternalHTTP.request(:put, url,
             headers: [{"content-type", "application/octet-stream"} | webdav_auth(tenant_id, s)],
             body: data,
             label: "WebDAV Endpoint"
           ) do
      if status in 200..299, do: :ok, else: {:error, http_error("WebDAV PUT", response)}
    end
  end

  defp put_object(tenant_id, s, name, data) do
    with {:ok, uri} <- s3_url(s, name),
         {:ok, headers} <- s3_headers(tenant_id, s, uri, "PUT", data),
         {:ok, %{status: status} = response} <-
           ExternalHTTP.request(:put, URI.to_string(uri),
             headers: [{"content-type", "application/octet-stream"} | headers],
             body: data,
             label: "S3 Endpoint"
           ) do
      if status in 200..299, do: :ok, else: {:error, http_error("S3 PUT", response)}
    end
  end

  defp get_object(tenant_id, %{provider: "webdav"} = s, name) do
    with {:ok, url} <- webdav_url(s, name),
         {:ok, %{status: status, body: body} = response} <-
           ExternalHTTP.request(:get, url,
             headers: webdav_auth(tenant_id, s),
             label: "WebDAV Endpoint",
             max_body: ReviewRelay.Settings.BackupFormat.max_bytes()
           ) do
      if status in 200..299, do: {:ok, body}, else: {:error, http_error("WebDAV GET", response)}
    end
  end

  defp get_object(tenant_id, s, name) do
    with {:ok, uri} <- s3_url(s, name),
         {:ok, headers} <- s3_headers(tenant_id, s, uri, "GET", nil),
         {:ok, %{status: status, body: body} = response} <-
           ExternalHTTP.request(:get, URI.to_string(uri),
             headers: headers,
             label: "S3 Endpoint",
             max_body: ReviewRelay.Settings.BackupFormat.max_bytes()
           ) do
      if status in 200..299, do: {:ok, body}, else: {:error, http_error("S3 GET", response)}
    end
  end

  defp http_error(label, response) do
    detail = ExternalHTTP.upstream_error_detail(response)
    text = "#{label} #{response.status}" <> if(detail != "", do: ": " <> detail, else: "")
    UserError.new(text, text)
  end

  @doc false
  def join_remote(prefix, name) do
    [String.trim(to_string(prefix || ""), "/"), name] |> Enum.reject(&(&1 == "")) |> Enum.join("/")
  end

  defp encode_path(path), do: path |> String.split("/") |> Enum.map_join("/", &encode_segment/1)

  defp encode_segment(segment), do: URI.encode(segment, &URI.char_unreserved?/1)

  defp webdav_url(%{endpoint: nil}, _),
    do: {:error, UserError.new("Bitte einen WebDAV-Endpunkt angeben.", "Please enter a WebDAV endpoint.")}

  defp webdav_url(s, name),
    do: {:ok, String.trim_trailing(s.endpoint, "/") <> "/" <> encode_path(join_remote(s.prefix, name))}

  defp webdav_auth(tenant_id, %{username_encrypted: user} = s) when is_binary(user) do
    username = Crypto.decrypt_secret_or_nil(tenant_id, user) || ""
    password = Crypto.decrypt_secret_or_nil(tenant_id, s.password_encrypted) || ""
    [{"authorization", "Basic " <> Base.encode64(username <> ":" <> password)}]
  end

  defp webdav_auth(_, _), do: []

  @doc false
  def s3_url(s, name) do
    key = encode_path(join_remote(s.prefix, name))

    cond do
      is_binary(s.endpoint) and s.endpoint != "" ->
        with {:ok, uri} <- ExternalHTTP.validate_external_http_url(String.trim_trailing(s.endpoint, "/"), "S3 Endpoint") do
          base = uri |> URI.to_string() |> String.trim_trailing("/")
          {:ok, URI.parse(base <> "/" <> encode_segment(to_string(s.bucket || "")) <> "/" <> key)}
        end

      is_nil(s.bucket) or s.bucket == "" ->
        {:error, UserError.new("Bitte einen S3-Bucket angeben.", "Please enter an S3 bucket.")}

      not Regex.match?(~r/^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$/i, s.bucket) ->
        {:error, UserError.new("Der S3-Bucket-Name ist ungültig.", "The S3 bucket name is invalid.")}

      not Regex.match?(~r/^[a-z0-9-]{2,40}$/i, s.region || "us-east-1") ->
        {:error, UserError.new("Die S3-Region ist ungültig.", "The S3 region is invalid.")}

      true ->
        {:ok, URI.parse("https://#{s.bucket}.s3.#{s.region || "us-east-1"}.amazonaws.com/#{key}")}
    end
  end

  @doc "AWS Signature Version 4 headers (`authorization`, `x-amz-date`, `x-amz-content-sha256`)."
  def s3_headers(tenant_id, s, %URI{} = uri, method, body, now \\ DateTime.utc_now()) do
    with access when is_binary(access) <- Crypto.decrypt_secret_or_nil(tenant_id, s.access_key_encrypted),
         secret when is_binary(secret) <- Crypto.decrypt_secret_or_nil(tenant_id, s.secret_key_encrypted) do
      {:ok, sigv4(access, secret, s.region || "us-east-1", uri, method, body, now)}
    else
      _ ->
        {:error,
         UserError.new("Bitte S3 Access Key und Secret Key angeben.", "Please enter the S3 access key and secret key.")}
    end
  end

  @doc false
  def sigv4(access, secret, region, uri, method, body, now) do
    full = Calendar.strftime(now, "%Y%m%dT%H%M%SZ")
    date = binary_part(full, 0, 8)
    payload_hash = if body, do: sha_hex(body), else: @empty_sha256
    host = if uri.port in [nil, 80, 443], do: uri.host, else: "#{uri.host}:#{uri.port}"

    canonical_uri =
      (uri.path || "/")
      |> String.split("/")
      |> Enum.map_join("/", fn part -> part |> URI.decode() |> encode_segment() end)
      |> then(&if(&1 == "", do: "/", else: &1))

    canonical_headers = "host:#{host}\nx-amz-content-sha256:#{payload_hash}\nx-amz-date:#{full}\n"
    signed_headers = "host;x-amz-content-sha256;x-amz-date"

    canonical_request =
      Enum.join([method, canonical_uri, uri.query || "", canonical_headers, signed_headers, payload_hash], "\n")

    scope = "#{date}/#{region}/s3/aws4_request"
    string_to_sign = "AWS4-HMAC-SHA256\n#{full}\n#{scope}\n#{sha_hex(canonical_request)}"

    signing_key =
      ("AWS4" <> secret)
      |> hmac(date)
      |> hmac(region)
      |> hmac("s3")
      |> hmac("aws4_request")

    signature = signing_key |> hmac(string_to_sign) |> Base.encode16(case: :lower)

    [
      {"authorization",
       "AWS4-HMAC-SHA256 Credential=#{access}/#{scope}, SignedHeaders=#{signed_headers}, Signature=#{signature}"},
      {"x-amz-date", full},
      {"x-amz-content-sha256", payload_hash}
    ]
  end

  defp hmac(key, data), do: :crypto.mac(:hmac, :sha256, key, data)
  defp sha_hex(data), do: :crypto.hash(:sha256, data) |> Base.encode16(case: :lower)

  defp blank(nil), do: nil

  defp blank(value) do
    case String.trim(to_string(value)) do
      "" -> nil
      v -> v
    end
  end
end
