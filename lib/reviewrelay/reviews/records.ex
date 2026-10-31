defmodule ReviewRelay.Reviews.Records do
  @moduledoc """
  Small data helpers shared by the Reviews domain modules: loading reviews/apps for an actor (policies filter by app
  access), optimistic-lock updates on `reviews.edit_version` and plain system writes.
  """

  require Ash.Query

  alias ReviewRelay.Actor
  alias ReviewRelay.Reviews.{App, Review}
  alias ReviewRelay.Tenancy

  @doc "UTC now with microseconds (all `*_at` columns are utc_datetime_usec)."
  def now, do: DateTime.utc_now()

  @doc "Loads a review the actor may read (app access via policies). `{:ok, review}` or `{:error, :not_found}`."
  def review_for(%Actor{} = actor, review_id) when is_binary(review_id) and review_id != "" do
    case Ash.get(Review, review_id, Tenancy.opts(actor, error?: false)) do
      {:ok, %Review{} = review} -> {:ok, review}
      _ -> {:error, :not_found}
    end
  rescue
    _ -> {:error, :not_found}
  end

  def review_for(_actor, _id), do: {:error, :not_found}

  @doc "Review plus its app for the actor (both must be readable)."
  def review_and_app(%Actor{} = actor, review_id) do
    with {:ok, review} <- review_for(actor, review_id),
         {:ok, app} <- app_for(actor, review.app_id) do
      {:ok, review, app}
    end
  end

  def app_for(%Actor{} = actor, app_id) when is_binary(app_id) do
    case Ash.get(App, app_id, Tenancy.opts(actor, error?: false)) do
      {:ok, %App{} = app} -> {:ok, app}
      _ -> {:error, :not_found}
    end
  rescue
    _ -> {:error, :not_found}
  end

  def app_for(_actor, _app_id), do: {:error, :not_found}

  @doc "Review by id as the system (nil when missing)."
  def get_review(tenant_id, review_id) do
    Ash.get!(Review, review_id, Tenancy.system_opts(tenant_id, error?: false))
  rescue
    _ -> nil
  end

  def get_app(tenant_id, app_id) when is_binary(app_id) do
    Ash.get!(App, app_id, Tenancy.system_opts(tenant_id, error?: false))
  rescue
    _ -> nil
  end

  def get_app(_tenant_id, _app_id), do: nil

  @doc """
  Optimistic lock: `UPDATE reviews SET edit_version = expected + 1, … WHERE id = ? AND edit_version = expected`.
  Returns `{:ok, review}` or `:conflict` when the version changed meanwhile.
  """
  def claim_version(tenant_id, review_id, expected, changes \\ %{}) when is_integer(expected) do
    attrs = changes |> Map.new() |> Map.put(:edit_version, expected + 1)

    Review
    |> Ash.Query.filter(id == ^review_id and edit_version == ^expected)
    |> Ash.bulk_update(
      :update,
      attrs,
      Tenancy.system_opts(tenant_id,
        strategy: [:atomic, :stream],
        return_records?: true,
        return_errors?: true,
        return_notifications?: true
      )
    )
    |> case do
      %Ash.BulkResult{status: :success, records: [review]} -> {:ok, review}
      _ -> :conflict
    end
  end

  @doc "Increments `edit_version` unconditionally (notes, inbox decisions) together with `changes`."
  def bump_version(tenant_id, review_id, changes \\ %{}) do
    Review
    |> Ash.Query.filter(id == ^review_id)
    |> Ash.bulk_update(
      :update,
      Map.new(changes),
      Tenancy.system_opts(tenant_id,
        strategy: [:atomic],
        atomic_update: %{edit_version: Ash.Expr.expr(edit_version + 1)},
        return_records?: true,
        return_errors?: true,
        return_notifications?: true
      )
    )
    |> case do
      %Ash.BulkResult{status: :success, records: [review]} -> {:ok, review}
      other -> {:error, other}
    end
  end

  @doc "Plain update of a review as the system (the DB trigger bumps edit_version for status/assignment changes)."
  def update_review!(tenant_id, %Review{} = review, attrs), do: update!(tenant_id, review, attrs)

  @doc "Creates a row of `resource` as the system."
  def create!(tenant_id, resource, attrs) do
    # Notifications are discarded: these resources have no notifiers and the writes often run inside transactions.
    {record, _notifications} =
      resource
      |> Ash.Changeset.for_create(:create, Map.new(attrs))
      |> Ash.create!(Tenancy.system_opts(tenant_id, return_notifications?: true))

    record
  end

  def update!(tenant_id, record, attrs) do
    {record, _notifications} =
      record
      |> Ash.Changeset.for_update(:update, Map.new(attrs))
      |> Ash.update!(Tenancy.system_opts(tenant_id, return_notifications?: true))

    record
  end

  @doc "Actor label for audit rows (`web:<username>` like the Node.js version)."
  def actor_label(%Actor{kind: :user, user: %{username: username}}), do: "web:#{username}"
  def actor_label(%Actor{} = actor), do: Actor.audit_label(actor)
  def actor_label(label) when is_binary(label), do: label
  def actor_label(_), do: "system"

  @doc "Display name of a user id (nil when missing)."
  def user_name(tenant_id, user_id) when is_binary(user_id) do
    case Ash.get(ReviewRelay.Accounts.User, user_id, Tenancy.system_opts(tenant_id, error?: false)) do
      {:ok, %{display_name: name}} -> name
      _ -> nil
    end
  end

  def user_name(_tenant_id, _user_id), do: nil
end
