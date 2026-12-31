defmodule Choreo.Sankey.Render.DOT do
  @moduledoc """
  DOT (Graphviz) rendering for `Choreo.Sankey` with flow-scaled edge `penwidth`.
  """

  alias Choreo.Internal
  alias Choreo.Sankey
  alias Choreo.Theme

  @doc "Renders a Sankey flow graph to a Graphviz DOT string."
  @spec to_dot(Sankey.t(), keyword()) :: String.t()
  def to_dot(%Sankey{} = sankey, opts \\ []) do
    theme = resolve_theme(Keyword.get(opts, :theme, :default))

    id_map = Map.new(Sankey.nodes(sankey), fn id -> {id, Internal.dot_id(id)} end)
    safe_graph = Internal.make_multi_graph_safe(sankey.graph, id_map)
    safe_sankey = %{sankey | graph: safe_graph}

    max_val =
      sankey
      |> Sankey.edges()
      |> Enum.map(fn {_f, _t, v} -> if is_number(v), do: v, else: 1 end)
      |> Enum.max(fn -> 1 end)

    hl_nodes =
      opts
      |> Keyword.get(:highlighted_nodes, [])
      |> Kernel.||([])
      |> Enum.map(&Internal.dot_id/1)
      |> MapSet.new()

    hl_edges =
      opts
      |> Keyword.get(:highlighted_edges, [])
      |> Kernel.||([])
      |> Enum.map(fn
        {from, to} -> {Internal.dot_id(from), Internal.dot_id(to)}
        other -> other
      end)
      |> MapSet.new()

    base_opts =
      Yog.Render.DOT.default_options()
      |> Map.put(:rankdir, :lr)
      |> Map.put(:splines, :spline)
      |> Map.put(:nodesep, 0.5)
      |> Map.put(:ranksep, 1.2)
      |> Map.put(:node_shape, :box)
      |> Map.put(:node_style, :filled)
      |> Map.put(:node_color, "white")
      |> Map.put(:node_fontname, theme.node_fontname)
      |> Map.put(:node_fontsize, theme.node_fontsize)
      |> Map.put(:node_fontcolor, theme.node_fontcolor)
      |> Map.put(:edge_color, theme.edge_color)
      |> Map.put(:edge_fontname, theme.edge_fontname)
      |> Map.put(:edge_fontsize, theme.edge_fontsize)
      |> Map.put(:edge_penwidth, theme.edge_penwidth)
      |> Map.put(:arrowhead, :normal)
      |> Map.put(:node_label, fn _id, data -> data[:label] || "" end)
      |> Map.put(:edge_label, fn _eid, weight -> format_value(weight, safe_sankey.unit) end)
      |> Map.put(:node_attributes, node_attributes_fn(theme, hl_nodes))
      |> Map.put(:edge_attributes, edge_attributes_fn(theme, max_val, hl_edges))
      |> Map.merge(theme_graph_overrides(theme))
      |> Map.merge(Map.new(opts))

    Yog.Multi.DOT.to_dot(safe_graph, base_opts)
  end

  @doc false
  def theme(name \\ :default, overrides \\ []) do
    resolve_theme(name) |> Theme.override(overrides)
  end

  defp resolve_theme(%Theme{} = theme), do: theme
  defp resolve_theme(:dark), do: dark_theme()
  defp resolve_theme(:minimal), do: minimal_theme()
  defp resolve_theme(:warm), do: warm_theme()
  defp resolve_theme(:forest), do: forest_theme()
  defp resolve_theme(:ocean), do: ocean_theme()
  defp resolve_theme(_), do: default_theme()

  defp default_theme do
    %Theme{
      name: :sankey_default,
      colors: %{source: "#0284c7", stage: "#6366f1", sink: "#16a34a"},
      node_fontname: "Helvetica",
      node_fontsize: 11,
      node_fontcolor: "white",
      edge_color: "#64748b",
      edge_fontname: "Helvetica",
      edge_fontsize: 9,
      edge_penwidth: 1.5
    }
  end

  defp dark_theme do
    %{default_theme() | name: :sankey_dark, graph_bgcolor: "#0f172a", edge_color: "#94a3b8"}
  end

  defp minimal_theme do
    %{
      default_theme()
      | name: :sankey_minimal,
        colors: %{source: "#ffffff", stage: "#ffffff", sink: "#ffffff"},
        node_fontcolor: "#1e293b",
        edge_color: "#334155"
    }
  end

  defp warm_theme do
    %{
      default_theme()
      | name: :sankey_warm,
        colors: %{source: "#ea580c", stage: "#d97706", sink: "#ca8a04"},
        graph_bgcolor: "#fffbeb"
    }
  end

  defp forest_theme do
    %{
      default_theme()
      | name: :sankey_forest,
        colors: %{source: "#0f766e", stage: "#15803d", sink: "#047857"},
        graph_bgcolor: "#f0fdf4"
    }
  end

  defp ocean_theme do
    %{
      default_theme()
      | name: :sankey_ocean,
        colors: %{source: "#0284c7", stage: "#0891b2", sink: "#1d4ed8"},
        graph_bgcolor: "#f0f9ff"
    }
  end

  defp theme_graph_overrides(%Theme{graph_bgcolor: nil}), do: %{}
  defp theme_graph_overrides(%Theme{graph_bgcolor: bg}), do: %{bgcolor: bg}

  defp node_attributes_fn(theme, hl_nodes) do
    fn id, data ->
      type = Map.get(data, :node_type, :stage)
      fill = data[:fillcolor] || Map.get(theme.colors, type, "#6366f1")
      base = [shape: data[:shape] || :box, color: Internal.darken(fill)]

      if MapSet.member?(hl_nodes, id) do
        [{:fillcolor, "#fef08a"}, {:fontcolor, "#1e293b"} | base]
      else
        [{:fillcolor, fill} | base]
      end
    end
  end

  defp edge_attributes_fn(theme, max_val, hl_edges) do
    fn from, to, edge_id, weight ->
      ratio = if is_number(weight) and max_val > 0, do: weight / max_val, else: 0.25
      penwidth = Float.round(1.0 + ratio * 7.0, 2) |> to_string()
      highlighted? = MapSet.member?(hl_edges, edge_id) or MapSet.member?(hl_edges, {from, to})
      color = if highlighted?, do: "#f59e0b", else: theme.edge_color
      [color: color, penwidth: penwidth]
    end
  end

  defp format_value(weight, nil), do: to_string(weight)
  defp format_value(weight, "$"), do: "$#{weight}"
  defp format_value(weight, unit), do: "#{weight} #{unit}"
end
