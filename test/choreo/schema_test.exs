defmodule Choreo.SchemaTest do
  use ExUnit.Case, async: true

  test "node_opts/1 builds shared visual node schema with optional fields" do
    default_keys = Choreo.Schema.node_opts() |> Keyword.keys()
    assert :label in default_keys
    assert :description in default_keys
    assert :shape in default_keys
    refute :cluster in default_keys

    cluster_keys = Choreo.Schema.node_opts(cluster: true) |> Keyword.keys()
    assert :cluster in cluster_keys

    no_desc_keys = Choreo.Schema.node_opts(description: false) |> Keyword.keys()
    refute :description in no_desc_keys

    extra_keys =
      Choreo.Schema.node_opts(extra: [custom_attr: [type: :string, required: false]])
      |> Keyword.keys()

    assert :custom_attr in extra_keys
  end
end
