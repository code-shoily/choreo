defmodule Choreo.Lab.DSL.IAM do
  import Choreo.Lab.DSL.Compiler

  @moduledoc """
  Experimental Livebook-friendly DSL for sketching `Choreo.IAM` permission graphs.

  Compiles down to the stable pipe-first `Choreo.IAM` builders and returns an
  ordinary `%Choreo.IAM{}` struct.

  ## Examples

      iex> require Choreo.Lab.DSL.IAM, as: IAMDSL
      ...> iam =
      ...>   IAMDSL.iam do
      ...>     boundary "Production AWS" do
      ...>       admin = role("Prod Admin", privileged: true)
      ...>       secrets = resource("Prod Secrets", sensitivity: :restricted)
      ...>     end
      ...>
      ...>     ci = service_account("GitHub Actions")
      ...>     ci ~> admin |> assumes()
      ...>     admin ~> secrets |> allows(actions: ["secretsmanager:GetSecretValue"])
      ...>   end
      iex> :secrets in Choreo.IAM.Analysis.effective_access(iam, :ci)
      true
  """

  @boundary_verbs [:boundary, :account, :project, :tenant]

  @node_builders %{
    user: :add_user,
    service_account: :add_service_account,
    bot: :add_service_account,
    group: :add_group,
    role: :add_role,
    policy: :add_policy,
    resource: :add_resource
  }

  @edge_verbs [:member_of, :assumes, :attaches, :allows, :denies, :can_manage]

  @doc "Returns the vocabulary supported by the IAM DSL."
  @spec taxonomy() :: map()
  def taxonomy do
    %{
      boundaries: @boundary_verbs,
      nodes: Map.keys(@node_builders),
      edges: [:~> | @edge_verbs]
    }
  end

  @doc "Compiles an IAM DSL block into a `%Choreo.IAM{}` struct."
  defmacro iam(do: block) do
    {steps, _env} = compile_block(block, %{vars: %{}, boundary: nil})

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
        compile_boundary_block(stripped, inner_block, env)

      _ ->
        compile_single(statement, env)
    end
  end

  defp compile_boundary_block({verb, meta, args}, inner_block, env)
       when verb in @boundary_verbs do
    {opts, positional} = pop_trailing_opts(args)

    case positional do
      [label] ->
        name = slug_atom(label) |> Atom.to_string()
        b_opts = maybe_put_label(opts, label)
        step = {:boundary, name, b_opts}
        inner_env = %{env | boundary: name}
        {inner_steps, updated_inner_env} = compile_block(inner_block, inner_env)
        {[step | inner_steps], %{updated_inner_env | boundary: env.boundary}}

      _ ->
        raise ArgumentError, "invalid #{verb} declaration#{line_suffix(meta)}"
    end
  end

  defp compile_boundary_block(other, _inner, _env) do
    raise ArgumentError,
          "unsupported block in IAM DSL: #{Macro.to_string(other)}#{line_suffix(line_meta(other))}"
  end

  defp compile_single({:=, _meta, [{var_name, _, ctx}, {verb, vmeta, args}]}, env)
       when is_atom(var_name) and is_atom(ctx) and is_map_key(@node_builders, verb) do
    {opts, positional} = pop_trailing_opts(args)
    label = List.first(positional)
    node_opts = build_node_opts(opts, label, env.boundary)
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
        node_opts = build_node_opts(opts, label, env.boundary)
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
              "unsupported statement in IAM DSL: #{Macro.to_string(expr)}#{line_suffix(line_meta(expr))}"
    end
  end

  defp build_node_opts(opts, label, nil), do: maybe_put_label(opts, label)

  defp build_node_opts(opts, label, boundary) do
    opts
    |> maybe_put_label(label)
    |> Keyword.put_new(:boundary, boundary)
  end

  defp resolve_ref!({name, _meta, ctx}, env, meta) when is_atom(name) and is_atom(ctx) do
    case Map.fetch(env.vars, name) do
      {:ok, id} -> id
      :error -> raise ArgumentError, "unknown variable #{name} in IAM DSL#{line_suffix(meta)}"
    end
  end

  defp resolve_ref!(atom, _env, _meta) when is_atom(atom), do: atom

  defp resolve_ref!(other, _env, meta) do
    raise ArgumentError,
          "expected a variable or atom node reference, got #{Macro.to_string(other)}#{line_suffix(meta)}"
  end

  defp parse_edge_modifiers([], _meta), do: {:allows, []}

  defp parse_edge_modifiers(modifiers, meta) do
    Enum.reduce(modifiers, {:allows, []}, fn
      {verb, _m, args}, {_edge_fun, acc_opts} when verb in @edge_verbs ->
        {opts, positional} = pop_trailing_opts(args || [])
        merged = maybe_put_edge_positional(verb, positional, opts)
        {verb, Keyword.merge(acc_opts, merged)}

      {:on, _m, [label]}, {edge_fun, acc_opts} ->
        {edge_fun, Keyword.put(acc_opts, :label, label)}

      other, _acc ->
        raise ArgumentError,
              "unknown IAM edge modifier #{Macro.to_string(other)}#{line_suffix(meta)}"
    end)
  end

  defp maybe_put_edge_positional(_verb, [], opts), do: opts
  defp maybe_put_edge_positional(:can_manage, [via], opts), do: Keyword.put_new(opts, :via, via)

  defp maybe_put_edge_positional(:allows, [action], opts) when is_binary(action),
    do: Keyword.put_new(opts, :actions, [action])

  defp maybe_put_edge_positional(:denies, [action], opts) when is_binary(action),
    do: Keyword.put_new(opts, :actions, [action])

  defp maybe_put_edge_positional(_verb, [label], opts), do: Keyword.put_new(opts, :label, label)

  defp build_pipeline(steps) do
    Enum.reduce(steps, quote(do: Choreo.IAM.new()), fn
      {:boundary, name, opts}, acc ->
        quote do: Choreo.IAM.add_boundary(unquote(acc), unquote(name), unquote(opts))

      {:node, builder, id, opts}, acc ->
        quote do: Choreo.IAM.unquote(builder)(unquote(acc), unquote(id), unquote(opts))

      {:edge, edge_fun, from, to, opts}, acc ->
        quote do:
                Choreo.IAM.unquote(edge_fun)(
                  unquote(acc),
                  unquote(from),
                  unquote(to),
                  unquote(opts)
                )
    end)
  end
end
