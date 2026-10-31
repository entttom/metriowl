defmodule ReviewRelay.Auth.ServerAdmins do
  @moduledoc "Lookups of server administrators (`findServerAdminByEmail`/`ById`, `serverSetupRequired`)."

  require Ash.Query
  alias ReviewRelay.Control.ServerAdmin

  @system [actor: ReviewRelay.Actor.system()]

  @doc "True until the first server administrator exists (then /setup is closed)."
  def setup_required? do
    not (ServerAdmin |> Ash.Query.limit(1) |> Ash.exists?(@system))
  rescue
    _ -> false
  end

  def get(id) when is_binary(id) do
    case Ash.get(ServerAdmin, id, Keyword.put(@system, :not_found_error?, false)) do
      {:ok, admin} -> admin
      _ -> nil
    end
  end

  def get(_), do: nil

  def find_by_email(email) when is_binary(email) do
    email = email |> String.trim() |> String.downcase()

    ServerAdmin
    |> Ash.Query.filter(email == ^email)
    |> Ash.read_one(@system)
    |> case do
      {:ok, admin} -> admin
      _ -> nil
    end
  end

  def record_login(%ServerAdmin{} = admin) do
    admin
    |> Ash.Changeset.for_update(:record_login, %{last_login_at: DateTime.utc_now()})
    |> Ash.update(@system)
  end
end
