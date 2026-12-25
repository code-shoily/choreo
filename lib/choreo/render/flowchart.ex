defmodule Choreo.Render.Flowchart do
  @moduledoc false

  alias Choreo.Theme

  @doc """
  Extracts `{highlighted_nodes, highlighted_edges}` as `MapSet`s from render options.
  """
  @spec highlight_sets(keyword()) :: {MapSet.t(), MapSet.t()}
  def highlight_sets(opts) do
    hl_nodes = MapSet.new(Keyword.get(opts, :highlighted_nodes, []) || [])
    hl_edges = MapSet.new(Keyword.get(opts, :highlighted_edges, []) || [])
    {hl_nodes, hl_edges}
  end

  @doc """
  Converts a simple-graph diagram (`%Yog.Graph{}`) into a virtual multigraph map
  `%{graph: multi_graph, edge_meta: multi_edge_meta}` for `Yog.Multi.Mermaid`.
  """
  @spec simple_to_virtual_multi(%{graph: Yog.Graph.t(), edge_meta: map()}) :: %{
          graph: Yog.Multi.Graph.t(),
          edge_meta: map()
        }
  def simple_to_virtual_multi(diagram) do
    {multi_graph, edge_id_map} = Choreo.Internal.to_multi_graph(diagram.graph)

    multi_edge_meta =
      Map.new(edge_id_map, fn {edge_id, {from, to}} ->
        {edge_id, Map.get(diagram.edge_meta, {from, to}, %{})}
      end)

    %{graph: multi_graph, edge_meta: multi_edge_meta}
  end

  @doc """
  Renders a `Yog.Multi.Graph` to a Mermaid flowchart using shared option wiring,
  theme defaults, optional subgraphs, and `stroke-dasharray` normalization.
  """
  @spec render(Yog.Multi.Graph.t(), Theme.t(), keyword(), map()) :: String.t()
  def render(%Yog.Multi.Graph{} = graph, %Theme{} = theme, opts, config) do
    default_direction = Map.get(config, :default_direction, :td)
    direction = Keyword.get(opts, :direction, default_direction)
    subgraphs = Map.get(config, :subgraphs, [])

    {hl_nodes, _hl_edges} = highlight_sets(opts)
    edge_label_fn = Map.fetch!(config, :edge_label)
    node_attributes_fn = with_highlight_fontcolor(Map.fetch!(config, :node_attributes), hl_nodes)

    safe_edge_label_fn = fn eid, weight ->
      eid |> edge_label_fn.(weight) |> Choreo.Render.Mermaid.sanitize_edge_label()
    end

    base =
      Yog.Multi.Mermaid.default_options()
      |> Map.put(:direction, direction)
      |> Map.put(:node_label, Map.fetch!(config, :node_label))
      |> Map.put(:edge_label, safe_edge_label_fn)
      |> Map.put(:node_shape, Map.fetch!(config, :node_shape))
      |> Map.put(:node_attributes, node_attributes_fn)
      |> Map.put(:edge_attributes, Map.fetch!(config, :edge_attributes))
      |> Map.put(:default_font_color, theme.node_fontcolor)
      |> maybe_put_link_stroke(theme, Map.get(config, :link_stroke, true))
      |> Map.merge(Map.new(opts))
      |> maybe_put_subgraphs(subgraphs)

    graph
    |> Yog.Multi.Mermaid.to_mermaid(base)
    |> normalize_output()
  end

  @doc false
  def with_highlight_fontcolor(attr_fn, hl_nodes) do
    fn id, data ->
      attrs = attr_fn.(id, data)

      if MapSet.member?(hl_nodes, id) do
        [{:Color, "#1e293b"} | attrs]
      else
        attrs
      end
    end
  end

  @doc false
  def normalize_output(mermaid) do
    mermaid
    |> String.replace("stroke_dasharray", "stroke-dasharray")
    |> String.replace("Color:", "color:")
  end

  defp maybe_put_link_stroke(base, theme, true),
    do: Map.put(base, :default_link_stroke, theme.edge_color)

  defp maybe_put_link_stroke(base, _theme, false), do: base

  defp maybe_put_subgraphs(base, []), do: base
  defp maybe_put_subgraphs(base, subgraphs), do: Map.put(base, :subgraphs, subgraphs)
end
