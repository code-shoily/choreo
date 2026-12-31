defmodule Choreo.Lab.DSL.SankeyTest do
  use ExUnit.Case, async: true

  alias Choreo.Sankey
  alias Choreo.Sankey.Analysis

  require Choreo.Lab.DSL.Sankey, as: SankeyDSL

  doctest Choreo.Lab.DSL.Sankey

  test "compiles cloud FinOps Sankey model" do
    cost =
      SankeyDSL.sankey unit: "$" do
        bill = source("AWS Bill")
        ec2 = stage("EC2")
        rds = stage("RDS")
        checkout = sink("Checkout Team")
        search = sink("Search Team")

        bill ~> ec2 |> flow(60)
        bill ~> rds |> flow(40)
        ec2 ~> checkout |> flow(35)
        ec2 ~> search |> flow(25)
        rds ~> checkout |> flow(40)
      end

    assert %Sankey{unit: "$"} = cost
    assert Analysis.total_flow(cost) == 100
    assert Analysis.imbalanced_nodes(cost) == []
    assert :flow in SankeyDSL.taxonomy().edges
  end
end
