defmodule Choreo.Dataflow.Render.Mermaid do
  @moduledoc """
  Mermaid.js rendering for `Choreo.Dataflow` pipeline diagrams.

  Produces dataflow-oriented visualisation:

    * **Sources** — stadium shape (data enters)
    * **Sinks** — rounded rectangles (data exits)
    * **Transforms** — subroutine rectangles (processing)
    * **Buffers** — cylinders (queues / topics)
    * **Conditionals** — rhombus (branching decisions)
    * **Merges** — trapezoid (joining streams)

  Edge styles:
    * **Normal** — solid grey
    * **Error** — dashed red
    * **Retry** — dashed orange
    * **Dead letter** — dashed grey
    * **Virtual** — dashed light grey

  Clusters are rendered as Mermaid subgraphs with optional fill colours.

  ## Further reading

    * [Dataflow Programming (Wikipedia)](https://en.wikipedia.org/wiki/Dataflow_programming)
    * [Enterprise Integration Patterns](https://www.enterpriseintegrationpatterns.com/)
  """

  alias Choreo.Render.Flowchart
  alias Choreo.Theme

  @doc """
  Renders a dataflow pipeline to a Mermaid flowchart string.

  ## Options

    * `:theme` — `:default`, `:dark`, `:minimal`, `:warm`, `:forest`, `:ocean`, or a `Choreo.Theme` struct
    * `:direction` — `:td` (default), `:lr`, `:bt`, `:rl`
    * `:highlighted_nodes` — list of node IDs to highlight
    * `:highlighted_edges` — list of `{from, to}` tuples to highlight
    * Any other option accepted by `Yog.Multi.Mermaid.to_mermaid/2`

  ## Examples

      iex> flow = Choreo.Dataflow.new()
      iex> flow = flow
      ...>   |> Choreo.Dataflow.add_source(:in, label: "Input")
      ...>   |> Choreo.Dataflow.add_transform(:proc, label: "Process")
      ...>   |> Choreo.Dataflow.add_sink(:out, label: "Output")
      ...>   |> Choreo.Dataflow.connect(:in, :proc, data_type: "raw")
      ...>   |> Choreo.Dataflow.connect(:proc, :out, data_type: "result")
      iex> mermaid = Choreo.Dataflow.Render.Mermaid.to_mermaid(flow)
      iex> String.contains?(mermaid, "graph TD")
      true
      iex> String.contains?(mermaid, "Input")
      true
      iex> String.contains?(mermaid, "Output")
      true
  """
  @spec to_mermaid(Choreo.Dataflow.t(), keyword()) :: String.t()
  def to_mermaid(%Choreo.Dataflow{} = flow, opts \\ []) do
    theme = resolve_theme(Keyword.get(opts, :theme, :default))
    virtual_flow = Flowchart.simple_to_virtual_multi(flow)
    {hl_nodes, hl_edges} = Flowchart.highlight_sets(opts)

    Flowchart.render(virtual_flow.graph, theme, opts, %{
      subgraphs: Choreo.Internal.build_mermaid_subgraphs(flow),
      link_stroke: false,
      node_label: &node_label/2,
      edge_label: fn edge_id, _weight -> edge_label(virtual_flow, edge_id) end,
      node_shape: &node_shape_fn/2,
      node_attributes: node_attributes_fn(theme, hl_nodes),
      edge_attributes: edge_attributes_fn(virtual_flow, theme, hl_edges)
    })
  end

  @doc """
  Returns a theme for `Choreo.Dataflow` Mermaid diagrams.
  """
  @spec theme(atom(), keyword()) :: Theme.t()
  def theme(name \\ :default, overrides \\ []) do
    resolve_theme(name) |> Choreo.Theme.override(overrides)
  end

  # ============================================================================
  # Theme helpers
  # ============================================================================

  defp resolve_theme(%Theme{} = theme), do: theme
  defp resolve_theme(name), do: Choreo.Dataflow.Render.DOT.theme(name)

  defp df_color(%Theme{colors: colors}, key) do
    Map.get(colors, key, "#64748b")
  end

  # ============================================================================
  # Node styling
  # ============================================================================

  defp node_shape_fn(_id, data) do
    case Map.get(data, :node_type, :transform) do
      :source -> :stadium
      :sink -> :rounded_rect
      :transform -> :subroutine
      :buffer -> :cylinder
      :conditional -> :rhombus
      :merge -> :trapezoid
      _ -> :subroutine
    end
  end

  defp node_attributes_fn(theme, hl_nodes) do
    fn id, data ->
      base =
        case Map.get(data, :node_type, :transform) do
          :source -> [{:fill, df_color(theme, :source)}]
          :sink -> [{:fill, df_color(theme, :sink)}]
          :transform -> [{:fill, df_color(theme, :transform)}]
          :buffer -> [{:fill, df_color(theme, :buffer)}]
          :conditional -> [{:fill, df_color(theme, :conditional)}]
          :merge -> [{:fill, df_color(theme, :merge)}]
          _ -> [{:fill, df_color(theme, :transform)}]
        end

      base =
        if color = data[:fillcolor],
          do: [{:fill, color} | Keyword.delete(base, :fill)],
          else: base

      base =
        if penwidth = data[:penwidth],
          do: [{:stroke_width, "#{penwidth}px"} | base],
          else: base

      if MapSet.member?(hl_nodes, id) do
        Keyword.drop(base, [:fill])
      else
        base
      end
    end
  end

  defp node_label(_id, data) do
    label = data[:label] || ""

    label =
      if rate = data[:rate] do
        "#{label}\n#{rate} evt/s"
      else
        label
      end

    if capacity = data[:capacity] do
      "#{label}\n(cap: #{capacity})"
    else
      label
    end
  end

  # ============================================================================
  # Edge styling
  # ============================================================================

  defp edge_attributes_fn(flow, theme, hl_edges) do
    fn from, to, edge_id, _weight ->
      meta = Map.get(flow.edge_meta, edge_id, %{})

      base = path_type_attrs(meta[:path_type] || :normal, theme)

      is_highlighted =
        MapSet.member?(hl_edges, edge_id) or
          MapSet.member?(hl_edges, {from, to})

      if is_highlighted do
        Keyword.drop(base, [:stroke, :stroke_width])
      else
        base
      end
    end
  end

  defp path_type_attrs(:virtual, _theme) do
    [{:stroke, "#cbd5e1"}, {:stroke_width, "1px"}, {:stroke_dasharray, "5 5"}]
  end

  defp path_type_attrs(:error, _theme) do
    [{:stroke, "#ef4444"}, {:stroke_width, "2px"}, {:stroke_dasharray, "5 5"}]
  end

  defp path_type_attrs(:retry, _theme) do
    [{:stroke, "#f97316"}, {:stroke_width, "2px"}, {:stroke_dasharray, "2 2"}]
  end

  defp path_type_attrs(:dead_letter, _theme) do
    [{:stroke, "#9ca3af"}, {:stroke_width, "2px"}, {:stroke_dasharray, "5 5"}]
  end

  defp path_type_attrs(_, theme) do
    [{:stroke, theme.edge_color}, {:stroke_width, "1px"}]
  end

  defp edge_label(flow, edge_id) do
    meta = Map.get(flow.edge_meta, edge_id, %{})
    label = meta[:label]
    rate = meta[:rate]

    case {label, rate} do
      {nil, nil} -> ""
      {label, nil} -> label
      {nil, rate} -> "#{rate} evt/s"
      {label, rate} -> "#{label}\n#{rate} evt/s"
    end
  end
end
