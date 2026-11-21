defmodule ReviewRelay.Auth.OAuth.Error do
  @moduledoc """
  OAuth protocol error (`{"error": code, "error_description": description}`, RFC 6749 §5.2). Descriptions are fixed
  English texts for clients, never user input or internal details.
  """
  defexception [:code, :description, status: 400]

  @impl true
  def message(%__MODULE__{code: code, description: description}), do: "#{code}: #{description}"

  def new(code, description, status \\ 400), do: %__MODULE__{code: code, description: description, status: status}

  def body(%__MODULE__{code: code, description: description}), do: %{error: code, error_description: description}
end
