defmodule Choreo.K8s.Analysis do
  @moduledoc """
  Static cluster, security, and reliability analysis for `Choreo.K8s`.

  Detects dangling services/ingresses, single-replica SPOFs, workloads exposed
  to external ingress, secrets mounted by exposed workloads, missing
  `NetworkPolicy` coverage, `default` `ServiceAccount` usage, orphaned
  configs/PVCs, and cross-namespace calls.
  """

  alias Choreo.Internal
  alias Choreo.K8s

  @doc """
  Returns `:service` nodes that do not `:selects` any workload.
  """
  @spec dangling_services(K8s.t()) :: [Yog.node_id()]
  def dangling_services(%K8s{} = k8s) do
    selecting =
      for {from, _to, _w, %{edge_type: :selects}} <- K8s.edges_with_meta(k8s),
          into: MapSet.new(),
          do: from

    k8s
    |> K8s.services()
    |> Enum.reject(&MapSet.member?(selecting, &1))
    |> Enum.sort_by(&to_string/1)
  end

  @doc """
  Returns `:ingress` nodes that do not `:routes` to any service.
  """
  @spec dangling_ingresses(K8s.t()) :: [Yog.node_id()]
  def dangling_ingresses(%K8s{} = k8s) do
    routing =
      for {from, _to, _w, %{edge_type: :routes}} <- K8s.edges_with_meta(k8s),
          into: MapSet.new(),
          do: from

    k8s
    |> K8s.ingresses()
    |> Enum.reject(&MapSet.member?(routing, &1))
    |> Enum.sort_by(&to_string/1)
  end

  @doc """
  Returns `:deployment` and `:stateful_set` workloads running with `replicas <= 1`
  (single points of failure).
  """
  @spec single_replica_workloads(K8s.t()) :: [Yog.node_id()]
  def single_replica_workloads(%K8s{} = k8s) do
    for {id, data} <- k8s.graph.nodes,
        data[:node_type] in [:deployment, :stateful_set],
        (data[:replicas] || 1) <= 1 do
      id
    end
    |> Enum.sort_by(&to_string/1)
  end

  @doc """
  Returns workloads reachable from any `:ingress` or `:load_balancer` `:service`.
  """
  @spec exposed_workloads(K8s.t()) :: [Yog.node_id()]
  def exposed_workloads(%K8s{} = k8s) do
    entry_points =
      for {id, data} <- k8s.graph.nodes,
          data[:node_type] == :ingress or
            (data[:node_type] == :service and data[:service_type] == :load_balancer),
          do: id

    simple = K8s.to_simple_graph(k8s)
    reachable = Internal.bfs_reachable(simple, entry_points)

    k8s
    |> K8s.workloads()
    |> Enum.filter(&MapSet.member?(reachable, &1))
    |> Enum.sort_by(&to_string/1)
  end

  @doc """
  Returns `:secret` nodes mounted by any externally exposed workload.
  """
  @spec exposed_secrets(K8s.t()) :: [Yog.node_id()]
  def exposed_secrets(%K8s{} = k8s) do
    exposed = MapSet.new(exposed_workloads(k8s))

    for {from, to, _w, %{edge_type: :mounts}} <- K8s.edges_with_meta(k8s),
        MapSet.member?(exposed, from),
        get_in(k8s.graph.nodes, [to, :node_type]) == :secret do
      to
    end
    |> Enum.uniq()
    |> Enum.sort_by(&to_string/1)
  end

  @doc """
  Returns workloads not targeted by any `:network_policy` via `:protects`.
  """
  @spec unprotected_workloads(K8s.t()) :: [Yog.node_id()]
  def unprotected_workloads(%K8s{} = k8s) do
    protected =
      for {_from, to, _w, %{edge_type: :protects}} <- K8s.edges_with_meta(k8s),
          into: MapSet.new(),
          do: to

    k8s
    |> K8s.workloads()
    |> Enum.reject(&MapSet.member?(protected, &1))
    |> Enum.sort_by(&to_string/1)
  end

  @doc """
  Returns workloads that either have no `:uses_sa` edge or reference a
  `ServiceAccount` marked `default: true`.
  """
  @spec default_service_account_workloads(K8s.t()) :: [Yog.node_id()]
  def default_service_account_workloads(%K8s{} = k8s) do
    sa_by_workload =
      for {from, to, _w, %{edge_type: :uses_sa}} <- K8s.edges_with_meta(k8s),
          into: %{},
          do: {from, to}

    k8s
    |> K8s.workloads()
    |> Enum.filter(fn w ->
      case Map.get(sa_by_workload, w) do
        nil -> true
        sa -> get_in(k8s.graph.nodes, [sa, :default]) == true
      end
    end)
    |> Enum.sort_by(&to_string/1)
  end

  @doc """
  Returns `:config_map`, `:secret`, and `:pvc` nodes not mounted by any workload.
  """
  @spec orphaned_configs(K8s.t()) :: [Yog.node_id()]
  def orphaned_configs(%K8s{} = k8s) do
    mounted =
      for {_from, to, _w, %{edge_type: :mounts}} <- K8s.edges_with_meta(k8s),
          into: MapSet.new(),
          do: to

    for {id, data} <- k8s.graph.nodes,
        data[:node_type] in [:config_map, :secret, :pvc],
        not MapSet.member?(mounted, id) do
      id
    end
    |> Enum.sort_by(&to_string/1)
  end

  @doc """
  Returns edges (`:calls`, `:routes`, `:selects`) that cross between two
  different namespaces.
  """
  @spec cross_namespace_traffic(K8s.t()) :: [{Yog.node_id(), Yog.node_id(), map()}]
  def cross_namespace_traffic(%K8s{} = k8s) do
    k8s
    |> K8s.edges_with_meta()
    |> Enum.filter(fn {from, to, _w, meta} ->
      ns_from = K8s.namespace_of(k8s, from)
      ns_to = K8s.namespace_of(k8s, to)

      meta[:edge_type] in [:calls, :routes, :selects] and
        not is_nil(ns_from) and not is_nil(ns_to) and ns_from != ns_to
    end)
    |> Enum.map(fn {from, to, _w, meta} -> {from, to, meta} end)
  end

  @doc """
  Runs a full Kubernetes cluster validation and returns `:ok` or `{:issues, findings}`.
  """
  @spec validate(K8s.t()) :: :ok | {:issues, [map()]}
  def validate(%K8s{} = k8s) do
    findings =
      Enum.map(dangling_ingresses(k8s), fn id ->
        %{severity: :high, kind: :dangling_ingress, message: "Ingress #{id} routes to no service"}
      end) ++
        Enum.map(dangling_services(k8s), fn id ->
          %{
            severity: :high,
            kind: :dangling_service,
            message: "Service #{id} selects no workload"
          }
        end) ++
        Enum.map(single_replica_workloads(k8s), fn id ->
          %{
            severity: :medium,
            kind: :single_replica,
            message: "Workload #{id} has replicas <= 1 (SPOF)"
          }
        end) ++
        Enum.map(unprotected_workloads(k8s), fn id ->
          %{
            severity: :medium,
            kind: :unprotected_workload,
            message: "Workload #{id} has no NetworkPolicy"
          }
        end) ++
        Enum.map(orphaned_configs(k8s), fn id ->
          %{
            severity: :low,
            kind: :orphaned_config,
            message: "Resource #{id} is not mounted by any workload"
          }
        end)

    if findings == [], do: :ok, else: {:issues, findings}
  end
end
