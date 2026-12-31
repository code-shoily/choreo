defmodule Choreo.IAM.Render.DOT do
  @moduledoc """
  DOT (Graphviz) rendering for `Choreo.IAM` permission graphs.
  """

  alias Choreo.IAM
  alias Choreo.Internal
  alias Choreo.Theme

  @doc """
  Renders an IAM model to a Graphviz DOT string.
  """
  @spec to_dot(IAM.t(), keyword()) :: String.t()
  def to_dot(%IAM{} = iam, opts \\ []) do
    theme = resolve_theme(Keyword.get(opts, :theme, :default))

    id_map = Map.new(IAM.nodes(iam), fn id -> {id, Internal.dot_id(id)} end)
    safe_graph = Internal.make_multi_graph_safe(iam.graph, id_map)
    safe_iam = %{iam | graph: safe_graph}
    subgraphs = Internal.build_cluster_subgraphs(safe_iam, theme)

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
      |> Map.put(:edge_label, fn edge_id, _w -> edge_label(safe_iam, edge_id) end)
      |> Map.put(:node_attributes, node_attributes_fn(theme, hl_nodes))
      |> Map.put(:edge_attributes, edge_attributes_fn(safe_iam, theme, hl_edges))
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
      name: :iam_default,
      colors: %{
        user: "#2563eb",
        service_account: "#0d9488",
        group: "#6366f1",
        role: "#d97706",
        policy: "#475569",
        resource: "#16a34a"
      },
      node_fontname: "Helvetica",
      node_fontsize: 11,
      node_fontcolor: "white",
      edge_color: "#64748b",
      edge_fontname: "Helvetica",
      edge_fontsize: 9,
      edge_penwidth: 1.2,
      cluster_fillcolor: "#f8fafc",
      cluster_style: :dashed,
      cluster_color: "#94a3b8"
    }
  end

  defp dark_theme do
    %{
      default_theme()
      | name: :iam_dark,
        graph_bgcolor: "#0f172a",
        edge_color: "#94a3b8",
        cluster_fillcolor: "#1e293b",
        cluster_color: "#475569"
    }
  end

  defp minimal_theme do
    %{
      default_theme()
      | name: :iam_minimal,
        colors: %{
          user: "#ffffff",
          service_account: "#ffffff",
          group: "#ffffff",
          role: "#ffffff",
          policy: "#ffffff",
          resource: "#ffffff"
        },
        node_fontcolor: "#1e293b",
        edge_color: "#334155",
        cluster_fillcolor: "#ffffff",
        cluster_color: "#94a3b8"
    }
  end

  defp warm_theme do
    %{
      default_theme()
      | name: :iam_warm,
        colors: %{
          user: "#ea580c",
          service_account: "#d97706",
          group: "#b45309",
          role: "#dc2626",
          policy: "#78716c",
          resource: "#ca8a04"
        },
        graph_bgcolor: "#fffbeb",
        cluster_fillcolor: "#fef3c7",
        cluster_color: "#d97706"
    }
  end

  defp forest_theme do
    %{
      default_theme()
      | name: :iam_forest,
        colors: %{
          user: "#15803d",
          service_account: "#0f766e",
          group: "#166534",
          role: "#4d7c0f",
          policy: "#3f6212",
          resource: "#047857"
        },
        graph_bgcolor: "#f0fdf4",
        cluster_fillcolor: "#dcfce7",
        cluster_color: "#16a34a"
    }
  end

  defp ocean_theme do
    %{
      default_theme()
      | name: :iam_ocean,
        colors: %{
          user: "#0284c7",
          service_account: "#0891b2",
          group: "#0369a1",
          role: "#1d4ed8",
          policy: "#334155",
          resource: "#0e7490"
        },
        graph_bgcolor: "#f0f9ff",
        cluster_fillcolor: "#e0f2fe",
        cluster_color: "#0284c7"
    }
  end

  defp theme_graph_overrides(%Theme{graph_bgcolor: nil}), do: %{}
  defp theme_graph_overrides(%Theme{graph_bgcolor: bg}), do: %{bgcolor: bg}

  defp node_label(_id, data) do
    label = data[:label] || ""

    cond do
      data[:node_type] == :role and data[:privileged] ->
        "#{label}\n[privileged]"

      data[:node_type] == :resource and data[:sensitivity] in [:confidential, :restricted] ->
        "#{label}\n[#{data[:sensitivity]}]"

      true ->
        label
    end
  end

  defp node_attributes_fn(theme, hl_nodes) do
    fn id, data ->
      type = Map.get(data, :node_type, :role)
      shape = data[:shape] || dot_shape(type)
      fill = data[:fillcolor] || Map.get(theme.colors, type, "#64748b")
      border = if data[:privileged], do: "#dc2626", else: Internal.darken(fill)
      penwidth = if data[:privileged], do: "2.5", else: to_string(data[:penwidth] || 1.2)

      base = [shape: shape, color: border, penwidth: penwidth]

      if MapSet.member?(hl_nodes, id) do
        [{:fillcolor, "#fef08a"}, {:fontcolor, "#1e293b"} | base]
      else
        [{:fillcolor, fill} | base]
      end
    end
  end

  defp dot_shape(:user), do: :ellipse
  defp dot_shape(:service_account), do: :component
  defp dot_shape(:group), do: :folder
  defp dot_shape(:role), do: :hexagon
  defp dot_shape(:policy), do: :note
  defp dot_shape(:resource), do: :cylinder
  defp dot_shape(_), do: :box

  defp edge_label(iam, edge_id) do
    meta = Map.get(iam.edge_meta, edge_id, %{})
    meta[:label] || ""
  end

  defp edge_attributes_fn(iam, theme, hl_edges) do
    fn from, to, edge_id, _w ->
      meta = Map.get(iam.edge_meta, edge_id, %{})
      highlighted? = MapSet.member?(hl_edges, edge_id) or MapSet.member?(hl_edges, {from, to})

      base =
        case meta[:edge_type] do
          :allows -> [color: "#16a34a", style: "solid"]
          :denies -> [color: "#dc2626", style: "dashed", penwidth: "2.0"]
          :assumes -> [color: "#d97706", style: "solid", penwidth: "1.5"]
          :can_manage -> [color: "#9333ea", style: "dashed", penwidth: "2.0"]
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
