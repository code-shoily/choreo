defmodule Choreo.Lab.DSL.Sankey do
  import Choreo.Lab.DSL.Compiler

  @moduledoc """
  Experimental Livebook-friendly DSL for sketching `Choreo.Sankey` flow networks.

  Compiles down to the stable pipe-first `Choreo.Sankey` builders and returns
  an ordinary `%Choreo.Sankey{}` struct.

  ## Examples

      iex> require Choreo.Lab.DSL.Sankey, as: SankeyDSL
      ...> s =
      ...>   SankeyDSL.sankey unit: "k rps" do
      ...>     cdn = source("Edge CDN")
      ...>     hit = sink("Cache Hit")
      ...>     origin = sink("Origin")
      ...>
      ...>     cdn ~> hit |> flow(38)
      ...>     cdn ~> origin |> flow(12)
      ...>   end
      iex> Choreo.Sankey.Analysis.total_flow(s)
      50
  """

  @node_builders %{
    source: :add_source,
    stage: :add_stage,
    node: :add_node,
    sink: :add_sink
  }

  @doc "Returns the vocabulary supported by the Sankey DSL."
  @spec taxonomy() :: map()
  def taxonomy do
    %{
      nodes: Map.keys(@node_builders),
      edges: [:~>, :flow, :value]
    }
  end

  @doc "Compiles a Sankey DSL block into a `%Choreo.Sankey{}` struct."
  defmacro sankey(opts \\ [], do: block) do
    {steps, _env} = compile_block_statements(block, %{vars: %{}}, &compile_statement/2)

    quote do
      unquote(build_pipeline(opts, steps))
    end
  end

  defp compile_statement({:=, _meta, [{var_name, _, ctx}, {verb, _vmeta, args}]}, env)
       when is_atom(var_name) and is_atom(ctx) and is_map_key(@node_builders, verb) do
    {opts, positional} = pop_trailing_opts(args)
    label = List.first(positional)
    node_opts = maybe_put_label(opts, label)

    {[{:node, Map.fetch!(@node_builders, verb), var_name, node_opts}],
     %{env | vars: Map.put(env.vars, var_name, var_name)}}
  end

  defp compile_statement({verb, meta, args}, env) when is_map_key(@node_builders, verb) do
    {opts, positional} = pop_trailing_opts(args)

    case positional do
      [label] ->
        id = slug_atom(label)
        {[{:node, Map.fetch!(@node_builders, verb), id, maybe_put_label(opts, label)}], env}

      _ ->
        raise ArgumentError, "invalid #{verb} declaration#{line_suffix(meta)}"
    end
  end

  defp compile_statement(expr, env) do
    case unwrap_pipe(expr, []) do
      {{:~>, meta, [from_ast, to_ast]}, modifiers} ->
        from_id = resolve_ref!(from_ast, env, meta)
        to_id = resolve_ref!(to_ast, env, meta)
        {value, edge_opts} = parse_flow_modifiers(modifiers, meta)
        {[{:flow, from_id, to_id, value, edge_opts}], env}

      _ ->
        raise ArgumentError,
              "unsupported statement in Sankey DSL: #{Macro.to_string(expr)}#{line_suffix(line_meta(expr))}"
    end
  end

  defp resolve_ref!({name, _meta, ctx}, env, meta) when is_atom(name) and is_atom(ctx) do
    case Map.fetch(env.vars, name) do
      {:ok, id} -> id
      :error -> raise ArgumentError, "unknown variable #{name} in Sankey DSL#{line_suffix(meta)}"
    end
  end

  defp resolve_ref!(atom, _env, _meta) when is_atom(atom), do: atom

  defp resolve_ref!(other, _env, meta) do
    raise ArgumentError,
          "expected a variable or atom node reference, got #{Macro.to_string(other)}#{line_suffix(meta)}"
  end

  defp parse_flow_modifiers(modifiers, meta) do
    {val, opts} =
      Enum.reduce(modifiers, {nil, []}, fn
        {verb, _m, args}, {_val, acc_opts} when verb in [:flow, :value] ->
          {kw, pos} = pop_trailing_opts(args || [])
          {List.first(pos), Keyword.merge(acc_opts, kw)}

        {:on, _m, [label]}, {val, acc_opts} ->
          {val, Keyword.put(acc_opts, :label, label)}

        other, _acc ->
          raise ArgumentError,
                "unknown Sankey edge modifier #{Macro.to_string(other)}#{line_suffix(meta)}"
      end)

    if is_nil(val) do
      raise ArgumentError, "Sankey flow edge requires |> flow(number)#{line_suffix(meta)}"
    end

    {val, opts}
  end

  defp build_pipeline(init_opts, steps) do
    Enum.reduce(steps, quote(do: Choreo.Sankey.new(unquote(init_opts))), fn
      {:node, builder, id, opts}, acc ->
        quote do: Choreo.Sankey.unquote(builder)(unquote(acc), unquote(id), unquote(opts))

      {:flow, from, to, value, opts}, acc ->
        quote do:
                Choreo.Sankey.flow(
                  unquote(acc),
                  unquote(from),
                  unquote(to),
                  unquote(value),
                  unquote(opts)
                )
    end)
  end
end
