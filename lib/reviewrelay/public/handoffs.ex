defmodule ReviewRelay.Public.Handoffs do
  @moduledoc """
  Support hand-off links (owner: Public, port of `src/lib/support-handoff.ts` and the creation part of
  `src/app/api/reviews/handoff/route.ts`). Contract used by the Reviews area; details live in
  `ReviewRelay.Public.SupportHandoffs`.
  """

  alias ReviewRelay.Actor
  alias ReviewRelay.Public.SupportHandoffs

  @doc """
  Creates a one-time help link for a review as `actor` (editor/admin with access to the review's app) and writes
  the audit event `review.support_handoff_created`. The full URL (`<base>/help/<tenant>/<token>`) is returned only
  here; show it once in a no-store response and never put it into a redirect URL.

  Returns `{:ok, %{url, display_code, handoff, expires_at}}` or `{:error, :forbidden | :review_not_found | term}`.
  """
  def create_link(tenant_id, actor, review_id, ttl_days \\ 14)

  def create_link(tenant_id, %Actor{tenant_id: tenant_id} = actor, review_id, ttl_days) when is_binary(tenant_id) do
    if Actor.editor?(actor) do
      with {:ok, created} <- SupportHandoffs.create(actor, review_id, ttl_days) do
        ReviewRelay.Audit.log(tenant_id, "review.support_handoff_created",
          entity_type: "review",
          entity_id: review_id,
          actor: actor,
          detail: %{handoffId: created.id, code: created.code, expiresAt: DateTime.to_iso8601(created.expires_at)}
        )

        {:ok,
         %{
           url: help_url(tenant_id, actor.tenant_slug, created.token),
           display_code: created.code,
           handoff: created.handoff,
           expires_at: created.expires_at
         }}
      end
    else
      {:error, :forbidden}
    end
  end

  def create_link(_tenant_id, _actor, _review_id, _ttl_days), do: {:error, :forbidden}

  @doc "Public help URL for a raw token."
  def help_url(tenant_id, slug, token) do
    slug = slug || tenant_slug(tenant_id)

    "#{ReviewRelayWeb.PublicURL.base_url()}/help/#{URI.encode(to_string(slug), &URI.char_unreserved?/1)}/#{URI.encode(token, &URI.char_unreserved?/1)}"
  end

  defp tenant_slug(tenant_id) do
    case ReviewRelay.Tenants.get(tenant_id) do
      {:ok, %{slug: slug}} -> to_string(slug)
      _ -> ""
    end
  end

  @doc """
  Telemetry sync (Sentry/Crashlytics) plus review correlation, run every 15 minutes by the extension automation.
  Returns `{:ok, %{checked, signals, failed, linked}}`.
  """
  def sync_telemetry(tenant_id), do: {:ok, ReviewRelay.Public.Telemetry.sync(tenant_id)}
end
