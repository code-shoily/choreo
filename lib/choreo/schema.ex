defmodule Choreo.Schema do
  @moduledoc false

  @visual_node_opts [
    shape: [
      type: :atom,
      required: false,
      doc: "Shape override (e.g. `:box`, `:cylinder`)."
    ],
    fillcolor: [
      type: :string,
      required: false,
      doc: "Background color override."
    ],
    fontcolor: [
      type: :string,
      required: false,
      doc: "Font color override."
    ],
    style: [
      type: :string,
      required: false,
      doc: "Style override (e.g. `\"filled\"`)."
    ],
    penwidth: [
      type: {:or, [:integer, :float]},
      required: false,
      doc: "Border thickness override."
    ],
    image: [
      type: :string,
      required: false,
      doc: "Image/icon path or URL override."
    ]
  ]

  @doc """
  Builds a shared `NimbleOptions` node schema.

  ## Options

    * `:description` — include `:description` option (default: `true`)
    * `:cluster` — include `:cluster` option (default: `false`)
    * `:extra` — additional domain-specific keyword options to append (default: `[]`)
  """
  @spec node_opts(keyword()) :: keyword()
  def node_opts(opts \\ []) do
    include_description? = Keyword.get(opts, :description, true)
    include_cluster? = Keyword.get(opts, :cluster, false)
    extra = Keyword.get(opts, :extra, [])

    label_opt =
      {:label,
       [
         type: :string,
         required: false,
         doc: "Display label (defaults to the node id)."
       ]}

    desc_opts =
      if include_description? do
        [
          description: [
            type: :string,
            required: false,
            doc: "Tooltip / annotation text."
          ]
        ]
      else
        []
      end

    cluster_opts =
      if include_cluster? do
        [
          cluster: [
            type: :string,
            required: false,
            doc: "Cluster name for visual grouping."
          ]
        ]
      else
        []
      end

    [label_opt | desc_opts ++ cluster_opts ++ extra ++ @visual_node_opts]
  end
end
