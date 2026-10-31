defmodule ReviewRelay.Public.EvidenceSharing do
  @moduledoc """
  Read-only public links to evidence packs (port of `src/lib/evidence-sharing.ts`).

  * token `rrshare_` + 24 random bytes base64url; only its sha256 hex is stored
  * optional password (≤ 256 characters), hashed with Argon2id; the Argon2 string carries its own salt,
    `password_salt` stays empty. Links imported from the Node.js version (`mix reviewrelay.import_sqlite`) keep
    their `hex(scrypt(password, password_salt, 32))` hash (N=16384 r=8 p=1) and are verified with
    `ReviewRelay.Auth.Scrypt`
  * optional expiry; revoking a pack revokes all of its links
  * wrong passwords are limited per share + client (8 per 15 min → 30 min lock), with a per-share backstop across
    all clients (200 per 60 min → 60 min lock). A correct password clears only the client's counter.
  """

  require Ash.Query
  alias ReviewRelay.Actor
  alias ReviewRelay.Intelligence.EvidencePack
  alias ReviewRelay.Public.{EvidenceShareLink, RateLimit}
  alias ReviewRelay.Tenancy
  alias ReviewRelay.UserError

  @client_limit [max_attempts: 8, window_ms: 15 * 60_000, lock_ms: 30 * 60_000]
  @share_limit [max_attempts: 200, window_ms: 60 * 60_000, lock_ms: 60 * 60_000]

  defp sha(value), do: ReviewRelay.Crypto.sha256_hex(value)
  defp share_key(id), do: "evidence-share:#{id}"
  defp client_key(id, ip), do: "#{share_key(id)}:ip:#{if ip in [nil, ""], do: "unknown", else: ip}"

  @doc """
  Creates a share link as `actor` (tenant admin). Attributes: `:evidence_pack_id`, `:password`, `:expires_at`
  (ISO string, `datetime-local` value or `DateTime`). Returns
  `{:ok, %{token, expires_at, password_protected}}` or `{:error, %ReviewRelay.UserError{}}`.
  """
  def create_share(%Actor{} = actor, attrs) do
    attrs = Map.new(attrs, fn {k, v} -> {to_string(k), v} end)
    opts = Tenancy.opts(actor)
    password = to_string(attrs["password"] || "")
    pack_id = to_string(attrs["evidence_pack_id"] || "")

    with {:ok, %EvidencePack{}} <- find_pack(pack_id, opts),
         :ok <-
           if(String.length(password) > 256,
             do:
               {:error,
                UserError.new(
                  "Das Freigabe-Passwort darf maximal 256 Zeichen lang sein.",
                  "The share password may be at most 256 characters long."
                )},
             else: :ok
           ),
         {:ok, expires_at} <- parse_expiry(attrs["expires_at"]) do
      token = "rrshare_" <> ReviewRelay.Crypto.random_token(24)
      password_hash = if password != "", do: Argon2.hash_pwd_salt(password)

      EvidenceShareLink
      |> Ash.Changeset.for_create(:create, %{
        evidence_pack_id: pack_id,
        token_hash: sha(token),
        password_salt: nil,
        password_hash: password_hash,
        expires_at: expires_at,
        created_by_user_id: actor.user_id
      })
      |> Ash.create(opts)
      |> case do
        {:ok, _link} -> {:ok, %{token: token, expires_at: expires_at, password_protected: not is_nil(password_hash)}}
        {:error, %Ash.Error.Forbidden{}} -> {:error, UserError.new("Keine Berechtigung.", "Not allowed.")}
        {:error, error} -> {:error, error}
      end
    end
  end

  defp find_pack(pack_id, opts) do
    case pack_id != "" && Ash.get(EvidencePack, pack_id, Keyword.put(opts, :not_found_error?, false)) do
      {:ok, %EvidencePack{} = pack} -> {:ok, pack}
      _ -> {:error, UserError.new("Evidence Pack nicht gefunden.", "Evidence pack not found.")}
    end
  end

  defp parse_expiry(nil), do: {:ok, nil}
  defp parse_expiry(%DateTime{} = value), do: future(value)

  defp parse_expiry(value) do
    case String.trim(to_string(value)) do
      "" -> {:ok, nil}
      text -> text |> parse_datetime() |> future()
    end
  end

  defp parse_datetime(text) do
    case DateTime.from_iso8601(text) do
      {:ok, dt, _} ->
        dt

      _ ->
        text = if Regex.match?(~r/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}$/, text), do: text <> ":00", else: text

        case NaiveDateTime.from_iso8601(text) do
          {:ok, naive} -> DateTime.from_naive!(naive, "Etc/UTC")
          _ -> nil
        end
    end
  end

  defp future(%DateTime{} = dt) do
    if DateTime.compare(dt, DateTime.utc_now()) == :gt, do: {:ok, dt}, else: future(nil)
  end

  defp future(_),
    do: {:error, UserError.new("Ablaufdatum muss in der Zukunft liegen.", "The expiry date must be in the future.")}

  @doc "Revokes every active link of a pack (tenant admin) and clears their rate limits. Returns the count."
  def revoke_shares(%Actor{} = actor, pack_id) do
    opts = Tenancy.opts(actor)

    links =
      EvidenceShareLink
      |> Ash.Query.filter(evidence_pack_id == ^pack_id)
      |> Ash.read!(opts)

    revoked =
      links
      |> Enum.filter(&is_nil(&1.revoked_at))
      |> Enum.map(fn link ->
        link |> Ash.Changeset.for_update(:update, %{revoked_at: DateTime.utc_now()}) |> Ash.update!(opts)
      end)

    for link <- links do
      RateLimit.clear(actor.tenant_id, share_key(link.id))
      RateLimit.clear_prefix(actor.tenant_id, "#{share_key(link.id)}:ip:")
    end

    length(revoked)
  end

  @doc """
  Resolves a public token (system actor of the tenant). Returns one of
  `%{status: :invalid}`, `%{status: :rate_limited, title, retry_after_seconds}`,
  `%{status: :password_required | :password_invalid, title}` or
  `%{status: :ok, title, body, created_at, expires_at}`.
  """
  def resolve(tenant_id, token, password \\ nil, client_ip \\ nil)

  def resolve(tenant_id, token, password, client_ip) when is_binary(token) and byte_size(token) <= 256 do
    opts = Tenancy.system_opts(tenant_id)
    hash = sha(token)
    now = DateTime.utc_now()

    link =
      EvidenceShareLink
      |> Ash.Query.filter(token_hash == ^hash and is_nil(revoked_at))
      |> Ash.Query.load(:evidence_pack)
      |> Ash.read_one!(opts)

    cond do
      is_nil(link) or is_nil(link.evidence_pack) ->
        %{status: :invalid}

      link.expires_at && DateTime.compare(link.expires_at, now) != :gt ->
        %{status: :invalid}

      link.password_hash ->
        case check_password(tenant_id, link, password, client_ip) do
          :ok -> ok(link)
          denied -> denied
        end

      true ->
        ok(link)
    end
  end

  def resolve(_tenant_id, _token, _password, _client_ip), do: %{status: :invalid}

  defp ok(link) do
    body =
      case Jason.decode(link.evidence_pack.body_json || "{}") do
        {:ok, value} -> value
        _ -> %{}
      end

    %{
      status: :ok,
      title: link.evidence_pack.title,
      body: body,
      created_at: link.evidence_pack.created_at,
      expires_at: link.expires_at
    }
  end

  # Rate check → hash → record under a per-client advisory lock, so parallel guesses cannot all pass the limit.
  defp check_password(tenant_id, link, password, client_ip) do
    share = share_key(link.id)
    client = client_key(link.id, client_ip)
    title = link.evidence_pack.title

    ReviewRelay.KeyLock.with_lock("#{tenant_id}:#{client}", fn ->
      cond do
        blocked = blocked(tenant_id, client, share) ->
          %{status: :rate_limited, title: title, retry_after_seconds: blocked.retry_after_seconds}

        password in [nil, ""] ->
          %{status: :password_required, title: title}

        String.length(to_string(password)) > 256 ->
          fail(tenant_id, client, share, title)

        password_matches?(to_string(password), link) ->
          RateLimit.clear(tenant_id, client)
          :ok

        true ->
          fail(tenant_id, client, share, title)
      end
    end)
  end

  @doc false
  # Argon2id (links created here) or the scrypt hash of an imported Node.js link. Never raises.
  def password_matches?(password, %{password_hash: "$argon2" <> _ = hash}), do: Argon2.verify_pass(password, hash)

  def password_matches?(password, %{password_hash: hash, password_salt: salt})
      when is_binary(hash) and is_binary(salt) and salt != "" do
    with {:ok, <<_::binary-size(32)>> = expected} <- Base.decode16(hash, case: :mixed),
         {:ok, actual} <- ReviewRelay.Auth.Scrypt.derive(password, salt, 32, ReviewRelay.Auth.Scrypt.legacy_params()) do
      :crypto.hash_equals(actual, expected)
    else
      _ -> false
    end
  end

  def password_matches?(_password, _link), do: false

  defp blocked(tenant_id, client, share) do
    client_status = RateLimit.status(tenant_id, client, @client_limit)
    share_status = RateLimit.status(tenant_id, share, @share_limit)

    cond do
      not client_status.allowed -> client_status
      not share_status.allowed -> share_status
      true -> nil
    end
  end

  defp fail(tenant_id, client, share, title) do
    client_status = RateLimit.record_failure(tenant_id, client, @client_limit)
    share_status = RateLimit.record_failure(tenant_id, share, @share_limit)

    cond do
      not client_status.allowed ->
        %{status: :rate_limited, title: title, retry_after_seconds: client_status.retry_after_seconds}

      not share_status.allowed ->
        %{status: :rate_limited, title: title, retry_after_seconds: share_status.retry_after_seconds}

      true ->
        %{status: :password_invalid, title: title}
    end
  end

  @doc "Public URL of a share token: `<base>/share/evidence/<tenant slug>/<token>` (raises for a disabled tenant)."
  def share_url(tenant_id, token) do
    case ReviewRelay.Tenants.enabled(tenant_id) do
      %{slug: slug} ->
        "#{ReviewRelayWeb.PublicURL.base_url()}/share/evidence/#{URI.encode(to_string(slug), &URI.char_unreserved?/1)}/#{URI.encode(token, &URI.char_unreserved?/1)}"

      nil ->
        raise ArgumentError, "TENANT_NOT_AVAILABLE"
    end
  end
end
