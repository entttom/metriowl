defmodule MetriOwl.Sales.Preferences do
  @moduledoc """
  Target currency of converted amounts (`MetriOwl.Sales.SalesPreference`): a team default set by admins and an
  optional personal choice. `target_currency/1` = personal choice, else team default, else `"EUR"`.

  Results of the writers are `{:ok, currency | nil}` or `{:error, %MetriOwl.UserError{}}`. Audit:
  `sales.target_currency_updated` (team default only; a personal choice is not audited).
  """

  require Ash.Query

  alias MetriOwl.{Actor, Audit, Tenancy, UserError}
  alias MetriOwl.Sales.{FX, SalesPreference}

  @fallback "EUR"

  @doc "The currency used when nothing is set."
  def fallback, do: @fallback

  @doc "Currencies that can be chosen (those with exchange rates)."
  @spec currencies() :: [String.t()]
  def currencies, do: FX.currencies() |> Enum.uniq() |> Enum.sort()

  @doc "The team default (`nil` when unset)."
  @spec team_currency(Actor.t()) :: String.t() | nil
  def team_currency(%Actor{tenant_id: tenant_id} = actor) when is_binary(tenant_id) do
    case row(actor, nil) do
      %{target_currency: code} -> code
      nil -> nil
    end
  end

  def team_currency(_actor), do: nil

  @doc "The personal choice of the actor's user (`nil` when unset or without a user; API credentials: their user's)."
  @spec personal_currency(Actor.t()) :: String.t() | nil
  def personal_currency(%Actor{kind: kind, user_id: user_id, tenant_id: tenant_id} = actor)
      when kind in [:user, :api_token] and is_binary(user_id) and is_binary(tenant_id) do
    case row(actor, user_id) do
      %{target_currency: code} -> code
      nil -> nil
    end
  end

  def personal_currency(_actor), do: nil

  @doc "The currency converted amounts are shown in for the actor."
  @spec target_currency(Actor.t()) :: String.t()
  def target_currency(actor), do: personal_currency(actor) || team_currency(actor) || @fallback

  @doc "Sets the team default (admins). `nil`/blank removes it."
  @spec set_team_currency(Actor.t(), String.t() | nil) :: {:ok, String.t() | nil} | {:error, UserError.t()}
  def set_team_currency(%Actor{} = actor, code) do
    with true <- Actor.admin?(actor) || {:error, forbidden()},
         {:ok, code} <- validate(code),
         {:ok, saved} <- save(actor, nil, code) do
      Audit.log(actor.tenant_id, "sales.target_currency_updated",
        entity_type: "sales_preference",
        entity_id: "team",
        actor: actor,
        detail: %{currency: saved}
      )

      {:ok, saved}
    end
  end

  @doc "Sets the personal choice of the actor's user. `nil`/blank falls back to the team default."
  @spec set_personal_currency(Actor.t(), String.t() | nil) :: {:ok, String.t() | nil} | {:error, UserError.t()}
  def set_personal_currency(%Actor{kind: kind, user_id: user_id} = actor, code)
      when kind in [:user, :api_token] and is_binary(user_id) do
    with {:ok, code} <- validate(code), do: save(actor, user_id, code)
  end

  def set_personal_currency(_actor, _code), do: {:error, forbidden()}

  # ------------------------------------------------------------------------------------------------ internals

  defp row(actor, nil) do
    SalesPreference |> Ash.Query.filter(is_nil(user_id)) |> Ash.read!(Tenancy.opts(actor)) |> List.first()
  end

  defp row(actor, user_id) do
    SalesPreference |> Ash.Query.filter(user_id == ^user_id) |> Ash.read!(Tenancy.opts(actor)) |> List.first()
  end

  defp validate(code) when code in [nil, ""], do: {:ok, nil}

  defp validate(code) when is_binary(code) do
    code = code |> String.trim() |> String.upcase()

    if code in currencies(),
      do: {:ok, code},
      else: {:error, UserError.new("Diese Währung ist nicht verfügbar.", "This currency is not available.")}
  end

  defp validate(_), do: {:error, UserError.new("Diese Währung ist nicht verfügbar.", "This currency is not available.")}

  defp save(actor, user_id, nil) do
    case row(actor, user_id) do
      nil -> {:ok, nil}
      existing -> existing |> Ash.destroy(Tenancy.opts(actor)) |> then(&result(&1, nil))
    end
  end

  defp save(actor, user_id, code) do
    case row(actor, user_id) do
      nil ->
        SalesPreference
        |> Ash.Changeset.for_create(:create, %{user_id: user_id, target_currency: code})
        |> Ash.create(Tenancy.opts(actor))
        |> result(code)

      existing ->
        existing
        |> Ash.Changeset.for_update(:update, %{target_currency: code})
        |> Ash.update(Tenancy.opts(actor))
        |> result(code)
    end
  end

  defp result(:ok, code), do: {:ok, code}
  defp result({:ok, _row}, code), do: {:ok, code}
  defp result({:error, %Ash.Error.Forbidden{}}, _code), do: {:error, forbidden()}

  defp result({:error, _}, _code),
    do: {:error, UserError.new("Die Einstellung konnte nicht gespeichert werden.", "The setting could not be saved.")}

  defp forbidden, do: UserError.new("Für diese Aktion fehlt die Berechtigung.", "You are not allowed to do this.")
end
