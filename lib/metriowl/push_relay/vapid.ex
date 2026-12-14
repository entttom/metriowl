defmodule MetriOwl.PushRelay.Vapid do
  @moduledoc """
  Checks the VAPID signature of a push request (RFC 8292) against the sender key an address is bound to.

  The request carries `Authorization: vapid t=<JWT>, k=<public key>` exactly as Web Push does
  (`MetriOwl.Notifications.WebPush.vapid_authorization/2`). Accepted only when

  * `k` is the bound sender key (P-256, uncompressed, base64url),
  * the JWT is signed with ES256 by that key,
  * `aud` is the relay's origin (`MetriOwl.PushRelay.Config.audience/0`),
  * `exp` lies in the future and at most 24 hours ahead (plus one minute for clock differences).

  `sub` is not checked. Nothing of the header is logged or returned.
  """

  @max_ahead 24 * 3600 + 60
  @p256 {1, 2, 840, 10_045, 3, 1, 7}

  @doc "`:ok` or `{:error, :forbidden}`. `now` is a UNIX time in seconds."
  @spec verify(String.t() | nil, String.t(), String.t() | nil, integer()) :: :ok | {:error, :forbidden}
  def verify(authorization, sender_key, audience, now \\ System.os_time(:second))

  def verify(authorization, sender_key, audience, now)
      when is_binary(authorization) and byte_size(authorization) <= 4096 and is_binary(audience) do
    with {:ok, jwt, k} <- parse(authorization),
         {:ok, key} <- decode64(k),
         {:ok, bound} <- decode64(sender_key),
         true <- byte_size(key) == 65 and Plug.Crypto.secure_compare(key, bound),
         {:ok, claims} <- verify_signature(jwt, key),
         true <- claims["aud"] == audience,
         exp when is_integer(exp) <- claims["exp"],
         true <- exp > now and exp <= now + @max_ahead do
      :ok
    else
      _ -> {:error, :forbidden}
    end
  end

  def verify(_authorization, _sender_key, _audience, _now), do: {:error, :forbidden}

  # `vapid t=<jwt>, k=<key>` (parameters in any order, separated by commas and/or spaces).
  defp parse(header) do
    case String.split(String.trim(header), ~r/\s+/, parts: 2) do
      [scheme, params] ->
        if String.downcase(scheme) == "vapid" do
          values =
            params
            |> String.split([",", " "], trim: true)
            |> Enum.flat_map(fn part ->
              case String.split(part, "=", parts: 2) do
                [name, value] -> [{String.downcase(String.trim(name)), String.trim(value)}]
                _ -> []
              end
            end)
            |> Map.new()

          case values do
            %{"t" => t, "k" => k} when t != "" and k != "" -> {:ok, t, k}
            _ -> :error
          end
        else
          :error
        end

      _ ->
        :error
    end
  end

  defp verify_signature(jwt, key) do
    jwk = JOSE.JWK.from_key({{:ECPoint, key}, {:namedCurve, @p256}})

    case JOSE.JWT.verify_strict(jwk, ["ES256"], jwt) do
      {true, %JOSE.JWT{fields: claims}, _jws} when is_map(claims) -> {:ok, claims}
      _ -> :error
    end
  rescue
    _ -> :error
  end

  defp decode64(value) when is_binary(value) do
    case Base.url_decode64(String.trim_trailing(value, "="), padding: false) do
      {:ok, decoded} -> {:ok, decoded}
      :error -> :error
    end
  end
end
