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
  alias Choreo.IAM
  alias Choreo.K8s
  alias Choreo.Livebook
  alias Choreo.MindMap
  alias Choreo.Planner
  alias Choreo.Requirement
  alias Choreo.Sankey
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

    if mmdc = Livebook.find_mmdc() do
      assert_mmdc_ok!(diagrams, mmdc)
    end
  end

  test "all Livebook Mermaid diagrams parse cleanly with mmdc" do
    {diagrams, _io} =
      ExUnit.CaptureIO.with_io(fn ->
        Mix.Tasks.Choreo.TestLivebooks.collect_mermaid_diagrams()
      end)

    assert diagrams != []

    if mmdc = Livebook.find_mmdc() do
      assert_mmdc_ok!(diagrams, mmdc)
    end
  end

  defp assert_mmdc_ok!(diagrams, mmdc) do
    case Livebook.validate_mermaid_with_cli(diagrams, mmdc) do
      :ok ->
        :ok

      {:error, report} ->
        flunk("""
        mmdc failed to render one or more Mermaid diagrams.

        Failures:
        #{report}
        """)
    end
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
      {"iam_flowchart", iam_diagram()},
      {"k8s_flowchart", k8s_diagram()},
      {"mind_map_flowchart", MindMap.to_mermaid(mind_map_model(), syntax: :flowchart)},
      {"planner_flowchart", Planner.to_mermaid(planner_model(), syntax: :flowchart)},
      {"sankey_flowchart", Sankey.to_mermaid(sankey_model(), syntax: :flowchart)},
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
      {"sankey_native", Sankey.to_mermaid(sankey_model(), syntax: :sankey)},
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

  defp iam_diagram do
    IAM.new()
    |> IAM.add_boundary("prod: aws/1", label: "Prod \"AWS\"")
    |> IAM.add_service_account(:ci, label: "CI Bot")
    |> IAM.add_role(:admin, label: "Admin", privileged: true, boundary: "prod: aws/1")
    |> IAM.add_resource(:secrets,
      label: "Secrets",
      sensitivity: :restricted,
      boundary: "prod: aws/1"
    )
    |> IAM.can_manage(:ci, :admin, via: @nasty_label)
    |> IAM.allows(:admin, :secrets, label: @nasty_label)
    |> IAM.to_mermaid(highlighted_nodes: [:admin])
  end

  defp k8s_diagram do
    K8s.new()
    |> K8s.add_namespace("prod/us-east", label: "Prod \"Cluster\"")
    |> K8s.add_ingress(:ing, label: "api.example.com", namespace: "prod/us-east")
    |> K8s.add_service(:svc, label: "api-svc", port: 4000, namespace: "prod/us-east")
    |> K8s.add_deployment(:api, label: "api", replicas: 3, namespace: "prod/us-east")
    |> K8s.routes(:ing, :svc, label: @nasty_label)
    |> K8s.selects(:svc, :api, label: @nasty_label)
    |> K8s.to_mermaid(highlighted_nodes: [:api])
  end

  defp sankey_model do
    Sankey.new(unit: "k rps")
    |> Sankey.add_source(:cdn, label: "Edge CDN, v2 #1")
    |> Sankey.add_stage(:origin, label: "Origin \"API\" | prod")
    |> Sankey.add_sink(:cache, label: "Cache Hit")
    |> Sankey.add_sink(:db, label: "Primary DB")
    |> Sankey.flow(:cdn, :cache, 38)
    |> Sankey.flow(:cdn, :origin, 12)
    |> Sankey.flow(:origin, :db, 12)
  end

  defp workflow_model do
    Workflow.new()
    |> Workflow.add_start(:s)
    |> Workflow.add_end(:e)
    |> Workflow.connect(:s, :e, label: @nasty_label)
  end
end
