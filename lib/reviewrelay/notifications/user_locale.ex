defmodule ReviewRelay.Notifications.UserLocale do
  @moduledoc """
  The language background notifications are written in, per user (German or English).

  The UI language is a browser cookie (`reviewrelay_locale`); background producers (sales alerts, sales reports) have
  no request, so the last UI language a signed-in user used is remembered here: `ReviewRelayWeb.Plugs.NotificationLocale`
  calls `remember/3` once per session and language change. Without a schema change it is stored as the personal
  onboarding flag `notification_locale_en` (row present = English, absent = German, the product default).

  Producers read all English users of a tenant once per pass with `english_users/1` and pick the text with `for_user/2`.
  """

  require Ash.Query
  require Logger

  alias ReviewRelay.Settings.OnboardingFlag
  alias ReviewRelay.Tenancy

  @flag "notification_locale_en"

  @doc "Stores `locale` (\"en\" or anything else = German) as the notification language of the user."
  @spec remember(String.t(), String.t(), String.t()) :: :ok
  def remember(tenant_id, user_id, locale) when is_binary(tenant_id) and is_binary(user_id) do
    opts = Tenancy.system_opts(tenant_id)

    existing =
      OnboardingFlag
      |> Ash.Query.filter(user_id == ^user_id and flag == @flag)
      |> Ash.read!(opts)

    case {locale, existing} do
      {"en", []} -> Ash.create!(OnboardingFlag, %{user_id: user_id, flag: @flag}, opts)
      {"en", _} -> :ok
      {_de, rows} -> Enum.each(rows, &Ash.destroy!(&1, opts))
    end

    :ok
  rescue
    error ->
      Logger.warning("[notifications:locale:#{tenant_id}] could not store the language: #{inspect(error.__struct__)}")
      :ok
  end

  @doc "User ids of the tenant whose notification language is English."
  @spec english_users(String.t()) :: MapSet.t(String.t())
  def english_users(tenant_id) when is_binary(tenant_id) do
    OnboardingFlag
    |> Ash.Query.filter(flag == @flag and not is_nil(user_id))
    |> Ash.Query.select([:user_id])
    |> Ash.read!(Tenancy.system_opts(tenant_id))
    |> MapSet.new(& &1.user_id)
  end

  @doc ~s(`"en"` or `"de"` for a user id, given the set from `english_users/1`.)
  @spec for_user(MapSet.t(String.t()), String.t()) :: String.t()
  def for_user(english, user_id), do: if(MapSet.member?(english, user_id), do: "en", else: "de")

  @doc "Language of one user."
  @spec get(String.t(), String.t()) :: String.t()
  def get(tenant_id, user_id), do: for_user(english_users(tenant_id), user_id)
end
