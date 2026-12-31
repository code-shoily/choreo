defmodule Choreo.IAM.Analysis do
  @moduledoc """
  Static IAM and RBAC security analysis for `Choreo.IAM`.

  Uses `Yog` graph traversal over permission, membership, role-assumption,
  and management edges to detect privilege escalation paths, compute effective
  access (honoring explicit `:denies`), measure blast radius, and flag
  separation-of-duties or IAM hygiene issues.
  """

  alias Choreo.IAM

  @grant_edge_types [:member_of, :assumes, :attaches, :allows]
  @escalation_edge_types [:member_of, :assumes, :attaches, :allows, :can_manage]

  @doc """
  Returns all resource IDs effectively accessible by `principal`.

  Traverses `:member_of`, `:assumes`, `:attaches`, and `:allows` edges, while
  subtracting any resource targeted by an explicit `:denies` edge reachable
  from `principal`.
  """
  @spec effective_access(IAM.t(), Yog.node_id()) :: [Yog.node_id()]
  def effective_access(%IAM{} = iam, principal) do
    if Map.has_key?(iam.graph.nodes, principal) do
      reachable_identity = bfs_nodes(iam, [principal], [:member_of, :assumes, :attaches])
      allowed = collect_targets(iam, reachable_identity, :allows)
      denied = collect_targets(iam, reachable_identity, :denies)

      allowed
      |> MapSet.difference(denied)
      |> Enum.filter(fn id -> get_in(iam.graph.nodes, [id, :node_type]) == :resource end)
      |> Enum.sort_by(&to_string/1)
    else
      []
    end
  end

  @doc """
  Returns all principals (`:user` and `:service_account`) that effectively have
  access to `resource`.
  """
  @spec who_can_access(IAM.t(), Yog.node_id()) :: [Yog.node_id()]
  def who_can_access(%IAM{} = iam, resource) do
    iam
    |> IAM.principals()
    |> Enum.filter(fn principal -> resource in effective_access(iam, principal) end)
    |> Enum.sort_by(&to_string/1)
  end

  @doc """
  Returns the shortest grant path from `principal` to `resource`, or `nil` if
  unreachable or explicitly denied.
  """
  @spec access_path(IAM.t(), Yog.node_id(), Yog.node_id()) :: [Yog.node_id()] | nil
  def access_path(%IAM{} = iam, principal, resource) do
    if resource in effective_access(iam, principal) do
      shortest_typed_path(iam, principal, resource, @grant_edge_types)
    else
      nil
    end
  end

  @doc """
  Finds privilege-escalation paths from principals to privileged roles
  (`privileged: true`) or restricted resources (`sensitivity: :restricted`)
  that involve at least one `:can_manage` hop or multi-hop role chaining.

  Returns a list of `%{principal: id, target: id, path: [id], via_manage: boolean()}` maps.
  """
  @spec privilege_escalation_paths(IAM.t()) :: [map()]
  def privilege_escalation_paths(%IAM{} = iam) do
    targets = privileged_targets(iam)

    for principal <- IAM.principals(iam),
        target <- targets,
        principal != target,
        path = shortest_typed_path(iam, principal, target, @escalation_edge_types),
        not is_nil(path),
        via_manage = path_uses_edge_type?(iam, path, :can_manage),
        via_manage or length(path) >= 3 do
      %{principal: principal, target: target, path: path, via_manage: via_manage}
    end
    |> Enum.sort_by(fn %{principal: p, target: t} -> {to_string(p), to_string(t)} end)
  end

  @doc """
  Computes the compromise blast radius for `principal`: all roles, policies,
  and resources reachable through grant and `:can_manage` edges.
  """
  @spec blast_radius(IAM.t(), Yog.node_id()) :: %{
          roles: [Yog.node_id()],
          resources: [Yog.node_id()],
          all: [Yog.node_id()]
        }
  def blast_radius(%IAM{} = iam, principal) do
    if Map.has_key?(iam.graph.nodes, principal) do
      reached =
        iam
        |> bfs_nodes([principal], @escalation_edge_types)
        |> MapSet.delete(principal)
        |> MapSet.to_list()
        |> Enum.sort_by(&to_string/1)

      roles = Enum.filter(reached, &(get_in(iam.graph.nodes, [&1, :node_type]) == :role))
      resources = Enum.filter(reached, &(get_in(iam.graph.nodes, [&1, :node_type]) == :resource))

      %{roles: roles, resources: resources, all: reached}
    else
      %{roles: [], resources: [], all: []}
    end
  end

  @doc """
  Checks for Separation of Duties (SoD) conflicts where a single principal can
  reach both targets in any `{target_a, target_b}` conflict pair.
  """
  @spec separation_of_duties_violations(IAM.t(), [{Yog.node_id(), Yog.node_id()}]) :: [map()]
  def separation_of_duties_violations(%IAM{} = iam, conflict_pairs) do
    for principal <- IAM.principals(iam),
        reached = bfs_nodes(iam, [principal], @grant_edge_types),
        {a, b} <- conflict_pairs,
        MapSet.member?(reached, a) and MapSet.member?(reached, b) do
      %{principal: principal, conflict: {a, b}}
    end
    |> Enum.sort_by(fn %{principal: p, conflict: {a, b}} ->
      {to_string(p), to_string(a), to_string(b)}
    end)
  end

  @doc """
  Returns principals that can access at least `:threshold` resources (default `3`)
  or any wildcard resource (`wildcard: true`).
  """
  @spec over_privileged_principals(IAM.t(), keyword()) :: [Yog.node_id()]
  def over_privileged_principals(%IAM{} = iam, opts \\ []) do
    threshold = Keyword.get(opts, :threshold, 3)

    iam
    |> IAM.principals()
    |> Enum.filter(fn principal ->
      access = effective_access(iam, principal)

      length(access) >= threshold or
        Enum.any?(access, fn r -> get_in(iam.graph.nodes, [r, :wildcard]) == true end)
    end)
    |> Enum.sort_by(&to_string/1)
  end

  @doc """
  Returns `:role` nodes that no principal, group, or role assumes or manages.
  """
  @spec unused_roles(IAM.t()) :: [Yog.node_id()]
  def unused_roles(%IAM{} = iam) do
    targeted =
      iam
      |> IAM.edges_with_meta()
      |> Enum.map(fn {_from, to, _w, _meta} -> to end)
      |> MapSet.new()

    iam
    |> IAM.roles()
    |> Enum.reject(&MapSet.member?(targeted, &1))
    |> Enum.sort_by(&to_string/1)
  end

  @doc """
  Returns `:policy` nodes that are not attached to any entity or grant no resource access.
  """
  @spec orphaned_policies(IAM.t()) :: [Yog.node_id()]
  def orphaned_policies(%IAM{} = iam) do
    edges = IAM.edges_with_meta(iam)
    attached = for {_from, to, _w, %{edge_type: :attaches}} <- edges, into: MapSet.new(), do: to

    granting =
      for {from, _to, _w, %{edge_type: type}} <- edges,
          type in [:allows, :denies],
          into: MapSet.new(),
          do: from

    iam
    |> IAM.policies()
    |> Enum.reject(&(MapSet.member?(attached, &1) and MapSet.member?(granting, &1)))
    |> Enum.sort_by(&to_string/1)
  end

  @doc """
  Returns `:assumes` edges that cross between two different boundaries.
  """
  @spec cross_boundary_assumptions(IAM.t()) :: [{Yog.node_id(), Yog.node_id(), map()}]
  def cross_boundary_assumptions(%IAM{} = iam) do
    iam
    |> IAM.edges_with_meta()
    |> Enum.filter(fn {from, to, _w, meta} ->
      meta[:edge_type] == :assumes and IAM.boundary_of(iam, from) != IAM.boundary_of(iam, to)
    end)
    |> Enum.map(fn {from, to, _w, meta} -> {from, to, meta} end)
  end

  @doc """
  Runs a full IAM security validation and returns `:ok` or `{:issues, findings}`.
  """
  @spec validate(IAM.t()) :: :ok | {:issues, [map()]}
  def validate(%IAM{} = iam) do
    findings =
      Enum.map(privilege_escalation_paths(iam), fn esc ->
        %{
          severity: if(esc.via_manage, do: :critical, else: :high),
          kind: :privilege_escalation,
          message: "Privilege escalation path from #{esc.principal} to #{esc.target}",
          details: esc
        }
      end) ++
        Enum.map(unused_roles(iam), fn role ->
          %{
            severity: :low,
            kind: :unused_role,
            message: "Role #{role} is never assumed",
            details: %{role: role}
          }
        end) ++
        Enum.map(orphaned_policies(iam), fn policy ->
          %{
            severity: :low,
            kind: :orphaned_policy,
            message: "Policy #{policy} is orphaned",
            details: %{policy: policy}
          }
        end)

    if findings == [], do: :ok, else: {:issues, findings}
  end

  # ============================================================================
  # Internal graph traversal helpers
  # ============================================================================

  defp privileged_targets(iam) do
    for {id, data} <- iam.graph.nodes,
        (data[:node_type] == :role and data[:privileged] == true) or
          (data[:node_type] == :resource and data[:sensitivity] == :restricted),
        do: id
  end

  defp collect_targets(iam, from_set, edge_type) do
    iam
    |> IAM.edges_with_meta()
    |> Enum.reduce(MapSet.new(), fn {from, to, _w, meta}, acc ->
      if meta[:edge_type] == edge_type and MapSet.member?(from_set, from) do
        MapSet.put(acc, to)
      else
        acc
      end
    end)
  end

  defp adjacency(iam, allowed_types) do
    iam
    |> IAM.edges_with_meta()
    |> Enum.reduce(%{}, fn {from, to, _w, meta}, acc ->
      if meta[:edge_type] in allowed_types do
        Map.update(acc, from, [to], &[to | &1])
      else
        acc
      end
    end)
  end

  defp bfs_nodes(iam, seeds, allowed_types) do
    adj = adjacency(iam, allowed_types)
    do_bfs(seeds, MapSet.new(seeds), adj)
  end

  defp do_bfs([], visited, _adj), do: visited

  defp do_bfs([curr | rest], visited, adj) do
    next =
      adj
      |> Map.get(curr, [])
      |> Enum.reject(&MapSet.member?(visited, &1))

    do_bfs(rest ++ next, MapSet.union(visited, MapSet.new(next)), adj)
  end

  defp shortest_typed_path(iam, start, goal, allowed_types) do
    adj = adjacency(iam, allowed_types)
    do_shortest_path(:queue.from_list([[start]]), MapSet.new([start]), goal, adj)
  end

  defp do_shortest_path(queue, visited, goal, adj) do
    case :queue.out(queue) do
      {:empty, _} ->
        nil

      {{:value, [curr | _] = path}, rest} ->
        if curr == goal do
          Enum.reverse(path)
        else
          neighbors =
            adj
            |> Map.get(curr, [])
            |> Enum.reject(&MapSet.member?(visited, &1))

          new_visited = MapSet.union(visited, MapSet.new(neighbors))

          new_queue =
            Enum.reduce(neighbors, rest, fn n, q -> :queue.in([n | path], q) end)

          do_shortest_path(new_queue, new_visited, goal, adj)
        end
    end
  end

  defp path_uses_edge_type?(iam, path, edge_type) do
    edges = IAM.edges_with_meta(iam)

    path
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.any?(fn [from, to] ->
      Enum.any?(edges, fn {f, t, _w, meta} ->
        f == from and t == to and meta[:edge_type] == edge_type
      end)
    end)
  end
end
