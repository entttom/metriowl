defmodule MetriOwl.Reviews.AndroidApps do
  @moduledoc """
  Android-only apps (`src/lib/android-apps.ts`): listed only on Google Play, so they have no App Store Connect
  connection and no Apple app id. Creation runs under an advisory lock so two admins cannot create the same package
  name twice (case-insensitive). `import_discovered/3` adds or maps the apps a Google Play connection lists
  (`MetriOwl.Reviews.GooglePlay.list_apps/2`) under the same lock and rules.
  """

  require Ash.Query
  require Logger

  alias MetriOwl.Actor
  alias MetriOwl.Reviews.{App, GooglePlayConnection, Records, StoreLinks}
  alias MetriOwl.Tenancy
  alias MetriOwl.UserError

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

    with :ok <- admin(actor),
         :ok <- present(name, {"Bitte einen App-Namen eingeben.", "Please enter an app name."}),
         :ok <- validate_package_name(package),
         :ok <-
           present(
             connection_id,
             {"Bitte eine Google-Play-Verbindung auswählen.", "Please select a Google Play connection."}
           ) do
      result =
        MetriOwl.KeyLock.with_lock("android-app:#{tenant_id}", fn ->
          with :ok <- connection_exists(tenant_id, connection_id),
               :ok <- assert_package_available(tenant_id, package) do
            # Written as the actor, so the App policies (tenant admin) apply; notifications are dropped inside the
            # lock transaction like in `import_one/3`.
            App
            |> Ash.Changeset.for_create(:create, %{
              connection_id: nil,
              apple_id: nil,
              name: name,
              bundle_id: nil,
              enabled: true,
              google_play_connection_id: connection_id,
              google_package_name: package,
              google_play_enabled: true
            })
            |> Ash.create(Tenancy.opts(actor, return_notifications?: true))
          end
        end)

      with {:ok, app} <- created(result) do
        MetriOwl.Audit.log(tenant_id, "app.android_created",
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

  # --------------------------------------------------------------------------------------------- discovery

  @doc """
  What importing each discovered Google Play app (`GooglePlay.list_apps/2`) would do in the tenant:
  `:new` (an Android-only app is created), `{:map, app}` (an existing app whose bundle id equals the package name,
  case-insensitive, and that has no package name yet gets it) or `{:taken, app}` (another app already uses the
  package name). Returns the discovered entries with a `:status` key.
  """
  def plan_discovered(tenant_id, discovered) do
    apps = App |> Ash.Query.sort(name: :asc) |> Ash.read!(Tenancy.system_opts(tenant_id))
    plan(apps, discovered)
  end

  @doc """
  The apps a Google Play connection lists (`GooglePlay.list_apps/2`), each with its `:status` from
  `plan_discovered/2` (admin). Returns `{:ok, planned}` or `{:error, %UserError{}}`.
  """
  def discover(%Actor{} = actor, connection_id) do
    tenant_id = actor.tenant_id
    connection_id = connection_id |> to_string() |> String.trim()

    with :ok <- admin(actor),
         :ok <- connection_exists(tenant_id, connection_id),
         {:ok, discovered} <- MetriOwl.Reviews.GooglePlay.list_apps(tenant_id, connection_id) do
      {:ok, plan_discovered(tenant_id, discovered)}
    end
  end

  defp plan(apps, discovered) do
    {planned, _claimed} =
      Enum.map_reduce(discovered, MapSet.new(), fn entry, claimed ->
        lower = String.downcase(entry.package_name)

        taken =
          Enum.find(apps, &(is_binary(&1.google_package_name) and String.downcase(&1.google_package_name) == lower))

        mappable =
          Enum.find(apps, fn app ->
            app.google_package_name in [nil, ""] and is_binary(app.bundle_id) and
              String.downcase(app.bundle_id) == lower and
              not MapSet.member?(claimed, app.id)
          end)

        cond do
          taken -> {Map.put(entry, :status, {:taken, taken}), claimed}
          mappable -> {Map.put(entry, :status, {:map, mappable}), MapSet.put(claimed, mappable.id)}
          true -> {Map.put(entry, :status, :new), claimed}
        end
      end)

    planned
  end

  @doc """
  Imports selected apps of a Google Play connection (admin). `selected` is a list of package names; the display
  names come from a fresh `GooglePlay.list_apps/2` call, so only apps the service account really lists are imported
  and nothing from the client is stored. Per package (see `plan_discovered/2`): creates an Android-only app, maps an
  existing app with the same bundle id, or skips a package name that is already assigned (or not listed).
  Returns `{:ok, %{created: n, mapped: n, skipped: n}}` or `{:error, %UserError{}}`.
  """
  def import_discovered(%Actor{} = actor, connection_id, selected) when is_list(selected) do
    tenant_id = actor.tenant_id
    connection_id = connection_id |> to_string() |> String.trim()

    selected =
      selected
      |> Enum.filter(&is_binary/1)
      |> Enum.map(&normalize_package_name/1)
      |> Enum.reject(&(&1 == ""))
      |> Enum.uniq_by(&String.downcase/1)
      |> Enum.take(5000)

    with :ok <- admin(actor),
         :ok <-
           present(
             connection_id,
             {"Bitte eine Google-Play-Verbindung auswählen.", "Please select a Google Play connection."}
           ),
         :ok <-
           if(selected == [],
             do: {:error, UserError.new("Bitte mindestens eine App auswählen.", "Please select at least one app.")},
             else: :ok
           ),
         :ok <- connection_exists(tenant_id, connection_id),
         {:ok, discovered} <- MetriOwl.Reviews.GooglePlay.list_apps(tenant_id, connection_id) do
      wanted = MapSet.new(selected, &String.downcase/1)
      chosen = Enum.filter(discovered, &MapSet.member?(wanted, String.downcase(&1.package_name)))
      unlisted = length(selected) - length(chosen)

      result =
        MetriOwl.KeyLock.with_lock("android-app:#{tenant_id}", fn ->
          with :ok <- connection_exists(tenant_id, connection_id) do
            done =
              tenant_id
              |> plan_discovered(chosen)
              |> Enum.map(&import_one(actor, connection_id, &1))

            {:ok, done}
          end
        end)

      case result do
        {:ok, done} ->
          Enum.each(done, &audit_import(actor, connection_id, &1))

          {:ok,
           %{
             created: Enum.count(done, &match?({:created, _}, &1)),
             mapped: Enum.count(done, &match?({:mapped, _}, &1)),
             skipped: Enum.count(done, &(&1 == :skipped)) + unlisted
           }}

        {:error, %UserError{}} = error ->
          error

        # A write that fails in the database rolls back the whole lock transaction (Ash rolls back the outer
        # transaction), so `with_lock` returns the Ash error instead of `{:ok, done}`: nothing was imported.
        {:error, other} ->
          Logger.warning("[android_apps] Google Play import rolled back: #{error_class(other)}")

          {:error,
           UserError.new(
             "Die Apps konnten nicht angelegt werden. Es wurde nichts geändert. Bitte erneut versuchen.",
             "The apps could not be added. Nothing was changed. Please try again."
           )}
      end
    end
  end

  defp created({:ok, %App{} = app, _notifications}), do: {:ok, app}
  defp created({:error, %UserError{}} = error), do: error

  defp created({:error, other}) do
    Logger.warning("[android_apps] Android app not created: #{error_class(other)}")

    {:error,
     UserError.new(
       "Die App konnte nicht angelegt werden. Bitte erneut versuchen.",
       "The app could not be added. Please try again."
     )}
  end

  defp error_class(%{__struct__: module}), do: inspect(module)
  defp error_class(other) when is_atom(other), do: inspect(other)
  defp error_class(_other), do: "unknown"

  defp admin(actor) do
    if Actor.admin?(actor),
      do: :ok,
      else:
        {:error,
         UserError.new(
           "Nur Admins dürfen Apps von Google Play hinzufügen.",
           "Only admins may add apps from Google Play."
         )}
  end

  # Writes run as the actor, so the App policies (tenant admin) apply as well.
  defp import_one(actor, connection_id, %{status: :new} = entry) do
    attrs = %{
      connection_id: nil,
      apple_id: nil,
      name: entry.display_name |> String.trim() |> String.slice(0, 100),
      bundle_id: nil,
      enabled: true,
      google_play_connection_id: connection_id,
      google_package_name: entry.package_name,
      google_play_enabled: true
    }

    with :ok <- validate_package_name(entry.package_name),
         {:ok, app, _notifications} <-
           App
           |> Ash.Changeset.for_create(:create, attrs)
           |> Ash.create(Tenancy.opts(actor, return_notifications?: true)) do
      {:created, app}
    else
      _ -> :skipped
    end
  end

  defp import_one(actor, connection_id, %{status: {:map, app}} = entry) do
    attrs = %{
      google_package_name: entry.package_name,
      google_play_connection_id: connection_id,
      google_play_enabled: true
    }

    case app
         |> Ash.Changeset.for_update(:update, attrs)
         |> Ash.update(Tenancy.opts(actor, return_notifications?: true)) do
      {:ok, app, _notifications} -> {:mapped, app}
      _ -> :skipped
    end
  end

  defp import_one(_actor, _connection_id, _entry), do: :skipped

  defp audit_import(actor, connection_id, {kind, app}) when kind in [:created, :mapped] do
    MetriOwl.Audit.log(
      actor.tenant_id,
      if(kind == :created, do: "app.android_imported", else: "app.google_play_mapped"),
      entity_type: "app",
      entity_id: app.id,
      user_id: actor.user_id,
      actor: Records.actor_label(actor),
      detail: %{name: app.name, packageName: app.google_package_name, googleConnectionId: connection_id}
    )
  end

  defp audit_import(_actor, _connection_id, _skipped), do: :ok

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
