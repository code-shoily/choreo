defmodule Choreo.K8s.Render.DOT do
  @moduledoc """
  DOT (Graphviz) rendering for `Choreo.K8s` cluster topologies.
  """

  alias Choreo.Internal
  alias Choreo.K8s
  alias Choreo.Theme

  @doc """
  Renders a Kubernetes topology to a Graphviz DOT string.
  """
  @spec to_dot(K8s.t(), keyword()) :: String.t()
  def to_dot(%K8s{} = k8s, opts \\ []) do
    theme = resolve_theme(Keyword.get(opts, :theme, :default))

    id_map = Map.new(K8s.nodes(k8s), fn id -> {id, Internal.dot_id(id)} end)
    safe_graph = Internal.make_multi_graph_safe(k8s.graph, id_map)
    safe_k8s = %{k8s | graph: safe_graph}
    subgraphs = Internal.build_cluster_subgraphs(safe_k8s, theme)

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
      |> Map.put(:ranksep, 1.0)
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
      |> Map.put(:node_label, &node_label/2)
      |> Map.put(:edge_label, fn edge_id, _w -> edge_label(safe_k8s, edge_id) end)
      |> Map.put(:node_attributes, node_attributes_fn(theme, hl_nodes))
      |> Map.put(:edge_attributes, edge_attributes_fn(safe_k8s, theme, hl_edges))
      |> Map.merge(theme_graph_overrides(theme))
      |> Map.merge(Map.new(opts))

    base_opts = if subgraphs != [], do: Map.put(base_opts, :subgraphs, subgraphs), else: base_opts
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
      name: :k8s_default,
      colors: %{
        ingress: "#0284c7",
        service: "#0d9488",
        deployment: "#326ce5",
        stateful_set: "#4f46e5",
        cron_job: "#7c3aed",
        config_map: "#64748b",
        secret: "#dc2626",
        pvc: "#d97706",
        service_account: "#0891b2",
        hpa: "#16a34a",
        network_policy: "#059669"
      },
      node_fontname: "Helvetica",
      node_fontsize: 11,
      node_fontcolor: "white",
      edge_color: "#64748b",
      edge_fontname: "Helvetica",
      edge_fontsize: 9,
      edge_penwidth: 1.2,
      cluster_fillcolor: "#eff6ff",
      cluster_style: :dashed,
      cluster_color: "#326ce5"
    }
  end

  defp dark_theme do
    %{
      default_theme()
      | name: :k8s_dark,
        graph_bgcolor: "#0f172a",
        edge_color: "#94a3b8",
        cluster_fillcolor: "#1e293b",
        cluster_color: "#38bdf8"
    }
  end

  defp minimal_theme do
    %{
      default_theme()
      | name: :k8s_minimal,
        colors: Map.new(default_theme().colors, fn {k, _} -> {k, "#ffffff"} end),
        node_fontcolor: "#1e293b",
        edge_color: "#334155",
        cluster_fillcolor: "#ffffff",
        cluster_color: "#94a3b8"
    }
  end

  defp warm_theme do
    %{
      default_theme()
      | name: :k8s_warm,
        graph_bgcolor: "#fffbeb",
        cluster_fillcolor: "#fef3c7",
        cluster_color: "#d97706"
    }
  end

  defp forest_theme do
    %{
      default_theme()
      | name: :k8s_forest,
        graph_bgcolor: "#f0fdf4",
        cluster_fillcolor: "#dcfce7",
        cluster_color: "#16a34a"
    }
  end

  defp ocean_theme do
    %{
      default_theme()
      | name: :k8s_ocean,
        graph_bgcolor: "#f0f9ff",
        cluster_fillcolor: "#e0f2fe",
        cluster_color: "#0284c7"
    }
  end

  defp theme_graph_overrides(%Theme{graph_bgcolor: nil}), do: %{}
  defp theme_graph_overrides(%Theme{graph_bgcolor: bg}), do: %{bgcolor: bg}

  defp node_label(_id, data) do
    label = data[:label] || ""

    case data[:node_type] do
      type when type in [:deployment, :stateful_set] ->
        "#{label}\n[x#{data[:replicas] || 1}]"

      :service ->
        if port = data[:port], do: "#{label}\n[:#{port}]", else: label

      :pvc ->
        if storage = data[:storage], do: "#{label}\n[#{storage}]", else: label

      _ ->
        label
    end
  end

  defp node_attributes_fn(theme, hl_nodes) do
    fn id, data ->
      type = Map.get(data, :node_type, :deployment)
      shape = data[:shape] || dot_shape(type)
      fill = data[:fillcolor] || Map.get(theme.colors, type, "#326ce5")
      border = Internal.darken(fill)
      penwidth = to_string(data[:penwidth] || 1.2)

      base = [shape: shape, color: border, penwidth: penwidth]

      if MapSet.member?(hl_nodes, id) do
        [{:fillcolor, "#fef08a"}, {:fontcolor, "#1e293b"} | base]
      else
        [{:fillcolor, fill} | base]
      end
    end
  end

  defp dot_shape(:ingress), do: :invtrapezium
  defp dot_shape(:service), do: :hexagon
  defp dot_shape(:deployment), do: :box3d
  defp dot_shape(:stateful_set), do: :box3d
  defp dot_shape(:cron_job), do: :component
  defp dot_shape(:config_map), do: :note
  defp dot_shape(:secret), do: :diamond
  defp dot_shape(:pvc), do: :cylinder
  defp dot_shape(:service_account), do: :ellipse
  defp dot_shape(:hpa), do: :parallelogram
  defp dot_shape(:network_policy), do: :octagon
  defp dot_shape(_), do: :box

  defp edge_label(k8s, edge_id) do
    meta = Map.get(k8s.edge_meta, edge_id, %{})
    meta[:label] || ""
  end

  defp edge_attributes_fn(k8s, theme, hl_edges) do
    fn from, to, edge_id, _w ->
      meta = Map.get(k8s.edge_meta, edge_id, %{})
      highlighted? = MapSet.member?(hl_edges, edge_id) or MapSet.member?(hl_edges, {from, to})

      base =
        case meta[:edge_type] do
          :routes -> [color: "#0284c7", style: "solid", penwidth: "1.8"]
          :selects -> [color: "#0d9488", style: "solid", penwidth: "1.5"]
          :mounts -> [color: "#d97706", style: "dashed"]
          :uses_sa -> [color: "#0891b2", style: "dotted"]
          :scales -> [color: "#16a34a", style: "dashed"]
          :protects -> [color: "#059669", style: "dashed"]
          :virtual -> [color: "#cbd5e1", style: "dashed"]
          _ -> [color: theme.edge_color, style: "solid"]
        end

      if highlighted? do
        [{:color, "#f59e0b"}, {:penwidth, "2.5"} | Keyword.drop(base, [:color, :penwidth])]
      else
        base
      end
    end
  end
end
