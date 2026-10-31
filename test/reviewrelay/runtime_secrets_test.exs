defmodule ReviewRelay.RuntimeSecretsTest do
  # Port of src/scripts/runtime-test.ts:21-35 (generated secrets stable, runtime poll interval defaults).
  use ExUnit.Case, async: true

  alias ReviewRelay.RuntimeSecrets

  @moduletag :tmp_dir

  test "runtime-test.ts: generated session secret and encryption key are stable and stored in the data dir",
       %{tmp_dir: dir} do
    session1 = RuntimeSecrets.session_secret(dir, nil)
    session2 = RuntimeSecrets.session_secret(dir, nil)
    assert session1 == session2 and byte_size(session1) >= 24

    key1 = RuntimeSecrets.encryption_key_hex(dir, nil)
    key2 = RuntimeSecrets.encryption_key_hex(dir, "")
    assert key1 == key2
    assert key1 =~ ~r/^[a-f0-9]{64}$/

    for file <- [RuntimeSecrets.session_file(), RuntimeSecrets.key_file()] do
      path = Path.join(dir, file)
      assert File.exists?(path)
      assert Bitwise.band(File.stat!(path).mode, 0o777) == 0o600
    end

    assert Path.wildcard(Path.join(dir, "*.tmp-*")) == []
  end

  test "environment values win and are validated", %{tmp_dir: dir} do
    assert RuntimeSecrets.session_secret(dir, String.duplicate("s", 24)) == String.duplicate("s", 24)
    assert_raise RuntimeError, ~r/at least 24/, fn -> RuntimeSecrets.session_secret(dir, "short") end
    key = String.duplicate("ab", 32)
    assert RuntimeSecrets.encryption_key_hex(dir, key) == key
    assert_raise RuntimeError, ~r/64 hex/, fn -> RuntimeSecrets.encryption_key_hex(dir, "nothex") end
    refute File.exists?(Path.join(dir, RuntimeSecrets.key_file()))
  end

  test "an invalid stored key is refused instead of being replaced", %{tmp_dir: dir} do
    File.write!(Path.join(dir, RuntimeSecrets.key_file()), "broken\n")
    assert_raise RuntimeError, ~r/invalid/, fn -> RuntimeSecrets.encryption_key_hex(dir, nil) end
  end

  test "the first writer wins; publish with replace: true overwrites atomically", %{tmp_dir: dir} do
    target = Path.join(dir, "secret")
    assert RuntimeSecrets.publish(target, "first") == "first"
    assert RuntimeSecrets.publish(target, "second") == "first"
    assert RuntimeSecrets.publish(target, "third", replace: true) == "third"
    assert File.read!(target) == "third\n"
  end

  test "runtime-test.ts: poll interval default 300; POLL_INTERVAL_SECONDS counts only from 60 s" do
    assert ReviewRelay.RuntimeConfig.env_default(nil) == 300
    assert ReviewRelay.RuntimeConfig.env_default("") == 300
    assert ReviewRelay.RuntimeConfig.env_default("30") == 300
    assert ReviewRelay.RuntimeConfig.env_default("abc") == 300
    assert ReviewRelay.RuntimeConfig.env_default(" 120 ") == 120
    assert ReviewRelay.RuntimeConfig.env_default("90.6") == 91
    assert ReviewRelay.RuntimeConfig.env_default("999999") == 86_400
  end

  test "server runtime form: a blank interval means the default (TS Number(value || 300))" do
    assert ReviewRelayWeb.ServerLive.Runtime.parse("") == {:ok, 300}
    assert ReviewRelayWeb.ServerLive.Runtime.parse(nil) == {:ok, 300}
    assert ReviewRelayWeb.ServerLive.Runtime.parse("59") == :error
    assert ReviewRelayWeb.ServerLive.Runtime.parse("123") == {:ok, 123}
  end
end
