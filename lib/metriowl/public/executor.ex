defmodule MetriOwl.Public.Executor do
  @moduledoc """
  Runs a `MetriOwl.Public.Operation` for an actor, shared by REST and MCP: permission and role check, input
  validation, paging, the call itself and the mapping of results and errors to a neutral answer.

  Returns one of

    * `{:ok, status, body}` – `body` is `%{data: …}` (plus `nextCursor`, `truncated` for lists)
    * `{:file, content_type, filename, binary}`
    * `{:error, status, code, detail, extra}` – `detail` already in the caller's language

  Missing permissions answer 403 `missing_permission` (or `permission_disabled` when every missing permission was
  switched off by the admin) with `requiredPermissions` and `missingPermissions`.
  """

  require Logger

  alias MetriOwl.{Actor, UserError}
  alias MetriOwl.Auth.Permissions
  alias MetriOwl.Public.{APIJSON, Operation, Schema}

  @default_limit 50
  @max_limit 200

  @doc "Permissions of `op` the actor does not have effectively, with the error code to answer."
  def missing(%Operation{permissions: required}, %Actor{} = actor) do
    missing = Enum.reject(required, &Actor.permitted?(actor, &1))

    code =
      if missing != [] and Enum.all?(missing, &(Map.get(actor.denied, &1) == :permission_disabled)),
        do: "permission_disabled",
        else: "missing_permission"

    {missing, code}
  end

  def run(%Operation{} = op, %Actor{} = actor, input, locale \\ "en") do
    {missing, code} = missing(op, actor)

    cond do
      missing != [] ->
        {:error, 403, code, permission_text(missing, code, locale),
         %{requiredPermissions: op.permissions, missingPermissions: missing}}

      not Permissions.role_at_least?(actor.role || "", op.min_role) ->
        {:error, 403, "forbidden", role_text(op.min_role, locale), %{}}

      true ->
        validated(op, actor, input, locale)
    end
  end

  defp validated(op, actor, input, locale) do
    {paging, input} = Map.split(Schema.stringify(input || %{}), ["limit", "cursor"])

    case Schema.validate(op.input, input) do
      {:ok, clean} ->
        case paging(op, paging) do
          {:ok, offset, limit} -> call(op, actor, clean, offset, limit, paging, locale)
          {:error, :cursor} -> {:error, 400, "invalid_cursor", tr(locale, "Ungültiger Cursor.", "Invalid cursor."), %{}}
        end

      {:error, fields} ->
        {:error, 422, "validation_failed", tr(locale, "Die Eingabe ist ungültig.", "The input is invalid."),
         %{fields: fields}}
    end
  end

  defp paging(%Operation{paginated?: false}, _), do: {:ok, 0, nil}

  defp paging(%Operation{name: name}, paging) do
    limit =
      case paging["limit"] do
        nil ->
          @default_limit

        n when is_integer(n) ->
          n

        text ->
          text
          |> to_string()
          |> Integer.parse()
          |> then(fn
            {n, _} -> n
            :error -> @default_limit
          end)
      end
      |> max(1)
      |> min(@max_limit)

    case paging["cursor"] do
      nil -> {:ok, 0, limit}
      "" -> {:ok, 0, limit}
      cursor -> with {:ok, offset} <- decode_cursor(cursor, name), do: {:ok, offset, limit}
    end
  end

  defp call(op, actor, input, offset, limit, paging, locale) do
    # Operations that page themselves get limit and cursor in the input.
    input = if op.paginated?, do: Map.merge(input, %{"limit" => limit, "cursor" => paging["cursor"]}), else: input

    case op.run.(actor, input) do
      {:ok, value} when op.paginated? and is_list(value) -> page(op, value, offset, limit)
      {:ok, value} -> {:ok, 200, %{data: APIJSON.clean(value)}}
      {:accepted, value} -> {:ok, 202, %{data: APIJSON.clean(value)}}
      {:created, value} -> {:ok, 201, %{data: APIJSON.clean(value)}}
      {:page, items, next} -> {:ok, 200, %{data: APIJSON.clean(items), nextCursor: next}}
      {:file, type, filename, body} -> {:file, type, filename, body}
      :ok -> {:ok, 200, %{data: %{ok: true}}}
      {:error, reason} -> error(reason, locale)
      other -> error(other, locale)
    end
  rescue
    error in UserError ->
      {:error, 422, "unprocessable", UserError.localized(error, locale), %{}}

    error in Ash.Error.Forbidden ->
      _ = error
      {:error, 403, "forbidden", tr(locale, "Keine Berechtigung.", "Forbidden."), %{}}

    error in Ash.Error.Invalid ->
      if not_found?(error),
        do: {:error, 404, "not_found", tr(locale, "Nicht gefunden.", "Not found."), %{}},
        else:
          {:error, 422, "validation_failed", tr(locale, "Die Eingabe ist ungültig.", "The input is invalid."),
           %{fields: ash_fields(error)}}

    error ->
      Logger.error("[api] operation #{op.name} failed: #{error |> Exception.message() |> String.slice(0, 500)}")

      {:error, 500, "internal_error", tr(locale, "Interner Fehler.", "Internal error."), %{}}
  end

  defp page(op, list, offset, limit) do
    items = list |> Enum.drop(offset) |> Enum.take(limit)
    next = if length(list) > offset + limit, do: encode_cursor(offset + limit, op.name)
    {:ok, 200, %{data: APIJSON.clean(items), nextCursor: next}}
  end

  @doc "Maps an operation error to `{:error, status, code, detail, extra}`."
  def error(%UserError{} = e, locale), do: {:error, 422, "unprocessable", UserError.localized(e, locale), %{}}
  def error(:not_found, locale), do: {:error, 404, "not_found", tr(locale, "Nicht gefunden.", "Not found."), %{}}
  def error(:forbidden, locale), do: {:error, 403, "forbidden", tr(locale, "Keine Berechtigung.", "Forbidden."), %{}}
  def error({:forbidden, %UserError{} = e}, locale), do: {:error, 403, "forbidden", UserError.localized(e, locale), %{}}

  def error({:status, status, code, %UserError{} = e}, locale),
    do: {:error, status, code, UserError.localized(e, locale), %{}}

  def error({:status, status, code, %UserError{} = e, extra}, locale),
    do: {:error, status, code, UserError.localized(e, locale), APIJSON.clean(extra)}

  def error({:validation, fields}, locale) when is_map(fields),
    do:
      {:error, 422, "validation_failed", tr(locale, "Die Eingabe ist ungültig.", "The input is invalid."),
       %{fields: fields}}

  def error({%UserError{} = e, _detail}, locale), do: error(e, locale)
  def error(%Ash.Error.Forbidden{}, locale), do: error(:forbidden, locale)

  def error(%Ash.Error.Invalid{} = e, locale) do
    if not_found?(e), do: error(:not_found, locale), else: error({:validation, ash_fields(e)}, locale)
  end

  def error(other, locale) do
    Logger.warning("[api] unexpected operation error: #{inspect(other) |> String.slice(0, 300)}")
    {:error, 422, "unprocessable", tr(locale, "Die Aktion ist fehlgeschlagen.", "The action failed."), %{}}
  end

  defp not_found?(%Ash.Error.Invalid{errors: errors}),
    do: Enum.any?(errors, &match?(%Ash.Error.Query.NotFound{}, &1))

  defp ash_fields(%Ash.Error.Invalid{errors: errors}) do
    Enum.reduce(errors, %{}, fn e, acc ->
      field = Map.get(e, :field) || Map.get(e, :fields) |> List.wrap() |> List.first() || "input"
      Map.put(acc, APIJSON.camel(field), "is invalid")
    end)
  end

  @doc "Opaque cursor for offset paging, bound to the operation."
  def encode_cursor(offset, name), do: Base.url_encode64(Jason.encode!(%{o: offset, n: name}), padding: false)

  def decode_cursor(cursor, name) when is_binary(cursor) do
    with {:ok, json} <- Base.url_decode64(cursor, padding: false),
         {:ok, %{"o" => o, "n" => ^name}} when is_integer(o) and o >= 0 <- Jason.decode(json) do
      {:ok, o}
    else
      _ -> {:error, :cursor}
    end
  end

  def decode_cursor(_, _), do: {:error, :cursor}

  defp permission_text(missing, "permission_disabled", locale),
    do:
      tr(
        locale,
        "Der Admin hat diese Berechtigung ausgeschaltet: #{Enum.join(missing, ", ")}.",
        "The admin switched off this permission: #{Enum.join(missing, ", ")}."
      )

  defp permission_text(missing, _, locale),
    do:
      tr(
        locale,
        "Fehlende Berechtigung: #{Enum.join(missing, ", ")}.",
        "Missing permission: #{Enum.join(missing, ", ")}."
      )

  defp role_text(role, locale),
    do: tr(locale, "Dafür ist die Rolle #{role} nötig.", "This needs the #{role} role.")

  defp tr("de", de, _en), do: de
  defp tr(_, _de, en), do: en
end
