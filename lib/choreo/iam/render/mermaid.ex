defmodule Choreo.IAM.Render.Mermaid do
  @moduledoc """
  Mermaid.js rendering for `Choreo.IAM` permission graphs.

  Renders a left-to-right flowchart (`graph LR`) with account/project boundaries
  as subgraphs and distinct shapes per IAM entity type.
  """

  alias Choreo.IAM
  alias Choreo.Internal
  alias Choreo.Render.Flowchart
  alias Choreo.Theme

  @doc """
  Renders an IAM model to a Mermaid flowchart string.
  """
  @spec to_mermaid(IAM.t(), keyword()) :: String.t()
  def to_mermaid(%IAM{} = iam, opts \\ []) do
    theme = resolve_theme(Keyword.get(opts, :theme, :default))
    {hl_nodes, hl_edges} = Flowchart.highlight_sets(opts)

    Flowchart.render(iam.graph, theme, opts, %{
      default_direction: :lr,
      subgraphs: Internal.build_mermaid_subgraphs(iam),
      node_shape: &node_shape_fn/2,
      node_label: &node_label/2,
      edge_label: fn edge_id, _w -> edge_label(iam, edge_id) end,
      node_attributes: node_attributes_fn(theme, hl_nodes),
      edge_attributes: edge_attributes_fn(iam, theme, hl_edges)
    })
  end

  @doc false
  def theme(name \\ :default, overrides \\ []) do
    resolve_theme(name) |> Theme.override(overrides)
  end

  defp resolve_theme(%Theme{} = theme), do: theme
  defp resolve_theme(name), do: Choreo.IAM.Render.DOT.theme(name)

  defp node_shape_fn(_id, data) do
    case Map.get(data, :node_type, :role) do
      :user -> :circle
      :service_account -> :stadium
      :group -> :rounded_rect
      :role -> :hexagon
      :policy -> :subroutine
      :resource -> :cylinder
      _ -> :rounded_rect
    end
  end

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
      fill = data[:fillcolor] || Map.get(theme.colors, type, "#64748b")
      stroke = if data[:privileged], do: "#dc2626", else: Internal.darken(fill)
      stroke_width = if data[:privileged], do: "3px", else: "#{data[:penwidth] || 2}px"

      base = [{:fill, fill}, {:stroke, stroke}, {:stroke_width, stroke_width}]

      if MapSet.member?(hl_nodes, id) do
        Keyword.drop(base, [:fill])
      else
        base
      end
    end
  end

  defp edge_label(iam, edge_id) do
    meta = Map.get(iam.edge_meta, edge_id, %{})
    meta[:label] || ""
  end

  defp edge_attributes_fn(iam, theme, hl_edges) do
    fn from, to, edge_id, _w ->
      meta = Map.get(iam.edge_meta, edge_id, %{})

      base =
        case meta[:edge_type] do
          :allows ->
            [{:stroke, "#16a34a"}, {:stroke_width, "2px"}]

          :denies ->
            [{:stroke, "#dc2626"}, {:stroke_width, "2px"}, {:stroke_dasharray, "5 5"}]

          :assumes ->
            [{:stroke, "#d97706"}, {:stroke_width, "2px"}]

          :can_manage ->
            [{:stroke, "#9333ea"}, {:stroke_width, "2.5px"}, {:stroke_dasharray, "5 5"}]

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
