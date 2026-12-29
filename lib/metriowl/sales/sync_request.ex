defmodule MetriOwl.Sales.SyncRequest do
  @moduledoc """
  Requests of an admin for a forced pass of one source ("sync now", resync), kept in `resync_requested_at` of the
  source. The sync job is unique per tenant, so a request made while a job is waiting or running adds no second job;
  the request stored with the source is what makes sure that it is not lost:

  * `start/3` at the beginning of a pass: a request newer than the start of the previous pass makes this pass a
    forced one.
  * `settle/3` at the end of a pass: a successful pass clears the request it has seen, never a newer one. A request
    made while the pass was running is reported, so that the worker runs once more (`Sales.Sync.pass/2`).

  A failed pass keeps the value, but the request counts as served: the following passes keep to the back-off.
  """

  require Ash.Query

  alias MetriOwl.Sales.SalesSource
  alias MetriOwl.Tenancy

  @doc "Notes the start of a pass and returns the source as stored now and whether the pass has to be forced."
  @spec start(String.t(), SalesSource.t(), DateTime.t()) :: {SalesSource.t(), boolean()}
  def start(tenant_id, %SalesSource{} = source, %DateTime{} = now) do
    opts = Tenancy.system_opts(tenant_id)

    # Writes the start first and reads the request afterwards: a request in between is seen here, later ones by settle/3.
    if stored = get(tenant_id, source.id),
      do: stored |> Ash.Changeset.for_update(:update, %{last_sync_started_at: now}, opts) |> Ash.update!(opts)

    current = get(tenant_id, source.id) || source
    {current, newer?(current.resync_requested_at, source.last_sync_started_at)}
  end

  @doc "Clears the request the pass has seen (only after a success). `true` if a newer request is waiting."
  @spec settle(String.t(), SalesSource.t(), boolean()) :: boolean()
  def settle(tenant_id, %SalesSource{resync_requested_at: seen} = source, success?) do
    if success? and seen, do: clear(tenant_id, source.id, seen)

    case get(tenant_id, source.id) do
      %SalesSource{resync_requested_at: %DateTime{} = requested} -> requested != seen
      _ -> false
    end
  end

  # One statement, so a request written at the same moment survives.
  defp clear(tenant_id, id, seen) do
    SalesSource
    |> Ash.Query.filter(id == ^id and resync_requested_at == ^seen)
    |> Ash.bulk_update!(
      :update,
      %{resync_requested_at: nil},
      Tenancy.system_opts(tenant_id, strategy: [:atomic, :stream])
    )
  end

  defp get(tenant_id, id), do: Ash.get!(SalesSource, id, Tenancy.system_opts(tenant_id, not_found_error?: false))

  defp newer?(nil, _started), do: false
  defp newer?(_requested, nil), do: true
  defp newer?(requested, started), do: DateTime.compare(requested, started) == :gt
end
