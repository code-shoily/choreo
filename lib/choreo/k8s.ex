defmodule Choreo.K8s do
  @moduledoc """
  Kubernetes cluster & workload topology builder on top of Yog.

  `Choreo.K8s` models Kubernetes resources — ingresses, services, deployments,
  stateful sets, cron jobs, config maps, secrets, persistent volume claims,
  service accounts, HPAs, and network policies — grouped by namespaces.

  `Choreo.K8s.Analysis` statically detects dangling services/ingresses,
  single-replica SPOFs on ingress paths, workloads missing `NetworkPolicy`
  coverage, `default` `ServiceAccount` usage, exposed secrets, orphaned
  configs/PVCs, and cross-namespace traffic.

  ## Quick Start

      k8s =
        Choreo.K8s.new()
        |> Choreo.K8s.add_namespace("prod", label: "prod")
        |> Choreo.K8s.add_ingress(:web_ing, label: "api.example.com", namespace: "prod", tls: true)
        |> Choreo.K8s.add_service(:api_svc, label: "api-svc", namespace: "prod", port: 4000)
        |> Choreo.K8s.add_deployment(:api, label: "api", namespace: "prod", replicas: 3)
        |> Choreo.K8s.add_secret(:db_creds, label: "db-creds", namespace: "prod")
        |> Choreo.K8s.routes(:web_ing, :api_svc, path: "/api")
        |> Choreo.K8s.selects(:api_svc, :api)
        |> Choreo.K8s.mounts(:api, :db_creds)

      Choreo.K8s.Analysis.validate(k8s)
      Choreo.K8s.to_mermaid(k8s)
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

  @namespace_schema [
    label: [type: :string, required: false],
    parent: [type: :string, required: false],
    style: [type: :string, required: false],
    color: [type: :string, required: false],
    fillcolor: [type: :string, required: false]
  ]

  @base_node_schema Choreo.Schema.node_opts(
                      extra: [
                        namespace: [type: :string, required: false]
                      ]
                    )

  @ingress_schema [
                    host: [type: :string, required: false],
                    tls: [type: :boolean, required: false, default: true]
                  ] ++ @base_node_schema

  @service_schema [
                    service_type: [
                      type: {:in, [:cluster_ip, :node_port, :load_balancer]},
                      required: false,
                      default: :cluster_ip
                    ],
                    port: [type: :integer, required: false]
                  ] ++ @base_node_schema

  @workload_schema [
                     replicas: [type: :integer, required: false, default: 1],
                     image: [type: :string, required: false]
                   ] ++ @base_node_schema

  @cron_job_schema [
                     schedule: [type: :string, required: false],
                     image: [type: :string, required: false]
                   ] ++ @base_node_schema

  @pvc_schema [
                storage: [type: :string, required: false]
              ] ++ @base_node_schema

  @service_account_schema [
                            default: [type: :boolean, required: false, default: false]
                          ] ++ @base_node_schema

  @hpa_schema [
                min_replicas: [type: :integer, required: false, default: 1],
                max_replicas: [type: :integer, required: false, default: 10]
              ] ++ @base_node_schema

  @edge_schema [
    label: [type: :string, required: false],
    path: [type: :string, required: false],
    port: [type: :integer, required: false],
    mount_path: [type: :string, required: false]
  ]

  # ============================================================================
  # Construction
  # ============================================================================

  @doc """
  Creates a new empty Kubernetes topology graph.

  ## Examples

      iex> k8s = Choreo.K8s.new()
      iex> Choreo.K8s.nodes(k8s)
      []
  """
  @spec new() :: t()
  def new do
    %__MODULE__{graph: Yog.Multi.directed()}
  end

  @doc "Adds a Kubernetes namespace cluster."
  @spec add_namespace(t(), String.t(), keyword()) :: t()
  def add_namespace(%__MODULE__{} = k8s, name, opts \\ []) do
    validated = NimbleOptions.validate!(opts, @namespace_schema)
    cluster_key = Internal.ensure_cluster_prefix(name)

    meta = %{
      label: Keyword.get(validated, :label, "ns: #{name}"),
      parent: validated[:parent],
      style: validated[:style],
      color: validated[:color],
      fillcolor: validated[:fillcolor]
    }

    %{k8s | clusters: Map.put(k8s.clusters, cluster_key, meta)}
  end

  @doc "Adds an Ingress resource."
  @spec add_ingress(t(), Yog.node_id(), keyword()) :: t()
  def add_ingress(%__MODULE__{} = k8s, id, opts \\ []) do
    add_node(k8s, id, :ingress, opts, @ingress_schema)
  end

  @doc "Adds a Service resource (`:cluster_ip`, `:node_port`, or `:load_balancer`)."
  @spec add_service(t(), Yog.node_id(), keyword()) :: t()
  def add_service(%__MODULE__{} = k8s, id, opts \\ []) do
    add_node(k8s, id, :service, opts, @service_schema)
  end

  @doc "Adds a Deployment workload."
  @spec add_deployment(t(), Yog.node_id(), keyword()) :: t()
  def add_deployment(%__MODULE__{} = k8s, id, opts \\ []) do
    add_node(k8s, id, :deployment, opts, @workload_schema)
  end

  @doc "Adds a StatefulSet workload."
  @spec add_stateful_set(t(), Yog.node_id(), keyword()) :: t()
  def add_stateful_set(%__MODULE__{} = k8s, id, opts \\ []) do
    add_node(k8s, id, :stateful_set, opts, @workload_schema)
  end

  @doc "Adds a CronJob workload."
  @spec add_cron_job(t(), Yog.node_id(), keyword()) :: t()
  def add_cron_job(%__MODULE__{} = k8s, id, opts \\ []) do
    add_node(k8s, id, :cron_job, opts, @cron_job_schema)
  end

  @doc "Adds a ConfigMap resource."
  @spec add_config_map(t(), Yog.node_id(), keyword()) :: t()
  def add_config_map(%__MODULE__{} = k8s, id, opts \\ []) do
    add_node(k8s, id, :config_map, opts, @base_node_schema)
  end

  @doc "Adds a Secret resource."
  @spec add_secret(t(), Yog.node_id(), keyword()) :: t()
  def add_secret(%__MODULE__{} = k8s, id, opts \\ []) do
    add_node(k8s, id, :secret, opts, @base_node_schema)
  end

  @doc "Adds a PersistentVolumeClaim (PVC) resource."
  @spec add_pvc(t(), Yog.node_id(), keyword()) :: t()
  def add_pvc(%__MODULE__{} = k8s, id, opts \\ []) do
    add_node(k8s, id, :pvc, opts, @pvc_schema)
  end

  @doc "Adds a ServiceAccount resource."
  @spec add_service_account(t(), Yog.node_id(), keyword()) :: t()
  def add_service_account(%__MODULE__{} = k8s, id, opts \\ []) do
    add_node(k8s, id, :service_account, opts, @service_account_schema)
  end

  @doc "Adds a HorizontalPodAutoscaler (HPA) resource."
  @spec add_hpa(t(), Yog.node_id(), keyword()) :: t()
  def add_hpa(%__MODULE__{} = k8s, id, opts \\ []) do
    add_node(k8s, id, :hpa, opts, @hpa_schema)
  end

  @doc "Adds a NetworkPolicy resource."
  @spec add_network_policy(t(), Yog.node_id(), keyword()) :: t()
  def add_network_policy(%__MODULE__{} = k8s, id, opts \\ []) do
    add_node(k8s, id, :network_policy, opts, @base_node_schema)
  end

  # ============================================================================
  # Relationships
  # ============================================================================

  @doc "Routes traffic from an Ingress to a Service (`:routes`)."
  @spec routes(t(), Yog.node_id(), Yog.node_id(), keyword()) :: t()
  def routes(%__MODULE__{} = k8s, ingress, service, opts \\ []) do
    add_edge(k8s, ingress, service, :routes, opts)
  end

  @doc "Connects a Service to the workload it selects (`:selects`)."
  @spec selects(t(), Yog.node_id(), Yog.node_id(), keyword()) :: t()
  def selects(%__MODULE__{} = k8s, service, workload, opts \\ []) do
    add_edge(k8s, service, workload, :selects, opts)
  end

  @doc "Connects a workload to a ConfigMap, Secret, or PVC it mounts (`:mounts`)."
  @spec mounts(t(), Yog.node_id(), Yog.node_id(), keyword()) :: t()
  def mounts(%__MODULE__{} = k8s, workload, config_or_volume, opts \\ []) do
    add_edge(k8s, workload, config_or_volume, :mounts, opts)
  end

  @doc "Connects a workload to its ServiceAccount (`:uses_sa`)."
  @spec uses_sa(t(), Yog.node_id(), Yog.node_id(), keyword()) :: t()
  def uses_sa(%__MODULE__{} = k8s, workload, service_account, opts \\ []) do
    add_edge(k8s, workload, service_account, :uses_sa, opts)
  end

  @doc "Connects an HPA to the workload it scales (`:scales`)."
  @spec scales(t(), Yog.node_id(), Yog.node_id(), keyword()) :: t()
  def scales(%__MODULE__{} = k8s, hpa, workload, opts \\ []) do
    add_edge(k8s, hpa, workload, :scales, opts)
  end

  @doc "Connects a NetworkPolicy to the workload it protects (`:protects`)."
  @spec protects(t(), Yog.node_id(), Yog.node_id(), keyword()) :: t()
  def protects(%__MODULE__{} = k8s, network_policy, workload, opts \\ []) do
    add_edge(k8s, network_policy, workload, :protects, opts)
  end

  @doc "Connects a workload to another Service or workload it calls (`:calls`)."
  @spec calls(t(), Yog.node_id(), Yog.node_id(), keyword()) :: t()
  def calls(%__MODULE__{} = k8s, from, to, opts \\ []) do
    add_edge(k8s, from, to, :calls, opts)
  end

  # ============================================================================
  # Query Helpers
  # ============================================================================

  @doc "Returns all node IDs in the Kubernetes topology."
  @spec nodes(t()) :: [Yog.node_id()]
  def nodes(%__MODULE__{graph: graph}), do: Map.keys(graph.nodes)

  @doc "Returns all workload node IDs (`:deployment`, `:stateful_set`, `:cron_job`)."
  @spec workloads(t()) :: [Yog.node_id()]
  def workloads(%__MODULE__{graph: graph}) do
    for {id, data} <- graph.nodes,
        data[:node_type] in [:deployment, :stateful_set, :cron_job],
        do: id
  end

  @doc "Returns all `:service` node IDs."
  @spec services(t()) :: [Yog.node_id()]
  def services(%__MODULE__{graph: graph}) do
    for {id, data} <- graph.nodes, data[:node_type] == :service, do: id
  end

  @doc "Returns all `:ingress` node IDs."
  @spec ingresses(t()) :: [Yog.node_id()]
  def ingresses(%__MODULE__{graph: graph}) do
    for {id, data} <- graph.nodes, data[:node_type] == :ingress, do: id
  end

  @doc "Returns all `:secret` node IDs."
  @spec secrets(t()) :: [Yog.node_id()]
  def secrets(%__MODULE__{graph: graph}) do
    for {id, data} <- graph.nodes, data[:node_type] == :secret, do: id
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

  @doc "Returns the namespace name (without `cluster_` prefix) for a node, or `nil`."
  @spec namespace_of(t(), Yog.node_id()) :: String.t() | nil
  def namespace_of(%__MODULE__{graph: graph}, id) do
    case get_in(graph.nodes, [id, :cluster]) do
      nil -> nil
      name -> String.replace_prefix(name, "cluster_", "")
    end
  end

  @doc "Converts the Kubernetes multigraph to a simple `Yog.Graph` for generic `Choreo.Analysis`."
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

  @doc "Renders the Kubernetes topology to a Mermaid flowchart string."
  @spec to_mermaid(t(), keyword()) :: String.t()
  def to_mermaid(%__MODULE__{} = k8s, opts \\ []) do
    Choreo.K8s.Render.Mermaid.to_mermaid(k8s, opts)
  end

  @doc "Renders the Kubernetes topology to a Graphviz DOT string."
  @spec to_dot(t(), keyword()) :: String.t()
  def to_dot(%__MODULE__{} = k8s, opts \\ []) do
    Choreo.K8s.Render.DOT.to_dot(k8s, opts)
  end

  @doc "Returns a theme for `Choreo.K8s` diagrams."
  @spec theme(atom(), keyword()) :: Choreo.Theme.t()
  def theme(name \\ :default, overrides \\ []) do
    Choreo.K8s.Render.DOT.theme(name, overrides)
  end

  # ============================================================================
  # Internal helpers
  # ============================================================================

  defp add_node(k8s, id, node_type, opts, schema) do
    validated = NimbleOptions.validate!(opts, schema)
    cluster = if ns = validated[:namespace], do: Internal.ensure_cluster_prefix(ns), else: nil

    data =
      validated
      |> Map.new()
      |> Map.put(:node_type, node_type)
      |> Map.put_new(:label, to_string(id))
      |> then(fn m -> if cluster, do: Map.put(m, :cluster, cluster), else: m end)

    clusters =
      if cluster do
        Map.put_new(k8s.clusters, cluster, %{label: "ns: #{validated[:namespace]}"})
      else
        k8s.clusters
      end

    %{k8s | graph: Yog.Multi.add_node(k8s.graph, id, data), clusters: clusters}
  end

  defp add_edge(k8s, from, to, edge_type, opts) do
    validated = NimbleOptions.validate!(opts, @edge_schema)

    label =
      cond do
        l = validated[:label] -> l
        path = validated[:path] -> path
        port = validated[:port] -> ":#{port}"
        mp = validated[:mount_path] -> mp
        true -> Atom.to_string(edge_type)
      end

    meta =
      validated
      |> Map.new()
      |> Map.put(:edge_type, edge_type)
      |> Map.put(:label, label)

    {new_graph, edge_id} = Yog.Multi.add_edge(k8s.graph, from, to, label)
    %{k8s | graph: new_graph, edge_meta: Map.put(k8s.edge_meta, edge_id, meta)}
  end

  # ============================================================================
  # Protocols
  # ============================================================================

  defimpl Choreo.DOT do
    def to_dot(k8s, opts), do: Choreo.K8s.Render.DOT.to_dot(k8s, opts)
  end

  defimpl Choreo.Mermaid do
    def to_mermaid(k8s, opts), do: Choreo.K8s.Render.Mermaid.to_mermaid(k8s, opts)
  end

  defimpl Choreo.Viewable do
    def rebuild(k8s, new_graph) do
      Choreo.Internal.rebuild_view(k8s, new_graph, %{edge_type: :virtual})
    end

    def zoom_predicate(_k8s, 0),
      do: fn _id, data ->
        data[:node_type] in [:ingress, :service, :deployment, :stateful_set]
      end

    def zoom_predicate(_k8s, 1),
      do: fn _id, data ->
        data[:node_type] in [
          :ingress,
          :service,
          :deployment,
          :stateful_set,
          :cron_job,
          :pvc,
          :secret
        ]
      end

    def zoom_predicate(_k8s, _level), do: fn _id, _data -> true end

    def virtual_edge_meta(_k8s), do: %{edge_type: :virtual}
  end
end
