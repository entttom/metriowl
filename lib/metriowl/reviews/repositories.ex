defmodule MetriOwl.Reviews.Repositories do
  @moduledoc """
  Interface of the GitHub repositories of an app (change `add-multiple-github-repos`). Other areas call only these
  functions; the table is `MetriOwl.Reviews.AppRepository`.

  * Reads for display: `list/2`, `default/2`, `find/3`.
  * Choosing the repository of a new issue: `resolve/3` (the requested one must belong to the app; without a request
    the default repository).
  * Tokens: `personal_access_token/3` (decrypted PAT of the matching entry, nil for none).
  * Admin writes: `add/3`, `update/3`, `remove/2`, `set_default_repo/3` (what writing the API field `githubRepo`
    does). They run under a per-app lock in one transaction so an app always has exactly one default repository,
    and write audit events `app.repository_added`, `app.repository_updated`, `app.repository_removed` without the
    token.
  """

  require Ash.Query

  alias MetriOwl.{Actor, Tenancy, UserError}
  alias MetriOwl.Reviews.{AppRepository, Records}

  @max_per_app 20
  @repo ~r/^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+$/
  # Marker some older apps store instead of a PAT ("use the GitHub App"); it is never sent as a token.
  @sentinel "github-app"

  @doc "Most repositories one app may have."
  def max_per_app, do: @max_per_app

  @doc "Allowed roles in display order."
  def roles, do: AppRepository.roles()

  @doc "Display labels of a role: `{de, en}`."
  def role_label("app"), do: {"App", "App"}
  def role_label("server"), do: {"Server", "Server"}
  def role_label("database"), do: {"Datenbank", "Database"}
  def role_label("website"), do: {"Website", "Website"}
  def role_label(_), do: {"Sonstiges", "Other"}

  @doc "True for a valid `owner/name`."
  def valid_repo?(value) when is_binary(value), do: Regex.match?(@repo, value)
  def valid_repo?(_), do: false

  @doc """
  Normalizes `owner/name`, `https://github.com/owner/name(.git)` or an `api.github.com/repos/...` URL to
  `owner/name`. Returns `{:ok, repo}` or `{:error, %UserError{}}`.
  """
  def normalize(raw) when is_binary(raw) do
    value = String.trim(raw)

    candidate =
      if String.contains?(value, "://") do
        case URI.parse(value) do
          %URI{host: "github.com", path: path} -> path_repo(path)
          %URI{host: "www.github.com", path: path} -> path_repo(path)
          %URI{host: "api.github.com", path: "/repos/" <> rest} -> path_repo(rest)
          _ -> nil
        end
      else
        value
      end

    candidate = candidate && String.replace_suffix(candidate, ".git", "")

    if valid_repo?(candidate),
      do: {:ok, candidate},
      else:
        {:error,
         UserError.new(
           "Das GitHub-Repository ist ungültig.",
           "The GitHub repository is invalid.",
           "Bitte im Format owner/repository eingeben, z. B. entttom/metriowl.",
           "Please enter it in the format owner/repository, e.g. entttom/metriowl."
         )}
  end

  def normalize(_), do: normalize("")

  defp path_repo(nil), do: nil

  defp path_repo(path) do
    case path |> String.trim("/") |> String.split("/") do
      [owner, name | _] -> owner <> "/" <> name
      _ -> nil
    end
  end

  # ------------------------------------------------------------------------------------------------------ reads

  @doc "Repositories of an app, default first, then in their order. `who` is a tenant id (system) or an actor."
  def list(who, app_id) when is_binary(app_id) do
    AppRepository
    |> Ash.Query.filter(app_id == ^app_id)
    |> Ash.read!(opts(who))
    |> sort()
  rescue
    _ -> []
  end

  def list(_who, _app_id), do: []

  @doc "Repositories of several apps as a map `app_id => [repositories]` (system read)."
  def by_app(tenant_id, app_ids) when is_list(app_ids) do
    AppRepository
    |> Ash.Query.filter(app_id in ^app_ids)
    |> Ash.read!(Tenancy.system_opts(tenant_id))
    |> Enum.group_by(& &1.app_id)
    |> Map.new(fn {app_id, rows} -> {app_id, sort(rows)} end)
  rescue
    _ -> %{}
  end

  defp sort(rows), do: Enum.sort_by(rows, &{not &1.is_default, &1.position, &1.created_at})

  @doc "The default repository of an app, or nil."
  def default(who, app_id), do: who |> list(app_id) |> Enum.find(& &1.is_default)

  @doc "`owner/name` of the default repository of an app, or nil."
  def default_repo(who, app_id) do
    case default(who, app_id) do
      %AppRepository{repo: repo} -> repo
      nil -> nil
    end
  end

  @doc "The entry of `repo` (case-insensitive) in the repositories of an app, or nil."
  def find(who, app_id, repo) when is_binary(repo) do
    wanted = String.downcase(String.trim(repo))
    who |> list(app_id) |> Enum.find(&(String.downcase(&1.repo) == wanted))
  end

  def find(_who, _app_id, _repo), do: nil

  @doc """
  Repository for a new GitHub issue of an app (system read). `requested` nil or blank means the default
  repository. Returns `{:ok, "owner/name"}` or `{:error, %UserError{}}`.
  """
  def resolve(tenant_id, app_id, requested) do
    requested = if is_binary(requested), do: String.trim(requested), else: ""

    cond do
      requested == "" ->
        case default_repo(tenant_id, app_id) do
          nil -> {:error, no_repository()}
          repo -> {:ok, repo}
        end

      entry = find(tenant_id, app_id, requested) ->
        {:ok, entry.repo}

      true ->
        {:error,
         UserError.new(
           "Das Repository #{requested} gehört nicht zu dieser App.",
           "The repository #{requested} does not belong to this app."
         )}
    end
  end

  @doc "Error for an app without a usable GitHub repository."
  def no_repository,
    do:
      UserError.new(
        "Für diese App ist kein gültiges GitHub-Repository konfiguriert.",
        "No valid GitHub repository is configured for this app."
      )

  @doc """
  Decrypted Personal Access Token stored for `repo` at the app `app_id`, or nil. Without `app_id` (nil) the entry of
  any app in the tenant with this repository and a token is used.
  """
  def personal_access_token(tenant_id, app_id, repo) do
    case token_encrypted(tenant_id, app_id, repo) do
      nil ->
        nil

      encrypted ->
        case MetriOwl.Crypto.decrypt_secret_or_nil(tenant_id, encrypted) do
          value when value in [nil, "", @sentinel] -> nil
          value -> value
        end
    end
  end

  @doc """
  Encrypted token column for `repo` (case-insensitive), preferring the entry of `app_id`; nil when none is stored.
  """
  def token_encrypted(tenant_id, app_id, repo) when is_binary(repo) do
    wanted = String.downcase(String.trim(repo))

    AppRepository
    |> Ash.Query.filter(not is_nil(token_encrypted) and token_encrypted != "")
    |> Ash.read!(Tenancy.system_opts(tenant_id))
    |> Enum.filter(&(String.downcase(&1.repo) == wanted))
    |> Enum.sort_by(&{&1.app_id != app_id, &1.created_at})
    |> Enum.find_value(& &1.token_encrypted)
  rescue
    _ -> nil
  end

  def token_encrypted(_tenant_id, _app_id, _repo), do: nil

  @doc "API shape of a repository entry (never the token)."
  def json(%AppRepository{} = entry) do
    %{
      id: entry.id,
      repo: entry.repo,
      role: entry.role,
      label: entry.label,
      is_default: entry.is_default,
      token_stored: token_stored?(entry)
    }
  end

  defp token_stored?(%AppRepository{token_encrypted: value}) when is_binary(value) and value != "", do: true
  defp token_stored?(_entry), do: false

  # ----------------------------------------------------------------------------------------------------- writes

  @doc """
  Adds a repository to an app. `params` (string keys): `repo` (required), `role`, `label`, `token`, `isDefault`
  (`true`/`"1"`). Returns `{:ok, entry}` or `{:error, %UserError{}}`.
  """
  def add(%Actor{} = actor, app_id, params) do
    with :ok <- admin(actor),
         :ok <- app_visible(actor, app_id),
         {:ok, repo} <- normalize(param(params, "repo")),
         {:ok, role} <- role(param(params, "role"), "app"),
         {:ok, label} <- label(param(params, "label")) do
      token = param(params, "token")

      locked(actor, app_id, fn existing ->
        cond do
          Enum.any?(existing, &(String.downcase(&1.repo) == String.downcase(repo))) ->
            {:error,
             UserError.new(
               "#{repo} ist dieser App bereits zugeordnet.",
               "#{repo} is already assigned to this app."
             )}

          length(existing) >= @max_per_app ->
            {:error,
             UserError.new(
               "Eine App kann höchstens #{@max_per_app} Repositories haben.",
               "An app can have at most #{@max_per_app} repositories."
             )}

          true ->
            default? = existing == [] or truthy?(Map.get(params, "isDefault"))
            if default?, do: clear_default(actor, existing)

            entry =
              AppRepository
              |> Ash.Changeset.for_create(:create, %{
                app_id: app_id,
                repo: repo,
                role: role,
                label: label,
                token_encrypted: if(token != "", do: MetriOwl.Crypto.encrypt_secret(actor.tenant_id, token)),
                is_default: default?,
                position: next_position(existing)
              })
              |> create!(actor)

            audit(actor, "app.repository_added", entry)
            {:ok, entry}
        end
      end)
    end
  end

  @doc """
  Changes a repository entry. `params` (string keys, each optional): `repo`, `role`, `label`, `token`,
  `clearToken`, `isDefault` (only `true` is honoured; a default is replaced by making another one the default).
  """
  def update(%Actor{} = actor, id, params) do
    with :ok <- admin(actor),
         {:ok, entry} <- fetch(actor, id),
         {:ok, attrs} <- update_attrs(actor, entry, params) do
      locked(actor, entry.app_id, fn existing ->
        duplicate? =
          Map.has_key?(attrs, :repo) and
            Enum.any?(existing, &(&1.id != entry.id and String.downcase(&1.repo) == String.downcase(attrs.repo)))

        if duplicate? do
          {:error,
           UserError.new(
             "#{attrs.repo} ist dieser App bereits zugeordnet.",
             "#{attrs.repo} is already assigned to this app."
           )}
        else
          make_default? = truthy?(Map.get(params, "isDefault")) and not entry.is_default
          if make_default?, do: clear_default(actor, existing)
          attrs = if make_default?, do: Map.put(attrs, :is_default, true), else: attrs

          updated = entry |> Ash.Changeset.for_update(:update, attrs) |> update!(actor)
          audit(actor, "app.repository_updated", updated, %{tokenChanged: Map.has_key?(attrs, :token_encrypted)})
          {:ok, updated}
        end
      end)
    end
  end

  defp update_attrs(actor, entry, params) do
    with {:ok, attrs} <- optional(params, "repo", %{}, &normalize/1, :repo),
         {:ok, attrs} <- optional(params, "role", attrs, &role(&1, nil), :role),
         {:ok, attrs} <- optional(params, "label", attrs, &label/1, :label) do
      token = param(params, "token")

      attrs =
        cond do
          truthy?(Map.get(params, "clearToken")) -> Map.put(attrs, :token_encrypted, nil)
          token != "" -> Map.put(attrs, :token_encrypted, MetriOwl.Crypto.encrypt_secret(actor.tenant_id, token))
          true -> attrs
        end

      {:ok, Map.reject(attrs, fn {key, value} -> key != :token_encrypted and value == Map.get(entry, key) end)}
    end
  end

  defp optional(params, key, attrs, fun, field) do
    if Map.has_key?(params, key) do
      case fun.(param(params, key)) do
        {:ok, value} -> {:ok, Map.put(attrs, field, value)}
        error -> error
      end
    else
      {:ok, attrs}
    end
  end

  @doc "Removes a repository entry; the next repository in order becomes the default when it was the default."
  def remove(%Actor{} = actor, id) do
    with :ok <- admin(actor),
         {:ok, entry} <- fetch(actor, id) do
      locked(actor, entry.app_id, fn existing ->
        entry |> Ash.Changeset.for_destroy(:destroy) |> destroy!(actor)

        if entry.is_default do
          case Enum.reject(existing, &(&1.id == entry.id)) do
            [next | _] ->
              next |> Ash.Changeset.for_update(:update, %{is_default: true}) |> update!(actor)

            [] ->
              :ok
          end
        end

        audit(actor, "app.repository_removed", entry)
        {:ok, entry}
      end)
    end
  end

  @doc """
  Writing the API field `githubRepo`: blank removes the default repository; a repository of the app becomes the
  default; another one is added as the default with the role `app`. A token in `token` is stored on that entry.
  """
  def set_default_repo(%Actor{} = actor, app_id, raw, token \\ "") do
    raw = if is_binary(raw), do: String.trim(raw), else: ""

    cond do
      raw == "" ->
        case default(actor, app_id) do
          nil -> {:ok, nil}
          entry -> remove(actor, entry.id)
        end

      entry = find(actor, app_id, raw) ->
        params = if token in [nil, ""], do: %{"isDefault" => true}, else: %{"isDefault" => true, "token" => token}
        update(actor, entry.id, params)

      true ->
        add(actor, app_id, %{"repo" => raw, "isDefault" => true, "token" => token || ""})
    end
  end

  @doc """
  App merge, before `mo_merge_app_rows` moves the rows (system actor, inside the caller's transaction): when the
  target has a default repository, the source's repositories lose their default flag, so they move as further
  repositories instead of being dropped by the partial unique index. A repository both apps have stays once (the
  target's entry wins).
  """
  def prepare_merge(tenant_id, source_app_id, target_app_id) do
    if default(tenant_id, target_app_id) do
      opts = Tenancy.system_opts(tenant_id, return_notifications?: true)

      tenant_id
      |> list(source_app_id)
      |> Enum.filter(& &1.is_default)
      |> Enum.each(&(&1 |> Ash.Changeset.for_update(:update, %{is_default: false}) |> Ash.update!(opts)))
    end

    :ok
  end

  # ---------------------------------------------------------------------------------------------------- helpers

  defp opts(%Actor{} = actor), do: Tenancy.opts(actor)
  defp opts(tenant_id) when is_binary(tenant_id), do: Tenancy.system_opts(tenant_id)

  defp admin(actor) do
    if Actor.admin?(actor) or actor.kind == :system,
      do: :ok,
      else: {:error, UserError.new("Nur Admins dürfen Repositories verwalten.", "Only admins may manage repositories.")}
  end

  defp app_visible(actor, app_id) do
    case is_binary(app_id) && Ash.get(MetriOwl.Reviews.App, app_id, Tenancy.opts(actor, error?: false)) do
      {:ok, %MetriOwl.Reviews.App{}} -> :ok
      _ -> {:error, UserError.new("Die App wurde nicht gefunden.", "The app was not found.")}
    end
  rescue
    _ -> {:error, UserError.new("Die App wurde nicht gefunden.", "The app was not found.")}
  end

  defp fetch(actor, id) do
    case is_binary(id) && Ash.get(AppRepository, id, Tenancy.opts(actor, error?: false)) do
      {:ok, %AppRepository{} = entry} -> {:ok, entry}
      _ -> {:error, not_found()}
    end
  rescue
    _ -> {:error, not_found()}
  end

  defp not_found, do: UserError.new("Das Repository wurde nicht gefunden.", "The repository was not found.")

  # Serializes writes per app; an `{:error, _}` result rolls the transaction back.
  defp locked(actor, app_id, fun) do
    MetriOwl.KeyLock.with_lock("app-repositories:#{actor.tenant_id}:#{app_id}", fn ->
      case fun.(list(actor.tenant_id, app_id)) do
        {:error, _} = error -> MetriOwl.Repo.rollback(error)
        result -> result
      end
    end)
    |> case do
      {:error, {:error, %UserError{}} = error} -> error
      other -> other
    end
  end

  defp clear_default(actor, existing) do
    existing
    |> Enum.filter(& &1.is_default)
    |> Enum.each(&(&1 |> Ash.Changeset.for_update(:update, %{is_default: false}) |> update!(actor)))
  end

  # Writes inside the per-app lock transaction: the notifications are returned and dropped (the resource has no
  # notifiers) instead of being reported as missed.
  defp create!(changeset, actor) do
    {record, _notifications} = Ash.create!(changeset, write_opts(actor))
    record
  end

  defp update!(changeset, actor) do
    {record, _notifications} = Ash.update!(changeset, write_opts(actor))
    record
  end

  defp destroy!(changeset, actor), do: Ash.destroy!(changeset, write_opts(actor))

  defp write_opts(actor), do: Tenancy.opts(actor, return_notifications?: true)

  defp next_position([]), do: 0
  defp next_position(existing), do: (existing |> Enum.map(& &1.position) |> Enum.max()) + 1

  defp role(value, fallback) do
    value = if value == "", do: fallback, else: value

    if value in roles(),
      do: {:ok, value},
      else: {:error, UserError.new("Die Rolle des Repositorys ist ungültig.", "The repository role is invalid.")}
  end

  defp label(""), do: {:ok, nil}

  defp label(value) do
    if String.length(value) <= 60,
      do: {:ok, value},
      else:
        {:error,
         UserError.new(
           "Die Bezeichnung ist zu lang (höchstens 60 Zeichen).",
           "The label is too long (at most 60 characters)."
         )}
  end

  defp param(params, key), do: params |> Map.get(key) |> to_string_or_empty() |> String.trim()

  defp to_string_or_empty(nil), do: ""
  defp to_string_or_empty(value) when is_binary(value), do: value
  defp to_string_or_empty(value) when is_atom(value) or is_number(value), do: to_string(value)
  defp to_string_or_empty(_), do: ""

  defp truthy?(value), do: value in [true, "true", "1", "on"]

  defp audit(actor, event, entry, extra \\ %{}) do
    MetriOwl.Audit.log(actor.tenant_id, event,
      entity_type: "app",
      entity_id: entry.app_id,
      user_id: actor.user_id,
      actor: Records.actor_label(actor),
      detail:
        Map.merge(
          %{repositoryId: entry.id, repo: entry.repo, role: entry.role, tokenStored: token_stored?(entry)},
          extra
        )
    )
  end
end
