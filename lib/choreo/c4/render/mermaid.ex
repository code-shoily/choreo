defmodule Choreo.C4.Render.Mermaid do
  @moduledoc """
  Mermaid.js rendering for `Choreo.C4` architecture diagrams.

  Produces C4-model-oriented flowchart visualisation:

    * **Person** — circle shape `((Label))`
    * **Software System** — rounded rectangle `[Label]`
    * **Container** — stadium shape `([Label])`
    * **Component** — subroutine shape `[[Label]]`

  Relationships are rendered as directed links with labels.
  Clusters group containers by their parent software system and
  components by their parent container.

  ## Further reading

    * [C4 Model notation](https://c4model.com/)
    * [Mermaid flowchart syntax](https://mermaid.js.org/syntax/flowchart.html)
  """

  alias Choreo.C4
  alias Choreo.Theme

  @doc """
  Renders a C4 model to a Mermaid flowchart string.

  ## Options

    * `:theme` — `:default`, `:dark`, `:warm`, `:forest`, `:ocean`, or a `Choreo.Theme` struct
    * `:direction` — `:lr` (default), `:td`, `:rl`, `:bt`
    * `:highlighted_nodes` — list of node IDs to highlight
    * `:highlighted_edges` — list of edge IDs or `{from, to}` tuples to highlight

  ## Examples

      iex> c4 = Choreo.C4.new()
      iex> c4 = c4
      ...>   |> Choreo.C4.add_person(:user, label: "User")
      ...>   |> Choreo.C4.add_software_system(:app, label: "App")
      ...>   |> Choreo.C4.add_relationship(:user, :app, label: "Uses")
      iex> mermaid = Choreo.C4.Render.Mermaid.to_mermaid(c4)
      iex> String.contains?(mermaid, "graph LR")
      true
      iex> String.contains?(mermaid, "User")
      true
      iex> String.contains?(mermaid, "App")
      true
  """
  @spec to_mermaid(C4.t(), keyword()) :: String.t()
  def to_mermaid(%C4{} = c4, opts \\ []) do
    theme = resolve_theme(Keyword.get(opts, :theme, :default))
    direction = Keyword.get(opts, :direction, :lr)
    subgraphs = Choreo.Internal.build_mermaid_subgraphs(c4)

    hl_nodes = MapSet.new(Keyword.get(opts, :highlighted_nodes, []) || [])
    hl_edges = MapSet.new(Keyword.get(opts, :highlighted_edges, []) || [])

    base_opts =
      Yog.Multi.Mermaid.default_options()
      |> Map.put(:direction, direction)
      |> Map.put(:node_shape, &node_shape_fn/2)
      |> Map.put(:node_label, &node_label/2)
      |> Map.put(:edge_label, fn edge_id, _weight -> edge_label(c4, edge_id) end)
      |> Map.put(:node_attributes, node_attributes_fn(theme, hl_nodes))
      |> Map.put(:edge_attributes, edge_attributes_fn(c4, theme, hl_edges))
      |> Map.put(:default_font_color, theme.node_fontcolor)
      |> Map.put(:default_link_stroke, theme.edge_color)
      |> Map.merge(Map.new(opts))

    base_opts =
      if subgraphs != [], do: Map.put(base_opts, :subgraphs, subgraphs), else: base_opts

    Yog.Multi.Mermaid.to_mermaid(c4.graph, base_opts)
    |> String.replace("stroke_dasharray", "stroke-dasharray")
  end

  # ============================================================================
  # Theme helpers
  # ============================================================================

  @doc false
  def theme(name \\ :default, overrides \\ []) do
    resolve_theme(name) |> Choreo.Theme.override(overrides)
  end

  defp resolve_theme(%Theme{} = theme), do: theme
  defp resolve_theme(name), do: Choreo.C4.Render.DOT.theme(name)

  defp c4_color(%Theme{colors: colors}, key) do
    Map.get(colors, key, "#64748b")
  end

  # ============================================================================
  # Node styling
  # ============================================================================

  defp node_shape_fn(_id, data) do
    case Map.get(data, :node_type, :software_system) do
      :person -> :circle
      :software_system -> :rounded_rect
      :container -> :stadium
      :component -> :subroutine
      _ -> :rounded_rect
    end
  end

  defp node_attributes_fn(theme, hl_nodes) do
    fn id, data ->
      base =
        case Map.get(data, :node_type, :software_system) do
          :person ->
            [
              {:fill, c4_color(theme, :person)},
              {:stroke, Choreo.Internal.darken(c4_color(theme, :person))},
              {:stroke_width, "3px"}
            ]

          :software_system ->
            [
              {:fill, c4_color(theme, :software_system)},
              {:stroke, Choreo.Internal.darken(c4_color(theme, :software_system))},
              {:stroke_width, "2px"}
            ]

          :container ->
            [
              {:fill, c4_color(theme, :container)},
              {:stroke, Choreo.Internal.darken(c4_color(theme, :container))},
              {:stroke_width, "2px"}
            ]

          :component ->
            [
              {:fill, c4_color(theme, :component)},
              {:stroke, Choreo.Internal.darken(c4_color(theme, :component))},
              {:stroke_width, "2px"},
              {:stroke_dasharray, "5 5"}
            ]

          _ ->
            [
              {:fill, c4_color(theme, :software_system)},
              {:stroke, Choreo.Internal.darken(c4_color(theme, :software_system))}
            ]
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
    tech = data[:technology]

    if tech && tech != "" do
      "#{label}\n[#{tech}]"
    else
      label
    end
  end

  # ============================================================================
  # Edge styling
  # ============================================================================

  defp edge_attributes_fn(c4, theme, hl_edges) do
    fn from, to, edge_id, _weight ->
      meta = Map.get(c4.edge_meta, edge_id, %{})

      if meta[:edge_type] == :virtual do
        [{:stroke, "#cbd5e1"}, {:stroke_width, "1px"}, {:stroke_dasharray, "5 5"}]
      else
        base = [{:stroke, theme.edge_color}, {:stroke_width, "2px"}]

        # Handle highlighting: Omit stroke/stroke_width if edge is highlighted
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
  end

  defp edge_label(c4, edge_id) do
    meta = Map.get(c4.edge_meta, edge_id, %{})
    label = meta[:label] || ""
    tech = meta[:technology]

    cond do
      tech && tech != "" ->
        "\"#{label} [#{tech}]\""

      label != "" ->
        "\"#{label}\""

      true ->
        ""
    end
  end
end
