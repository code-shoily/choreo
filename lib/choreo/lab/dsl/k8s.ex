defmodule Choreo.Lab.DSL.K8s do
  import Choreo.Lab.DSL.Compiler

  @moduledoc """
  Experimental Livebook-friendly DSL for sketching `Choreo.K8s` topologies.

  Compiles down to the stable pipe-first `Choreo.K8s` builders and returns an
  ordinary `%Choreo.K8s{}` struct.

  ## Examples

      iex> require Choreo.Lab.DSL.K8s, as: K8sDSL
      ...> k8s =
      ...>   K8sDSL.k8s do
      ...>     namespace "prod" do
      ...>       ing = ingress("api.example.com", tls: true)
      ...>       svc = service("api-svc", port: 4000)
      ...>       api = deployment("api", replicas: 3)
      ...>       creds = secret("db-creds")
      ...>     end
      ...>
      ...>     ing ~> svc |> routes("/api")
      ...>     svc ~> api |> selects()
      ...>     api ~> creds |> mounts("/etc/secrets")
      ...>   end
      iex> Choreo.K8s.Analysis.exposed_secrets(k8s)
      [:creds]
  """

  @namespace_verbs [:namespace, :ns]

  @node_builders %{
    ingress: :add_ingress,
    service: :add_service,
    svc: :add_service,
    deployment: :add_deployment,
    deploy: :add_deployment,
    stateful_set: :add_stateful_set,
    cron_job: :add_cron_job,
    config_map: :add_config_map,
    secret: :add_secret,
    pvc: :add_pvc,
    service_account: :add_service_account,
    sa: :add_service_account,
    hpa: :add_hpa,
    network_policy: :add_network_policy,
    netpol: :add_network_policy
  }

  @edge_verbs [:routes, :selects, :mounts, :uses_sa, :scales, :protects, :calls]

  @doc "Returns the vocabulary supported by the K8s DSL."
  @spec taxonomy() :: map()
  def taxonomy do
    %{
      namespaces: @namespace_verbs,
      nodes: Map.keys(@node_builders),
      edges: [:~> | @edge_verbs]
    }
  end

  @doc "Compiles a K8s DSL block into a `%Choreo.K8s{}` struct."
  defmacro k8s(do: block) do
    {steps, _env} = compile_block(block, %{vars: %{}, namespace: nil})

    quote do
      unquote(build_pipeline(steps))
    end
  end

  defp compile_block(block, env) do
    compile_block_statements(block, env, &compile_statement/2)
  end

  defp compile_statement(statement, env) do
    case extract_do_block(statement) do
      {inner_block, stripped} when not is_nil(inner_block) ->
        compile_namespace_block(stripped, inner_block, env)

      _ ->
        compile_single(statement, env)
    end
  end

  defp compile_namespace_block({verb, meta, args}, inner_block, env)
       when verb in @namespace_verbs do
    {opts, positional} = pop_trailing_opts(args)

    case positional do
      [label] ->
        name = slug_atom(label) |> Atom.to_string()
        ns_opts = maybe_put_label(opts, "ns: #{label}")
        step = {:namespace, name, ns_opts}
        inner_env = %{env | namespace: name}
        {inner_steps, updated_inner_env} = compile_block(inner_block, inner_env)
        {[step | inner_steps], %{updated_inner_env | namespace: env.namespace}}

      _ ->
        raise ArgumentError, "invalid #{verb} declaration#{line_suffix(meta)}"
    end
  end

  defp compile_namespace_block(other, _inner, _env) do
    raise ArgumentError,
          "unsupported block in K8s DSL: #{Macro.to_string(other)}#{line_suffix(line_meta(other))}"
  end

  defp compile_single({:=, _meta, [{var_name, _, ctx}, {verb, vmeta, args}]}, env)
       when is_atom(var_name) and is_atom(ctx) and is_map_key(@node_builders, verb) do
    {opts, positional} = pop_trailing_opts(args)
    label = List.first(positional)
    node_opts = build_node_opts(opts, label, env.namespace)
    builder = Map.fetch!(@node_builders, verb)

    {[{:node, builder, var_name, node_opts}],
     %{env | vars: Map.put(env.vars, var_name, var_name)}}
  rescue
    e in ArgumentError ->
      reraise ArgumentError, "#{Exception.message(e)}#{line_suffix(vmeta)}", __STACKTRACE__
  end

  defp compile_single({verb, meta, args}, env) when is_map_key(@node_builders, verb) do
    {opts, positional} = pop_trailing_opts(args)

    case positional do
      [label] ->
        id = slug_atom(label)
        node_opts = build_node_opts(opts, label, env.namespace)
        {[{:node, Map.fetch!(@node_builders, verb), id, node_opts}], env}

      _ ->
        raise ArgumentError, "invalid #{verb} declaration#{line_suffix(meta)}"
    end
  end

  defp compile_single(expr, env) do
    case unwrap_pipe(expr, []) do
      {{:~>, meta, [from_ast, to_ast]}, modifiers} ->
        from_id = resolve_ref!(from_ast, env, meta)
        to_id = resolve_ref!(to_ast, env, meta)
        {edge_fun, edge_opts} = parse_edge_modifiers(modifiers, meta)
        {[{:edge, edge_fun, from_id, to_id, edge_opts}], env}

      _ ->
        raise ArgumentError,
              "unsupported statement in K8s DSL: #{Macro.to_string(expr)}#{line_suffix(line_meta(expr))}"
    end
  end

  defp build_node_opts(opts, label, nil), do: maybe_put_label(opts, label)

  defp build_node_opts(opts, label, namespace) do
    opts
    |> maybe_put_label(label)
    |> Keyword.put_new(:namespace, namespace)
  end

  defp resolve_ref!({name, _meta, ctx}, env, meta) when is_atom(name) and is_atom(ctx) do
    case Map.fetch(env.vars, name) do
      {:ok, id} -> id
      :error -> raise ArgumentError, "unknown variable #{name} in K8s DSL#{line_suffix(meta)}"
    end
  end

  defp resolve_ref!(atom, _env, _meta) when is_atom(atom), do: atom

  defp resolve_ref!(other, _env, meta) do
    raise ArgumentError,
          "expected a variable or atom node reference, got #{Macro.to_string(other)}#{line_suffix(meta)}"
  end

  defp parse_edge_modifiers([], _meta), do: {:calls, []}

  defp parse_edge_modifiers(modifiers, meta) do
    Enum.reduce(modifiers, {:calls, []}, fn
      {verb, _m, args}, {_edge_fun, acc_opts} when verb in @edge_verbs ->
        {opts, positional} = pop_trailing_opts(args || [])
        merged = maybe_put_edge_positional(verb, positional, opts)
        {verb, Keyword.merge(acc_opts, merged)}

      {:on, _m, [label]}, {edge_fun, acc_opts} ->
        {edge_fun, Keyword.put(acc_opts, :label, label)}

      other, _acc ->
        raise ArgumentError,
              "unknown K8s edge modifier #{Macro.to_string(other)}#{line_suffix(meta)}"
    end)
  end

  defp maybe_put_edge_positional(_verb, [], opts), do: opts
  defp maybe_put_edge_positional(:routes, [path], opts), do: Keyword.put_new(opts, :path, path)
  defp maybe_put_edge_positional(:mounts, [mp], opts), do: Keyword.put_new(opts, :mount_path, mp)
  defp maybe_put_edge_positional(_verb, [label], opts), do: Keyword.put_new(opts, :label, label)

  defp build_pipeline(steps) do
    Enum.reduce(steps, quote(do: Choreo.K8s.new()), fn
      {:namespace, name, opts}, acc ->
        quote do: Choreo.K8s.add_namespace(unquote(acc), unquote(name), unquote(opts))

      {:node, builder, id, opts}, acc ->
        quote do: Choreo.K8s.unquote(builder)(unquote(acc), unquote(id), unquote(opts))

      {:edge, edge_fun, from, to, opts}, acc ->
        quote do:
                Choreo.K8s.unquote(edge_fun)(
                  unquote(acc),
                  unquote(from),
                  unquote(to),
                  unquote(opts)
                )
    end)
  end
end
