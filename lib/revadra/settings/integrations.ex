defmodule Revadra.Settings.Integrations do
  @moduledoc """
  Issue/support integrations used from the review workspace (owner: Settings).

  Thin contract over `Revadra.Settings.SupportTickets`, `Revadra.Settings.IssueSync` and
  `Revadra.Settings.GithubApp`. `review` may be a `%Revadra.Reviews.Review{}` or a review id; the actor must be
  allowed to access the review's app.
  """

  alias Revadra.Settings.{GithubApp, IssueSync, SupportTickets}

  @doc "Creates a support ticket for a review. Returns `{:ok, ticket}` (`%{id, external_id, url, state}`)."
  def create_support_ticket(tenant_id, actor, review, integration_id),
    do: SupportTickets.create_ticket(tenant_id, actor, review, integration_id)

  @doc "Creates an issue (GitHub/Jira/Linear) for a review. Returns `{:ok, link}` (`%Revadra.Settings.IssueLink{}`)."
  def create_issue(tenant_id, actor, review, integration_id),
    do: IssueSync.create_from_review(tenant_id, actor, review, integration_id)

  @doc """
  Installation token or PAT for a GitHub repository. Returns `{:ok, token}`, `{:error, :not_configured}` (neither a
  GitHub App nor a PAT of an app with this repository) or `{:error, %Revadra.UserError{}}`.
  """
  def github_token(tenant_id, owner, repo) do
    full = "#{owner}/#{repo}"
    pat = app_pat(tenant_id, full)

    cond do
      GithubApp.get_config(tenant_id) != nil -> GithubApp.auth_token(tenant_id, full, pat)
      pat != nil -> GithubApp.auth_token(tenant_id, full, pat)
      true -> {:error, :not_configured}
    end
  end

  defp app_pat(tenant_id, full) do
    require Ash.Query

    Revadra.Reviews.App
    |> Ash.Query.filter(github_repo == ^full and not is_nil(github_token_encrypted))
    |> Ash.Query.limit(1)
    |> Ash.read_one!(Revadra.Tenancy.system_opts(tenant_id))
    |> case do
      nil -> nil
      app -> app.github_token_encrypted
    end
  end
end
