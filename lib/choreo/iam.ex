defmodule Choreo.IAM do
  @moduledoc """
  Identity and Access Management (IAM) & RBAC permission-graph builder on top of Yog.

  `Choreo.IAM` models principals (users, service accounts), groups, assumable roles,
  policies, and protected resources across account/project boundaries. Because it is
  backed by a `Yog.Multi.Graph`, `Choreo.IAM.Analysis` can statically compute effective
  access (honoring explicit `:denies`), privilege-escalation paths, blast radius,
  separation-of-duties conflicts, and cross-boundary role assumptions.

  ## Node types

    * `:user` — human identity (optional `:mfa`, `:external`)
    * `:service_account` — workload, CI runner, or bot identity
    * `:group` — directory or team group
    * `:role` — assumable role (optional `:privileged`)
    * `:policy` — permission bundle (optional `:effect`, `:actions`)
    * `:resource` — protected asset (optional `:sensitivity`, `:wildcard`)

  ## Edge types

    * `:member_of` — principal belongs to a group
    * `:assumes` — identity or role assumes another role
    * `:attaches` — policy attached to a principal, group, or role
    * `:allows` — grants access to a resource
    * `:denies` — explicit deny overriding allow edges to a resource
    * `:can_manage` — administrative control over another IAM entity (escalation vector)

  ## Quick Start

      iam =
        Choreo.IAM.new()
        |> Choreo.IAM.add_boundary("prod", label: "Production AWS")
        |> Choreo.IAM.add_service_account(:ci_bot, label: "GitHub Actions")
        |> Choreo.IAM.add_role(:ci_role, label: "CI Deployer", boundary: "prod")
        |> Choreo.IAM.add_role(:prod_admin, label: "Prod Admin", privileged: true, boundary: "prod")
        |> Choreo.IAM.add_resource(:secrets, label: "Prod Secrets", sensitivity: :restricted, boundary: "prod")
        |> Choreo.IAM.assumes(:ci_bot, :ci_role)
        |> Choreo.IAM.can_manage(:ci_role, :prod_admin, via: "iam:PassRole")
        |> Choreo.IAM.allows(:prod_admin, :secrets, actions: ["secretsmanager:GetSecretValue"])

      Choreo.IAM.Analysis.privilege_escalation_paths(iam)
      Choreo.IAM.to_mermaid(iam)
  """

  alias Choreo.Internal

  @type t :: %__MODULE__{
          graph: Yog.Multi.Graph.t(),
          edge_meta: %{optional(Yog.Multi.Graph.edge_id()) => map()},
          clusters: %{String.t() => map()},
          highlighted_nodes: [Yog.node_id()],
          highlighted_edges: [Yog.Multi.Graph.edge_id() | {Yog.node_id(), Yog.node_id()}]
        }

  defstruct graph: nil,
            edge_meta: %{},
            clusters: %{},
            highlighted_nodes: [],
            highlighted_edges: []

  @boundary_schema [
    label: [type: :string, required: false],
    parent: [type: :string, required: false],
    style: [type: :string, required: false],
    color: [type: :string, required: false],
    fillcolor: [type: :string, required: false]
  ]

  @base_node_schema Choreo.Schema.node_opts(
                      extra: [
                        boundary: [type: :string, required: false]
                      ]
                    )

  @user_schema [
                 mfa: [type: :boolean, required: false, default: true],
                 external: [type: :boolean, required: false, default: false]
               ] ++ @base_node_schema

  @service_account_schema [
                            automated: [type: :boolean, required: false, default: true]
                          ] ++ @base_node_schema

  @group_schema @base_node_schema

  @role_schema [
                 privileged: [type: :boolean, required: false, default: false]
               ] ++ @base_node_schema

  @policy_schema [
                   effect: [type: {:in, [:allow, :deny]}, required: false, default: :allow],
                   actions: [type: {:list, :string}, required: false, default: []]
                 ] ++ @base_node_schema

  @resource_schema [
                     sensitivity: [
                       type: {:in, [:public, :internal, :confidential, :restricted]},
                       required: false,
                       default: :internal
                     ],
                     wildcard: [type: :boolean, required: false, default: false]
                   ] ++ @base_node_schema

  @edge_schema [
    label: [type: :string, required: false],
    actions: [type: {:list, :string}, required: false, default: []],
    condition: [type: :string, required: false],
    via: [type: :string, required: false]
  ]

  # ============================================================================
  # Construction
  # ============================================================================

  @doc """
  Creates a new empty IAM permission graph.

  ## Examples

      iex> iam = Choreo.IAM.new()
      iex> Choreo.IAM.nodes(iam)
      []
  """
  @spec new() :: t()
  def new do
    %__MODULE__{graph: Yog.Multi.directed()}
  end

  @doc """
  Adds an account, organization, project, or tenant boundary cluster.
  """
  @spec add_boundary(t(), String.t(), keyword()) :: t()
  def add_boundary(%__MODULE__{} = iam, name, opts \\ []) do
    validated = NimbleOptions.validate!(opts, @boundary_schema)
    cluster_key = Internal.ensure_cluster_prefix(name)

    meta = %{
      label: Keyword.get(validated, :label, to_string(name)),
      parent: validated[:parent],
      style: validated[:style],
      color: validated[:color],
      fillcolor: validated[:fillcolor]
    }

    %{iam | clusters: Map.put(iam.clusters, cluster_key, meta)}
  end

  @doc """
  Adds a human user principal.
  """
  @spec add_user(t(), Yog.node_id(), keyword()) :: t()
  def add_user(%__MODULE__{} = iam, id, opts \\ []) do
    add_node(iam, id, :user, opts, @user_schema)
  end

  @doc """
  Adds a service account / workload identity.
  """
  @spec add_service_account(t(), Yog.node_id(), keyword()) :: t()
  def add_service_account(%__MODULE__{} = iam, id, opts \\ []) do
    add_node(iam, id, :service_account, opts, @service_account_schema)
  end

  @doc """
  Adds a group node.
  """
  @spec add_group(t(), Yog.node_id(), keyword()) :: t()
  def add_group(%__MODULE__{} = iam, id, opts \\ []) do
    add_node(iam, id, :group, opts, @group_schema)
  end

  @doc """
  Adds an assumable role node.
  """
  @spec add_role(t(), Yog.node_id(), keyword()) :: t()
  def add_role(%__MODULE__{} = iam, id, opts \\ []) do
    add_node(iam, id, :role, opts, @role_schema)
  end

  @doc """
  Adds a reusable policy node.
  """
  @spec add_policy(t(), Yog.node_id(), keyword()) :: t()
  def add_policy(%__MODULE__{} = iam, id, opts \\ []) do
    add_node(iam, id, :policy, opts, @policy_schema)
  end

  @doc """
  Adds a protected resource node (bucket, database, secret, cluster, etc.).
  """
  @spec add_resource(t(), Yog.node_id(), keyword()) :: t()
  def add_resource(%__MODULE__{} = iam, id, opts \\ []) do
    add_node(iam, id, :resource, opts, @resource_schema)
  end

  # ============================================================================
  # Relationships
  # ============================================================================

  @doc """
  Connects a principal to a group (`:member_of`).
  """
  @spec member_of(t(), Yog.node_id(), Yog.node_id(), keyword()) :: t()
  def member_of(%__MODULE__{} = iam, principal, group, opts \\ []) do
    add_edge(iam, principal, group, :member_of, opts)
  end

  @doc """
  Declares that `from` can assume `role` (`:assumes`).
  """
  @spec assumes(t(), Yog.node_id(), Yog.node_id(), keyword()) :: t()
  def assumes(%__MODULE__{} = iam, from, role, opts \\ []) do
    add_edge(iam, from, role, :assumes, opts)
  end

  @doc """
  Attaches `policy` to a principal, group, or role (`:attaches`).
  """
  @spec attaches(t(), Yog.node_id(), Yog.node_id(), keyword()) :: t()
  def attaches(%__MODULE__{} = iam, target, policy, opts \\ []) do
    add_edge(iam, target, policy, :attaches, opts)
  end

  @doc """
  Grants access from a principal, group, role, or policy to `resource` (`:allows`).
  """
  @spec allows(t(), Yog.node_id(), Yog.node_id(), keyword()) :: t()
  def allows(%__MODULE__{} = iam, from, resource, opts \\ []) do
    add_edge(iam, from, resource, :allows, opts)
  end

  @doc """
  Explicitly denies access from `from` to `resource` (`:denies`).
  """
  @spec denies(t(), Yog.node_id(), Yog.node_id(), keyword()) :: t()
  def denies(%__MODULE__{} = iam, from, resource, opts \\ []) do
    add_edge(iam, from, resource, :denies, opts)
  end

  @doc """
  Declares administrative control over another IAM entity (`:can_manage`),
  such as `iam:PassRole`, `iam:AttachRolePolicy`, or `sts:AssumeRole` delegation.
  """
  @spec can_manage(t(), Yog.node_id(), Yog.node_id(), keyword()) :: t()
  def can_manage(%__MODULE__{} = iam, from, target, opts \\ []) do
    add_edge(iam, from, target, :can_manage, opts)
  end

  # ============================================================================
  # Query Helpers
  # ============================================================================

  @doc "Returns all node IDs in the IAM graph."
  @spec nodes(t()) :: [Yog.node_id()]
  def nodes(%__MODULE__{graph: graph}), do: Map.keys(graph.nodes)

  @doc "Returns all principals (`:user` and `:service_account` nodes)."
  @spec principals(t()) :: [Yog.node_id()]
  def principals(%__MODULE__{graph: graph}) do
    for {id, data} <- graph.nodes, data[:node_type] in [:user, :service_account], do: id
  end

  @doc "Returns all `:role` node IDs."
  @spec roles(t()) :: [Yog.node_id()]
  def roles(%__MODULE__{graph: graph}) do
    for {id, data} <- graph.nodes, data[:node_type] == :role, do: id
  end

  @doc "Returns all `:policy` node IDs."
  @spec policies(t()) :: [Yog.node_id()]
  def policies(%__MODULE__{graph: graph}) do
    for {id, data} <- graph.nodes, data[:node_type] == :policy, do: id
  end

  @doc "Returns all `:resource` node IDs."
  @spec resources(t()) :: [Yog.node_id()]
  def resources(%__MODULE__{graph: graph}) do
    for {id, data} <- graph.nodes, data[:node_type] == :resource, do: id
  end

  @doc "Returns all edges as `{from, to, weight}` tuples."
  @spec edges(t()) :: [{Yog.node_id(), Yog.node_id(), any()}]
  def edges(%__MODULE__{graph: graph}) do
    Enum.map(graph.edges, fn {_eid, edge} -> edge end)
  end

  @doc "Returns all edges with metadata as `{from, to, weight, meta}` tuples."
  @spec edges_with_meta(t()) :: [{Yog.node_id(), Yog.node_id(), any(), map()}]
  def edges_with_meta(%__MODULE__{graph: graph, edge_meta: edge_meta}) do
    Enum.map(graph.edges, fn {eid, {from, to, weight}} ->
      {from, to, weight, Map.get(edge_meta, eid, %{})}
    end)
  end

  @doc "Returns the boundary name (without `cluster_` prefix) for a node, or `nil`."
  @spec boundary_of(t(), Yog.node_id()) :: String.t() | nil
  def boundary_of(%__MODULE__{graph: graph}, id) do
    case get_in(graph.nodes, [id, :cluster]) do
      nil -> nil
      name -> String.replace_prefix(name, "cluster_", "")
    end
  end

  @doc "Converts the IAM multigraph to a simple `Yog.Graph` for generic `Choreo.Analysis`."
  @spec to_simple_graph(t(), keyword()) :: Yog.Graph.t()
  def to_simple_graph(%__MODULE__{graph: graph}, _opts \\ []) do
    simple = Yog.directed()

    simple =
      Enum.reduce(graph.nodes, simple, fn {id, data}, acc ->
        Yog.Model.add_node(acc, id, data)
      end)

    Enum.reduce(graph.edges, simple, fn {_eid, {from, to, _weight}}, acc ->
      case Yog.Model.add_edge(acc, from, to, 1) do
        {:ok, g} -> g
        {:error, _} -> acc
      end
    end)
  end

  # ============================================================================
  # Rendering
  # ============================================================================

  @doc "Renders the IAM model to a Mermaid flowchart string."
  @spec to_mermaid(t(), keyword()) :: String.t()
  def to_mermaid(%__MODULE__{} = iam, opts \\ []) do
    Choreo.IAM.Render.Mermaid.to_mermaid(iam, opts)
  end

  @doc "Renders the IAM model to a Graphviz DOT string."
  @spec to_dot(t(), keyword()) :: String.t()
  def to_dot(%__MODULE__{} = iam, opts \\ []) do
    Choreo.IAM.Render.DOT.to_dot(iam, opts)
  end

  @doc "Returns a theme for `Choreo.IAM` diagrams."
  @spec theme(atom(), keyword()) :: Choreo.Theme.t()
  def theme(name \\ :default, overrides \\ []) do
    Choreo.IAM.Render.DOT.theme(name, overrides)
  end

  # ============================================================================
  # Internal helpers
  # ============================================================================

  defp add_node(iam, id, node_type, opts, schema) do
    validated = NimbleOptions.validate!(opts, schema)
    cluster = if b = validated[:boundary], do: Internal.ensure_cluster_prefix(b), else: nil

    data =
      validated
      |> Map.new()
      |> Map.put(:node_type, node_type)
      |> Map.put_new(:label, to_string(id))
      |> then(fn m -> if cluster, do: Map.put(m, :cluster, cluster), else: m end)

    clusters =
      if cluster do
        Map.put_new(iam.clusters, cluster, %{label: validated[:boundary]})
      else
        iam.clusters
      end

    %{iam | graph: Yog.Multi.add_node(iam.graph, id, data), clusters: clusters}
  end

  defp add_edge(iam, from, to, edge_type, opts) do
    validated = NimbleOptions.validate!(opts, @edge_schema)

    label =
      cond do
        l = validated[:label] -> l
        via = validated[:via] -> via
        actions = validated[:actions] -> format_actions(edge_type, actions)
        true -> Atom.to_string(edge_type)
      end

    meta =
      validated
      |> Map.new()
      |> Map.put(:edge_type, edge_type)
      |> Map.put(:label, label)

    {new_graph, edge_id} = Yog.Multi.add_edge(iam.graph, from, to, label)
    %{iam | graph: new_graph, edge_meta: Map.put(iam.edge_meta, edge_id, meta)}
  end

  defp format_actions(edge_type, []), do: Atom.to_string(edge_type)
  defp format_actions(_edge_type, [single]), do: single
  defp format_actions(_edge_type, actions), do: Enum.join(actions, ", ")

  # ============================================================================
  # Protocols
  # ============================================================================

  defimpl Choreo.DOT do
    def to_dot(iam, opts), do: Choreo.IAM.Render.DOT.to_dot(iam, opts)
  end

  defimpl Choreo.Mermaid do
    def to_mermaid(iam, opts), do: Choreo.IAM.Render.Mermaid.to_mermaid(iam, opts)
  end

  defimpl Choreo.Viewable do
    def rebuild(iam, new_graph) do
      Choreo.Internal.rebuild_view(iam, new_graph, %{edge_type: :virtual})
    end

    def zoom_predicate(_iam, 0),
      do: fn _id, data -> data[:node_type] in [:user, :service_account, :resource] end

    def zoom_predicate(_iam, 1),
      do: fn _id, data ->
        data[:node_type] in [:user, :service_account, :group, :role, :resource]
      end

    def zoom_predicate(_iam, _level), do: fn _id, _data -> true end

    def virtual_edge_meta(_iam), do: %{edge_type: :virtual}
  end
end
