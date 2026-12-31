defmodule Choreo.IAMTest do
  use ExUnit.Case, async: true

  alias Choreo.IAM
  alias Choreo.IAM.Analysis
  alias Choreo.View

  require Choreo.Lab.DSL.IAM, as: IAMDSL

  doctest Choreo.IAM

  defp sample_iam do
    IAM.new()
    |> IAM.add_boundary("ci", label: "CI Account")
    |> IAM.add_boundary("prod", label: "Production AWS")
    |> IAM.add_user(:alice, label: "Alice", boundary: "ci")
    |> IAM.add_service_account(:ci_bot, label: "GitHub Actions", boundary: "ci")
    |> IAM.add_group(:devs, label: "Developers", boundary: "ci")
    |> IAM.add_role(:ci_role, label: "CI Deployer", boundary: "prod")
    |> IAM.add_role(:prod_admin, label: "Prod Admin", privileged: true, boundary: "prod")
    |> IAM.add_role(:unused_role, label: "Legacy Role", boundary: "prod")
    |> IAM.add_policy(:read_logs, label: "ReadLogs", actions: ["logs:Get*"])
    |> IAM.add_policy(:orphan_policy, label: "OrphanPolicy")
    |> IAM.add_resource(:logs, label: "App Logs", sensitivity: :internal, boundary: "prod")
    |> IAM.add_resource(:secrets,
      label: "Prod Secrets",
      sensitivity: :restricted,
      boundary: "prod"
    )
    |> IAM.member_of(:alice, :devs)
    |> IAM.attaches(:devs, :read_logs)
    |> IAM.allows(:read_logs, :logs, actions: ["logs:Get*"])
    |> IAM.assumes(:ci_bot, :ci_role)
    |> IAM.can_manage(:ci_role, :prod_admin, via: "iam:PassRole")
    |> IAM.allows(:prod_admin, :secrets, actions: ["secretsmanager:GetSecretValue"])
  end

  describe "builder & queries" do
    test "adds nodes, boundaries, and edges with metadata" do
      iam = sample_iam()
      assert :alice in IAM.principals(iam)
      assert :ci_bot in IAM.principals(iam)
      assert :prod_admin in IAM.roles(iam)
      assert :read_logs in IAM.policies(iam)
      assert :secrets in IAM.resources(iam)
      assert IAM.boundary_of(iam, :prod_admin) == "prod"
      assert IAM.boundary_of(iam, :read_logs) == nil
      assert length(IAM.edges(iam)) == 6
    end
  end

  describe "Choreo.IAM.Analysis" do
    test "computes effective_access, who_can_access, and honors explicit denies" do
      iam = sample_iam()
      assert Analysis.effective_access(iam, :alice) == [:logs]
      assert Analysis.who_can_access(iam, :logs) == [:alice]
      assert Analysis.access_path(iam, :alice, :logs) == [:alice, :devs, :read_logs, :logs]

      denied_iam = IAM.denies(iam, :alice, :logs, label: "explicit deny")
      assert Analysis.effective_access(denied_iam, :alice) == []
      assert Analysis.access_path(denied_iam, :alice, :logs) == nil
    end

    test "detects privilege escalation paths and blast radius" do
      iam = sample_iam()
      escalations = Analysis.privilege_escalation_paths(iam)

      assert Enum.any?(escalations, fn esc ->
               esc.principal == :ci_bot and esc.target == :prod_admin and esc.via_manage == true and
                 esc.path == [:ci_bot, :ci_role, :prod_admin]
             end)

      radius = Analysis.blast_radius(iam, :ci_bot)
      assert :prod_admin in radius.roles
      assert :secrets in radius.resources
    end

    test "detects SoD violations, over-privileged principals, unused roles, orphaned policies, and cross-boundary assumptions" do
      iam =
        sample_iam()
        |> IAM.add_role(:approver, label: "Approver")
        |> IAM.add_role(:deployer, label: "Deployer")
        |> IAM.assumes(:alice, :approver)
        |> IAM.assumes(:alice, :deployer)
        |> IAM.add_resource(:all_s3, label: "s3://*", wildcard: true)
        |> IAM.allows(:alice, :all_s3)

      assert [%{principal: :alice, conflict: {:approver, :deployer}}] =
               Analysis.separation_of_duties_violations(iam, [{:approver, :deployer}])

      assert :alice in Analysis.over_privileged_principals(iam)
      assert Analysis.unused_roles(iam) == [:unused_role]
      assert Analysis.orphaned_policies(iam) == [:orphan_policy]

      cross = Analysis.cross_boundary_assumptions(iam)
      assert Enum.any?(cross, fn {from, to, _meta} -> from == :ci_bot and to == :ci_role end)

      assert {:issues, findings} = Analysis.validate(iam)
      assert Enum.any?(findings, &(&1.kind == :privilege_escalation and &1.severity == :critical))
      assert Enum.any?(findings, &(&1.kind == :unused_role))
      assert Enum.any?(findings, &(&1.kind == :orphaned_policy))
    end
  end

  describe "rendering, protocols, and Lab DSL" do
    test "renders Mermaid and DOT across themes with highlight contrast" do
      iam = sample_iam()

      for theme <- [:default, :dark, :minimal, :warm, :forest, :ocean] do
        mmd = IAM.to_mermaid(iam, theme: theme, highlighted_nodes: [:prod_admin])
        dot = IAM.to_dot(iam, theme: theme, highlighted_nodes: [:prod_admin])

        assert mmd =~ "graph LR"
        assert mmd =~ "color:#1e293b"
        assert mmd =~ "subgraph prod"
        assert dot =~ "digraph"
        assert dot =~ "Prod Admin"
      end

      assert Choreo.to_mermaid(iam) =~ "graph LR"
      assert Choreo.to_dot(iam) =~ "digraph"
      assert IAM.theme(:default).name == :iam_default
    end

    test "supports Choreo.View zoom and generic Choreo.Analysis" do
      iam = sample_iam()
      zoom0 = View.zoom(iam, level: 0)
      assert :alice in IAM.nodes(zoom0)
      assert :secrets in IAM.nodes(zoom0)
      refute :read_logs in IAM.nodes(zoom0)

      assert :ci_role in Choreo.Analysis.cut_vertices(iam)
    end

    test "Lab DSL compiles to Choreo.IAM struct and raises on unknown vars" do
      iam =
        IAMDSL.iam do
          account "Prod" do
            admin = role("Admin", privileged: true)
            db = resource("Orders DB", sensitivity: :restricted)
          end

          bot = service_account("Deploy Bot")
          bot ~> admin |> can_manage("iam:PassRole")
          admin ~> db |> allows("rds:*")
        end

      assert %IAM{} = iam
      assert :db in Analysis.blast_radius(iam, :bot).resources
      assert :role in IAMDSL.taxonomy().nodes
    end
  end
end
