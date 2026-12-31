defmodule Choreo.Sankey.Analysis do
  @moduledoc """
  Quantitative flow-network analysis for `Choreo.Sankey`.

  Checks flow conservation (`imbalanced_nodes/2`), computes per-node and sink
  shares of total volume, finds the dominant (highest-volume) flow path,
  computes stage-to-stage conversion rates, and validates acyclicity.
  """

  alias Choreo.Sankey

  @doc "Returns the sum of all incoming flow values into `node_id`."
  @spec total_inflow(Sankey.t(), Yog.node_id()) :: number()
  def total_inflow(%Sankey{} = sankey, node_id) do
    sankey
    |> Sankey.edges()
    |> Enum.reduce(0, fn
      {_from, ^node_id, val}, acc when is_number(val) -> acc + val
      _, acc -> acc
    end)
  end

  @doc "Returns the sum of all outgoing flow values leaving `node_id`."
  @spec total_outflow(Sankey.t(), Yog.node_id()) :: number()
  def total_outflow(%Sankey{} = sankey, node_id) do
    sankey
    |> Sankey.edges()
    |> Enum.reduce(0, fn
      {^node_id, _to, val}, acc when is_number(val) -> acc + val
      _, acc -> acc
    end)
  end

  @doc "Returns the total flow entering the network across all source nodes."
  @spec total_flow(Sankey.t()) :: number()
  def total_flow(%Sankey{} = sankey) do
    sankey
    |> Sankey.sources()
    |> Enum.reduce(0, fn src, acc -> acc + total_outflow(sankey, src) end)
  end

  @doc """
  Returns intermediate nodes (having both inflow and outflow) where
  `abs(inflow - outflow) > tolerance` (default `1.0e-6`), useful for detecting
  unaccounted spend, leaked traffic, or funnel discrepancies.
  """
  @spec imbalanced_nodes(Sankey.t(), keyword()) :: [
          %{node: Yog.node_id(), inflow: number(), outflow: number(), delta: number()}
        ]
  def imbalanced_nodes(%Sankey{} = sankey, opts \\ []) do
    tol = Keyword.get(opts, :tolerance, 1.0e-6)

    for id <- Sankey.nodes(sankey),
        inflow = total_inflow(sankey, id),
        outflow = total_outflow(sankey, id),
        inflow > 0 and outflow > 0,
        delta = outflow - inflow,
        abs(delta) > tol do
      %{node: id, inflow: inflow, outflow: outflow, delta: delta}
    end
    |> Enum.sort_by(&to_string(&1.node))
  end

  @doc """
  Returns the fraction (`0.0` to `1.0`) of `total_flow/1` passing through each node.
  """
  @spec node_shares(Sankey.t()) :: %{Yog.node_id() => float()}
  def node_shares(%Sankey{} = sankey) do
    total = total_flow(sankey)

    if total <= 0 do
      Map.new(Sankey.nodes(sankey), &{&1, 0.0})
    else
      Map.new(Sankey.nodes(sankey), fn id ->
        volume = max(total_inflow(sankey, id), total_outflow(sankey, id))
        {id, Float.round(volume / total, 4)}
      end)
    end
  end

  @doc """
  Returns final distribution across all sinks as
  `[%{sink: id, value: amount, share: float()}]`, sorted descending by value.
  """
  @spec sink_breakdown(Sankey.t()) :: [%{sink: Yog.node_id(), value: number(), share: float()}]
  def sink_breakdown(%Sankey{} = sankey) do
    total = total_flow(sankey)

    sankey
    |> Sankey.sinks()
    |> Enum.map(fn sink ->
      val = total_inflow(sankey, sink)
      share = if total > 0, do: Float.round(val / total, 4), else: 0.0
      %{sink: sink, value: val, share: share}
    end)
    |> Enum.sort_by(fn %{value: v, sink: s} -> {-v, to_string(s)} end)
  end

  @doc """
  Computes the conversion/retention ratio (`0.0` to `1.0`) from `from_id` to `to_id`,
  measured as `node_volume(to_id) / node_volume(from_id)`.
  """
  @spec conversion_rate(Sankey.t(), Yog.node_id(), Yog.node_id()) :: float()
  def conversion_rate(%Sankey{} = sankey, from_id, to_id) do
    from_vol = max(total_inflow(sankey, from_id), total_outflow(sankey, from_id))
    to_vol = max(total_inflow(sankey, to_id), total_outflow(sankey, to_id))

    if from_vol > 0, do: Float.round(to_vol / from_vol, 4), else: 0.0
  end

  @doc """
  Finds the dominant (highest-bottleneck-volume) path from any source to any sink.

  Returns `%{path: [node_id], flow: number()}` or `nil` when empty or cyclic.
  """
  @spec dominant_path(Sankey.t()) :: %{path: [Yog.node_id()], flow: number()} | nil
  def dominant_path(%Sankey{} = sankey) do
    if cyclic?(sankey) do
      nil
    else
      simple = Sankey.to_simple_graph(sankey)
      sources = Sankey.sources(sankey)
      sinks = MapSet.new(Sankey.sinks(sankey))

      sources
      |> Enum.flat_map(&walk_dominant_paths(simple, &1, sinks, [&1], nil))
      |> Enum.max_by(fn %{flow: f} -> f end, fn -> nil end)
    end
  end

  @doc "Returns `true` if the Sankey graph contains a cycle."
  @spec cyclic?(Sankey.t()) :: boolean()
  def cyclic?(%Sankey{} = sankey) do
    sankey |> Sankey.to_simple_graph() |> Yog.cyclic?()
  end

  @doc """
  Validates the Sankey graph for cycles and flow-conservation imbalances.
  """
  @spec validate(Sankey.t()) :: :ok | {:issues, [map()]}
  def validate(%Sankey{} = sankey) do
    cycle_issues =
      if cyclic?(sankey) do
        [%{severity: :error, kind: :cycle, message: "Sankey diagrams must be acyclic (DAG)"}]
      else
        []
      end

    imbalance_issues =
      Enum.map(imbalanced_nodes(sankey), fn %{node: id, inflow: i, outflow: o} ->
        %{
          severity: :warning,
          kind: :flow_imbalance,
          message: "Node #{id} has inflow #{i} != outflow #{o}",
          details: %{node: id, inflow: i, outflow: o}
        }
      end)

    findings = cycle_issues ++ imbalance_issues
    if findings == [], do: :ok, else: {:issues, findings}
  end

  defp walk_dominant_paths(graph, curr, sinks, path, min_val) do
    if MapSet.member?(sinks, curr) and length(path) > 1 do
      [%{path: Enum.reverse(path), flow: min_val || 0}]
    else
      graph
      |> Yog.successors(curr)
      |> Enum.flat_map(fn {next, weight} ->
        next_min = if is_nil(min_val), do: weight, else: min(min_val, weight)
        walk_dominant_paths(graph, next, sinks, [next | path], next_min)
      end)
    end
  end
end
