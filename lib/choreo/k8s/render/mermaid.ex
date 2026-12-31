defmodule Choreo.K8s.Render.Mermaid do
  @moduledoc """
  Mermaid.js rendering for `Choreo.K8s` cluster topologies.

  Renders a left-to-right flowchart (`graph LR`) with namespaces as subgraphs
  and distinct shapes for ingresses, services, workloads, configs, secrets,
  PVCs, HPAs, and network policies.
  """

  alias Choreo.Internal
  alias Choreo.K8s
  alias Choreo.Render.Flowchart
  alias Choreo.Theme

  @doc """
  Renders a Kubernetes topology to a Mermaid flowchart string.
  """
  @spec to_mermaid(K8s.t(), keyword()) :: String.t()
  def to_mermaid(%K8s{} = k8s, opts \\ []) do
    theme = resolve_theme(Keyword.get(opts, :theme, :default))
    {hl_nodes, hl_edges} = Flowchart.highlight_sets(opts)

    Flowchart.render(k8s.graph, theme, opts, %{
      default_direction: :lr,
      subgraphs: Internal.build_mermaid_subgraphs(k8s),
      node_shape: &node_shape_fn/2,
      node_label: &node_label/2,
      edge_label: fn edge_id, _w -> edge_label(k8s, edge_id) end,
      node_attributes: node_attributes_fn(theme, hl_nodes),
      edge_attributes: edge_attributes_fn(k8s, theme, hl_edges)
    })
  end

  @doc false
  def theme(name \\ :default, overrides \\ []) do
    resolve_theme(name) |> Theme.override(overrides)
  end

  defp resolve_theme(%Theme{} = theme), do: theme
  defp resolve_theme(name), do: Choreo.K8s.Render.DOT.theme(name)

  defp node_shape_fn(_id, data) do
    case Map.get(data, :node_type, :deployment) do
      :ingress -> :trapezoid_alt
      :service -> :hexagon
      :deployment -> :subroutine
      :stateful_set -> :subroutine
      :cron_job -> :stadium
      :config_map -> :rounded_rect
      :secret -> :rhombus
      :pvc -> :cylinder
      :service_account -> :circle
      :hpa -> :parallelogram
      :network_policy -> :stadium
      _ -> :rounded_rect
    end
  end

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
      fill = data[:fillcolor] || Map.get(theme.colors, type, "#326ce5")
      stroke = Internal.darken(fill)
      stroke_width = "#{data[:penwidth] || 2}px"

      base = [{:fill, fill}, {:stroke, stroke}, {:stroke_width, stroke_width}]

      if MapSet.member?(hl_nodes, id) do
        Keyword.drop(base, [:fill])
      else
        base
      end
    end
  end

  defp edge_label(k8s, edge_id) do
    meta = Map.get(k8s.edge_meta, edge_id, %{})
    meta[:label] || ""
  end

  defp edge_attributes_fn(k8s, theme, hl_edges) do
    fn from, to, edge_id, _w ->
      meta = Map.get(k8s.edge_meta, edge_id, %{})

      base =
        case meta[:edge_type] do
          :routes ->
            [{:stroke, "#0284c7"}, {:stroke_width, "2px"}]

          :selects ->
            [{:stroke, "#0d9488"}, {:stroke_width, "2px"}]

          :mounts ->
            [{:stroke, "#d97706"}, {:stroke_width, "1.5px"}, {:stroke_dasharray, "5 5"}]

          :uses_sa ->
            [{:stroke, "#0891b2"}, {:stroke_width, "1.5px"}, {:stroke_dasharray, "3 3"}]

          :scales ->
            [{:stroke, "#16a34a"}, {:stroke_width, "1.5px"}, {:stroke_dasharray, "5 5"}]

          :protects ->
            [{:stroke, "#059669"}, {:stroke_width, "1.5px"}, {:stroke_dasharray, "5 5"}]

          :virtual ->
            [{:stroke, "#cbd5e1"}, {:stroke_width, "1px"}, {:stroke_dasharray, "5 5"}]

          _ ->
            [{:stroke, theme.edge_color}, {:stroke_width, "1.5px"}]
        end

      if MapSet.member?(hl_edges, edge_id) or MapSet.member?(hl_edges, {from, to}) do
        Keyword.drop(base, [:stroke, :stroke_width])
      else
        base
      end
    end
  end
end
