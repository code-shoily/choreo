defmodule Choreo.Sankey do
  @moduledoc """
  Weighted flow-network (Sankey diagram) builder on top of Yog.

  `Choreo.Sankey` models quantitative flows across stages — such as cloud FinOps
  cost attribution, product conversion funnels, production traffic/cache splits,
  or budget allocations.

  By default, `to_mermaid/2` renders native Mermaid `sankey-beta` syntax (with
  `syntax: :flowchart` also available), while `to_dot/2` renders a Graphviz
  diagram with edge `penwidth` scaled proportionally to flow volume.

  ## Quick Start

      sankey =
        Choreo.Sankey.new(unit: "k rps")
        |> Choreo.Sankey.add_source(:cdn, label: "Edge CDN")
        |> Choreo.Sankey.add_sink(:cache_hit, label: "Cache Hit")
        |> Choreo.Sankey.add_stage(:origin, label: "Origin API")
        |> Choreo.Sankey.add_sink(:replica, label: "Read Replica")
        |> Choreo.Sankey.add_sink(:primary, label: "Primary DB")
        |> Choreo.Sankey.flow(:cdn, :cache_hit, 38)
        |> Choreo.Sankey.flow(:cdn, :origin, 12)
        |> Choreo.Sankey.flow(:origin, :replica, 9)
        |> Choreo.Sankey.flow(:origin, :primary, 3)

      Choreo.Sankey.Analysis.imbalanced_nodes(sankey)
      Choreo.Sankey.to_mermaid(sankey)
  """

  @type t :: %__MODULE__{
          graph: Yog.Multi.Graph.t(),
          edge_meta: %{optional(Yog.Multi.Graph.edge_id()) => map()},
          clusters: %{String.t() => map()},
          unit: String.t() | nil,
          highlighted_nodes: [Yog.node_id()],
          highlighted_edges: [Yog.Multi.Graph.edge_id() | {Yog.node_id(), Yog.node_id()}]
        }

  defstruct graph: nil,
            edge_meta: %{},
            clusters: %{},
            unit: nil,
            highlighted_nodes: [],
            highlighted_edges: []

  @new_schema [
    unit: [type: :string, required: false, doc: "Optional unit label (e.g. \"$\", \"rps\")."]
  ]

  @node_schema Choreo.Schema.node_opts()

  @flow_schema [
    label: [type: :string, required: false]
  ]

  # ============================================================================
  # Construction
  # ============================================================================

  @doc """
  Creates a new empty Sankey flow graph.

  ## Examples

      iex> sankey = Choreo.Sankey.new(unit: "$")
      iex> sankey.unit
      "$"
  """
  @spec new(keyword()) :: t()
  def new(opts \\ []) do
    validated = NimbleOptions.validate!(opts, @new_schema)
    %__MODULE__{graph: Yog.Multi.directed(), unit: validated[:unit]}
  end

  @doc "Adds a generic node (defaults to `:stage`)."
  @spec add_node(t(), Yog.node_id(), keyword()) :: t()
  def add_node(%__MODULE__{} = sankey, id, opts \\ []) do
    do_add_node(sankey, id, :stage, opts)
  end

  @doc "Adds a source (entry) node."
  @spec add_source(t(), Yog.node_id(), keyword()) :: t()
  def add_source(%__MODULE__{} = sankey, id, opts \\ []) do
    do_add_node(sankey, id, :source, opts)
  end

  @doc "Adds an intermediate stage node."
  @spec add_stage(t(), Yog.node_id(), keyword()) :: t()
  def add_stage(%__MODULE__{} = sankey, id, opts \\ []) do
    do_add_node(sankey, id, :stage, opts)
  end

  @doc "Adds a sink (terminal) node."
  @spec add_sink(t(), Yog.node_id(), keyword()) :: t()
  def add_sink(%__MODULE__{} = sankey, id, opts \\ []) do
    do_add_node(sankey, id, :sink, opts)
  end

  @doc """
  Adds a directed flow edge with a positive numeric `value`.

  Raises `ArgumentError` if `value` is not a positive number.
  """
  @spec flow(t(), Yog.node_id(), Yog.node_id(), number(), keyword()) :: t()
  def flow(sankey, from, to, value, opts \\ [])

  def flow(%__MODULE__{} = sankey, from, to, value, opts)
      when is_number(value) and value > 0 do
    validated = NimbleOptions.validate!(opts, @flow_schema)

    sankey =
      sankey
      |> ensure_node(from)
      |> ensure_node(to)

    meta =
      validated
      |> Map.new()
      |> Map.put(:value, value)
      |> Map.put(:edge_type, :flow)

    {new_graph, edge_id} = Yog.Multi.add_edge(sankey.graph, from, to, value)
    %{sankey | graph: new_graph, edge_meta: Map.put(sankey.edge_meta, edge_id, meta)}
  end

  def flow(%__MODULE__{}, _from, _to, value, _opts) do
    raise ArgumentError, "Sankey flow value must be a positive number, got: #{inspect(value)}"
  end

  # ============================================================================
  # Query Helpers
  # ============================================================================

  @doc "Returns all node IDs in the Sankey graph."
  @spec nodes(t()) :: [Yog.node_id()]
  def nodes(%__MODULE__{graph: graph}), do: Map.keys(graph.nodes)

  @doc "Returns all edges as `{from, to, value}` tuples."
  @spec edges(t()) :: [{Yog.node_id(), Yog.node_id(), number()}]
  def edges(%__MODULE__{graph: graph}) do
    Enum.map(graph.edges, fn {_eid, edge} -> edge end)
  end

  @doc "Returns all edges with metadata as `{from, to, value, meta}` tuples."
  @spec edges_with_meta(t()) :: [{Yog.node_id(), Yog.node_id(), number(), map()}]
  def edges_with_meta(%__MODULE__{graph: graph, edge_meta: edge_meta}) do
    Enum.map(graph.edges, fn {eid, {from, to, value}} ->
      {from, to, value, Map.get(edge_meta, eid, %{})}
    end)
  end

  @doc "Returns source node IDs (nodes with zero incoming flow)."
  @spec sources(t()) :: [Yog.node_id()]
  def sources(%__MODULE__{} = sankey) do
    incoming =
      for {_from, to, _val} <- edges(sankey), into: MapSet.new(), do: to

    sankey
    |> nodes()
    |> Enum.reject(&MapSet.member?(incoming, &1))
    |> Enum.sort_by(&to_string/1)
  end

  @doc "Returns sink node IDs (nodes with zero outgoing flow)."
  @spec sinks(t()) :: [Yog.node_id()]
  def sinks(%__MODULE__{} = sankey) do
    outgoing =
      for {from, _to, _val} <- edges(sankey), into: MapSet.new(), do: from

    sankey
    |> nodes()
    |> Enum.reject(&MapSet.member?(outgoing, &1))
    |> Enum.sort_by(&to_string/1)
  end

  @doc "Converts the Sankey multigraph to a simple `Yog.Graph` (summing parallel edge weights)."
  @spec to_simple_graph(t(), keyword()) :: Yog.Graph.t()
  def to_simple_graph(%__MODULE__{graph: graph}, _opts \\ []) do
    simple = Yog.directed()

    simple =
      Enum.reduce(graph.nodes, simple, fn {id, data}, acc ->
        Yog.Model.add_node(acc, id, data)
      end)

    grouped =
      Enum.reduce(graph.edges, %{}, fn {_eid, {from, to, weight}}, acc ->
        val = if is_number(weight), do: weight, else: 1
        Map.update(acc, {from, to}, val, &(&1 + val))
      end)

    Enum.reduce(grouped, simple, fn {{from, to}, weight}, acc ->
      case Yog.Model.add_edge(acc, from, to, weight) do
        {:ok, g} -> g
        {:error, _} -> acc
      end
    end)
  end

  # ============================================================================
  # Rendering
  # ============================================================================

  @doc """
  Renders the Sankey graph to Mermaid syntax (`:sankey` default or `:flowchart`).
  """
  @spec to_mermaid(t(), keyword()) :: String.t()
  def to_mermaid(%__MODULE__{} = sankey, opts \\ []) do
    Choreo.Sankey.Render.Mermaid.to_mermaid(sankey, opts)
  end

  @doc "Renders the Sankey graph to Graphviz DOT syntax with flow-scaled penwidth."
  @spec to_dot(t(), keyword()) :: String.t()
  def to_dot(%__MODULE__{} = sankey, opts \\ []) do
    Choreo.Sankey.Render.DOT.to_dot(sankey, opts)
  end

  @doc "Returns a theme for `Choreo.Sankey` diagrams."
  @spec theme(atom(), keyword()) :: Choreo.Theme.t()
  def theme(name \\ :default, overrides \\ []) do
    Choreo.Sankey.Render.DOT.theme(name, overrides)
  end

  # ============================================================================
  # Internal helpers
  # ============================================================================

  defp do_add_node(sankey, id, node_type, opts) do
    validated = NimbleOptions.validate!(opts, @node_schema)

    data =
      validated
      |> Map.new()
      |> Map.put(:node_type, node_type)
      |> Map.put_new(:label, to_string(id))

    %{sankey | graph: Yog.Multi.add_node(sankey.graph, id, data)}
  end

  defp ensure_node(sankey, id) do
    if Map.has_key?(sankey.graph.nodes, id) do
      sankey
    else
      do_add_node(sankey, id, :stage, [])
    end
  end

  # ============================================================================
  # Protocols
  # ============================================================================

  defimpl Choreo.DOT do
    def to_dot(sankey, opts), do: Choreo.Sankey.Render.DOT.to_dot(sankey, opts)
  end

  defimpl Choreo.Mermaid do
    def to_mermaid(sankey, opts), do: Choreo.Sankey.Render.Mermaid.to_mermaid(sankey, opts)
  end

  defimpl Choreo.Viewable do
    def rebuild(sankey, new_graph) do
      Choreo.Internal.rebuild_view(sankey, new_graph, %{edge_type: :virtual, value: 1})
    end

    def zoom_predicate(_sankey, 0),
      do: fn _id, data -> data[:node_type] in [:source, :sink] end

    def zoom_predicate(_sankey, _level), do: fn _id, _data -> true end

    def virtual_edge_meta(_sankey), do: %{edge_type: :virtual, value: 1}
  end
end
