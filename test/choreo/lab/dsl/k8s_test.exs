defmodule Choreo.Lab.DSL.K8sTest do
  use ExUnit.Case, async: true

  alias Choreo.K8s
  alias Choreo.K8s.Analysis

  require Choreo.Lab.DSL.K8s, as: K8sDSL

  doctest Choreo.Lab.DSL.K8s

  test "compiles namespaces, ingresses, services, workloads, secrets, and policies" do
    k8s =
      K8sDSL.k8s do
        namespace "prod" do
          ing = ingress("api.example.com", tls: true)
          svc = service("api-svc", port: 4000)
          api = deployment("api", replicas: 3)
          creds = secret("db-creds")
          netpol = network_policy("api-netpol")
        end

        ing ~> svc |> routes("/api")
        svc ~> api |> selects()
        api ~> creds |> mounts("/etc/secrets")
        netpol ~> api |> protects()
      end

    assert %K8s{} = k8s
    assert Analysis.exposed_secrets(k8s) == [:creds]
    assert Analysis.validate(k8s) == :ok
  end
end
