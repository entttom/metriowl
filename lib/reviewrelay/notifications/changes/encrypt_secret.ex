defmodule ReviewRelay.Notifications.Changes.EncryptSecret do
  @moduledoc """
  Encrypts a secret argument into an `*_encrypted` attribute with the tenant key (`ReviewRelay.Crypto.encrypt_secret/2`).

  Options:
    * `:argument` / `:attribute` – source argument and target attribute
    * `:required` – a create without a value fails (`:message` is the `%ReviewRelay.UserError{}` shown)
    * `:url_label` – validates the value as an external integration URL first (SSRF guard)
    * `:generate` – function returning a value when a create has none (e.g. a random webhook secret)

  A blank value on update keeps the stored secret (SecretField semantics). The plain value is never stored or
  logged; a generated value is put into the record metadata `:generated_secret` so it can be shown once.
  """
  use Ash.Resource.Change

  alias ReviewRelay.Notifications.InvalidInput

  @impl true
  def change(changeset, opts, _context) do
    argument = Keyword.fetch!(opts, :argument)
    attribute = Keyword.fetch!(opts, :attribute)
    value = changeset |> Ash.Changeset.get_argument(argument) |> normalize()
    creating = changeset.action_type == :create

    cond do
      value == nil and creating and is_function(opts[:generate], 0) ->
        generated = opts[:generate].()

        changeset
        |> put_encrypted(attribute, generated)
        |> Ash.Changeset.after_action(fn _cs, record ->
          {:ok, Ash.Resource.put_metadata(record, :generated_secret, generated)}
        end)

      value == nil and creating and opts[:required] ->
        Ash.Changeset.add_error(changeset, InvalidInput.new(argument, opts[:message] || missing()))

      value == nil ->
        changeset

      opts[:url_label] ->
        case ReviewRelay.ExternalHTTP.validate_external_http_url(value, opts[:url_label]) do
          {:ok, _uri} -> put_encrypted(changeset, attribute, value)
          {:error, error} -> Ash.Changeset.add_error(changeset, InvalidInput.new(argument, error))
        end

      true ->
        put_encrypted(changeset, attribute, value)
    end
  end

  defp put_encrypted(changeset, attribute, value), do: encrypt_into(changeset, attribute, value)

  @doc """
  Sets `attribute` to the encrypted `value`. The tenant key is only known once the action runs (the tenant may be
  passed to `Ash.create/2` instead of the changeset), so the attribute gets a placeholder now and the ciphertext in
  a before-action hook.
  """
  def encrypt_into(changeset, attribute, value) do
    changeset
    |> Ash.Changeset.force_change_attribute(attribute, "")
    |> Ash.Changeset.before_action(fn changeset ->
      tenant_id = ReviewRelay.Tenancy.tenant_id_from_prefix(changeset.tenant)
      Ash.Changeset.force_change_attribute(changeset, attribute, ReviewRelay.Crypto.encrypt_secret(tenant_id, value))
    end)
  end

  defp normalize(nil), do: nil

  defp normalize(value) do
    case value |> to_string() |> String.trim() do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp missing, do: ReviewRelay.UserError.new("Ein Pflichtfeld fehlt.", "A required field is missing.")
end
