defmodule ReviewRelayWeb.FormReset do
  @moduledoc """
  Empties a form in the browser after a successful action.

  A LiveView patch never clears what the user typed – not even when the form is rendered under a new id, because the
  fields of function components keep their identity and are moved into the new form. A handler that wants an
  "add" form to start over therefore calls `reset/2` with the form's DOM id; `assets/js/form_reset.js` sets the
  form back to the values the server rendered and closes an "Add …" disclosure around it.
  """

  @doc "Resets the form with DOM id `form_id` after the current patch."
  def reset(socket, form_id) when is_binary(form_id),
    do: Phoenix.LiveView.push_event(socket, "form-reset", %{id: form_id})
end
