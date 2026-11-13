defmodule ReviewRelay.Notifications.SalesLink do
  @moduledoc """
  Link target of `sales_alert` notifications. The notification table has no link column (and no schema changes are
  allowed for this feature), so the producer appends the in-app path as the **last line** of the body
  (`/sales/reports/<id>`, `/sales/insights`, `/stores`; older rows may still carry `/settings/sales`, which redirects). Consumers split it off again:

  * the inbox shows it as a button instead of text,
  * e-mail and Telegram replace it with an absolute link (`Mailer.app_url/2`, needs the SMTP `base_url`),
  * push opens it.

  Only rows of type `sales_alert` are ever split, other types keep their body untouched.
  """

  @path ~r{\A/(sales|settings/sales|stores)(/[A-Za-z0-9._~%-]+)*(\?[A-Za-z0-9._~%=&-]*)?\z}

  @doc "Appends `path` (must be an in-app path of the sales area) as the last body line."
  @spec append(String.t(), String.t() | nil) :: String.t()
  def append(body, nil), do: body

  def append(body, path) when is_binary(path) do
    if Regex.match?(@path, path), do: body <> "\n" <> path, else: body
  end

  @doc "`{text, path | nil}` of a notification body; only for `sales_alert` rows."
  @spec split(String.t() | nil, String.t() | nil) :: {String.t(), String.t() | nil}
  def split(type, body) when type == "sales_alert" and is_binary(body) do
    case String.split(body, "\n") |> Enum.reverse() do
      [last | rest] ->
        if Regex.match?(@path, last), do: {rest |> Enum.reverse() |> Enum.join("\n"), last}, else: {body, nil}

      [] ->
        {body, nil}
    end
  end

  def split(_type, body), do: {to_string(body), nil}
end
