defmodule ReviewRelay.Insights.EvidenceShares do
  @moduledoc """
  Share links for evidence packs from the analyst page (`share_create` / `share_revoke` of the former
  `/api/intelligence/analyst` route). `evidence-sharing.ts` belongs to Public: creation (Argon2id password hash in
  `password_hash`, `rrshare_` token stored as SHA-256), revocation (including the rate-limit reset) and the URL come
  from `ReviewRelay.Public.EvidenceSharing`, which also resolves the links on the public share page.
  """

  alias ReviewRelay.Public.EvidenceSharing

  @doc "Creates a share link. Returns `{:ok, %{token, url, expires_at, password_protected}}` or `{:error, %UserError{}}`."
  def create(actor, %{evidence_pack_id: _} = input) do
    with {:ok, share} <- EvidenceSharing.create_share(actor, input) do
      {:ok, Map.put(share, :url, EvidenceSharing.share_url(actor.tenant_id, share.token))}
    end
  end

  @doc "Revokes every active link of a pack; returns the number of revoked links."
  def revoke(actor, pack_id), do: EvidenceSharing.revoke_shares(actor, pack_id)
end
