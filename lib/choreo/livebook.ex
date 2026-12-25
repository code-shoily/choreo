defmodule Choreo.Livebook do
  @moduledoc """
  Shared helpers for parsing and headlessly evaluating Choreo Livebooks.

  Used by `Mix.Tasks.Choreo.TestLivebooks` and `Choreo.MCP` so that both
  tools validate notebooks with the same parser, mock suite, and evaluation
  semantics.
  """

  @doc """
  Extracts `elixir` code blocks from a Livebook markdown string.

  The parser is nested-fence aware: it matches the exact opening backtick
  sequence and only closes the block on the same sequence. This avoids
  truncating blocks that contain triple-backtick strings.
  """
  @spec extract_elixir_blocks(String.t()) :: [String.t()]
  def extract_elixir_blocks(content) do
    content
    |> String.split("\n")
    |> Enum.reduce({[], nil, []}, fn line, {blocks, current_block, current_lines} ->
      case current_block do
        nil ->
          case Regex.run(~r/^(`{3,})elixir\s*$/, line) do
            [_, ticks] -> {blocks, ticks, []}
            _ -> {blocks, nil, []}
          end

        ticks ->
          if String.trim(line) == ticks do
            block = Enum.reverse(current_lines) |> Enum.join("\n")
            {[block | blocks], nil, []}
          else
            {blocks, ticks, [line | current_lines]}
          end
      end
    end)
    |> elem(0)
    |> Enum.reverse()
  end

  @mermaid_capture_key :choreo_livebook_mermaid_captures

  @doc """
  Evaluates the extracted Elixir blocks in a headless environment.

  * Strips `Mix.install([...])` calls (the host already has dependencies).
  * Redirects `Kino.*` calls to headless mocks.
  * Replaces visual renderers with headless capture helpers so they return plain values.

  Returns `:ok` on success or `{:error, exception, stacktrace}` on failure.
  """
  @spec evaluate_blocks([String.t()]) :: :ok | {:error, struct(), Exception.stacktrace()}
  def evaluate_blocks(blocks) do
    case evaluate_blocks_with_mermaid(blocks) do
      {:ok, _diagrams} -> :ok
      {:error, _, _} = error -> error
    end
  end

  @doc """
  Like `evaluate_blocks/1`, but also returns all deduplicated Mermaid diagram
  strings passed to `Choreo.Lab.Siren.new/1`, `Choreo.Lab.Sketch.new/1`, or
  `Kino.Mermaid.new/1` during evaluation.
  """
  @spec evaluate_blocks_with_mermaid([String.t()]) ::
          {:ok, [String.t()]} | {:error, struct(), Exception.stacktrace()}
  def evaluate_blocks_with_mermaid(blocks) do
    code_to_eval = Enum.map_join(blocks, "\n", &prepare_block/1)

    env =
      __ENV__
      |> Map.put(:aliases, [{Kino, Choreo.Livebook.KinoMock} | __ENV__.aliases])
      |> Map.put(:requires, [Choreo.Livebook.KinoMock | __ENV__.requires])

    Process.put(@mermaid_capture_key, [])

    try do
      Code.with_diagnostics(fn ->
        Code.eval_string(code_to_eval, [], env)
      end)

      diagrams =
        @mermaid_capture_key
        |> Process.get([])
        |> Enum.reverse()
        |> Enum.uniq()

      {:ok, diagrams}
    rescue
      exception -> {:error, exception, __STACKTRACE__}
    after
      Process.delete(@mermaid_capture_key)
    end
  end

  @doc false
  def capture_mermaid(source, _opts \\ []) do
    if is_binary(source) and source != "" do
      case Process.get(@mermaid_capture_key) do
        list when is_list(list) -> Process.put(@mermaid_capture_key, [source | list])
        _ -> :ok
      end
    end

    source
  end

  @doc false
  @spec find_mmdc() :: String.t() | nil
  def find_mmdc do
    if System.get_env("CI") in [nil, "", "false", "0"] do
      System.find_executable("mmdc")
    else
      nil
    end
  end

  @mmdc_batch_size 40

  @doc false
  @spec validate_mermaid_with_cli([{String.t(), String.t()}], String.t()) ::
          :ok | {:error, String.t()}
  def validate_mermaid_with_cli([], _mmdc), do: :ok

  def validate_mermaid_with_cli(diagrams, mmdc) do
    tmp_dir = Path.join(System.tmp_dir!(), "choreo_mmdc_#{System.unique_integer([:positive])}")
    File.mkdir_p!(tmp_dir)

    try do
      failures =
        diagrams
        |> Enum.chunk_every(@mmdc_batch_size)
        |> Enum.flat_map(fn chunk ->
          case run_mmdc_batch(mmdc, chunk, tmp_dir) do
            {_out, 0} -> []
            {_batch_out, _code} -> pinpoint_mmdc_failures(mmdc, chunk, tmp_dir)
          end
        end)

      case failures do
        [] -> :ok
        _ -> {:error, format_mmdc_failures(failures)}
      end
    after
      File.rm_rf!(tmp_dir)
    end
  end

  defp run_mmdc_batch(mmdc, diagrams, tmp_dir) do
    id = System.unique_integer([:positive])
    input_md = Path.join(tmp_dir, "batch_#{id}.md")
    output_md = Path.join(tmp_dir, "batch_#{id}_out.md")

    md_content =
      Enum.map_join(diagrams, "\n\n", fn {name, mmd} ->
        "## #{name}\n\n```mermaid\n#{String.trim_trailing(mmd)}\n```"
      end)

    File.write!(input_md, md_content)
    run_mmdc(mmdc, ["-i", input_md, "-o", output_md])
  end

  defp run_mmdc(mmdc, args) do
    System.cmd(mmdc, args, stderr_to_stdout: true, env: puppeteer_env())
  end

  defp puppeteer_env do
    case System.get_env("PUPPETEER_EXECUTABLE_PATH") do
      path when is_binary(path) and path != "" ->
        []

      _ ->
        case find_system_chrome() do
          nil -> []
          chrome -> [{"PUPPETEER_EXECUTABLE_PATH", chrome}]
        end
    end
  end

  defp find_system_chrome do
    candidates = [
      "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
      "/Applications/Chromium.app/Contents/MacOS/Chromium",
      "/Applications/Brave Browser.app/Contents/MacOS/Brave Browser",
      "/usr/bin/google-chrome",
      "/usr/bin/chromium",
      "/usr/bin/chromium-browser"
    ]

    Enum.find(candidates, &File.exists?/1)
  end

  defp pinpoint_mmdc_failures(mmdc, diagrams, tmp_dir) do
    do_pinpoint_mmdc_failures(mmdc, diagrams, tmp_dir)
  end

  defp do_pinpoint_mmdc_failures(_mmdc, [], _tmp_dir), do: []

  defp do_pinpoint_mmdc_failures(mmdc, [{name, mmd}], tmp_dir) do
    safe_name = String.replace(name, ~r/[^a-zA-Z0-9_-]/, "_")
    in_file = Path.join(tmp_dir, "#{safe_name}.mmd")
    out_file = Path.join(tmp_dir, "#{safe_name}.svg")
    File.write!(in_file, mmd)

    case run_mmdc(mmdc, ["-i", in_file, "-o", out_file]) do
      {_out, 0} -> []
      {err, code} -> [{name, code, err, mmd}]
    end
  end

  defp do_pinpoint_mmdc_failures(mmdc, diagrams, tmp_dir) do
    {left, right} = Enum.split(diagrams, div(length(diagrams), 2))

    Enum.flat_map([left, right], fn half ->
      if batch_passes?(mmdc, half, tmp_dir) do
        []
      else
        do_pinpoint_mmdc_failures(mmdc, half, tmp_dir)
      end
    end)
  end

  defp batch_passes?(mmdc, diagrams, tmp_dir) do
    match?({_out, 0}, run_mmdc_batch(mmdc, diagrams, tmp_dir))
  end

  defp format_mmdc_failures(failures) do
    Enum.map_join(failures, "\n---\n", fn {name, code, err, mmd} ->
      """
      Diagram: #{name} (exit #{code})
      Error:
      #{String.trim(err)}

      Mermaid:
      #{String.trim(mmd)}
      """
    end)
  end

  @doc """
  Parses markdown headers and their contents, skipping lines inside fenced
  code blocks so that commented Elixir code is not mistaken for a section.
  """
  @spec parse_sections(String.t()) :: [%{section: String.t(), content: String.t()}]
  def parse_sections(content) do
    lines = String.split(content, "\n")

    {sections, current_section, current_body, _fence} =
      Enum.reduce(lines, {[], nil, [], nil}, fn line,
                                                {acc_sections, current_name, acc_body,
                                                 fence_ticks} ->
        case parse_line(line, fence_ticks) do
          {:fence, ticks} ->
            {acc_sections, current_name, [line | acc_body], ticks}

          {:header, header} when fence_ticks == nil ->
            new_acc_sections =
              if current_name do
                [%{section: current_name, content: join_body(acc_body)} | acc_sections]
              else
                acc_sections
              end

            {new_acc_sections, header, [], fence_ticks}

          _ ->
            {acc_sections, current_name, [line | acc_body], fence_ticks}
        end
      end)

    final_sections =
      if current_section do
        [%{section: current_section, content: join_body(current_body)} | sections]
      else
        sections
      end

    Enum.reverse(final_sections)
  end

  defp parse_line(line, nil) do
    case Regex.run(~r/^(`{3,})\s*$/, line) do
      [_, ticks] ->
        {:fence, ticks}

      _ ->
        case Regex.run(~r/^(`{3,})\w+\s*$/, line) do
          [_, ticks] -> {:fence, ticks}
          _ -> if String.starts_with?(line, "#"), do: {:header, String.trim(line)}, else: :text
        end
    end
  end

  defp parse_line(line, ticks) do
    if String.trim(line) == ticks do
      {:fence, nil}
    else
      :text
    end
  end

  defp join_body(body), do: body |> Enum.reverse() |> Enum.join("\n")

  defp prepare_block(code) do
    case Code.string_to_quoted(code) do
      {:ok, ast} ->
        ast
        |> Macro.prewalk(&rewrite_headless_ast/1)
        |> Macro.to_string()

      {:error, _reason} ->
        code
    end
  end

  defp rewrite_headless_ast({{:., _, [{:__aliases__, _, [:Mix]}, :install]}, _, _args}) do
    :ok
  end

  defp rewrite_headless_ast(
         {{:., _, [{:__aliases__, _, [:Choreo, :Lab, widget]}, :new]}, meta, args}
       )
       when widget in [:Siren, :Sketch] do
    {{:., meta, [{:__aliases__, meta, [:"Elixir", :Choreo, :Livebook]}, :capture_mermaid]}, meta,
     args}
  end

  defp rewrite_headless_ast(other), do: other
end
