defmodule Choreo.SankeyTest do
  use ExUnit.Case, async: true

  alias Choreo.Sankey
  alias Choreo.Sankey.Analysis
  alias Choreo.View

  doctest Choreo.Sankey

  defp traffic_sankey do
    Sankey.new(unit: "k rps")
    |> Sankey.add_source(:cdn, label: "Edge CDN")
    |> Sankey.add_sink(:cache_hit, label: "Cache Hit")
    |> Sankey.add_stage(:origin, label: "Origin API")
    |> Sankey.add_sink(:replica, label: "Read Replica")
    |> Sankey.add_sink(:primary, label: "Primary DB")
    |> Sankey.flow(:cdn, :cache_hit, 38)
    |> Sankey.flow(:cdn, :origin, 12)
    |> Sankey.flow(:origin, :replica, 9)
    |> Sankey.flow(:origin, :primary, 3)
  end

  describe "builder & queries" do
    test "builds weighted flow graph and rejects non-positive flows" do
      s = traffic_sankey()
      assert Sankey.sources(s) == [:cdn]
      assert Sankey.sinks(s) == [:cache_hit, :primary, :replica]
      assert length(Sankey.edges(s)) == 4

      assert_raise ArgumentError, ~r/positive number/, fn ->
        Sankey.flow(s, :cdn, :origin, 0)
      end

      assert_raise ArgumentError, ~r/positive number/, fn ->
        Sankey.flow(s, :cdn, :origin, -5)
      end
    end
  end

  describe "Choreo.Sankey.Analysis" do
    test "computes inflow, outflow, shares, sink breakdown, conversion rate, and dominant path" do
      s = traffic_sankey()
      assert Analysis.total_flow(s) == 50
      assert Analysis.total_inflow(s, :origin) == 12
      assert Analysis.total_outflow(s, :origin) == 12
      assert Analysis.imbalanced_nodes(s) == []
      assert Analysis.validate(s) == :ok

      shares = Analysis.node_shares(s)
      assert shares[:cache_hit] == 0.76
      assert shares[:origin] == 0.24

      assert [
               %{sink: :cache_hit, value: 38, share: 0.76},
               %{sink: :replica, value: 9, share: 0.18},
               %{sink: :primary, value: 3, share: 0.06}
             ] = Analysis.sink_breakdown(s)

      assert Analysis.conversion_rate(s, :cdn, :origin) == 0.24
      assert Analysis.dominant_path(s) == %{path: [:cdn, :cache_hit], flow: 38}
    end

    test "detects flow conservation imbalances and cycles" do
      leaking =
        Sankey.new()
        |> Sankey.flow(:a, :b, 100)
        |> Sankey.flow(:b, :c, 70)

      assert [%{node: :b, inflow: 100, outflow: 70, delta: -30}] =
               Analysis.imbalanced_nodes(leaking)

      assert {:issues, [%{kind: :flow_imbalance}]} = Analysis.validate(leaking)

      cyclic =
        Sankey.new()
        |> Sankey.flow(:a, :b, 10)
        |> Sankey.flow(:b, :a, 10)

      assert Analysis.cyclic?(cyclic)
      assert {:issues, [%{kind: :cycle}]} = Analysis.validate(cyclic)
      assert Analysis.dominant_path(cyclic) == nil

      assert_raise ArgumentError, ~r/contains a cycle/, fn ->
        Sankey.to_mermaid(cyclic, syntax: :sankey)
      end
    end
  end

  describe "rendering, protocols, and generic analysis" do
    test "renders native sankey-beta, flowchart, and DOT across themes" do
      s = traffic_sankey()
      native = Sankey.to_mermaid(s)
      assert native =~ "sankey-beta"
      assert native =~ "Edge CDN,Cache Hit,38"
      assert native =~ "Origin API,Read Replica,9"

      for theme <- [:default, :dark, :minimal, :warm, :forest, :ocean] do
        fc = Sankey.to_mermaid(s, syntax: :flowchart, theme: theme, highlighted_nodes: [:origin])
        dot = Sankey.to_dot(s, theme: theme, highlighted_nodes: [:origin])
        assert fc =~ "graph LR"
        assert fc =~ "color:#1e293b"
        assert dot =~ "digraph"
        assert dot =~ "penwidth"
      end

      assert Choreo.to_mermaid(s) =~ "sankey-beta"
      assert Choreo.to_dot(s) =~ "digraph"
      assert Sankey.theme(:default).name == :sankey_default
    end

    test "supports Choreo.View zoom and generic Choreo.Analysis" do
      s = traffic_sankey()
      zoom0 = View.zoom(s, level: 0)
      assert :cdn in Sankey.nodes(zoom0)
      assert :cache_hit in Sankey.nodes(zoom0)
      refute :origin in Sankey.nodes(zoom0)

      assert :origin in Choreo.Analysis.cut_vertices(s)
    end
  end
end
