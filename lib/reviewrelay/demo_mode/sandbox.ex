defmodule ReviewRelay.DemoMode.Sandbox do
  @moduledoc """
  Per-visitor demo sandboxes (demo mode only, `ReviewRelay.DemoMode`). Every visitor who starts the demo gets an own
  tenant with the full demo data (`ReviewRelay.DemoSeed`), so nobody sees or breaks what another visitor did.

    * **Pool**: `refill/0` keeps `pool_size` seeded sandboxes ready (tenants with the slug prefix `demo-s-` and no
      `demo_visits` row), so a start takes no seeding time. An empty pool seeds on demand (about two seconds).
    * **Claim**: `claim/1` takes a pooled sandbox and creates the visit (`ReviewRelay.Control.DemoVisit`, unique per
      tenant, so two concurrent claims never share a sandbox). Refused while `max_active` sandboxes are in use.
    * **Accounts**: admin, editor and viewer of `<token>.sandbox.demo.test` with a random password that is never
      stored in clear or shown; visitors are signed in by `ReviewRelayWeb.DemoController` and switch roles there.
    * **Expiry**: `expire_due/1` deletes sandboxes after `hours` or after `idle_hours` without activity. The visit
      row stays for the statistics (`ended_at`).

  Settings (`config :reviewrelay, :demo_sandbox`, from `REVIEWRELAY_DEMO_*` in `config/runtime.exs`): `pool_size`
  (3), `max_active` (100), `hours` (24), `idle_hours` (3), `starts_per_ip_hour` (5).
  """

  import Ecto.Query, only: [from: 2]
  require Logger

  alias ReviewRelay.Control.DemoVisit
  alias ReviewRelay.{DemoSeed, Repo, UserError}

  @slug_prefix "demo-s-"
  @roles ~w(admin editor viewer)
  @defaults [pool_size: 3, max_active: 100, hours: 24, idle_hours: 3, starts_per_ip_hour: 5]
  @system [actor: ReviewRelay.Actor.system()]

  @doc "Sandbox settings merged over the defaults."
  def config, do: Keyword.merge(@defaults, Application.get_env(:reviewrelay, :demo_sandbox, []))

  def config(key), do: Keyword.fetch!(config(), key)

  @doc "Roles a visitor can switch between."
  def roles, do: @roles

  @doc "True for the slug of a sandbox tenant."
  def sandbox_slug?(slug), do: String.starts_with?(to_string(slug), @slug_prefix)

  # -- pool ----------------------------------------------------------------------------------------------------------

  @doc "Seeds one sandbox into the pool. Returns the tenant."
  def create_pooled do
    token = 6 |> :crypto.strong_rand_bytes() |> Base.encode16(case: :lower)

    %{tenant: tenant} =
      DemoSeed.run(
        slug: @slug_prefix <> token,
        email_domain: token <> ".sandbox.demo.test",
        password: 24 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false),
        server_admin: false
      )

    tenant
  end

  @doc "Number of seeded sandboxes waiting in the pool."
  def pool_count, do: length(pool_ids())

  @doc "Number of sandboxes in use."
  def active_count do
    Repo.aggregate(from(v in "demo_visits", where: is_nil(v.ended_at), select: 1), :count)
  end

  @doc "Seeds sandboxes until the pool holds `pool_size` (never more than `max_active` + pool in total)."
  def refill do
    missing = config(:pool_size) - pool_count()

    if missing > 0 do
      Enum.each(1..missing, fn _ -> create_pooled() end)
      missing
    else
      0
    end
  end

  defp pool_ids do
    Repo.all(
      from(t in "tenants",
        where: like(t.slug, ^(@slug_prefix <> "%")) and t.enabled == true,
        where: fragment("NOT EXISTS (SELECT 1 FROM demo_visits v WHERE v.tenant_id = ?)", t.id),
        order_by: [asc: t.created_at],
        select: t.id
      )
    )
  end

  # -- claim ---------------------------------------------------------------------------------------------------------

  @doc """
  Claims a sandbox for a new visitor. `meta`: `referrer_host`, `utm_source`, `utm_medium`, `utm_campaign`, `device`,
  `locale` (see `ReviewRelay.DemoMode.Stats.meta/2`). Returns `{:ok, %{visit, tenant_id, user_id}}` (the admin) or
  `{:error, %UserError{}}`.
  """
  def claim(meta) do
    if active_count() >= config(:max_active) do
      {:error, full_error()}
    else
      with {:ok, visit} <- claim_tenant(fn tenant_id -> insert_visit(tenant_id, meta) end) do
        {:ok, %{visit: visit, tenant_id: visit.tenant_id, user_id: user_for_role(visit.tenant_id, "admin")}}
      end
    end
  end

  @doc """
  Gives an existing visit a fresh sandbox ("reset my demo") and deletes the old one. Returns
  `{:ok, %{visit, tenant_id, user_id}}` or `{:error, %UserError{}}`.
  """
  def reset(%DemoVisit{} = visit) do
    old_tenant_id = visit.tenant_id

    with {:ok, visit} <- claim_tenant(fn tenant_id -> move_visit(visit, tenant_id) end) do
      remove_tenant(old_tenant_id)
      {:ok, %{visit: visit, tenant_id: visit.tenant_id, user_id: user_for_role(visit.tenant_id, "admin")}}
    end
  end

  # Takes the oldest pooled tenant (or seeds one) and binds it with `bind`; a concurrent claim of the same tenant
  # fails on the unique tenant_id and retries with the next one.
  defp claim_tenant(bind, attempts \\ 3)

  defp claim_tenant(_bind, 0), do: {:error, start_error()}

  defp claim_tenant(bind, attempts) do
    tenant_id =
      case pool_ids() do
        [id | _] -> id
        [] -> create_pooled().id
      end

    case bind.(tenant_id) do
      {:ok, visit} ->
        enqueue_refill()
        {:ok, visit}

      {:error, _} ->
        claim_tenant(bind, attempts - 1)
    end
  rescue
    error ->
      Logger.error("[demo] sandbox claim failed: #{Exception.message(error)}")
      {:error, start_error()}
  end

  defp insert_visit(tenant_id, meta) do
    now = DateTime.utc_now()

    attrs =
      meta
      |> Map.take([:referrer_host, :utm_source, :utm_medium, :utm_campaign, :device, :locale])
      |> Map.merge(%{
        tenant_id: tenant_id,
        started_at: now,
        last_seen_at: now,
        expires_at: DateTime.add(now, config(:hours) * 3600, :second)
      })

    DemoVisit |> Ash.Changeset.for_create(:create, attrs) |> Ash.create(@system)
  end

  defp move_visit(visit, tenant_id) do
    now = DateTime.utc_now()

    visit
    |> Ash.Changeset.for_update(:update, %{
      tenant_id: tenant_id,
      last_seen_at: now,
      expires_at: DateTime.add(now, config(:hours) * 3600, :second)
    })
    |> Ash.update(@system)
  end

  defp enqueue_refill do
    if ReviewRelay.DemoMode.enabled?() do
      %{} |> ReviewRelay.Workers.DemoSandboxes.new() |> Oban.insert()
    end
  end

  # -- lookups -------------------------------------------------------------------------------------------------------

  @doc "The active visit of a sandbox tenant, or `nil` (no sandbox, or already ended)."
  def active_visit(tenant_id) when is_binary(tenant_id) do
    require Ash.Query

    DemoVisit
    |> Ash.Query.filter(tenant_id == ^tenant_id and is_nil(ended_at))
    |> Ash.read_one!(@system)
  end

  def active_visit(_), do: nil

  @doc "Id of the sandbox user with `role` (`admin`, `editor`, `viewer`), or `nil`."
  def user_for_role(tenant_id, role) when role in @roles do
    Repo.one(
      from(u in "users", where: u.username == ^role and u.enabled == true, select: type(u.id, :string), limit: 1),
      prefix: ReviewRelay.Tenancy.prefix(tenant_id)
    )
  end

  def user_for_role(_tenant_id, _role), do: nil

  # -- expiry --------------------------------------------------------------------------------------------------------

  @doc "Deletes sandboxes past `expires_at` or idle for `idle_hours`. Returns the number of sandboxes removed."
  def expire_due(now \\ DateTime.utc_now()) do
    idle_since = DateTime.add(now, -config(:idle_hours) * 3600, :second)

    due =
      Repo.all(
        from(v in "demo_visits",
          where: is_nil(v.ended_at) and (v.expires_at < ^now or v.last_seen_at < ^idle_since),
          select: {type(v.id, :string), v.tenant_id}
        )
      )

    Enum.each(due, fn {visit_id, tenant_id} ->
      remove_tenant(tenant_id)

      Repo.query!("UPDATE demo_visits SET ended_at = $1 WHERE id = $2::text::uuid AND ended_at IS NULL", [now, visit_id])
    end)

    length(due)
  end

  @doc "Ends a visit now (its sandbox is deleted)."
  def end_visit(%DemoVisit{} = visit) do
    remove_tenant(visit.tenant_id)
    Repo.query!("UPDATE demo_visits SET ended_at = now() WHERE id = $1::text::uuid AND ended_at IS NULL", [visit.id])
    :ok
  end

  defp remove_tenant(nil), do: :ok

  defp remove_tenant(tenant_id) do
    case ReviewRelay.Tenants.get(tenant_id) do
      {:ok, %{slug: slug} = tenant} ->
        if sandbox_slug?(slug) do
          # Open views of the sandbox go to the login page before the schema disappears.
          message = {:tenant_changed, tenant_id, false}
          Phoenix.PubSub.broadcast(ReviewRelay.PubSub, "tenant_status:" <> tenant_id, message)
          DemoSeed.remove(tenant)
          Repo.query!("DELETE FROM control_audit_log WHERE tenant_id = $1", [tenant_id])
        end

        :ok

      _ ->
        :ok
    end
  rescue
    error -> Logger.error("[demo] removing sandbox #{tenant_id} failed: #{Exception.message(error)}")
  end

  # -- errors --------------------------------------------------------------------------------------------------------

  @doc false
  def full_error do
    UserError.new(
      "Gerade sind sehr viele Demos aktiv. Bitte versuche es in ein paar Minuten noch einmal.",
      "Too many demos are running right now. Please try again in a few minutes."
    )
  end

  @doc false
  def start_error do
    UserError.new(
      "Die Demo konnte nicht gestartet werden. Bitte versuche es noch einmal.",
      "The demo could not be started. Please try again."
    )
  end

  @doc false
  def rate_error do
    UserError.new(
      "Von deinem Netzwerk wurden gerade viele Demos gestartet. Bitte versuche es später noch einmal.",
      "Many demos were started from your network recently. Please try again later."
    )
  end
end
