defmodule ReviewRelay.Reviews.AndroidApps do
  @moduledoc """
  Android-only apps (`src/lib/android-apps.ts`): listed only on Google Play, so they have no App Store Connect
  connection and no Apple app id. Creation runs under an advisory lock so two admins cannot create the same package
  name twice (case-insensitive).
  """

  require Ash.Query

  alias ReviewRelay.Actor
  alias ReviewRelay.Reviews.{App, GooglePlayConnection, Records, StoreLinks}
  alias ReviewRelay.Tenancy
  alias ReviewRelay.UserError

  def normalize_package_name(value), do: value |> to_string() |> String.trim()

  @doc "`:ok` or `{:error, %UserError{}}` for a package name."
  def validate_package_name("") do
    {:error,
     UserError.new(
       "Bitte einen Package-Namen eingeben. Format: com.example.app",
       "Please enter a package name. Format: com.example.app"
     )}
  end

  def validate_package_name(name) do
    if String.length(name) > 150 or not Regex.match?(StoreLinks.google_package_name_pattern(), name) do
      {:error,
       UserError.new(
         "Der Package-Name ist ungültig. Mindestens zwei Segmente, jedes beginnt mit einem Buchstaben, z. B. com.example.app.",
         "The package name is invalid. At least two segments, each starting with a letter, e.g. com.example.app."
       )}
    else
      :ok
    end
  end

  @doc "`:ok` or `{:error, %UserError{}}` when another app already uses the package name (case-insensitive)."
  def assert_package_available(tenant_id, name, except_app_id \\ nil) do
    lower = String.downcase(name)
    except = except_app_id || ""

    App
    |> Ash.Query.filter(not is_nil(google_package_name) and id != ^except)
    |> Ash.read!(Tenancy.system_opts(tenant_id))
    |> Enum.find(&(String.downcase(&1.google_package_name) == lower))
    |> case do
      nil ->
        :ok

      other ->
        {:error,
         UserError.new(
           "Der Package-Name #{name} ist bereits der App „#{other.name}“ zugeordnet.",
           "The package name #{name} is already assigned to the app “#{other.name}”."
         )}
    end
  end

  @doc "Creates an Android-only app (admin). Params: name, packageName, googleConnectionId. Returns `{:ok, app}`."
  def create(%Actor{} = actor, params) do
    tenant_id = actor.tenant_id
    name = params |> Map.get("name", "") |> to_string() |> String.trim() |> String.slice(0, 100)
    package = params |> Map.get("packageName", "") |> normalize_package_name()
    connection_id = params |> Map.get("googleConnectionId", "") |> to_string() |> String.trim()

    with :ok <- present(name, {"Bitte einen App-Namen eingeben.", "Please enter an app name."}),
         :ok <- validate_package_name(package),
         :ok <-
           present(
             connection_id,
             {"Bitte eine Google-Play-Verbindung auswählen.", "Please select a Google Play connection."}
           ) do
      result =
        ReviewRelay.KeyLock.with_lock("android-app:#{tenant_id}", fn ->
          with :ok <- connection_exists(tenant_id, connection_id),
               :ok <- assert_package_available(tenant_id, package) do
            {:ok,
             Records.create!(tenant_id, App, %{
               connection_id: nil,
               apple_id: nil,
               name: name,
               bundle_id: nil,
               enabled: true,
               google_play_connection_id: connection_id,
               google_package_name: package,
               google_play_enabled: true
             })}
          end
        end)

      with {:ok, app} <- result do
        ReviewRelay.Audit.log(tenant_id, "app.android_created",
          entity_type: "app",
          entity_id: app.id,
          user_id: actor.user_id,
          actor: Records.actor_label(actor),
          detail: %{name: name, packageName: package, googleConnectionId: connection_id}
        )

        {:ok, app}
      end
    end
  end

  defp present("", {de, en}), do: {:error, UserError.new(de, en)}
  defp present(_value, _text), do: :ok

  defp connection_exists(tenant_id, id) do
    case Ash.get(GooglePlayConnection, id, Tenancy.system_opts(tenant_id, error?: false)) do
      {:ok, %GooglePlayConnection{}} ->
        :ok

      _ ->
        {:error,
         UserError.new(
           "Die ausgewählte Google-Play-Verbindung existiert nicht mehr.",
           "The selected Google Play connection no longer exists."
         )}
    end
  end
end
