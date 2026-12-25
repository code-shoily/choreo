defmodule Choreo.MermaidSanitizationTest do
  use ExUnit.Case, async: true

  alias Choreo.C4
  alias Choreo.Dataflow
  alias Choreo.DecisionTree
  alias Choreo.Dependency
  alias Choreo.Domain
  alias Choreo.ERD
  alias Choreo.FSM
  alias Choreo.MindMap
  alias Choreo.Planner
  alias Choreo.Render.Mermaid
  alias Choreo.Sequence
  alias Choreo.ThreatModel
  alias Choreo.UML
  alias Choreo.Workflow

  @nasty_label "a | b \"quoted\" [x] (y) {z} <t>; #42\nline2"

  describe "sanitize_edge_label/1" do
    test "leaves plain labels untouched" do
      assert Mermaid.sanitize_edge_label("") == ""
      assert Mermaid.sanitize_edge_label(nil) == ""
      assert Mermaid.sanitize_edge_label("raw bytes") == "raw bytes"
    end

    test "escapes pipes, quotes, hashes, newlines, and quotes special chars" do
      sanitized = Mermaid.sanitize_edge_label(@nasty_label)
      assert String.starts_with?(sanitized, "\"")
      assert String.ends_with?(sanitized, "\"")
      refute sanitized =~ "\n"
      refute sanitized =~ "|"
      assert sanitized =~ "#124;"
      assert sanitized =~ "#quot;"
      assert sanitized =~ "#35;"
      assert sanitized =~ "<br/>"
    end
  end

  describe "native_label/1" do
    test "strips or replaces delimiters that break native Mermaid diagrams" do
      sanitized = Mermaid.native_label(@nasty_label)
      refute sanitized =~ "\""
      refute sanitized =~ "|"
      refute sanitized =~ ";"
      refute sanitized =~ "#"
      refute sanitized =~ "\n"
    end
  end

  describe "flowchart renderers with special characters" do
    test "Choreo escapes edge labels, fields labels, and cluster IDs" do
      system =
        Choreo.new()
        |> Choreo.add_cluster("us-east-1: prod/api", label: "Prod \"API\"")
        |> Choreo.add_service(:api, label: "Gateway", cluster: "us-east-1: prod/api")
        |> Choreo.add_database(:db, label: "DB")
        |> Choreo.connect(:api, :db, label: @nasty_label)

      mmd = Choreo.to_mermaid(system)
      assert mmd =~ "subgraph us_east_1_prod_api"
      assert mmd =~ ~s(-->|")
      refute mmd =~ ~s(-->|a | b)
    end

    test "Choreo undirected graphs sanitize edge labels without double-escaping quotes" do
      system =
        Choreo.new(directed: false)
        |> Choreo.add_service(:a, label: "A", description: "desc, with; bad: #chars\nline2")
        |> Choreo.add_service(:b, label: "B")
        |> Choreo.connect(:a, :b, label: "a -- b | c; #1\nnext")

      mmd = Choreo.to_mermaid(system)
      refute mmd =~ "#quot;"
      refute mmd =~ "a -- b"
      refute mmd =~ "; #1"
      refute mmd =~ "title:desc, with;"
    end

    test "C4 does not double-quote plain or tech edge labels and UML does not double-quote node labels" do
      c4 =
        C4.new()
        |> C4.add_person(:u, label: "User")
        |> C4.add_software_system(:s, label: "System")
        |> C4.add_relationship(:u, :s, label: "Uses")
        |> C4.add_relationship(:s, :u, label: "Notifies", technology: "Email")

      c4_mmd = C4.to_mermaid(c4)
      assert c4_mmd =~ "-->|Uses|"
      assert c4_mmd =~ ~s(-->|"Notifies [Email]"|)
      refute c4_mmd =~ "#quot;Uses#quot;"

      uml =
        UML.new()
        |> UML.add_class(:user, label: "User")

      uml_mmd = UML.to_mermaid(uml, syntax: :flowchart)
      assert uml_mmd =~ ~s(["<b>User</b>"])
      refute uml_mmd =~ "#quot;<b>User</b>#quot;"
    end

    test "highlighted nodes use dark text color on yellow highlight fill across flowchart renderers" do
      diagrams = [
        C4.new() |> C4.add_person(:u) |> C4.to_mermaid(highlighted_nodes: [:u]),
        Dataflow.new() |> Dataflow.add_source(:s) |> Dataflow.to_mermaid(highlighted_nodes: [:s]),
        Workflow.new() |> Workflow.add_task(:t) |> Workflow.to_mermaid(highlighted_nodes: [:t]),
        ThreatModel.new()
        |> ThreatModel.add_process(:p)
        |> ThreatModel.to_mermaid(highlighted_nodes: [:p]),
        DecisionTree.new()
        |> DecisionTree.set_root(:r)
        |> DecisionTree.to_mermaid(highlighted_nodes: [:r]),
        Dependency.new()
        |> Dependency.add_module(:m)
        |> Dependency.to_mermaid(highlighted_nodes: [:m]),
        FSM.new()
        |> FSM.add_state(:a)
        |> FSM.to_mermaid(syntax: :flowchart, highlighted_nodes: [:a]),
        MindMap.new()
        |> MindMap.set_root(:r)
        |> MindMap.to_mermaid(syntax: :flowchart, highlighted_nodes: [:r]),
        UML.new()
        |> UML.add_class(:c)
        |> UML.to_mermaid(syntax: :flowchart, highlighted_nodes: [:c]),
        Planner.new()
        |> Planner.add_task(:t, title: "T")
        |> Planner.to_mermaid(syntax: :flowchart, highlighted_nodes: [:t])
      ]

      for mmd <- diagrams do
        assert mmd =~ "color:#1e293b"
        refute mmd =~ "Color:"
      end
    end

    test "C4, Dataflow, Workflow, ThreatModel, DecisionTree, Dependency, FSM, MindMap sanitize edge labels" do
      c4 =
        C4.new()
        |> C4.add_person(:u, label: "User")
        |> C4.add_software_system(:s, label: "System")
        |> C4.add_relationship(:u, :s, label: @nasty_label)

      df =
        Dataflow.new()
        |> Dataflow.add_source(:a, label: "A")
        |> Dataflow.add_sink(:b, label: "B")
        |> Dataflow.connect(:a, :b, data_type: @nasty_label)

      wf =
        Workflow.new()
        |> Workflow.add_start(:s)
        |> Workflow.add_end(:e)
        |> Workflow.connect(:s, :e, label: @nasty_label)

      tm =
        ThreatModel.new()
        |> ThreatModel.add_external_entity(:u)
        |> ThreatModel.add_process(:p)
        |> ThreatModel.data_flow(:u, :p, label: @nasty_label)

      dt =
        DecisionTree.new()
        |> DecisionTree.set_root(:r, label: "Q?")
        |> DecisionTree.add_outcome(:o, label: "Yes")
        |> DecisionTree.branch(:r, :o, @nasty_label)

      dep =
        Dependency.new()
        |> Dependency.add_application(:a)
        |> Dependency.add_library(:b)
        |> Dependency.depends_on(:a, :b, label: @nasty_label)

      fsm =
        FSM.new()
        |> FSM.add_initial_state(:idle)
        |> FSM.add_final_state(:done)
        |> FSM.add_transition(:idle, :done, label: @nasty_label)

      mm =
        MindMap.new()
        |> MindMap.set_root(:r)
        |> MindMap.add_topic(:t)
        |> MindMap.branch(:r, :t, label: @nasty_label)

      for mmd <- [
            C4.to_mermaid(c4),
            Dataflow.to_mermaid(df),
            Workflow.to_mermaid(wf),
            ThreatModel.to_mermaid(tm),
            DecisionTree.to_mermaid(dt),
            Dependency.to_mermaid(dep),
            FSM.to_mermaid(fsm, syntax: :flowchart),
            MindMap.to_mermaid(mm, syntax: :flowchart)
          ] do
        assert mmd =~ "#124;"
        assert mmd =~ "#quot;"
        refute mmd =~ ~s(-->|a | b)
      end
    end
  end

  describe "native Mermaid renderers with special characters" do
    test "Sequence, ERD, and UML sanitize semicolons, hashes, quotes, and pipes" do
      seq =
        Sequence.new()
        |> Sequence.add_participant(:client, label: "Client #1; web")
        |> Sequence.add_participant(:api, label: "API | v2")
        |> Sequence.message(:client, :api, label: @nasty_label)

      seq_mmd = Sequence.to_mermaid(seq)
      refute seq_mmd =~ "; #42"
      refute seq_mmd =~ "a | b"

      erd =
        ERD.new()
        |> ERD.add_table(:users,
          columns: [%{name: :id, type: :uuid, key: :pk, comment: @nasty_label}]
        )
        |> ERD.add_table(:posts, columns: [%{name: :id, type: :uuid, key: :pk}])
        |> ERD.add_relationship(:users, :posts, cardinality: :one_to_many, label: @nasty_label)

      erd_mmd = ERD.to_mermaid(erd)
      refute erd_mmd =~ "a | b"
      refute erd_mmd =~ "; #42"

      uml =
        UML.new()
        |> UML.add_class(:a)
        |> UML.add_class(:b)
        |> UML.add_relationship(:a, :b, type: :associates, label: @nasty_label)

      uml_mmd = UML.to_mermaid(uml, syntax: :class_diagram)
      refute uml_mmd =~ "a | b"
      refute uml_mmd =~ "; #42"
    end

    test "Dependency classDiagram, ThreatModel sequence, and Domain sanitize bad chars" do
      dep =
        Dependency.new()
        |> Dependency.add_application("1-app!", label: @nasty_label)
        |> Dependency.add_library(:lib, label: "Lib")
        |> Dependency.depends_on("1-app!", :lib, label: @nasty_label)

      dep_mmd = Dependency.to_mermaid(dep, syntax: :class_diagram)
      assert dep_mmd =~ "class dep_1_app"
      refute dep_mmd =~ "a | b"
      refute dep_mmd =~ "; #42"

      tm =
        ThreatModel.new()
        |> ThreatModel.add_external_entity(:u, label: @nasty_label)
        |> ThreatModel.add_process(:p, label: "API")
        |> ThreatModel.data_flow(:u, :p, label: @nasty_label)

      tm_seq = ThreatModel.to_sequence(tm)
      refute tm_seq =~ "a | b"
      refute tm_seq =~ "; #42"

      domain =
        Domain.new()
        |> Domain.add_type("1-order", label: "Order")
        |> Domain.add_type(:item, label: "Item")
        |> Domain.connect("1-order", :item, label: @nasty_label)

      for mmd <- [
            Domain.to_mermaid(domain, syntax: :class_diagram),
            Domain.to_mermaid(domain, syntax: :erd)
          ] do
        refute mmd =~ "a | b"
        refute mmd =~ "; #42"
        refute mmd =~ "\nline2"
      end
    end

    test "MindMap, Workflow swimlane, and Planner native syntaxes sanitize bad chars" do
      mm =
        MindMap.new()
        |> MindMap.set_root(:r, label: "Root (v1) [beta] {x}; #1")
        |> MindMap.add_topic(:t, label: @nasty_label)
        |> MindMap.branch(:r, :t)

      for syntax <- [:mindmap, :ishikawa] do
        mm_mmd = MindMap.to_mermaid(mm, syntax: syntax)
        refute mm_mmd =~ "("
        refute mm_mmd =~ "["
        refute mm_mmd =~ "{"
        refute mm_mmd =~ ";"
        refute mm_mmd =~ "#"
      end

      wf =
        Workflow.new()
        |> Workflow.add_swimlane("ops", label: @nasty_label)
        |> Workflow.add_task(:t1, label: "T1", swimlane: "ops")
        |> Workflow.add_task(:t2, label: "T2", swimlane: "ops")
        |> Workflow.connect(:t1, :t2, label: @nasty_label)

      wf_swim = Workflow.to_mermaid(wf, syntax: :swimlane)
      assert wf_swim =~ "#124;"
      assert wf_swim =~ "#quot;"
      refute wf_swim =~ ~s(-->|"a | b)

      planner =
        Planner.new(name: "Plan: Q1 #1; \"v2\"")
        |> Planner.add_milestone(:m1, title: "M1: Core [v1]")
        |> Planner.add_task(:t1, title: "Task: A [x] \"q\" #1;\nline2", status: :todo)
        |> Planner.add_task(:t2, title: "Task B", status: :in_progress)
        |> Planner.contains(:m1, :t1)
        |> Planner.depends_on(:t2, :t1)

      kanban = Planner.to_mermaid(planner, syntax: :kanban)
      refute kanban =~ "[Task: A [x]"
      refute kanban =~ ";\nline2"

      gantt = Planner.to_mermaid(planner, syntax: :gantt)
      refute gantt =~ "Task: A"
      refute gantt =~ ";\nline2"

      compat = Planner.to_mermaid(planner, syntax: :kanban_compat)
      assert compat =~ "#quot;"
      refute compat =~ ";\nline2"

      swim = Planner.to_mermaid(planner, syntax: :swimlane, swimlane_by: :milestone)
      refute swim =~ "\nline2"
    end
  end
end
