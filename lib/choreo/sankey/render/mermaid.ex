defmodule Choreo.Sankey.Render.Mermaid do
  @moduledoc """
  Mermaid.js rendering for `Choreo.Sankey`.

  Supports two syntaxes:

    * `:sankey` (default) — native Mermaid `sankey-beta` syntax (`source,target,value`).
      Raises `ArgumentError` if the graph contains a cycle.
    * `:flowchart` — left-to-right `graph LR` flowchart.
  """

  alias Choreo.Internal
  alias Choreo.Render.Flowchart
  alias Choreo.Render.Mermaid, as: MermaidRender
  alias Choreo.Sankey
  alias Choreo.Theme

  @doc "Renders a Sankey flow graph to Mermaid syntax."
  @spec to_mermaid(Sankey.t(), keyword()) :: String.t()
  def to_mermaid(%Sankey{} = sankey, opts \\ []) do
    case Keyword.get(opts, :syntax, :sankey) do
      :flowchart -> to_flowchart(sankey, opts)
      :sankey -> to_native_sankey(sankey)
    end
  end

  @doc false
  def theme(name \\ :default, overrides \\ []) do
    resolve_theme(name) |> Theme.override(overrides)
  end

  defp to_native_sankey(%Sankey{} = sankey) do
    if Choreo.Sankey.Analysis.cyclic?(sankey) do
      raise ArgumentError, "Sankey contains a cycle and cannot be rendered with :sankey syntax"
    end

    lines =
      sankey.graph.edges
      |> Enum.sort_by(fn {edge_id, _} -> edge_id end)
      |> Enum.map(fn {_eid, {from, to, value}} ->
        from_label = sanitize_csv_label(node_display_label(sankey, from))
        to_label = sanitize_csv_label(node_display_label(sankey, to))
        "#{from_label},#{to_label},#{value}"
      end)

    Enum.join(["sankey-beta", "" | lines], "\n") <> "\n"
  end

  defp to_flowchart(%Sankey{} = sankey, opts) do
    theme = resolve_theme(Keyword.get(opts, :theme, :default))
    {hl_nodes, hl_edges} = Flowchart.highlight_sets(opts)

    Flowchart.render(sankey.graph, theme, opts, %{
      default_direction: :lr,
      node_shape: &node_shape_fn/2,
      node_label: fn _id, data -> data[:label] || "" end,
      edge_label: fn _eid, weight -> format_value(weight, sankey.unit) end,
      node_attributes: node_attributes_fn(theme, hl_nodes),
      edge_attributes: edge_attributes_fn(theme, hl_edges)
    })
  end

  defp node_display_label(sankey, id) do
    case Map.get(sankey.graph.nodes, id) do
      %{label: label} when is_binary(label) and label != "" -> label
      _ -> to_string(id)
    end
  end

  defp sanitize_csv_label(label) do
    label
    |> MermaidRender.native_label()
    |> String.replace(",", " ")
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
  end

  defp resolve_theme(%Theme{} = theme), do: theme
  defp resolve_theme(name), do: Choreo.Sankey.Render.DOT.theme(name)

  defp node_shape_fn(_id, data) do
    case Map.get(data, :node_type, :stage) do
      :source -> :stadium
      :sink -> :rounded_rect
      _ -> :subroutine
    end
  end

  defp node_attributes_fn(theme, hl_nodes) do
    fn id, data ->
      type = Map.get(data, :node_type, :stage)
      fill = data[:fillcolor] || Map.get(theme.colors, type, "#6366f1")
      base = [{:fill, fill}, {:stroke, Internal.darken(fill)}, {:stroke_width, "2px"}]
      if MapSet.member?(hl_nodes, id), do: Keyword.drop(base, [:fill]), else: base
    end
  end

  defp edge_attributes_fn(theme, hl_edges) do
    fn from, to, edge_id, _w ->
      base = [{:stroke, theme.edge_color}, {:stroke_width, "2px"}]

      if MapSet.member?(hl_edges, edge_id) or MapSet.member?(hl_edges, {from, to}) do
        Keyword.drop(base, [:stroke, :stroke_width])
      else
        base
      end
    end
  end

  defp format_value(weight, nil), do: to_string(weight)
  defp format_value(weight, "$"), do: "$#{weight}"
  defp format_value(weight, unit), do: "#{weight} #{unit}"
end
