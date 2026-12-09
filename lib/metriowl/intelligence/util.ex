defmodule MetriOwl.Intelligence.Util do
  @moduledoc """
  Small helpers shared by the intelligence modules: text cleaning, tokenizing, Jaccard similarity, Ash options for
  actors/system work, schemaless Ecto access to tenant tables (aggregates and insert-or-ignore link rows) and audit.
  """

  import Ecto.Query
  alias MetriOwl.{Actor, Repo, Tenancy}

  @doc "Current time (UTC, microseconds) as stored by the Ash timestamps."
  def now, do: DateTime.utc_now()

  @doc "Time `seconds` from now (negative = past)."
  def from_now(seconds), do: DateTime.add(DateTime.utc_now(), seconds, :second)

  @doc "Trimmed string or nil (`clean` of the Node.js version), optionally cut to `max` characters."
  def clean(value, max \\ nil)
  def clean(nil, _max), do: nil

  def clean(value, max) do
    trimmed = value |> to_string() |> String.trim()
    trimmed = if max, do: String.slice(trimmed, 0, max), else: trimmed
    if trimmed == "", do: nil, else: trimmed
  end

  @doc """
  Ash options: the user actor for web calls, the system actor for background work (`nil`, a system actor or an
  audit label string such as `"telegram:<id>"`, which internal callers pass for system work).
  Any other actor (e.g. a server administrator) is refused instead of silently running as the system actor
  (security review finding 10).
  """
  def ash_opts(_tenant_id, %Actor{kind: kind} = actor) when kind in [:user, :api_token], do: Tenancy.opts(actor)
  def ash_opts(tenant_id, nil), do: Tenancy.system_opts(tenant_id)
  def ash_opts(tenant_id, %Actor{kind: :system}), do: Tenancy.system_opts(tenant_id)
  def ash_opts(tenant_id, label) when is_binary(label), do: Tenancy.system_opts(tenant_id)
  def ash_opts(_tenant_id, _actor), do: raise(ArgumentError, "UNSUPPORTED_ACTOR")

  @doc "System options for a tenant."
  def system(tenant_id, extra \\ []), do: Tenancy.system_opts(tenant_id, extra)

  @doc "Audit entry with the actor (struct or label like \"worker\")."
  def audit(tenant_id, event, opts) do
    {actor, opts} = Keyword.pop(opts, :actor)
    MetriOwl.Audit.log(tenant_id, event, Keyword.put(opts, :actor, audit_actor(actor)))
  end

  defp audit_actor(nil), do: "system"
  defp audit_actor(actor), do: actor

  @doc "Postgres schema of the tenant."
  def prefix(tenant_id), do: Tenancy.prefix(tenant_id)

  @doc "Runs a schemaless Ecto query inside the tenant schema."
  def all(tenant_id, query), do: Repo.all(query, prefix: prefix(tenant_id))
  def one(tenant_id, query), do: Repo.one(query, prefix: prefix(tenant_id))

  @doc "Insert-or-ignore (`INSERT OR IGNORE` of the Node.js version) for link tables. Returns the number of new rows."
  def insert_ignore(_tenant_id, _table, []), do: 0

  def insert_ignore(tenant_id, table, rows) do
    {count, _} = Repo.insert_all(table, rows, prefix: prefix(tenant_id), on_conflict: :nothing)
    count
  end

  @doc "Deletes the rows matching `query` (a schemaless Ecto query). Returns the number of deleted rows."
  def delete_all(tenant_id, query) do
    {count, _} = Repo.delete_all(query, prefix: prefix(tenant_id))
    count
  end

  @doc "Updates rows of a tenant table matching `query` (a schemaless Ecto query)."
  def update_all(tenant_id, query, set) do
    {count, _} = Repo.update_all(query, [set: set], prefix: prefix(tenant_id))
    count
  end

  @doc "New UUID string for primary keys."
  def uuid, do: Ash.UUID.generate()

  @doc "Effective review time expression (`COALESCE(apple_created_at, created_at)`)."
  defmacro effective_at(binding) do
    quote do
      fragment("COALESCE(?, ?)", field(unquote(binding), :apple_created_at), field(unquote(binding), :created_at))
    end
  end

  @doc """
  Word tokens like `text.toLowerCase().normalize("NFC").replace(/[^a-z0-9äöüß]+/gi, " ")`: lower-cased, NFC, only
  ASCII letters/digits and äöüß survive, `min` characters, stopwords removed.
  """
  def words(text, stopwords, min \\ 3) do
    text
    |> to_string()
    |> String.downcase()
    |> :unicode.characters_to_nfc_binary()
    |> String.replace(~r/[^a-z0-9äöüß]+/iu, " ")
    |> String.split(~r/\s+/u, trim: true)
    |> Enum.filter(&(String.length(&1) >= min and not MapSet.member?(stopwords, &1)))
  end

  @doc "Jaccard similarity of two sets."
  def jaccard(a, b) do
    if MapSet.size(a) == 0 or MapSet.size(b) == 0 do
      0.0
    else
      intersection = MapSet.size(MapSet.intersection(a, b))
      intersection / (MapSet.size(a) + MapSet.size(b) - intersection)
    end
  end

  @doc ~s|German decimal (`toFixed(digits).replace(".", ",")`).|
  def de_decimal(value, digits) do
    value |> :erlang.float_to_binary(decimals: digits) |> String.replace(".", ",", global: false)
  end

  @doc "Parses a JSON column, falling back on errors."
  def json(nil, fallback), do: fallback
  def json("", fallback), do: fallback

  def json(raw, fallback) when is_binary(raw) do
    case Jason.decode(raw) do
      {:ok, value} -> value
      _ -> fallback
    end
  end

  def json(_raw, fallback), do: fallback

  @doc "All app ids the actor may see (`:all` resolved to every app of the tenant)."
  def visible_app_ids(%Actor{app_ids: :all, tenant_id: tenant_id}) do
    all(tenant_id, from(a in "apps", select: a.id))
  end

  def visible_app_ids(%Actor{app_ids: ids}) when is_list(ids), do: ids
  def visible_app_ids(_), do: []

  @doc """
  The module of another area's contract (e.g. `contract(MetriOwl.AI.Drafts).generate(...)`). By default the real
  module; tests can substitute a fake with `put_contract/2`. Behaviour is identical to a direct call.
  """
  def contract(module) when is_atom(module), do: :persistent_term.get({__MODULE__, :contract, module}, module)

  @doc "Error result for a missing/forbidden record."
  def not_found(de, en), do: {:error, MetriOwl.UserError.new(de, en)}
end
