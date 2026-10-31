defmodule ReviewRelay.DemoSeed.Rand do
  @moduledoc "Deterministic pseudo-random helpers of the demo seed (seeded once per run, like the Node.js mulberry32)."

  @seed {20_261_025, 7, 42}

  @doc "Seeds the process-local generator so every run produces the same demo."
  def seed!, do: :rand.seed(:exsss, @seed)

  def float, do: :rand.uniform()
  def chance(p), do: :rand.uniform() < p
  def int(min, max), do: min + :rand.uniform(max - min + 1) - 1
  def pick(list), do: Enum.at(list, :rand.uniform(length(list)) - 1)

  @doc "Weighted pick from `[{value, weight}]`."
  def weighted(entries) do
    total = entries |> Enum.map(&elem(&1, 1)) |> Enum.sum()
    roll = :rand.uniform() * total

    Enum.reduce_while(entries, roll, fn {value, weight}, left ->
      if left - weight <= 0, do: {:halt, {:found, value}}, else: {:cont, left - weight}
    end)
    |> case do
      {:found, value} -> value
      _ -> entries |> List.last() |> elem(0)
    end
  end
end
