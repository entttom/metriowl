defmodule ReviewRelay.Public.SupportHandoffs do
  @moduledoc """
  Support hand-off links (port of `src/lib/support-handoff.ts`): a reviewer gets a one-time public link
  `/help/<tenant>/<token>` to send more details (text, optional e-mail, device, app version, attachment).

  * token: 32 random bytes base64url, only its sha256 hex is stored; reference code `RR-` + 8 upper-case hex chars
  * TTL 14 days (clamped 1..90); `expired` is set lazily when the link is opened after `expires_at`
  * submissions: at most 25 per link, 5 per 15 minutes and one per 15 seconds; e-mail is stored encrypted
  """

  require Ash.Query
  alias ReviewRelay.Actor
  alias ReviewRelay.Public.{SupportHandoff, SupportHandoffSubmission}
  alias ReviewRelay.Reviews.{App, Review}
  alias ReviewRelay.Tenancy

  @day_ms 86_400_000

  def token_hash(token), do: ReviewRelay.Crypto.sha256_hex(token)

  defp display_code, do: "RR-" <> Base.encode16(:crypto.strong_rand_bytes(4), case: :upper)

  @doc """
  Creates a hand-off link as `actor` (an editor/admin who can access the review's app; enforced by the policy).
  Returns `{:ok, %{id, token, code, expires_at, handoff}}` or `{:error, :review_not_found | :forbidden}`.
  """
  def create(%Actor{} = actor, review_id, ttl_days \\ 14) do
    opts = Tenancy.system_opts(actor.tenant_id)

    case is_binary(review_id) && Ash.get(Review, review_id, Keyword.put(opts, :not_found_error?, false)) do
      {:ok, %Review{}} ->
        token = ReviewRelay.Crypto.random_token(32)
        expires_at = DateTime.add(DateTime.utc_now(), clamp_ttl(ttl_days) * @day_ms, :millisecond)

        SupportHandoff
        |> Ash.Changeset.for_create(:create, %{
          review_id: review_id,
          public_token_hash: token_hash(token),
          display_code: unique_code(opts),
          expires_at: expires_at,
          state: "open",
          created_by_user_id: actor.user_id
        })
        |> Ash.create(Tenancy.opts(actor))
        |> case do
          {:ok, handoff} ->
            {:ok, %{id: handoff.id, token: token, code: handoff.display_code, expires_at: expires_at, handoff: handoff}}

          {:error, %Ash.Error.Forbidden{}} ->
            {:error, :forbidden}

          {:error, error} ->
            {:error, error}
        end

      _ ->
        {:error, :review_not_found}
    end
  end

  defp clamp_ttl(ttl) when is_integer(ttl), do: ttl |> max(1) |> min(90)
  defp clamp_ttl(ttl) when is_float(ttl), do: clamp_ttl(trunc(ttl))

  defp clamp_ttl(ttl) when is_binary(ttl) do
    case Float.parse(String.trim(ttl)) do
      {value, _} -> clamp_ttl(value)
      :error -> 14
    end
  end

  defp clamp_ttl(_), do: 14

  defp unique_code(opts) do
    code = display_code()

    exists? =
      SupportHandoff
      |> Ash.Query.filter(display_code == ^code)
      |> Ash.exists?(opts)

    if exists?, do: unique_code(opts), else: code
  end

  @doc "Hand-offs of a review visible to `actor` (newest first)."
  def for_review(%Actor{} = actor, review_id) do
    SupportHandoff
    |> Ash.Query.filter(review_id == ^review_id)
    |> Ash.Query.sort(created_at: :desc)
    |> Ash.read!(Tenancy.opts(actor))
  end

  @doc "Submissions of a hand-off visible to `actor` (newest first, without the encrypted e-mail)."
  def submissions(%Actor{} = actor, handoff_id) do
    SupportHandoffSubmission
    |> Ash.Query.filter(handoff_id == ^handoff_id)
    |> Ash.Query.sort(submitted_at: :desc)
    |> Ash.read!(Tenancy.opts(actor))
  end

  @doc """
  Looks up a link by its public token (public page, system actor). Returns nil or
  `%{handoff: %SupportHandoff{}, state:, display_code:, app_id:, app_name:}`; marks overdue links as `expired`.
  """
  def by_token(tenant_id, token) when is_binary(token) and token != "" and byte_size(token) <= 512 do
    opts = Tenancy.system_opts(tenant_id)
    hash = token_hash(token)

    with %SupportHandoff{} = handoff <-
           SupportHandoff |> Ash.Query.filter(public_token_hash == ^hash) |> Ash.read_one!(opts),
         {:ok, %Review{app_id: app_id}} <-
           Ash.get(Review, handoff.review_id, Keyword.put(opts, :not_found_error?, false)),
         {:ok, %App{} = app} <- Ash.get(App, app_id, Keyword.put(opts, :not_found_error?, false)) do
      handoff = expire_if_due(handoff, opts)
      %{handoff: handoff, state: handoff.state, display_code: handoff.display_code, app_id: app.id, app_name: app.name}
    else
      _ -> nil
    end
  end

  def by_token(_tenant_id, _token), do: nil

  defp expire_if_due(handoff, opts) do
    if DateTime.compare(handoff.expires_at, DateTime.utc_now()) == :lt do
      if handoff.state == "expired" do
        handoff
      else
        handoff |> Ash.Changeset.for_update(:update, %{state: "expired"}) |> Ash.update!(opts)
      end
    else
      handoff
    end
  end

  @doc "True when the link can no longer receive submissions."
  def unavailable?(%{state: state}), do: state in ["expired", "closed"]

  @doc """
  Stores a public submission. `input`: `:details` (required, ≤ 10 000), `:email` (optional, ≤ 254, encrypted),
  `:device` (≤ 300), `:app_version` (≤ 100), `:attachment_path`, `:attachment_name`, `:attachment_content_type`.
  Returns `{:ok, %{id, code}}` or `{:error, :unavailable | :submission_limit | :rate_limit | :invalid_details | :invalid_email}`.
  """
  def submit(tenant_id, token, input) do
    opts = Tenancy.system_opts(tenant_id)

    found = by_token(tenant_id, token)

    with %{handoff: handoff} <- if(found && not unavailable?(found), do: found, else: {:error, :unavailable}),
         :ok <- assert_submission_rate(handoff.id, opts),
         {:ok, details} <- validate_details(input[:details]),
         {:ok, email} <- validate_email(input[:email]) do
      now = DateTime.utc_now()

      tx_opts = Keyword.put(opts, :return_notifications?, true)

      ReviewRelay.Repo.transaction(fn ->
        {submission, _notifications} =
          SupportHandoffSubmission
          |> Ash.Changeset.for_create(:create, %{
            handoff_id: handoff.id,
            email_encrypted: email && ReviewRelay.Crypto.encrypt_secret(tenant_id, email),
            details: details,
            device: optional_text(input[:device], 300),
            app_version: optional_text(input[:app_version], 100),
            attachment_path: input[:attachment_path],
            attachment_name: input[:attachment_name] && String.slice(plain_text(input[:attachment_name]), 0, 255),
            attachment_content_type:
              input[:attachment_content_type] && String.slice(input[:attachment_content_type], 0, 120),
            submitted_at: now
          })
          |> Ash.create!(tx_opts)

        handoff |> Ash.Changeset.for_update(:update, %{state: "submitted"}) |> Ash.update!(tx_opts)
        submission
      end)
      |> case do
        {:ok, submission} -> {:ok, %{id: submission.id, code: handoff.display_code}}
        {:error, reason} -> {:error, reason}
      end
    end
  end

  defp assert_submission_rate(handoff_id, opts) do
    base = Ash.Query.filter(SupportHandoffSubmission, handoff_id == ^handoff_id)
    since = DateTime.add(DateTime.utc_now(), -15 * 60, :second)

    latest =
      base
      |> Ash.Query.sort(submitted_at: :desc)
      |> Ash.Query.limit(1)
      |> Ash.read_one!(opts)

    cond do
      Ash.count!(base, opts) >= 25 ->
        {:error, :submission_limit}

      Ash.count!(Ash.Query.filter(base, submitted_at >= ^since), opts) >= 5 ->
        {:error, :rate_limit}

      latest && DateTime.diff(DateTime.utc_now(), latest.submitted_at, :millisecond) < 15_000 ->
        {:error, :rate_limit}

      true ->
        :ok
    end
  end

  defp validate_details(details) do
    details = details |> plain_text() |> String.trim()
    if details == "" or String.length(details) > 10_000, do: {:error, :invalid_details}, else: {:ok, details}
  end

  # Public form input: invalid UTF-8 and control characters (NUL included, which PostgreSQL cannot store) are
  # dropped; line breaks and tabs stay.
  defp plain_text(value) do
    value
    |> to_string()
    |> String.replace_invalid("")
    |> String.replace(~r/[\x{0000}-\x{0008}\x{000B}\x{000C}\x{000E}-\x{001F}\x{007F}]/u, "")
  end

  defp validate_email(email) do
    email = email |> plain_text() |> String.trim()

    cond do
      email == "" -> {:ok, nil}
      String.length(email) > 254 or not Regex.match?(~r/^\S+@\S+\.\S+$/u, email) -> {:error, :invalid_email}
      true -> {:ok, email}
    end
  end

  defp optional_text(value, max) do
    case value |> plain_text() |> String.trim() |> String.slice(0, max) do
      "" -> nil
      text -> text
    end
  end
end
