defmodule MetriOwl.Support.Installations do
  @moduledoc """
  Registration and authentication of installations for the app endpoints (design 3 of `add-in-app-support`).

  `register/4` hands out a random secret (32 bytes, Base64url) exactly once and stores only its SHA-256 hash; a repeated
  registration of the same installation id replaces the hash (the old secret stops working, conversations stay). The
  block state of an installation is never changed or revealed by registering. `authenticate/4` compares the hash in
  constant time and answers the same way for an unknown installation and a wrong secret.

  Installation ids are normalised like the usage analytics does (trimmed, lower case, 8 to 64 characters
  `A-Z a-z 0-9 _ -`), so the ids of both areas match. All calls run as the system actor (the caller has verified the
  app key). `delete/3` removes all support data of one installation (`MetriOwl.Support.Privacy`).
  """

  require Ash.Query

  alias MetriOwl.{Crypto, Tenancy}
  alias MetriOwl.Support.{Privacy, SupportInstallation}

  @id ~r/^[A-Za-z0-9_-]{8,64}$/
  @dummy_hash Crypto.sha256_hex("support-dummy-secret")
  @touch_after_s 600

  @doc "Normalised installation id or `:error`."
  @spec normalize_id(term()) :: {:ok, String.t()} | :error
  def normalize_id(value) when is_binary(value) do
    id = value |> String.trim() |> String.downcase()
    if Regex.match?(@id, id), do: {:ok, id}, else: :error
  end

  def normalize_id(_), do: :error

  @doc """
  Registers (or re-registers) an installation. `attrs`: `"platform"`, `"locale"`. Returns `{:ok, secret}` or
  `{:error, :invalid_installation_id}`.
  """
  @spec register(String.t(), String.t(), term(), map()) :: {:ok, String.t()} | {:error, :invalid_installation_id}
  def register(tenant_id, app_id, installation_id, attrs) do
    case normalize_id(installation_id) do
      {:ok, id} ->
        secret = :crypto.strong_rand_bytes(32) |> Base.url_encode64(padding: false)

        values = %{
          secret_hash: Crypto.sha256_hex(secret),
          platform: text(attrs["platform"], 32),
          locale: text(attrs["locale"], 16)
        }

        upsert(tenant_id, app_id, id, values)
        {:ok, secret}

      :error ->
        {:error, :invalid_installation_id}
    end
  end

  defp upsert(tenant_id, app_id, id, values) do
    opts = Tenancy.system_opts(tenant_id)

    case find(tenant_id, app_id, id) do
      nil ->
        values = Map.merge(values, %{app_id: app_id, installation_id: id})

        case Ash.create(SupportInstallation, values, opts) do
          {:ok, installation} -> installation
          # Two first registrations at once: the other one won, replace its secret.
          {:error, _} -> update_existing(tenant_id, app_id, id, values, opts)
        end

      installation ->
        installation
        |> Ash.Changeset.for_update(:update, Map.put(values, :last_seen_at, DateTime.utc_now()), opts)
        |> Ash.update!()
    end
  end

  defp update_existing(tenant_id, app_id, id, values, opts) do
    tenant_id
    |> find(app_id, id)
    |> Ash.Changeset.for_update(:update, Map.take(values, [:secret_hash, :platform, :locale]), opts)
    |> Ash.update!()
  end

  @doc "The installation row (system read) or nil."
  @spec find(String.t(), String.t(), String.t()) :: SupportInstallation.t() | nil
  def find(tenant_id, app_id, id) do
    SupportInstallation
    |> Ash.Query.filter(app_id == ^app_id and installation_id == ^id)
    |> Ash.read_one!(Tenancy.system_opts(tenant_id))
  end

  @doc """
  The installation when `secret` is its secret; `:error` otherwise (unknown installation, wrong or missing secret,
  malformed id). Updates `last_seen_at` at most every #{@touch_after_s} seconds.
  """
  @spec authenticate(String.t(), String.t(), term(), term()) :: {:ok, SupportInstallation.t()} | :error
  def authenticate(tenant_id, app_id, installation_id, secret) do
    with {:ok, id} <- normalize_id(installation_id),
         secret when is_binary(secret) and secret != "" <- secret do
      installation = find(tenant_id, app_id, id)
      stored = if installation, do: installation.secret_hash, else: @dummy_hash

      if Plug.Crypto.secure_compare(Crypto.sha256_hex(secret), stored) and installation do
        {:ok, touch(tenant_id, installation)}
      else
        :error
      end
    else
      _ -> :error
    end
  end

  defp touch(tenant_id, installation) do
    now = DateTime.utc_now()

    if DateTime.diff(now, installation.last_seen_at) >= @touch_after_s do
      installation
      |> Ash.Changeset.for_update(:update, %{last_seen_at: now}, Tenancy.system_opts(tenant_id))
      |> Ash.update!()
    else
      installation
    end
  end

  @doc "Deletes everything the installation has in the support area (the app's `DELETE /installation`)."
  @spec delete(String.t(), SupportInstallation.t()) :: map()
  def delete(tenant_id, %SupportInstallation{} = installation),
    do: Privacy.erase_installation(tenant_id, installation.app_id, installation.installation_id)

  @doc "True when the installation is blocked (silent shadow-ban)."
  def blocked?(%SupportInstallation{blocked_at: blocked_at}), do: not is_nil(blocked_at)

  defp text(value, max) when is_binary(value),
    do: value |> String.replace(<<0>>, "") |> String.trim() |> String.slice(0, max)

  defp text(_value, _max), do: ""
end
