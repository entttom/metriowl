defmodule ReviewRelay.Auth.Scrypt do
  @moduledoc """
  scrypt key derivation for password hashes imported from the Node.js version (port of `src/lib/scrypt-params.ts`).

  Erlang has no scrypt, so the derivation is a small Rust NIF (`native/rr_scrypt`, crate `scrypt`) that runs on a
  dirty CPU scheduler. Like `deriveScryptKeyAsync`, at most two derivations run at once (a strong one needs about
  128 MiB); further callers wait in FIFO order (`ReviewRelay.Auth.Scrypt.Limiter`). Parameters are bounded as in
  `validScryptParams`: N a power of two in 2^14..2^20, r in 1..16, p in 1..4 – checked here and again in the NIF.

  New password hashes are always Argon2id (`ReviewRelay.Auth.Passwords`); scrypt is only verified.
  """

  alias ReviewRelay.Auth.Scrypt.{Limiter, NIF}

  @legacy %{n: 16_384, r: 8, p: 1}
  @max_key_length 128

  @doc "Parameters of Node's `scryptSync` defaults (legacy `scrypt$…` hashes)."
  def legacy_params, do: @legacy

  @doc "True for parameters inside the bounds of `validScryptParams`."
  def valid_params?(%{n: n, r: r, p: p}) when is_integer(n) and is_integer(r) and is_integer(p) do
    n >= 16_384 and n <= 1_048_576 and Bitwise.band(n, n - 1) == 0 and r in 1..16 and p in 1..4
  end

  def valid_params?(_), do: false

  @doc """
  Derives `length` bytes with scrypt. Returns `{:ok, key}` or `{:error, :invalid_params}`. Blocks while two other
  derivations are running.
  """
  def derive(secret, salt, length, %{n: n, r: r, p: p} = params)
      when is_binary(secret) and is_binary(salt) and is_integer(length) do
    if valid_params?(params) and length in 1..@max_key_length do
      log_n = n |> :math.log2() |> round()
      Limiter.run(fn -> nif_derive(secret, salt, log_n, r, p, length) end)
    else
      {:error, :invalid_params}
    end
  end

  def derive(_secret, _salt, _length, _params), do: {:error, :invalid_params}

  defp nif_derive(secret, salt, log_n, r, p, length) do
    {:ok, NIF.derive(secret, salt, log_n, r, p, length)}
  rescue
    ArgumentError -> {:error, :invalid_params}
  end

  defmodule NIF do
    @moduledoc false
    use Rustler, otp_app: :reviewrelay, crate: "rr_scrypt"

    def derive(_password, _salt, _log_n, _r, _p, _length), do: :erlang.nif_error(:nif_not_loaded)
  end

  defmodule Limiter do
    @moduledoc """
    Counting semaphore with FIFO waiters: at most two scrypt derivations at once. A caller that dies while it
    holds or waits for a slot frees it (monitor).
    """
    use GenServer

    @max_parallel 2

    def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, :ok, Keyword.put_new(opts, :name, __MODULE__))

    @doc "Runs `fun` once a slot is free and returns its result."
    def run(fun) when is_function(fun, 0) do
      ref = GenServer.call(__MODULE__, :acquire, :infinity)

      try do
        fun.()
      after
        GenServer.cast(__MODULE__, {:release, ref})
      end
    end

    @doc false
    def max_parallel, do: @max_parallel

    @impl true
    def init(:ok), do: {:ok, %{running: %{}, waiting: :queue.new()}}

    @impl true
    def handle_call(:acquire, {pid, _} = from, state) do
      ref = Process.monitor(pid)

      if map_size(state.running) < @max_parallel do
        {:reply, ref, %{state | running: Map.put(state.running, ref, pid)}}
      else
        {:noreply, %{state | waiting: :queue.in({ref, from}, state.waiting)}}
      end
    end

    @impl true
    def handle_cast({:release, ref}, state) do
      if Map.has_key?(state.running, ref), do: {:noreply, free(ref, state)}, else: {:noreply, state}
    end

    @impl true
    def handle_info({:DOWN, ref, :process, _pid, _reason}, state) do
      if Map.has_key?(state.running, ref) do
        {:noreply, free(ref, state)}
      else
        {:noreply, %{state | waiting: :queue.filter(fn {r, _} -> r != ref end, state.waiting)}}
      end
    end

    defp free(ref, state) do
      Process.demonitor(ref, [:flush])
      state = %{state | running: Map.delete(state.running, ref)}

      case :queue.out(state.waiting) do
        {{:value, {next, {pid, _} = from}}, waiting} ->
          GenServer.reply(from, next)
          %{state | running: Map.put(state.running, next, pid), waiting: waiting}

        {:empty, _} ->
          state
      end
    end
  end
end
