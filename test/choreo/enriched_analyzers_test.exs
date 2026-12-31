defmodule Choreo.EnrichedAnalyzersTest do
  use ExUnit.Case, async: true

  alias Choreo.Analysis.Tracing
  alias Choreo.C4
  alias Choreo.Domain
  alias Choreo.Infrastructure
  alias Choreo.Sequence

  describe "Choreo.Domain.Analysis enrichments" do
    test "detects unhandled_commands, unconsumed_events, orphan_aggregates, context_coupling, and event_chain" do
      domain =
        Domain.new()
        |> Domain.add_context_boundary("orders", label: "Orders")
        |> Domain.add_context_boundary("billing", label: "Billing")
        |> Domain.add_actor(:customer, label: "Customer", cluster: "orders")
        |> Domain.add_command(:place_order, label: "Place Order", cluster: "orders")
        |> Domain.add_command(:orphan_cmd, label: "Orphan Cmd", cluster: "orders")
        |> Domain.add_aggregate(:order, label: "Order", cluster: "orders")
        |> Domain.add_aggregate(:orphan_agg, label: "Orphan Agg", cluster: "billing")
        |> Domain.add_event(:order_placed, label: "Order Placed", cluster: "orders")
        |> Domain.add_event(:dead_event, label: "Dead Event", cluster: "orders")
        |> Domain.add_policy(:charge_policy, label: "Charge Policy", cluster: "billing")
        |> Domain.initiates(:customer, :place_order)
        |> Domain.handles(:place_order, :order)
        |> Domain.emits(:order, :order_placed)
        |> Domain.emits(:order, :dead_event)
        |> Domain.triggers(:order_placed, :charge_policy)

      assert Domain.Analysis.unhandled_commands(domain) == [:orphan_cmd]
      assert Domain.Analysis.unconsumed_events(domain) == [:dead_event]
      assert Domain.Analysis.orphan_aggregates(domain) == [:orphan_agg]

      assert [
               %{
                 from_context: "orders",
                 to_context: "billing",
                 count: 1,
                 edges: [{:order_placed, :charge_policy}]
               }
             ] = Domain.Analysis.context_coupling(domain)

      chain = Domain.Analysis.event_chain(domain, :customer)
      assert :place_order in chain
      assert :order in chain
      assert :order_placed in chain
      assert :charge_policy in chain
      assert Domain.Analysis.event_chain(domain, :missing) == []
    end
  end

  describe "Choreo.C4.Analysis enrichments & to_simple_graph" do
    test "detects shared_datastores, external_dependencies, blast_radius, technology_inventory, cross_system_coupling, and generic cut_vertices" do
      c4 =
        C4.new()
        |> C4.add_software_system(:shop, label: "Shop", scope: :in)
        |> C4.add_software_system(:stripe, label: "Stripe", scope: :out)
        |> C4.add_container(:web, label: "Web", technology: "LiveView", parent: :shop)
        |> C4.add_container(:api, label: "API", technology: "Phoenix", parent: :shop)
        |> C4.add_container(:worker, label: "Worker", technology: "Phoenix", parent: :shop)
        |> C4.add_container(:db,
          label: "Orders DB",
          technology: "PostgreSQL",
          shape: :cylinder,
          parent: :shop
        )
        |> C4.add_relationship(:web, :api, label: "Calls", technology: "HTTPS")
        |> C4.add_relationship(:api, :db, label: "Writes", technology: "SQL")
        |> C4.add_relationship(:worker, :db, label: "Reads", technology: "SQL")
        |> C4.add_relationship(:api, :stripe, label: "Charges", technology: "HTTPS")

      assert [%{datastore: :db, callers: [:api, :worker]}] = C4.Analysis.shared_datastores(c4)

      assert [%{from: :api, to: :stripe, label: "Charges", technology: "HTTPS"}] =
               C4.Analysis.external_dependencies(c4)

      assert C4.Analysis.blast_radius(c4, :db) == [:api, :web, :worker]
      assert C4.Analysis.blast_radius(c4, :missing) == []

      inv = C4.Analysis.technology_inventory(c4)
      assert inv["Phoenix"] == [:api, :worker]
      assert inv["PostgreSQL"] == [:db]

      assert [{:api, :stripe, _meta}] = C4.Analysis.cross_system_coupling(c4)
      assert :api in Choreo.Analysis.cut_vertices(c4)
    end
  end

  describe "Choreo.Sequence.Analysis enrichments" do
    test "computes message_counts, chattiest_participants, sync_call_depth, round_trips, and async_ratio" do
      seq =
        Sequence.new()
        |> Sequence.add_actor(:user, label: "User")
        |> Sequence.add_participant(:api, label: "API")
        |> Sequence.add_participant(:db, label: "DB")
        |> Sequence.add_participant(:queue, label: "Queue")
        |> Sequence.message(:user, :api, label: "POST /orders")
        |> Sequence.activate(:api)
        |> Sequence.message(:api, :db, label: "INSERT")
        |> Sequence.activate(:db)
        |> Sequence.return(:db, :api, label: "ok")
        |> Sequence.deactivate(:db)
        |> Sequence.async(:api, :queue, label: "order.created")
        |> Sequence.return(:api, :user, label: "201")
        |> Sequence.deactivate(:api)

      counts = Sequence.Analysis.message_counts(seq)
      assert counts[:api] == %{sent: 3, received: 2, total: 5}
      assert [{:api, 5} | _] = Sequence.Analysis.chattiest_participants(seq)
      assert Sequence.Analysis.sync_call_depth(seq) == 2
      assert Sequence.Analysis.round_trips(seq, :user, :api) == 1
      assert Sequence.Analysis.round_trips(seq, :api, :db) == 1
      assert_in_delta Sequence.Analysis.async_ratio(seq), 0.3333, 0.001
    end
  end

  describe "Choreo.Infrastructure.Analysis enrichments" do
    test "computes public_entry_paths, single_points_of_failure, and blast_radius" do
      infra =
        Infrastructure.new()
        |> Infrastructure.add_vpc("vpc", label: "Prod VPC")
        |> Infrastructure.add_subnet_public("pub", parent: "vpc")
        |> Infrastructure.add_subnet_private("priv", parent: "vpc")
        |> Infrastructure.add_internet(:inet, label: "Internet")
        |> Infrastructure.add_load_balancer(:alb, cluster: "pub")
        |> Infrastructure.add_compute(:api, cluster: "priv")
        |> Infrastructure.add_managed_db(:db, cluster: "priv")
        |> Infrastructure.connect(:inet, :alb)
        |> Infrastructure.connect(:alb, :api)
        |> Infrastructure.connect(:api, :db)

      paths = Infrastructure.Analysis.public_entry_paths(infra)

      assert Enum.any?(paths, fn %{from: f, to: t, path: p} ->
               f == :inet and t == :db and p == [:inet, :alb, :api, :db]
             end)

      spofs = Infrastructure.Analysis.single_points_of_failure(infra)
      assert :alb in spofs
      assert :api in spofs
      assert Infrastructure.Analysis.blast_radius(infra, :db) == [:alb, :api, :inet]
    end
  end

  describe "Choreo.Analysis.Tracing enrichments" do
    test "computes upstream_sources, untraced_nodes, and trace_matrix" do
      system =
        Choreo.new()
        |> Choreo.add_cluster("wf", label: "Workflow")
        |> Choreo.add_cluster("db", label: "Database")
        |> Choreo.add_service(:auth, cluster: "wf")
        |> Choreo.add_service(:orphan, cluster: "wf")
        |> Choreo.add_database(:users, cluster: "db")
        |> Choreo.trace(:auth, :users, type: :reads)

      assert Tracing.upstream_sources(system, :auth) == [:users]
      assert Tracing.upstream_sources(system, :missing) == []
      assert Tracing.untraced_nodes(system) == [:orphan]

      assert [%{from_cluster: "wf", to_cluster: "db", type: :reads, count: 1}] =
               Tracing.trace_matrix(system)
    end
  end
end
