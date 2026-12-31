defmodule Choreo.Lab.DSL.IAMTest do
  use ExUnit.Case, async: true

  alias Choreo.IAM
  alias Choreo.IAM.Analysis

  require Choreo.Lab.DSL.IAM, as: IAMDSL

  doctest Choreo.Lab.DSL.IAM

  test "compiles boundaries, principals, roles, policies, resources, and edges" do
    iam =
      IAMDSL.iam do
        account "Production" do
          admin = role("Prod Admin", privileged: true)
          secrets = resource("Secrets", sensitivity: :restricted)
        end

        bot = service_account("CI Bot")
        bot ~> admin |> can_manage("iam:PassRole")
        admin ~> secrets |> allows("secretsmanager:*")
      end

    assert %IAM{} = iam
    assert :secrets in Analysis.blast_radius(iam, :bot).resources
  end
end
