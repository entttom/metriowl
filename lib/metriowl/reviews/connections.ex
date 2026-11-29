defmodule MetriOwl.Reviews.Connections do
  @moduledoc """
  App Store Connect connections (`/api/connections/create|update|delete|sync`): .p8 upload (≤64 KB) or pasted key,
  PEM markers, team keys need an issuer id, test after save (failure → `last_error`), delete only while unused.
  Results: `{:ok, text}` or `{:error, text, detail}` with `{de, en}` pairs.
  """

  require Ash.Query

  alias MetriOwl.Actor
  alias MetriOwl.Reviews.{App, AppStore, AppStoreConnection, FriendlyError, Records}
  alias MetriOwl.Tenancy

  @max_key_bytes 64 * 1024

  def list(%Actor{} = actor), do: AppStoreConnection |> Ash.Query.sort(name: :asc) |> Ash.read!(Tenancy.opts(actor))

  def apps_by_connection(%Actor{} = actor) do
    App
    |> Ash.Query.filter(not is_nil(connection_id))
    |> Ash.read!(Tenancy.opts(actor))
    |> Enum.group_by(& &1.connection_id)
  end

  defp str(params, key), do: params |> Map.get(key, "") |> to_string() |> String.trim()

  defp valid_pem?(key),
    do: String.contains?(key, "-----BEGIN PRIVATE KEY-----") and String.contains?(key, "-----END PRIVATE KEY-----")

  @doc "`upload` is `nil` or `%{name: filename, content: binary, size: bytes}`."
  def create(%Actor{} = actor, params, upload \\ nil) do
    case create_connection(actor, params, upload) do
      {:ok, text, _id} -> {:ok, text}
      {:error, text, detail, _id} -> {:error, text, detail}
      error -> error
    end
  end

  @doc """
  Like `create/3`, but also returns the id of the stored connection: `{:ok, text, id}`; `{:error, text, detail, id}`
  when the connection was kept although the test failed (Apple unreachable); `{:error, text, detail}` when nothing
  was stored.
  """
  def create_connection(%Actor{} = actor, params, upload \\ nil),
    do: admin_only(actor, fn -> do_create_connection(actor, params, upload) end)

  defp do_create_connection(actor, params, upload) do
    name = str(params, "name")
    key_type = str(params, "keyType") |> then(&if(&1 == "", do: "team", else: &1))
    issuer_id = str(params, "issuerId")
    key_id = str(params, "keyId")

    with :ok <-
           check(
             name == "",
             {"Bitte einen Namen für die App-Store-Verbindung eingeben.",
              "Please enter a name for the App Store connection."}
           ),
         :ok <-
           check(
             key_id == "",
             {"Die Key ID fehlt.", "The key ID is missing."},
             {"Du findest sie in App Store Connect beim API-Key.",
              "You can find it in App Store Connect next to the API key."}
           ),
         :ok <-
           check(
             key_type not in ["team", "individual"],
             {"Der ausgewählte Key-Typ ist ungültig.", "The selected key type is invalid."}
           ),
         :ok <-
           check(
             key_type == "team" and issuer_id == "",
             {"Für einen Team API Key ist die Issuer ID erforderlich.", "A team API key requires the issuer ID."}
           ),
         {:ok, key} <- private_key(str(params, "privateKey"), upload, :create),
         :ok <-
           check(
             key == "",
             {"Es wurde kein privater Schlüssel angegeben.", "No private key was provided."},
             {"Bitte die .p8-Datei hochladen oder den Schlüsseltext einfügen.",
              "Please upload the .p8 file or paste the key text."}
           ),
         :ok <-
           check(
             not valid_pem?(key),
             {"Die .p8-Datei enthält keinen gültigen privaten Schlüssel.",
              "The .p8 file does not contain a valid private key."},
             {"Bitte die unveränderte Schlüsseldatei aus App Store Connect verwenden.",
              "Please use the unmodified key file from App Store Connect."}
           ) do
      connection =
        AppStoreConnection
        |> Ash.Changeset.for_create(:create, %{
          name: name,
          key_type: key_type,
          issuer_id: blank(issuer_id),
          key_id: key_id,
          private_key_encrypted: MetriOwl.Crypto.encrypt_secret(actor.tenant_id, key),
          enabled: true
        })
        |> Ash.create!(Tenancy.opts(actor))

      case AppStore.test_connection(actor.tenant_id, connection.id) do
        {:ok, _} ->
          audit(actor, "appstore.connection_created", connection.id, nil)

          {:ok,
           {"App-Store-Connect-Verbindung wurde gespeichert und erfolgreich getestet.",
            "App Store Connect connection saved and tested successfully."}, connection.id}

        {:error, reason} ->
          {{de, en}, detail} = FriendlyError.explain(reason, :appstore)

          if rejected_credentials?(reason) do
            # Apple refused the key: nothing is kept, so correcting the form and submitting again does not leave a
            # second, broken entry behind. The message itself says so (callers may drop the detail).
            Ash.destroy!(connection, Tenancy.system_opts(actor.tenant_id))

            {:error, {"#{de} Die Verbindung wurde nicht gespeichert.", "#{en} The connection was not saved."}, detail}
          else
            # Apple could not be asked (network, timeout, 5xx, rate limit): the credentials may be fine, so the
            # connection is kept with the error and can be tested again from its page.
            Records.update!(actor.tenant_id, connection, %{last_error: FriendlyError.line(reason, :appstore)})
            audit(actor, "appstore.connection_created", connection.id, nil)

            {:error,
             {"Die Verbindung wurde gespeichert, aber der Verbindungstest ist fehlgeschlagen.",
              "The connection was saved, but the connection test failed."}, detail || {de, en}, connection.id}
          end
      end
    end
  end

  @doc """
  Tests a stored connection again (the "Test again" button): success clears `last_error`, a failure stores the
  friendly error line. `{:ok, text}` or `{:error, text, detail}`.
  """
  def test(%Actor{} = actor, connection_id), do: admin_only(actor, fn -> do_test(actor, connection_id) end)

  defp do_test(actor, connection_id) do
    case get(actor, connection_id) do
      nil ->
        {:error, {"Die App-Store-Verbindung wurde nicht gefunden.", "The App Store connection was not found."}, nil}

      %{enabled: false} = connection ->
        {:error, {"„#{connection.name}“ ist deaktiviert.", "“#{connection.name}” is disabled."},
         {"Aktiviere das Konto, um es zu testen.", "Enable the account to test it."}}

      connection ->
        case AppStore.test_connection(actor.tenant_id, connection.id) do
          {:ok, _} ->
            Records.update!(actor.tenant_id, connection, %{last_error: nil})
            {:ok, {"Der Zugang zu „#{connection.name}“ funktioniert.", "Access to “#{connection.name}” works."}}

          {:error, reason} ->
            {message, detail} = FriendlyError.explain(reason, :appstore)
            Records.update!(actor.tenant_id, connection, %{last_error: FriendlyError.line(reason, :appstore)})
            {:error, message, detail}
        end
    end
  end

  # App Store Connect answers 401/403 for a wrong key, key ID or issuer ID.
  defp rejected_credentials?(reason),
    do: reason |> AppStore.error_text() |> String.match?(~r/App Store Connect (401|403)\b/)

  defp check(condition, text, detail \\ nil)
  defp check(true, text, detail), do: {:error, text, detail}
  defp check(false, _text, _detail), do: :ok

  defp private_key(pasted, nil, _mode), do: {:ok, pasted}
  defp private_key(pasted, %{size: 0}, _mode), do: {:ok, pasted}

  defp private_key(_pasted, %{size: size, name: name, content: content}, mode) do
    p8? = name in [nil, ""] or String.ends_with?(String.downcase(name), ".p8")

    cond do
      mode == :create and size > @max_key_bytes ->
        {:error, {"Die hochgeladene .p8-Datei ist unerwartet groß.", "The uploaded .p8 file is unexpectedly large."},
         {"Apple-.p8-Schlüssel sind nur wenige KB groß. Bitte die richtige Datei auswählen.",
          "Apple .p8 keys are only a few KB in size. Please select the correct file."}}

      size > @max_key_bytes or not p8? ->
        {:error, {"Bitte eine Apple-.p8-Schlüsseldatei auswählen.", "Please select an Apple .p8 key file."}, nil}

      true ->
        {:ok, String.trim(content)}
    end
  end

  def update(%Actor{} = actor, params, upload \\ nil),
    do: admin_only(actor, fn -> do_update(actor, params, upload) end)

  defp do_update(actor, params, upload) do
    connection = get(actor, Map.get(params, "connectionId"))
    name = str(params, "name") |> String.slice(0, 100)
    key_type = str(params, "keyType") |> then(&if(&1 == "", do: "team", else: &1))
    issuer_id = str(params, "issuerId") |> String.slice(0, 200)
    key_id = str(params, "keyId") |> String.slice(0, 200)
    enabled = Map.get(params, "enabled") == "1"

    with :ok <-
           check(
             is_nil(connection),
             {"Die App-Store-Verbindung wurde nicht gefunden.", "The App Store connection was not found."}
           ),
         :ok <-
           check(
             name == "",
             {"Bitte einen Namen für die App-Store-Verbindung eingeben.",
              "Please enter a name for the App Store connection."}
           ),
         :ok <- check(key_id == "", {"Die Key ID fehlt.", "The key ID is missing."}),
         :ok <-
           check(
             key_type not in ["team", "individual"],
             {"Der ausgewählte Key-Typ ist ungültig.", "The selected key type is invalid."}
           ),
         :ok <-
           check(
             key_type == "team" and issuer_id == "",
             {"Für einen Team API Key ist die Issuer ID erforderlich.", "A team API key requires the issuer ID."}
           ),
         {:ok, key} <- private_key(str(params, "privateKey"), upload, :update),
         :ok <-
           check(
             key != "" and not valid_pem?(key),
             {"Der neue Schlüssel ist kein gültiger privater Schlüssel.", "The new key is not a valid private key."},
             {"Bitte die unveränderte .p8-Datei aus App Store Connect verwenden.",
              "Please use the unmodified .p8 file from App Store Connect."}
           ) do
      issuer = if key_type == "individual", do: nil, else: blank(issuer_id)

      changed? =
        key != "" or key_type != connection.key_type or key_id != connection.key_id or issuer != connection.issuer_id

      attrs =
        %{name: name, key_type: key_type, issuer_id: issuer, key_id: key_id, enabled: enabled}
        |> then(
          &if(key != "",
            do: Map.put(&1, :private_key_encrypted, MetriOwl.Crypto.encrypt_secret(actor.tenant_id, key)),
            else: &1
          )
        )
        |> then(&if(changed?, do: Map.put(&1, :last_error, nil), else: &1))

      updated = connection |> Ash.Changeset.for_update(:update, attrs) |> Ash.update!(Tenancy.opts(actor))

      audit(actor, "appstore.connection_updated", connection.id, %{
        name: name,
        keyType: key_type,
        keyId: key_id,
        enabled: enabled,
        credentialsChanged: changed?,
        privateKeyReplaced: key != ""
      })

      cond do
        changed? and enabled ->
          case AppStore.test_connection(actor.tenant_id, connection.id) do
            {:ok, _} ->
              {:ok,
               {"Verbindung „#{name}“ wurde gespeichert und erfolgreich getestet.",
                "Connection “#{name}” was saved and tested successfully."}}

            {:error, reason} ->
              {message, detail} = FriendlyError.explain(reason, :appstore)
              Records.update!(actor.tenant_id, updated, %{last_error: FriendlyError.line(reason, :appstore)})

              {:error,
               {"Die Änderungen wurden gespeichert, aber der Verbindungstest ist fehlgeschlagen.",
                "The changes were saved, but the connection test failed."}, detail || message}
          end

        enabled == connection.enabled ->
          {:ok, {"Verbindung „#{name}“ wurde gespeichert.", "Connection “#{name}” was saved."}}

        enabled ->
          {:ok, {"Verbindung „#{name}“ wurde aktiviert.", "Connection “#{name}” was enabled."}}

        true ->
          {:ok,
           {"Verbindung „#{name}“ wurde deaktiviert. Ihre Apps werden nicht mehr abgefragt.",
            "Connection “#{name}” was disabled. Its apps are no longer polled."}}
      end
    end
  end

  def delete(%Actor{} = actor, connection_id), do: admin_only(actor, fn -> do_delete(actor, connection_id) end)

  defp do_delete(actor, connection_id) do
    connection = get(actor, connection_id)

    if is_nil(connection) do
      {:error, {"Die App-Store-Verbindung wurde nicht gefunden.", "The App Store connection was not found."}, nil}
    else
      id = connection.id
      used = App |> Ash.Query.filter(connection_id == ^id) |> Ash.count!(Tenancy.system_opts(actor.tenant_id))

      if used > 0 do
        {:error,
         {"„#{connection.name}“ wird noch von #{used} App(s) verwendet und kann nicht gelöscht werden.",
          "“#{connection.name}” is still used by #{used} app(s) and cannot be deleted."},
         {"Deaktiviere die Verbindung stattdessen – Apps, Reviews und Antworten bleiben erhalten.",
          "Disable the connection instead – apps, reviews and responses are kept."}}
      else
        Ash.destroy!(connection, Tenancy.opts(actor))
        audit(actor, "appstore.connection_deleted", id, %{name: connection.name, keyId: connection.key_id})

        {:ok,
         {"App-Store-Verbindung „#{connection.name}“ wurde gelöscht.",
          "App Store connection “#{connection.name}” was deleted."}}
      end
    end
  end

  def sync(%Actor{} = actor, connection_id), do: admin_only(actor, fn -> do_sync(actor, connection_id) end)

  defp do_sync(actor, connection_id) do
    connection = get(actor, connection_id)

    cond do
      connection_id in [nil, ""] ->
        {:error, {"Es wurde keine App-Store-Verbindung ausgewählt.", "No App Store connection was selected."}, nil}

      is_nil(connection) ->
        {:error,
         {"Die ausgewählte App-Store-Verbindung wurde nicht gefunden.",
          "The selected App Store connection was not found."}, nil}

      not connection.enabled ->
        {:error, {"„#{connection.name}“ ist deaktiviert.", "“#{connection.name}” is disabled."},
         {"Aktiviere die Verbindung, um Apps zu synchronisieren.", "Enable the connection to sync apps."}}

      true ->
        case AppStore.sync_apps(actor.tenant_id, connection.id, Records.actor_label(actor)) do
          {:ok, _count} ->
            {:ok,
             {"Apps für „#{connection.name}“ wurden synchronisiert.",
              "Apps for “#{connection.name}” were synchronized."}}

          {:error, reason} ->
            {message, detail} = FriendlyError.explain(reason, :appstore)

            Records.update!(actor.tenant_id, get(actor, connection.id), %{
              last_error: FriendlyError.line(reason, :appstore)
            })

            {:error, message, detail}
        end
    end
  end

  @doc "One App Store Connect connection the actor may see (tenant admins only), or nil."
  def fetch(%Actor{} = actor, id), do: get(actor, id)

  # Store accounts are tenant-admin work. The web pages sit in the `tenant_admin` live session; this check keeps
  # the rule when another caller (REST, MCP) reaches the functions.
  defp admin_only(%Actor{} = actor, fun) do
    if Actor.admin?(actor),
      do: fun.(),
      else:
        {:error, {"Nur Admins dürfen Store-Verbindungen verwalten.", "Only admins may manage store connections."}, nil}
  end

  defp get(%Actor{} = actor, id) when is_binary(id) and id != "" do
    Ash.get!(AppStoreConnection, id, Tenancy.opts(actor, error?: false))
  rescue
    _ -> nil
  end

  defp get(_actor, _id), do: nil

  defp audit(actor, event, id, detail) do
    MetriOwl.Audit.log(actor.tenant_id, event,
      entity_type: "app_store_connection",
      entity_id: id,
      user_id: actor.user_id,
      actor: Records.actor_label(actor),
      detail: detail
    )
  end

  defp blank(""), do: nil
  defp blank(value), do: value
end
