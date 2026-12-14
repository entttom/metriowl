defmodule MetriOwl.Support.Uploads do
  @moduledoc """
  Images uploaded over the API for a later support reply (`POST /v1/support/attachments`, then `attachmentIds` in
  `support_reply_send`; task 9.2 of `add-mobile-app-foundation`).

  * One upload is one JPEG or PNG of at most #{8_000_000} bytes (`MetriOwl.Support.RateLimit.max_image_bytes/0`, the
    limit of the web composer). It is checked and cleaned by `MetriOwl.Support.Images` before it is stored, so the
    file on disk never holds metadata; a reply runs it through the same code path as an image of the web composer.
  * Storage needs no table: the file lies below the support directory of the tenant (`MetriOwl.Support.Storage`) at
    `support/_uploads/<user_id>/<uuid>.<ext>`. The tenant directory binds it to the workspace, the user directory to
    the person; a reply that names an id of another person or another workspace finds nothing and is refused.
  * An upload is valid for #{3600} seconds (`expiresAt`); a reply that uses it deletes it. Unused uploads are
    deleted by the hourly maintenance job (`sweep/2`, called by `MetriOwl.Support.Retention.run/2`).
  * At most #{20} unused uploads per person at a time.
  """

  alias MetriOwl.{Actor, UserError}
  alias MetriOwl.Support.{Images, RateLimit, Storage}

  @dir "_uploads"
  @ttl_s 3600
  @max_pending 20
  @types %{"image/png" => "png", "image/jpeg" => "jpg"}
  @id ~r/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/
  @user ~r/^[A-Za-z0-9_-]{1,100}$/

  @doc "Content types an upload may claim."
  def content_types, do: Map.keys(@types)

  @doc "Seconds an upload stays usable."
  def ttl_seconds, do: @ttl_s

  @doc """
  Stores an uploaded image for the acting person. Returns `{:ok, %{id, content_type, size, expires_at}}` or
  `{:error, :too_large | :invalid | :too_many | :no_user | :store_failed}`. `opts[:now]` for tests.
  """
  @spec store(Actor.t(), binary(), keyword()) :: {:ok, map()} | {:error, atom()}
  def store(%Actor{} = actor, data, opts \\ []) when is_binary(data) do
    now = Keyword.get_lazy(opts, :now, &DateTime.utc_now/0)

    with {:ok, user_dir} <- user_dir(actor),
         :ok <- size(data),
         {:ok, image} <- sanitize(data),
         :ok <- pending(actor.tenant_id, user_dir, now) do
      id = Ash.UUID.generate()
      relative = Path.join(user_dir, "#{id}.#{image.extension}")

      case Storage.write(actor.tenant_id, relative, image.data) do
        :ok ->
          {:ok,
           %{
             id: id,
             content_type: image.content_type,
             size: byte_size(image.data),
             expires_at: DateTime.add(now, @ttl_s, :second)
           }}

        :error ->
          {:error, :store_failed}
      end
    end
  end

  @doc """
  The images of the given upload ids of the acting person, in order: `{:ok, [%{data: binary, path: relative}]}`, or
  `{:error, %UserError{}}` when an id is unknown, expired or belongs to someone else (nothing is returned then).
  """
  @spec fetch(Actor.t(), [String.t()], keyword()) :: {:ok, [map()]} | {:error, UserError.t()}
  def fetch(actor, ids, opts \\ [])
  def fetch(%Actor{}, [], _opts), do: {:ok, []}

  def fetch(%Actor{} = actor, ids, opts) when is_list(ids) do
    now = Keyword.get_lazy(opts, :now, &DateTime.utc_now/0)

    case user_dir(actor) do
      {:ok, user_dir} -> find_all(actor.tenant_id, user_dir, Enum.uniq(ids), now)
      _ -> {:error, unknown()}
    end
  end

  def fetch(_actor, _ids, _opts), do: {:error, unknown()}

  @doc "Deletes used uploads (relative paths from `fetch/3`)."
  @spec delete(String.t(), [map()]) :: non_neg_integer()
  def delete(tenant_id, found), do: Storage.delete_files(tenant_id, Enum.map(found, & &1.path))

  @doc "Deletes uploads older than #{3600} seconds (maintenance). Returns the number of files deleted."
  @spec sweep(String.t(), DateTime.t()) :: non_neg_integer()
  def sweep(tenant_id, now) do
    limit = DateTime.to_unix(now) - @ttl_s
    expired = for {path, mtime} <- list(tenant_id, "*"), mtime <= limit, do: path
    Storage.delete_files(tenant_id, expired)
  end

  # ------------------------------------------------------------------------------------------------ helpers

  defp user_dir(%Actor{tenant_id: tenant_id, user_id: user_id}) when is_binary(tenant_id) and is_binary(user_id) do
    if Regex.match?(@user, user_id), do: {:ok, Path.join(["support", @dir, user_id])}, else: {:error, :no_user}
  end

  defp user_dir(_actor), do: {:error, :no_user}

  defp size(data) do
    if byte_size(data) > RateLimit.max_image_bytes(), do: {:error, :too_large}, else: :ok
  end

  defp sanitize(data) do
    case Images.sanitize(data) do
      {:ok, image} -> {:ok, image}
      {:error, _} -> {:error, :invalid}
    end
  end

  defp pending(tenant_id, user_dir, now) do
    limit = DateTime.to_unix(now) - @ttl_s
    count = Enum.count(list(tenant_id, Path.basename(user_dir)), fn {_path, mtime} -> mtime > limit end)
    if count >= @max_pending, do: {:error, :too_many}, else: :ok
  end

  defp find_all(tenant_id, user_dir, ids, now) do
    ids
    |> Enum.reduce_while({:ok, []}, fn id, {:ok, acc} ->
      case find(tenant_id, user_dir, id, now) do
        {:ok, found} -> {:cont, {:ok, [found | acc]}}
        :error -> {:halt, {:error, unknown()}}
      end
    end)
    |> case do
      {:ok, found} -> {:ok, Enum.reverse(found)}
      error -> error
    end
  end

  defp find(tenant_id, user_dir, id, now) when is_binary(id) do
    if Regex.match?(@id, id) do
      limit = DateTime.to_unix(now) - @ttl_s

      Enum.find_value(Map.values(@types), :error, fn extension ->
        relative = Path.join(user_dir, "#{id}.#{extension}")

        with {:ok, absolute} <- Storage.resolve(tenant_id, relative),
             {:ok, %File.Stat{type: :regular, mtime: mtime}} when mtime > limit <- File.stat(absolute, time: :posix),
             {:ok, data} <- Storage.read(tenant_id, relative) do
          {:ok, %{data: data, path: relative}}
        else
          _ -> nil
        end
      end)
    else
      :error
    end
  end

  defp find(_tenant_id, _user_dir, _id, _now), do: :error

  # Files below `support/_uploads/<user>/` as `[{relative, mtime}]`; `user` is a validated directory name or `*`.
  defp list(tenant_id, user) do
    base = Path.expand(MetriOwl.Env.tenant_files_dir(tenant_id))

    for absolute <- Path.wildcard(Path.join([Storage.root(tenant_id), @dir, user, "*"])),
        {:ok, %File.Stat{type: :regular, mtime: mtime}} <- [File.stat(absolute, time: :posix)] do
      {Path.relative_to(absolute, base), mtime}
    end
  end

  defp unknown,
    do:
      UserError.new(
        "Ein Bild ist unbekannt, abgelaufen oder gehört einer anderen Person.",
        "An image is unknown, expired or belongs to someone else."
      )
end
