defmodule Choreo.Sequence.Render.Mermaid do
  @moduledoc """
  Mermaid `sequenceDiagram` renderer for `Choreo.Sequence`.

  Mermaid is the natural home for sequence diagrams, so this renderer uses
  native sequence-diagram syntax rather than flowchart syntax.
  """

  alias Choreo.Render.Mermaid, as: MermaidRender
  alias Choreo.Sequence
  alias Choreo.Theme

  @doc """
  Renders a `Choreo.Sequence` as a Mermaid `sequenceDiagram`.
  """
  @spec to_mermaid(Sequence.t(), keyword()) :: String.t()
  def to_mermaid(%Sequence{} = seq, opts \\ []) do
    theme = theme(Keyword.get(opts, :theme, :default))

    theme_directives =
      if Keyword.has_key?(opts, :theme) do
        [render_theme_directive(theme)]
      else
        []
      end

    header = "sequenceDiagram"

    labels = Sequence.participant_labels(seq)
    id_map = MermaidRender.native_id_map(Sequence.participants(seq), "participant")

    participants =
      seq
      |> Sequence.participants()
      |> Enum.map(&render_participant(&1, labels, id_map, seq))

    body =
      seq
      |> Sequence.events()
      |> Enum.map(&render_event(&1, seq.edge_meta, labels, id_map))

    (theme_directives ++ [header] ++ participants ++ body)
    |> Enum.join("\n")
    |> String.trim_trailing()
  end

  defp render_participant(id, labels, id_map, seq) do
    label = MermaidRender.native_label(labels[id] || Macro.camelize(Atom.to_string(id)))
    safe_id = Map.fetch!(id_map, id)
    meta = Sequence.participant(seq, id) || %{}
    kind = meta[:node_type] || :participant

    prefix =
      case kind do
        :actor -> "    actor "
        :participant -> "    participant "
      end

    "#{prefix}#{safe_id} as #{label}"
  end

  defp render_event(%{type: :message, edge_id: eid}, edge_meta, _labels, id_map) do
    meta = Map.get(edge_meta, eid, %{})
    from = meta[:from]
    to = meta[:to]

    from_label = Map.fetch!(id_map, from)
    to_label = Map.fetch!(id_map, to)

    arrow =
      case meta[:type] do
        :async -> "-)"
        :return -> "-->>"
        :self -> "->>"
        _ -> "->>"
      end

    label = if meta[:label], do: ": #{MermaidRender.native_label(meta[:label])}", else: ""
    "    #{from_label}#{arrow}#{to_label}#{label}"
  end

  defp render_event(
         %{type: :activation, participant: p, action: action},
         _edge_meta,
         _labels,
         id_map
       ) do
    label = Map.fetch!(id_map, p)
    "    #{action} #{label}"
  end

  defp render_event(%{type: :note, position: pos, text: text}, _edge_meta, _labels, id_map) do
    {position_word, target} =
      case pos do
        {:over, id} ->
          {"over", Map.fetch!(id_map, id)}

        {:left, id} ->
          {"left of", Map.fetch!(id_map, id)}

        {:right, id} ->
          {"right of", Map.fetch!(id_map, id)}

        {:between, a, b} ->
          {"over", Map.fetch!(id_map, a) <> ", " <> Map.fetch!(id_map, b)}
      end

    sanitized = MermaidRender.native_label(text)
    "    Note #{position_word} #{target}: #{sanitized}"
  end

  defp render_event(
         %{type: :fragment, action: action, kind: kind, label: label},
         _edge_meta,
         _labels,
         _id_map
       )
       when action in [:start, :arm] do
    prefix = "    " <> Atom.to_string(kind)
    suffix = if label, do: " " <> MermaidRender.native_label(label), else: ""
    prefix <> suffix
  end

  defp render_event(%{type: :fragment, action: :end}, _edge_meta, _labels, _id_map) do
    "    end"
  end

  defp render_theme_directive(theme) do
    actor_bkg = theme.colors[:participant] || "#e8f4f8"
    actor_border = Choreo.Internal.darken(actor_bkg)
    actor_text = theme.node_fontcolor
    line_color = theme.edge_color
    note_bkg = theme.colors[:note] || "#ffffcc"
    note_border = Choreo.Internal.darken(note_bkg)
    activation_bkg = theme.colors[:activation] || "#10b981"
    activation_border = Choreo.Internal.darken(activation_bkg)

    init_map = %{
      theme: "base",
      themeVariables: %{
        actorBkg: actor_bkg,
        actorBorder: actor_border,
        actorTextColor: actor_text,
        actorLineColor: line_color,
        signalColor: line_color,
        signalTextColor: actor_text,
        labelBoxBkgColor: note_bkg,
        labelBoxBorderColor: note_border,
        labelTextColor: actor_text,
        activationBkgColor: activation_bkg,
        activationBorderColor: activation_border
      }
    }

    "%%{init: #{Choreo.JSON.encode!(init_map)}}%%"
  end

  # ============================================================================
  # Theme helpers
  # ============================================================================

  @doc false
  def theme(name \\ :default, overrides \\ []) do
    resolve_theme(name) |> Choreo.Theme.override(overrides)
  end

  defp resolve_theme(%Theme{} = theme), do: theme
  defp resolve_theme(name), do: Choreo.Sequence.Render.DOT.theme(name)
end
