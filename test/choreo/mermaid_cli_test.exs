defmodule Choreo.MermaidCLITest do
  @moduledoc """
  Optional local integration tests that validate rendered Mermaid diagrams with
  the Mermaid CLI (`mmdc`).

  Excluded by default in `test/test_helper.exs` so `mix test` stays fast and
  never depends on a browser/Node toolchain. Run locally with:

      mix test --include mermaid_cli
      mix test --only mermaid_cli

  Tests are skipped automatically in CI or when `mmdc` is not on `PATH`.
  """

  use ExUnit.Case, async: false

  alias Choreo.C4
  alias Choreo.Dataflow
  alias Choreo.DecisionTree
  alias Choreo.Dependency
  alias Choreo.Domain
  alias Choreo.ERD
  alias Choreo.FSM
  alias Choreo.MindMap
  alias Choreo.Planner
  alias Choreo.Requirement
  alias Choreo.Sequence
  alias Choreo.ThreatModel
  alias Choreo.UML
  alias Choreo.Workflow

  @moduletag :mermaid_cli
  @moduletag timeout: 120_000

  @nasty_label "a | b \"quoted\" [x] (y) {z} <t>; #42\nline2"

  test "all rendered Mermaid diagrams parse cleanly with mmdc" do
    diagrams = sample_diagrams()
    assert Enum.all?(diagrams, fn {_name, mmd} -> is_binary(mmd) and mmd != "" end)

    if mmdc = resolve_mmdc() do
      verify_with_mmdc!(mmdc, diagrams)
    end
  end

  defp resolve_mmdc do
    if System.get_env("CI") in [nil, "", "false", "0"] do
      System.find_executable("mmdc")
    else
      nil
    end
  end

  defp verify_with_mmdc!(mmdc, diagrams) do
    tmp_dir = Path.join(System.tmp_dir!(), "choreo_mmdc_#{System.unique_integer([:positive])}")
    File.mkdir_p!(tmp_dir)

    try do
      input_md = Path.join(tmp_dir, "all.md")
      output_md = Path.join(tmp_dir, "out.md")

      md_content =
        Enum.map_join(diagrams, "\n\n", fn {name, mmd} ->
          "## #{name}\n\n```mermaid\n#{String.trim_trailing(mmd)}\n```"
        end)

      File.write!(input_md, md_content)

      case run_mmdc(mmdc, ["-i", input_md, "-o", output_md]) do
        {_out, 0} ->
          :ok

        {batch_out, _code} ->
          failures = pinpoint_failures(mmdc, diagrams, tmp_dir)

          flunk("""
          mmdc failed to render one or more Mermaid diagrams.

          Failures:
          #{format_failures(failures, batch_out)}
          """)
      end
    after
      File.rm_rf!(tmp_dir)
    end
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

  defp pinpoint_failures(mmdc, diagrams, tmp_dir) do
    Enum.flat_map(diagrams, fn {name, mmd} ->
      in_file = Path.join(tmp_dir, "#{name}.mmd")
      out_file = Path.join(tmp_dir, "#{name}.svg")
      File.write!(in_file, mmd)

      case run_mmdc(mmdc, ["-i", in_file, "-o", out_file]) do
        {_out, 0} -> []
        {err, code} -> [{name, code, err, mmd}]
      end
    end)
  end

  defp format_failures([], batch_out), do: batch_out

  defp format_failures(failures, _batch_out) do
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

  defp sample_diagrams do
    flowchart_diagrams() ++ native_diagrams()
  end

  defp flowchart_diagrams do
    [
      {"choreo_flowchart", choreo_flowchart()},
      {"choreo_undirected", choreo_undirected()},
      {"c4", c4_diagram()},
      {"dataflow", dataflow_diagram()},
      {"decision_tree", decision_tree_diagram()},
      {"dependency_flowchart", Dependency.to_mermaid(dependency_model())},
      {"domain_flowchart", Domain.to_mermaid(domain_model())},
      {"fsm_flowchart", FSM.to_mermaid(fsm_model(), syntax: :flowchart)},
      {"mind_map_flowchart", MindMap.to_mermaid(mind_map_model(), syntax: :flowchart)},
      {"planner_flowchart", Planner.to_mermaid(planner_model(), syntax: :flowchart)},
      {"threat_model_flowchart", ThreatModel.to_mermaid(threat_model())},
      {"uml_flowchart", UML.to_mermaid(uml_model(), syntax: :flowchart)},
      {"workflow_flowchart", Workflow.to_mermaid(workflow_model())}
    ]
  end

  defp native_diagrams do
    [
      {"choreo_architecture", choreo_architecture()},
      {"dependency_class_diagram",
       Dependency.to_mermaid(dependency_model(), syntax: :class_diagram)},
      {"domain_class_diagram", Domain.to_mermaid(domain_model(), syntax: :class_diagram)},
      {"domain_erd", Domain.to_mermaid(domain_model(), syntax: :erd)},
      {"erd", erd_diagram()},
      {"fsm_state_diagram", FSM.to_mermaid(fsm_model(), syntax: :state_diagram)},
      {"mind_map_native", MindMap.to_mermaid(mind_map_model(), syntax: :mindmap)},
      {"planner_kanban", Planner.to_mermaid(planner_model(), syntax: :kanban)},
      {"planner_kanban_compat", Planner.to_mermaid(planner_model(), syntax: :kanban_compat)},
      {"planner_gantt", Planner.to_mermaid(planner_model(), syntax: :gantt)},
      {"requirement", requirement_diagram()},
      {"sequence", sequence_diagram()},
      {"threat_model_sequence", ThreatModel.to_sequence(threat_model())},
      {"uml_class_diagram", UML.to_mermaid(uml_model(), syntax: :class_diagram)}
    ]
  end

  defp choreo_flowchart do
    Choreo.new()
    |> Choreo.add_cluster("us-east-1: prod/api", label: "Prod \"API\"")
    |> Choreo.add_service(:api,
      label: "Gateway",
      cluster: "us-east-1: prod/api",
      description: "desc, with; bad: #chars\nline2"
    )
    |> Choreo.add_database(:db, label: "DB")
    |> Choreo.connect(:api, :db, label: @nasty_label)
    |> Choreo.to_mermaid()
  end

  defp choreo_undirected do
    Choreo.new(directed: false)
    |> Choreo.add_service(:a, label: "Node A")
    |> Choreo.add_service(:b, label: "Node B")
    |> Choreo.connect(:a, :b, label: "a -- b | c; #1\nnext")
    |> Choreo.to_mermaid()
  end

  defp choreo_architecture do
    Choreo.new()
    |> Choreo.add_cluster("us-east-1: prod/api", label: "Prod \"API\"")
    |> Choreo.add_service(:api, label: "API / v2", cluster: "us-east-1: prod/api")
    |> Choreo.add_database(:db, label: "Postgres #1", cluster: "us-east-1: prod/api")
    |> Choreo.connect(:api, :db)
    |> Choreo.to_mermaid(syntax: :architecture)
  end

  defp c4_diagram do
    C4.new()
    |> C4.add_person(:u, label: "User")
    |> C4.add_software_system(:s, label: "System")
    |> C4.add_relationship(:u, :s, label: @nasty_label)
    |> C4.add_relationship(:s, :u, label: "Notifies", technology: "Email")
    |> C4.to_mermaid()
  end

  defp dataflow_diagram do
    Dataflow.new()
    |> Dataflow.add_source(:a, label: "A")
    |> Dataflow.add_sink(:b, label: "B")
    |> Dataflow.connect(:a, :b, data_type: @nasty_label)
    |> Dataflow.to_mermaid()
  end

  defp decision_tree_diagram do
    DecisionTree.new()
    |> DecisionTree.set_root(:r, label: "Q?")
    |> DecisionTree.add_outcome(:o, label: "Yes")
    |> DecisionTree.branch(:r, :o, @nasty_label)
    |> DecisionTree.to_mermaid()
  end

  defp dependency_model do
    Dependency.new()
    |> Dependency.add_application("1-app!", label: @nasty_label)
    |> Dependency.add_library(:lib, label: "Lib")
    |> Dependency.depends_on("1-app!", :lib, label: @nasty_label)
  end

  defp domain_model do
    Domain.new()
    |> Domain.add_type("1-order", label: "Order")
    |> Domain.add_type(:item, label: "Item")
    |> Domain.connect("1-order", :item, label: @nasty_label)
  end

  defp erd_diagram do
    ERD.new()
    |> ERD.add_table(:users,
      columns: [%{name: :id, type: :uuid, key: :pk, comment: @nasty_label}]
    )
    |> ERD.add_table(:posts, columns: [%{name: :id, type: :uuid, key: :pk}])
    |> ERD.add_relationship(:users, :posts, cardinality: :one_to_many, label: @nasty_label)
    |> ERD.to_mermaid()
  end

  defp fsm_model do
    FSM.new()
    |> FSM.add_initial_state(:idle, label: "Idle \"0\"")
    |> FSM.add_final_state(:done, label: "Done")
    |> FSM.add_transition(:idle, :done, label: @nasty_label)
  end

  defp mind_map_model do
    MindMap.new()
    |> MindMap.set_root(:r, label: "Root (v1) [beta] {x}; #1")
    |> MindMap.add_topic(:t, label: @nasty_label)
    |> MindMap.branch(:r, :t, label: @nasty_label)
  end

  defp planner_model do
    Planner.new(name: "Plan: Q1 #1; \"v2\"")
    |> Planner.add_milestone(:m1, title: "M1: Core [v1]")
    |> Planner.add_task(:t1, title: "Task: A [x] \"q\" #1;\nline2", status: :todo)
    |> Planner.add_task(:t2, title: "Task B", status: :in_progress)
    |> Planner.contains(:m1, :t1)
    |> Planner.depends_on(:t2, :t1)
  end

  defp requirement_diagram do
    Requirement.new()
    |> Requirement.add_requirement(:r1, id: "R-1", text: @nasty_label)
    |> Requirement.add_component(:c1, label: "Auth \"Service\"")
    |> Requirement.satisfies(:c1, :r1)
    |> Requirement.to_mermaid()
  end

  defp sequence_diagram do
    Sequence.new()
    |> Sequence.add_participant(:client, label: "Client #1; web")
    |> Sequence.add_participant(:api, label: "API | v2")
    |> Sequence.message(:client, :api, label: @nasty_label)
    |> Sequence.to_mermaid()
  end

  defp threat_model do
    ThreatModel.new()
    |> ThreatModel.add_external_entity(:u, label: @nasty_label)
    |> ThreatModel.add_process(:p, label: "API")
    |> ThreatModel.data_flow(:u, :p, label: @nasty_label)
  end

  defp uml_model do
    UML.new()
    |> UML.add_class(:a, label: "Class A")
    |> UML.add_class(:b, label: "Class B")
    |> UML.add_relationship(:a, :b, type: :associates, label: @nasty_label)
  end

  defp workflow_model do
    Workflow.new()
    |> Workflow.add_start(:s)
    |> Workflow.add_end(:e)
    |> Workflow.connect(:s, :e, label: @nasty_label)
  end
end
