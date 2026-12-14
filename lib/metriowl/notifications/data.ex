defmodule MetriOwl.Notifications.Data do
  @moduledoc """
  Reads and system writes of rows owned by other areas (users, apps, reviews, drafts) that the notification and
  Telegram code needs. Kept in one place so the background code does not spread knowledge of foreign resources.
  Everything here runs as the system actor of the tenant.
  """

  require Ash.Query
  alias MetriOwl.Accounts.{User, UserAppAccess}
  alias MetriOwl.Reviews.{App, Review, ReviewDraft}
  alias MetriOwl.Tenancy

  def opts(tenant_id), do: Tenancy.system_opts(tenant_id)

  def get(resource, tenant_id, id) when (is_binary(id) and id != "") or is_integer(id) do
    case Ash.get(resource, id, Keyword.put(opts(tenant_id), :not_found_error?, false)) do
      {:ok, record} -> record
      _ -> nil
    end
  end

  def get(_resource, _tenant_id, _id), do: nil

  def user(tenant_id, id), do: get(User, tenant_id, id)
  def app(tenant_id, id), do: get(App, tenant_id, id)

  @doc "Apps the actor may access (App policies), by name."
  def apps_for(%MetriOwl.Actor{} = actor),
    do: App |> Ash.Query.sort(name: :asc) |> Ash.read!(Tenancy.opts(actor))

  def review(tenant_id, id), do: get(Review, tenant_id, id)
  def draft(tenant_id, id), do: get(ReviewDraft, tenant_id, id)

  @doc "Id of the newest draft of a review created by the user, or nil (draft-ready push to devices)."
  def latest_draft_id(tenant_id, review_id, user_id) do
    ReviewDraft
    |> Ash.Query.filter(review_id == ^review_id and created_by_user_id == ^user_id)
    |> Ash.Query.sort(created_at: :desc)
    |> Ash.Query.limit(1)
    |> Ash.read!(opts(tenant_id))
    |> case do
      [draft] -> draft.id
      [] -> nil
    end
  end

  @doc "Re-reads a record (or returns nil when given nil)."
  def reload(_tenant_id, nil), do: nil
  def reload(tenant_id, %resource{id: id}), do: get(resource, tenant_id, id)

  @doc "All users of the tenant."
  def users(tenant_id), do: Ash.read!(User, opts(tenant_id))

  @doc "Enabled users who can access the app (`usersForApp`)."
  def users_for_app(tenant_id, app_id) do
    users = User |> Ash.Query.filter(enabled == true) |> Ash.read!(opts(tenant_id))

    restricted_ids =
      if Enum.all?(users, &(&1.role == "admin" or &1.access_all_apps)) do
        MapSet.new()
      else
        UserAppAccess
        |> Ash.Query.filter(app_id == ^app_id)
        |> Ash.read!(opts(tenant_id))
        |> MapSet.new(& &1.user_id)
      end

    Enum.filter(users, &(&1.role == "admin" or &1.access_all_apps or MapSet.member?(restricted_ids, &1.id)))
  end

  def admins_for_app(tenant_id, app_id), do: tenant_id |> users_for_app(app_id) |> Enum.filter(&(&1.role == "admin"))

  @doc "User linked to a Telegram user id."
  def user_by_telegram_id(_tenant_id, nil), do: nil
  def user_by_telegram_id(_tenant_id, ""), do: nil

  def user_by_telegram_id(tenant_id, telegram_id) do
    telegram_id = to_string(telegram_id)

    User
    |> Ash.Query.filter(telegram_user_id == ^telegram_id)
    |> Ash.Query.limit(1)
    |> Ash.read_one!(opts(tenant_id))
  end

  def any_user?(tenant_id), do: User |> Ash.Query.limit(1) |> Ash.read!(opts(tenant_id)) != []

  @doc "Updates a row of any resource as the system (generic `:update` action)."
  def update!(tenant_id, record, attrs) do
    record |> Ash.Changeset.for_update(:update, attrs) |> Ash.update!(opts(tenant_id))
  end

  def create!(tenant_id, resource, attrs) do
    resource |> Ash.Changeset.for_create(:create, attrs) |> Ash.create!(opts(tenant_id))
  end

  def now, do: DateTime.utc_now()
end
