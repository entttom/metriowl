defmodule Revadra.Insights.EvidenceShares do
  @moduledoc """
  Share links for evidence packs from the analyst page (`createEvidenceShare` / `revokeEvidenceShares` of
  `src/lib/evidence-sharing.ts`). Rows are written through the `Revadra.Public.EvidenceShareLink` resource (owner:
  Public) with the actor, so its policies apply; the public share page (Public area) resolves them.

  Token: `rrshare_` + 24 random bytes (base64url), stored as SHA-256 hex. An optional password (≤256 characters) is
  stored as an Argon2id hash (`password_hash`, salt embedded; `password_salt` stays nil) following the project
  decision "Argon2id only" – see the coordination note in PORTING.md.
  """

  require Ash.Query
  alias Revadra.Intelligence.EvidencePack
  alias Revadra.Public.EvidenceShareLink
  alias Revadra.UserError

  @doc "Creates a share link. Returns `{:ok, %{token, url, expires_at, password_protected}}` or `{:error, %UserError{}}`."
  def create(actor, %{evidence_pack_id: pack_id} = input) do
    opts = Revadra.Tenancy.opts(actor)
    password = to_string(input[:password] || "")
    expires = Revadra.Insights.SQL.parse_time(input[:expires_at])

    cond do
      is_nil(pack(pack_id, opts)) ->
        {:error, UserError.new("Evidence Pack nicht gefunden.", "Evidence pack not found.")}

      String.length(password) > 256 ->
        {:error,
         UserError.new(
           "Das Freigabe-Passwort darf maximal 256 Zeichen lang sein.",
           "The share password may be at most 256 characters long."
         )}

      expires && NaiveDateTime.compare(expires, NaiveDateTime.utc_now()) != :gt ->
        {:error, UserError.new("Ablaufdatum muss in der Zukunft liegen.", "The expiry date must be in the future.")}

      true ->
        raw = "rrshare_" <> Base.url_encode64(:crypto.strong_rand_bytes(24), padding: false)

        EvidenceShareLink
        |> Ash.Changeset.for_create(:create, %{
          evidence_pack_id: pack_id,
          token_hash: Revadra.Crypto.sha256_hex(raw),
          password_salt: nil,
          password_hash: if(password == "", do: nil, else: Argon2.hash_pwd_salt(password)),
          expires_at: expires && DateTime.from_naive!(expires, "Etc/UTC"),
          created_by_user_id: actor.user_id
        })
        |> Ash.create!(opts)

        {:ok, %{token: raw, url: url(actor, raw), expires_at: expires, password_protected: password != ""}}
    end
  end

  @doc "Revokes every active link of a pack; returns the number of revoked links."
  def revoke(actor, pack_id) do
    opts = Revadra.Tenancy.opts(actor)
    now = DateTime.utc_now()

    EvidenceShareLink
    |> Ash.Query.filter(evidence_pack_id == ^pack_id and is_nil(revoked_at))
    |> Ash.read!(opts)
    |> Enum.map(fn link -> link |> Ash.Changeset.for_update(:update, %{revoked_at: now}) |> Ash.update!(opts) end)
    |> length()
  end

  @doc "Public URL of a share token: `{BASE_URL}/share/evidence/{tenant slug}/{token}`."
  def url(actor, token) do
    base = "BASE_URL" |> Revadra.Env.app_env("http://localhost:3100") |> String.trim_trailing("/")
    "#{base}/share/evidence/#{URI.encode_www_form(to_string(actor.tenant_slug))}/#{URI.encode_www_form(token)}"
  end

  defp pack(nil, _opts), do: nil
  defp pack("", _opts), do: nil

  defp pack(id, opts) do
    EvidencePack |> Ash.Query.filter(id == ^id) |> Ash.read_one!(opts)
  end
end
