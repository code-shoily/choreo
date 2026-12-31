defmodule Choreo.K8sTest do
  use ExUnit.Case, async: true

  alias Choreo.K8s
  alias Choreo.K8s.Analysis
  alias Choreo.View

  require Choreo.Lab.DSL.K8s, as: K8sDSL

  doctest Choreo.K8s

  defp sample_k8s do
    K8s.new()
    |> K8s.add_namespace("edge", label: "ns: edge")
    |> K8s.add_namespace("prod", label: "ns: prod")
    |> K8s.add_ingress(:web_ing, label: "api.example.com", namespace: "edge", tls: true)
    |> K8s.add_ingress(:dead_ing, label: "old.example.com", namespace: "edge")
    |> K8s.add_service(:api_svc, label: "api-svc", namespace: "prod", port: 4000)
    |> K8s.add_service(:orphan_svc, label: "orphan-svc", namespace: "prod", port: 8080)
    |> K8s.add_deployment(:api, label: "api", namespace: "prod", replicas: 3)
    |> K8s.add_stateful_set(:pg, label: "postgres", namespace: "prod", replicas: 1)
    |> K8s.add_cron_job(:cleanup, label: "nightly-cleanup", namespace: "prod")
    |> K8s.add_secret(:db_creds, label: "db-creds", namespace: "prod")
    |> K8s.add_config_map(:unused_cm, label: "unused-cm", namespace: "prod")
    |> K8s.add_pvc(:pg_data, label: "pg-data", namespace: "prod", storage: "100Gi")
    |> K8s.add_service_account(:api_sa, label: "api-sa", namespace: "prod")
    |> K8s.add_service_account(:default_sa, label: "default", namespace: "prod", default: true)
    |> K8s.add_hpa(:api_hpa,
      label: "api-hpa",
      namespace: "prod",
      min_replicas: 3,
      max_replicas: 12
    )
    |> K8s.add_network_policy(:api_netpol, label: "api-netpol", namespace: "prod")
    |> K8s.routes(:web_ing, :api_svc, path: "/api")
    |> K8s.selects(:api_svc, :api)
    |> K8s.mounts(:api, :db_creds, mount_path: "/etc/secrets")
    |> K8s.mounts(:pg, :pg_data, mount_path: "/var/lib/postgresql/data")
    |> K8s.uses_sa(:api, :api_sa)
    |> K8s.uses_sa(:pg, :default_sa)
    |> K8s.scales(:api_hpa, :api)
    |> K8s.protects(:api_netpol, :api)
    |> K8s.calls(:api, :pg, port: 5432)
  end

  describe "builder & queries" do
    test "builds Kubernetes topology with namespaces and metadata" do
      k8s = sample_k8s()
      assert :api in K8s.workloads(k8s)
      assert :pg in K8s.workloads(k8s)
      assert :api_svc in K8s.services(k8s)
      assert :web_ing in K8s.ingresses(k8s)
      assert :db_creds in K8s.secrets(k8s)
      assert K8s.namespace_of(k8s, :web_ing) == "edge"
      assert K8s.namespace_of(k8s, :api) == "prod"
      assert length(K8s.edges(k8s)) == 9
    end
  end

  describe "Choreo.K8s.Analysis" do
    test "detects dangling ingresses/services, single-replica SPOFs, and exposed secrets" do
      k8s = sample_k8s()
      assert Analysis.dangling_ingresses(k8s) == [:dead_ing]
      assert Analysis.dangling_services(k8s) == [:orphan_svc]
      assert Analysis.single_replica_workloads(k8s) == [:pg]
      assert Analysis.exposed_workloads(k8s) == [:api, :pg]
      assert Analysis.exposed_secrets(k8s) == [:db_creds]
    end

    test "detects unprotected workloads, default SA usage, orphaned configs, and cross-namespace traffic" do
      k8s = sample_k8s()
      assert Analysis.unprotected_workloads(k8s) == [:cleanup, :pg]
      assert Analysis.default_service_account_workloads(k8s) == [:cleanup, :pg]
      assert Analysis.orphaned_configs(k8s) == [:unused_cm]

      cross = Analysis.cross_namespace_traffic(k8s)
      assert Enum.any?(cross, fn {from, to, _meta} -> from == :web_ing and to == :api_svc end)

      assert {:issues, findings} = Analysis.validate(k8s)
      assert Enum.any?(findings, &(&1.kind == :dangling_ingress))
      assert Enum.any?(findings, &(&1.kind == :dangling_service))
      assert Enum.any?(findings, &(&1.kind == :single_replica))
      assert Enum.any?(findings, &(&1.kind == :unprotected_workload))
      assert Enum.any?(findings, &(&1.kind == :orphaned_config))
    end
  end

  describe "rendering, protocols, and Lab DSL" do
    test "renders Mermaid and DOT across themes with highlight contrast" do
      k8s = sample_k8s()

      for theme <- [:default, :dark, :minimal, :warm, :forest, :ocean] do
        mmd = K8s.to_mermaid(k8s, theme: theme, highlighted_nodes: [:pg])
        dot = K8s.to_dot(k8s, theme: theme, highlighted_nodes: [:pg])

        assert mmd =~ "graph LR"
        assert mmd =~ "color:#1e293b"
        assert mmd =~ "subgraph prod"
        assert dot =~ "digraph"
        assert dot =~ "api-svc"
      end

      assert Choreo.to_mermaid(k8s) =~ "graph LR"
      assert Choreo.to_dot(k8s) =~ "digraph"
      assert K8s.theme(:default).name == :k8s_default
    end

    test "supports Choreo.View zoom and generic Choreo.Analysis" do
      k8s = sample_k8s()
      zoom0 = View.zoom(k8s, level: 0)
      assert :api in K8s.nodes(zoom0)
      refute :unused_cm in K8s.nodes(zoom0)

      assert :api in Choreo.Analysis.cut_vertices(k8s)
    end

    test "Lab DSL compiles to Choreo.K8s struct" do
      k8s =
        K8sDSL.k8s do
          namespace "prod" do
            ing = ingress("app.example.com", tls: true)
            svc = service("web-svc", port: 80)
            web = deployment("web", replicas: 2)
            netpol = network_policy("web-netpol")
          end

          ing ~> svc |> routes("/")
          svc ~> web |> selects()
          netpol ~> web |> protects()
        end

      assert %K8s{} = k8s
      assert Analysis.validate(k8s) == :ok
      assert :deployment in K8sDSL.taxonomy().nodes
    end
  end
end
