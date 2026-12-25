defmodule Choreo.Lab.DSL.Compiler do
  @moduledoc """
  Shared helper functions for Choreo Lab DSL compilers.

  This module encapsulates AST parsing and utility operations used during macro expansion
  of the experimental diagram DSLs.
  """

  @doc """
  Unwraps a block or single statement into a list of statements.
  """
  @spec statements(Macro.t()) :: [Macro.t()]
  def statements({:__block__, _meta, list}), do: list
  def statements(nil), do: []
  def statements(single), do: [single]

  @doc """
  Pops trailing options (a keyword list) from an argument list.
  """
  @spec pop_trailing_opts([any()]) :: {keyword(), [any()]}
  def pop_trailing_opts(args) do
    case List.last(args) do
      last when is_list(last) ->
        if Keyword.keyword?(last), do: {last, Enum.drop(args, -1)}, else: {[], args}

      _other ->
        {[], args}
    end
  end

  @doc """
  Pops a `do` block from an argument list.
  """
  @spec pop_do_block([any()]) :: {Macro.t() | nil, [any()]}
  def pop_do_block(args) do
    case List.last(args) do
      last when is_list(last) ->
        if Keyword.keyword?(last) and Keyword.has_key?(last, :do) do
          block = Keyword.get(last, :do)

          case Keyword.delete(last, :do) do
            [] -> {block, Enum.drop(args, -1)}
            rest -> {block, List.replace_at(args, -1, rest)}
          end
        else
          {nil, args}
        end

      _other ->
        {nil, args}
    end
  end

  @doc """
  Derives a snake_case atom from a string or atom label.
  """
  @spec slug_atom(String.t() | atom()) :: atom()
  def slug_atom(label) do
    label
    |> to_string()
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9]+/u, "_")
    |> String.trim("_")
    |> case do
      "" -> raise ArgumentError, "cannot derive a node id from an empty label"
      slug -> String.to_atom(slug)
    end
  end

  @doc """
  Extracts line metadata from an AST node.
  """
  @spec line_meta(Macro.t()) :: keyword()
  def line_meta({_name, meta, _args}) when is_list(meta), do: meta
  def line_meta(_other), do: []

  @doc """
  Formats a line number suffix for error messages.
  """
  @spec line_suffix(keyword()) :: String.t()
  def line_suffix(meta) when is_list(meta) do
    case Keyword.get(meta, :line) do
      nil -> ""
      line -> " (line #{line})"
    end
  end

  def line_suffix(_meta), do: ""

  @doc """
  Unwraps a pipeline of modifications.
  """
  @spec unwrap_pipe(Macro.t(), [Macro.t()]) :: {Macro.t(), [Macro.t()]}
  def unwrap_pipe({:|>, _meta, [left, right]}, acc), do: unwrap_pipe(left, [right | acc])
  def unwrap_pipe(base, acc), do: {base, acc}

  @doc """
  Extracts a `do` block from a constructor statement (assigned or inline).
  Returns `{block, stripped_statement}` or `{nil, nil}`.
  """
  @spec extract_do_block(Macro.t()) :: {Macro.t() | nil, Macro.t() | nil}
  def extract_do_block({:=, meta, [var, constructor]}) do
    case pop_do_block_from_call(constructor) do
      {block, stripped_constructor} when not is_nil(block) ->
        {block, {:=, meta, [var, stripped_constructor]}}

      _ ->
        {nil, nil}
    end
  end

  def extract_do_block(call) do
    case pop_do_block_from_call(call) do
      {block, stripped_call} when not is_nil(block) ->
        {block, stripped_call}

      _ ->
        {nil, nil}
    end
  end

  defp pop_do_block_from_call({name, meta, args}) when is_atom(name) and is_list(args) do
    case pop_do_block(args) do
      {block, stripped_args} when not is_nil(block) ->
        {block, {name, meta, stripped_args}}

      _ ->
        {nil, nil}
    end
  end

  defp pop_do_block_from_call(_other), do: {nil, nil}

  @doc """
  Recursively compiles all statements in a block using a provided processor function.
  """
  @spec compile_block_statements(Macro.t(), any(), (Macro.t(), any() -> {any(), any()})) ::
          {any(), any()}
  def compile_block_statements(block, env, process_statement_fn) do
    {steps_reversed, env} =
      block
      |> statements()
      |> Enum.reduce({[], env}, fn statement, {steps, env} ->
        {statement_steps, env} = process_statement_fn.(statement, env)
        {Enum.reverse(statement_steps, steps), env}
      end)

    {Enum.reverse(steps_reversed), env}
  end

  @doc """
  Adds `:label` to `opts` if not already set and `label` is a string or atom.
  """
  @spec maybe_put_label(keyword(), any()) :: keyword()
  def maybe_put_label(opts, nil), do: opts

  def maybe_put_label(opts, label) when is_binary(label),
    do: Keyword.put_new(opts, :label, label)

  def maybe_put_label(opts, label) when is_atom(label),
    do: Keyword.put_new(opts, :label, to_string(label))

  def maybe_put_label(opts, _other), do: opts

  @doc """
  Derives a node ID atom from an atom or string label.
  """
  @spec id_from_label(any(), String.t()) :: atom()
  def id_from_label(id, _domain) when is_atom(id), do: id
  def id_from_label(id, _domain) when is_binary(id), do: slug_atom(id)

  def id_from_label(other, domain) do
    raise ArgumentError,
          "inline #{domain} node label/id must be a string or atom, got #{inspect(other)}"
  end

  @doc """
  Derives a cluster ID string from an atom or string label.
  """
  @spec cluster_id_from_label(any(), String.t()) :: String.t()
  def cluster_id_from_label(id, _domain) when is_atom(id), do: to_string(id)
  def cluster_id_from_label(id, _domain) when is_binary(id), do: id |> slug_atom() |> to_string()

  def cluster_id_from_label(other, domain) do
    raise ArgumentError,
          "inline #{domain} cluster label/id must be a string or atom, got #{inspect(other)}"
  end

  @doc """
  Pops `key` from `opts` and writes its value to `:label` if `:label` is not already set.
  """
  @spec normalize_label_alias(keyword(), atom()) :: keyword()
  def normalize_label_alias(opts, key) do
    {value, opts} = Keyword.pop(opts, key)
    if value == nil, do: opts, else: Keyword.put_new(opts, :label, value)
  end

  @doc """
  Resolves `{id, opts}` for a node constructor call.
  """
  @spec node_id_and_opts(atom() | nil, [any()], keyword(), keyword(), String.t()) ::
          {atom(), keyword()}
  def node_id_and_opts(var, positional, opts, meta, domain) do
    {explicit_id, opts} = Keyword.pop(opts, :id)

    cond do
      length(positional) > 1 ->
        raise ArgumentError,
              "#{domain} node constructors take at most one positional label/id#{line_suffix(meta)}"

      explicit_id != nil ->
        {explicit_id, maybe_put_label(opts, List.first(positional))}

      var != nil ->
        {var, maybe_put_label(opts, List.first(positional))}

      positional != [] ->
        label_or_id = List.first(positional)
        {id_from_label(label_or_id, domain), maybe_put_label(opts, label_or_id)}

      true ->
        raise ArgumentError,
              "inline #{domain} node constructors need a label/id or `id:` option#{line_suffix(meta)}"
    end
  end

  @doc """
  Resolves `{id, opts}` for a cluster constructor call.
  """
  @spec cluster_id_and_opts(atom() | nil, [any()], keyword(), keyword(), String.t(), keyword()) ::
          {String.t(), keyword()}
  def cluster_id_and_opts(var, positional, opts, meta, domain, cfg \\ []) do
    {explicit_id, opts} = Keyword.pop(opts, :id)
    prefix? = Keyword.get(cfg, :prefix, false)
    format_id = if prefix?, do: &Choreo.Internal.ensure_cluster_prefix/1, else: &to_string/1

    cond do
      length(positional) > 1 ->
        raise ArgumentError,
              "cluster constructors take at most one positional label/id#{line_suffix(meta)}"

      explicit_id != nil ->
        {format_id.(explicit_id), maybe_put_label(opts, List.first(positional))}

      var != nil ->
        {format_id.(var), maybe_put_label(opts, List.first(positional))}

      positional != [] ->
        label_or_id = List.first(positional)

        {label_or_id |> cluster_id_from_label(domain) |> format_id.(),
         maybe_put_label(opts, label_or_id)}

      true ->
        raise ArgumentError,
              "inline #{domain} cluster constructors need a label/id or `id:` option#{line_suffix(meta)}"
    end
  end

  @doc """
  Resolves a variable reference AST node against `scope_map`, raising on unknown variables.
  """
  @spec resolve_var_reference(any(), map(), String.t(), atom(), keyword()) :: any()
  def resolve_var_reference({var, _meta, context}, scope_map, kind_label, key, meta)
      when is_atom(var) and is_atom(context) do
    case Map.fetch(scope_map, var) do
      {:ok, id} ->
        id

      :error ->
        raise ArgumentError,
              "unknown #{kind_label} variable `#{var}` in `#{key}:`#{line_suffix(meta)}"
    end
  end

  def resolve_var_reference(value, _scope_map, _kind_label, _key, _meta), do: value

  @doc """
  Combines inline endpoint node declarations with an edge step.
  """
  @spec edge_declaration_steps([map()], map()) :: [tuple()]
  def edge_declaration_steps(nodes, edge) do
    nodes
    |> Enum.reduce([], fn node, acc -> [{:node, node} | acc] end)
    |> then(fn acc -> [{:edge, edge} | acc] end)
    |> Enum.reverse()
  end

  @doc """
  Builds a quoted `apply(module, builder, [acc, id, opts])` pipeline step.
  """
  @spec pipe_builder_step(module(), %{id: any(), builder: atom(), opts: keyword()}, Macro.t()) ::
          Macro.t()
  def pipe_builder_step(module, %{id: id, builder: builder, opts: opts}, acc) do
    quote do
      apply(unquote(module), unquote(builder), [
        unquote(acc),
        unquote(Macro.escape(id)),
        unquote(Macro.escape(opts))
      ])
    end
  end

  @doc """
  Builds a quoted `module.fun(acc, from, to, opts)` edge pipeline step.
  """
  @spec pipe_edge_step(
          module(),
          atom(),
          %{from: any(), to: any(), opts: keyword()},
          Macro.t()
        ) :: Macro.t()
  def pipe_edge_step(module, fun, %{from: from, to: to, opts: opts}, acc) do
    quote do
      apply(unquote(module), unquote(fun), [
        unquote(acc),
        unquote(Macro.escape(from)),
        unquote(Macro.escape(to)),
        unquote(Macro.escape(opts))
      ])
    end
  end

  @doc """
  Generates autocomplete stub functions for DSL verbs.
  """
  defmacro def_dsl_stubs(verbs) do
    quote bind_quoted: [verbs: verbs] do
      for verb <- verbs do
        def unquote(verb)(_arg1 \\ nil, _arg2 \\ nil, _opts \\ []) do
          raise "DSL constructor `#{unquote(verb)}` must be called inside a DSL block"
        end
      end
    end
  end
end
