defmodule ReviewRelay.AI.Access do
  @moduledoc """
  Which AI access a tenant uses (owner: AI).

    * `:own` – an `openai_settings` row with `access_mode = "own"`: the tenant's provider, URL, key and models.
    * `:server` – no row, or `access_mode = "server"`, while `ReviewRelay.AI.ServerAccess.available?/1`: the server
      admin's provider and models.
    * `:none` – neither.

  An own key that fails never falls back to the server access.
  """

  alias ReviewRelay.AI.{OpenaiSetting, Providers, ServerAccess}
  alias ReviewRelay.{Tenancy, UserError}

  defstruct [:source, :provider, :base_url, :api_style, :api_key, :model, :fast_model, :settings]

  @doc "The tenant row (`openai_settings`, id 1) or `nil`."
  def settings(tenant_id) do
    case Ash.get(OpenaiSetting, 1, Tenancy.system_opts(tenant_id, not_found_error?: false)) do
      {:ok, %OpenaiSetting{} = settings} -> settings
      _ -> nil
    end
  end

  @doc "`:own`, `:server` or `:none` (no decryption)."
  def mode(tenant_id), do: mode_for(settings(tenant_id), tenant_id)

  @doc false
  def mode_for(%OpenaiSetting{access_mode: "server"}, tenant_id), do: server_or_none(tenant_id)
  def mode_for(%OpenaiSetting{}, _tenant_id), do: :own
  def mode_for(nil, tenant_id), do: server_or_none(tenant_id)

  defp server_or_none(tenant_id), do: if(ServerAccess.available?(tenant_id), do: :server, else: :none)

  @doc "Resolves the access with the decrypted key: `{:ok, %Access{}}` or `{:error, %UserError{}}`."
  def resolve(tenant_id) do
    settings = settings(tenant_id)

    case mode_for(settings, tenant_id) do
      :own -> own(tenant_id, settings)
      :server -> server(settings)
      :none when is_nil(settings) -> {:error, not_configured()}
      :none -> {:error, ServerAccess.not_available()}
    end
  end

  defp own(tenant_id, %OpenaiSetting{} = settings) do
    case ReviewRelay.Crypto.decrypt_secret_or_nil(tenant_id, settings.api_key_encrypted) do
      nil ->
        {:error,
         UserError.new(
           "Der gespeicherte API-Key kann nicht entschlüsselt werden. Bitte den Key neu hinterlegen.",
           "The stored API key cannot be decrypted. Please save the key again."
         )}

      key ->
        preset = Providers.preset(settings.provider)

        {:ok,
         %__MODULE__{
           source: :own,
           provider: settings.provider,
           base_url: blank_to_nil(settings.base_url) || preset.base_url,
           api_style: settings.api_style,
           api_key: key,
           model: settings.model,
           fast_model: blank_to_nil(settings.fast_model),
           settings: settings
         }}
    end
  end

  defp server(settings) do
    with {:ok, conn} <- ServerAccess.connection() do
      {:ok, struct(__MODULE__, Map.merge(conn, %{source: :server, settings: settings}))}
    end
  end

  @doc false
  def not_configured, do: UserError.new("OpenAI ist nicht eingerichtet.", "OpenAI is not configured.")

  # Background steps that may run on the cheaper `fast_model`.
  @fast_operations ~w(review_enrichment classification review_translation draft_backtranslation quality_gate review_query_plan)

  def fast_operations, do: @fast_operations

  @doc """
  The model of a call. On the server access the server models always apply (callers' overrides are ignored, so a
  tenant cannot pick a more expensive model on the server's account); otherwise the caller's model wins.
  """
  def model_for(%__MODULE__{source: :server} = access, operation, _requested), do: default_model(access, operation)

  def model_for(%__MODULE__{} = access, operation, requested),
    do: blank_to_nil(requested) || default_model(access, operation)

  defp default_model(access, operation) do
    if to_string(operation) in @fast_operations and access.fast_model,
      do: access.fast_model,
      else: access.model
  end

  defp blank_to_nil(value) when is_binary(value) do
    case String.trim(value) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp blank_to_nil(_), do: nil
end
