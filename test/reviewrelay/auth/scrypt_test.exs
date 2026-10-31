defmodule ReviewRelay.Auth.ScryptTest do
  # scrypt NIF + imported password hashes (src/lib/passwords.ts, src/lib/scrypt-params.ts, checks of db-test.ts).
  # Not async: the FIFO test needs the shared limiter to itself.
  use ExUnit.Case, async: false

  alias ReviewRelay.Auth.{Passwords, Scrypt}
  alias ReviewRelay.Auth.Scrypt.Limiter

  @password "correct horse battery staple"
  # Produced by hashPassword (STRONG_SCRYPT) and the 1.0 legacy format of the Node.js version.
  @scrypt2 "scrypt2$131072$8$1$320317a115a1767b88db206b46bd6fc8$62f188120235306191c0c0d361c95a90d2a093f30c285f7c593c8c1ae18bbc5aafc23c4eee1e4cb93d5108201f93e7f6e735763329443693d5aab3e17c95ed49"
  @legacy "scrypt$2471e340321abd125d45102cad16e4be$00566843e6e7077d711d65a6bd973bbebbde87109a927a90931f9ef0b4017e0e56876b2e0b93b87e8428941118c87caf48dfe92d10c73c32e78c1ed0c0c880ee"

  test "db-test: scrypt2 and legacy scrypt hashes of the Node.js version verify" do
    assert Passwords.verify(@password, @scrypt2)
    assert Passwords.verify(@password, @legacy)
    refute Passwords.verify("wrong password", @scrypt2)
    refute Passwords.verify("wrong password", @legacy)
  end

  test "db-test: legacy and scrypt hashes need a rehash, Argon2id does not" do
    assert Passwords.needs_rehash?(@legacy)
    assert Passwords.needs_rehash?(@scrypt2)
    refute Passwords.needs_rehash?(Passwords.hash("a fresh password"))
    assert "$argon2id$" <> _ = Passwords.hash("a fresh password")
  end

  test "known scrypt vector (RFC 7914, N=16384 r=8 p=1)" do
    {:ok, key} = Scrypt.derive("pleaseletmein", "SodiumChloride", 64, %{n: 16_384, r: 8, p: 1})

    assert Base.encode16(key, case: :lower) ==
             "7023bdcb3afd7348461c06cd81fd38ebfda8fbba904f8e3ea9b543f6545da1f2d5432955613f0fcf62d49705242a9af9e61e85dc0d651e40dfcf017b45575887"
  end

  test "validScryptParams: out-of-bounds parameters are refused without a derivation" do
    for params <- [
          %{n: 8192, r: 8, p: 1},
          %{n: 2_097_152, r: 8, p: 1},
          %{n: 30_000, r: 8, p: 1},
          %{n: 16_384, r: 0, p: 1},
          %{n: 16_384, r: 17, p: 1},
          %{n: 16_384, r: 8, p: 0},
          %{n: 16_384, r: 8, p: 5}
        ] do
      refute Scrypt.valid_params?(params)
      assert {:error, :invalid_params} = Scrypt.derive("x", "salt", 64, params)
    end

    assert {:error, :invalid_params} = Scrypt.derive("x", "salt", 0, Scrypt.legacy_params())
    assert {:error, :invalid_params} = Scrypt.derive("x", "salt", 129, Scrypt.legacy_params())

    # The NIF checks the bounds itself as well.
    assert_raise ArgumentError, fn -> Scrypt.NIF.derive("x", "salt", 25, 8, 1, 64) end

    # Malformed or out-of-bounds stored hashes simply do not verify.
    refute Passwords.verify(@password, String.replace(@scrypt2, "131072", "2097152"))
    refute Passwords.verify(@password, String.replace(@scrypt2, "$8$1$", "$32$1$"))
    refute Passwords.verify(@password, "scrypt2$131072$8$1$zz$00")
    refute Passwords.verify(@password, "scrypt$abcd$0011")
    refute Passwords.verify(@password, "scrypt$$")
    refute Passwords.verify(@password, nil)
  end

  test "deriveScryptKeyAsync: at most two derivations at once, waiting callers in FIFO order" do
    parent = self()

    run = fn id ->
      Limiter.run(fn ->
        send(parent, {:started, id, self()})

        receive do
          :go -> id
        end
      end)
    end

    first = Task.async(fn -> run.(1) end)
    second = Task.async(fn -> run.(2) end)
    assert_receive {:started, 1, p1}
    assert_receive {:started, 2, p2}

    waiting =
      for id <- 3..5 do
        task = Task.async(fn -> run.(id) end)
        # Queue them in a defined order.
        Process.sleep(20)
        task
      end

    refute_receive {:started, _, _}, 50
    send(p1, :go)
    assert Task.await(first) == 1
    assert_receive {:started, 3, p3}
    refute_receive {:started, _, _}, 50
    send(p2, :go)
    assert_receive {:started, 4, p4}
    send(p3, :go)
    assert_receive {:started, 5, p5}
    Enum.each([p4, p5], &send(&1, :go))
    assert Enum.map([second | waiting], &Task.await/1) == [2, 3, 4, 5]
  end

  test "evidence-sharing: share passwords of imported Node.js links (scrypt, salt string) still verify" do
    alias ReviewRelay.Public.EvidenceSharing
    # hex(scryptSync("share password 1", salt, 32)) from src/lib/evidence-sharing.ts
    link = %{
      password_salt: "9f1c2b3a4d5e6f708192a3b4c5d6e7f8",
      password_hash: "86b530fdd48227e00eb946b6ec9ef75f16d8204c52dbfdfeccb7e31735faf387"
    }

    assert EvidenceSharing.password_matches?("share password 1", link)
    refute EvidenceSharing.password_matches?("share password 2", link)
    refute EvidenceSharing.password_matches?("share password 1", %{link | password_salt: nil})
    refute EvidenceSharing.password_matches?("share password 1", %{link | password_hash: "zz"})

    argon = %{password_salt: nil, password_hash: Argon2.hash_pwd_salt("share password 1")}
    assert EvidenceSharing.password_matches?("share password 1", argon)
  end

  test "a caller that dies while holding a slot frees it" do
    parent = self()

    holder =
      spawn(fn ->
        Limiter.run(fn ->
          send(parent, :holding)
          Process.sleep(:infinity)
        end)
      end)

    assert_receive :holding
    other = Task.async(fn -> Limiter.run(fn -> Process.sleep(200) end) end)
    Process.exit(holder, :kill)
    assert Task.await(other) == :ok
    assert Limiter.run(fn -> :free end) == :free
  end
end
