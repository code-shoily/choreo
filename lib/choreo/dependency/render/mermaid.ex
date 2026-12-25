defmodule Choreo.Dependency.Render.Mermaid do
  @moduledoc """
  Mermaid.js rendering for `Choreo.Dependency` graphs.

  Produces dependency-oriented visualisation:

    * **Applications** — subroutine shapes
    * **Libraries** — cylinder shapes
    * **Modules** — rounded rectangles
    * **Interfaces** — rhombus shapes
    * **Tests** — rounded rectangles

  Edge styles:
    * **uses** — solid grey
    * **imports** — dashed
    * **calls** — dotted (styled as dashed in Mermaid with small dashes)
    * **inherits** — solid bold
    * **dev** — dashed grey

  Layout is top-to-bottom by default so dependencies point downward.
  """

  alias Choreo.Theme

  @doc """
  Renders a dependency graph to a Mermaid diagram string.

  ## Options

    * `:syntax` — `:flowchart` (default) or `:class_diagram` (native `classDiagram` syntax)
    * `:theme` — `:default`, `:dark`, `:minimal`, `:warm`, `:forest`, `:ocean`, or a `Choreo.Theme` struct (for `:flowchart` syntax)
    * `:direction` — `:td` (default), `:lr`, `:bt`, `:rl`
    * `:highlighted_nodes` — list of node IDs to highlight (for `:flowchart` syntax)
    * `:highlighted_edges` — list of edge IDs/tuples to highlight (for `:flowchart` syntax)

  ## Examples

      iex> deps = Choreo.Dependency.new()
      iex> deps = deps
      ...>   |> Choreo.Dependency.add_application(:api, label: "API")
      ...>   |> Choreo.Dependency.add_module(:auth, label: "Auth")
      ...>   |> Choreo.Dependency.depends_on(:api, :auth)
      iex> mermaid = Choreo.Dependency.Render.Mermaid.to_mermaid(deps)
      iex> String.contains?(mermaid, "graph TD")
      true
      iex> String.contains?(mermaid, "API")
      true
      iex> String.contains?(mermaid, "Auth")
      true

      iex> deps = Choreo.Dependency.new() |> Choreo.Dependency.add_application(:api)
      iex> mermaid = Choreo.Dependency.Render.Mermaid.to_mermaid(deps, syntax: :class_diagram)
      iex> String.contains?(mermaid, "classDiagram")
      true
      iex> String.contains?(mermaid, "class api")
      true
  """
  @spec to_mermaid(Choreo.Dependency.t(), keyword()) :: String.t()
  def to_mermaid(%Choreo.Dependency{} = deps, opts \\ []) do
    case Keyword.get(opts, :syntax, :flowchart) do
      :class_diagram ->
        to_native_class_diagram(deps, opts)

      :flowchart ->
        theme = resolve_theme(Keyword.get(opts, :theme, :default))
        direction = Keyword.get(opts, :direction, :td)
        subgraphs = Choreo.Internal.build_mermaid_subgraphs(deps)
        cycle_edges = cycle_edge_set(deps)

        hl_nodes = MapSet.new(Keyword.get(opts, :highlighted_nodes, []) || [])
        hl_edges = MapSet.new(Keyword.get(opts, :highlighted_edges, []) || [])

        base_opts =
          Yog.Multi.Mermaid.default_options()
          |> Map.put(:direction, direction)
          |> Map.put(:node_shape, &node_shape_fn/2)
          |> Map.put(:node_label, &node_label/2)
          |> Map.put(:edge_label, fn edge_id, _weight ->
            deps |> edge_label(edge_id) |> Choreo.Render.Mermaid.sanitize_edge_label()
          end)
          |> Map.put(
            :node_attributes,
            Choreo.Render.Flowchart.with_highlight_fontcolor(
              node_attributes_fn(theme, hl_nodes),
              hl_nodes
            )
          )
          |> Map.put(:edge_attributes, edge_attributes_fn(deps, cycle_edges, theme, hl_edges))
          |> Map.put(:default_font_color, theme.node_fontcolor)
          |> Map.put(:default_link_stroke, theme.edge_color)
          |> Map.merge(Map.new(opts))

        base_opts =
          if subgraphs != [], do: Map.put(base_opts, :subgraphs, subgraphs), else: base_opts

        Yog.Multi.Mermaid.to_mermaid(deps.graph, base_opts)
        |> Choreo.Render.Flowchart.normalize_output()
    end
  end

  defp to_native_class_diagram(deps, opts) do
    direction = Keyword.get(opts, :direction, :td)
    direction_part = "  direction #{String.upcase(to_string(direction))}\n"
    id_map = Choreo.Render.Mermaid.native_id_map(Map.keys(deps.graph.nodes), "dep")

    class_defs =
      deps.graph.nodes
      |> Enum.sort_by(fn {id, _data} -> id end)
      |> Enum.map_join("\n", fn {id, data} ->
        label = Choreo.Render.Mermaid.native_label(data[:label] || to_string(id))
        safe_id = Map.fetch!(id_map, id)

        stereotype =
          case data[:node_type] do
            :application -> "<<application>>"
            :library -> "<<library>>"
            :module -> "<<module>>"
            :interface -> "<<interface>>"
            :test -> "<<test>>"
            _ -> ""
          end

        if stereotype != "" do
          "  class #{safe_id}[\"#{label}\"] {\n    #{stereotype}\n  }"
        else
          "  class #{safe_id}[\"#{label}\"]"
        end
      end)

    relations =
      deps.graph.edges
      |> Map.keys()
      |> Enum.sort()
      |> Enum.map_join("\n", fn edge_id ->
        {from, to, _weight} = Map.get(deps.graph.edges, edge_id)
        meta = Map.get(deps.edge_meta, edge_id, %{})
        type = meta[:type] || :uses

        arrow =
          case type do
            :inherits -> "--|>"
            :imports -> "..>"
            :calls -> "..>"
            :uses -> "-->"
            :dev -> "..>"
            _ -> "-->"
          end

        label = Choreo.Render.Mermaid.native_label(meta[:label] || to_string(type))
        safe_from = Map.fetch!(id_map, from)
        safe_to = Map.fetch!(id_map, to)
        "  #{safe_from} #{arrow} #{safe_to} : #{label}"
      end)

    "classDiagram\n" <> direction_part <> class_defs <> "\n" <> relations <> "\n"
  end

  # ============================================================================
  # Cycle highlighting
  # ============================================================================

  defp cycle_edge_set(deps) do
    cycles = Choreo.Dependency.Analysis.cyclic_dependencies(deps)

    cycles
    |> Enum.flat_map(fn path ->
      path
      |> Enum.chunk_every(2, 1, :discard)
      |> Enum.map(fn [from, to] -> {from, to} end)
    end)
    |> MapSet.new()
  end

  # ============================================================================
  # Theme helpers
  # ============================================================================

  @doc false
  def theme(name \\ :default, overrides \\ []) do
    resolve_theme(name) |> Choreo.Theme.override(overrides)
  end

  defp resolve_theme(%Theme{} = theme), do: theme
  defp resolve_theme(name), do: Choreo.Dependency.Render.DOT.theme(name)

  defp dep_color(%Theme{colors: colors}, key) do
    Map.get(colors, key, "#64748b")
  end

  # ============================================================================
  # Node styling
  # ============================================================================

  defp node_shape_fn(_id, data) do
    case Map.get(data, :node_type, :module) do
      :application -> :subroutine
      :library -> :cylinder
      :module -> :rounded_rect
      :interface -> :rhombus
      :test -> :rounded_rect
      _ -> :rounded_rect
    end
  end

  defp node_attributes_fn(theme, hl_nodes) do
    fn id, data ->
      base =
        case Map.get(data, :node_type, :module) do
          :application ->
            [
              {:fill, dep_color(theme, :application)},
              {:stroke, Choreo.Internal.darken(dep_color(theme, :application))}
            ]

          :library ->
            [
              {:fill, dep_color(theme, :library)},
              {:stroke, Choreo.Internal.darken(dep_color(theme, :library))}
            ]

          :module ->
            [
              {:fill, dep_color(theme, :module)},
              {:stroke, Choreo.Internal.darken(dep_color(theme, :module))}
            ]

          :interface ->
            [
              {:fill, dep_color(theme, :interface)},
              {:stroke, Choreo.Internal.darken(dep_color(theme, :interface))}
            ]

          :test ->
            [
              {:fill, dep_color(theme, :test)},
              {:stroke, Choreo.Internal.darken(dep_color(theme, :test))}
            ]

          _ ->
            [
              {:fill, dep_color(theme, :module)},
              {:stroke, Choreo.Internal.darken(dep_color(theme, :module))}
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
    data[:label] || ""
  end

  # ============================================================================
  # Edge styling
  # ============================================================================

  defp edge_attributes_fn(deps, cycle_edges, theme, hl_edges) do
    fn from, to, edge_id, _weight ->
      meta = Map.get(deps.edge_meta, edge_id, %{})

      if meta[:edge_type] == :virtual do
        [{:stroke, "#cbd5e1"}, {:stroke_width, "1px"}, {:stroke_dasharray, "5 5"}]
      else
        base = dep_type_attrs(meta[:type] || :uses, theme)

        # Highlight cycle edges in red and thick stroke
        base =
          if MapSet.member?(cycle_edges, {from, to}) do
            [
              {:stroke, "#ef4444"},
              {:stroke_width, "3px"} | Keyword.drop(base, [:stroke, :stroke_width])
            ]
          else
            base
          end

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

  defp dep_type_attrs(:imports, theme),
    do: [{:stroke, theme.edge_color}, {:stroke_width, "2px"}]

  defp dep_type_attrs(:calls, theme),
    do: [{:stroke, theme.edge_color}, {:stroke_width, "2px"}]

  defp dep_type_attrs(:inherits, theme), do: [{:stroke, theme.edge_color}, {:stroke_width, "3px"}]

  defp dep_type_attrs(:dev, _theme),
    do: [{:stroke, "#9ca3af"}, {:stroke_width, "1.5px"}]

  defp dep_type_attrs(_, theme), do: [{:stroke, theme.edge_color}, {:stroke_width, "2px"}]

  defp edge_label(deps, edge_id) do
    meta = Map.get(deps.edge_meta, edge_id, %{})
    meta[:label] || ""
  end
end
