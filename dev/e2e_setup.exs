# Prepares the demo tenant for the local browser check with ReviewRelayDev.VendorMock:
#   mix reviewrelay.demo_seed --force && mix run dev/e2e_setup.exs
#   REVIEWRELAY_DEV_MOCK_VENDORS=1 mix phx.server
# Sets a fake OpenAI key and enables the demo App Store Connect connection with a freshly generated EC key.
alias ReviewRelay.{Crypto, Repo, Tenancy}
import Ecto.Query

{:ok, tenant} = ReviewRelay.Tenants.get_by_slug("demo")
prefix = Tenancy.prefix(tenant.id)
now = DateTime.utc_now()

Repo.insert_all(
  "openai_settings",
  [
    %{
      id: 1,
      api_key_encrypted: Crypto.encrypt_secret(tenant.id, "sk-dev-mock-key"),
      model: "gpt-5.6-luna",
      system_prompt: "",
      updated_at: now
    }
  ],
  prefix: prefix,
  on_conflict: {:replace, [:api_key_encrypted, :model, :updated_at]},
  conflict_target: [:id]
)

pem =
  :public_key.generate_key({:namedCurve, :secp256r1})
  |> then(&:public_key.pem_entry_encode(:ECPrivateKey, &1))
  |> List.wrap()
  |> :public_key.pem_encode()

{count, _} =
  from(c in "app_store_connections")
  |> Repo.update_all(
    [
      set: [
        enabled: true,
        key_id: "MOCKKEY123",
        issuer_id: "00000000-0000-0000-0000-000000000000",
        key_type: "team",
        private_key_encrypted: Crypto.encrypt_secret(tenant.id, pem),
        last_error: nil,
        updated_at: now
      ]
    ],
    prefix: prefix
  )

IO.puts("e2e setup: OpenAI configured, #{count} App Store connection(s) enabled")
