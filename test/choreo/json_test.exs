defmodule Choreo.JSONTest do
  use ExUnit.Case, async: true

  test "encode!/2 emits valid JSON for Choreo render metadata" do
    encoded =
      Choreo.JSON.encode!(%{
        theme: "base",
        themeVariables: %{
          actorBkg: "#ffffff",
          enabled: true,
          retries: 3,
          missing: nil,
          labels: ["one", "two"]
        }
      })

    assert {:ok, decoded} = Choreo.JSON.decode(encoded)
    assert decoded["theme"] == "base"
    assert decoded["themeVariables"]["actorBkg"] == "#ffffff"
    assert decoded["themeVariables"]["enabled"] == true
    assert decoded["themeVariables"]["retries"] == 3
    assert decoded["themeVariables"]["missing"] == nil
    assert decoded["themeVariables"]["labels"] == ["one", "two"]
  end

  test "decode/2 parses valid JSON and returns error on invalid JSON" do
    assert {:ok, %{"jsonrpc" => "2.0", "id" => 1}} =
             Choreo.JSON.decode(~s({"jsonrpc":"2.0","id":1}))

    assert {:error, _reason} = Choreo.JSON.decode("{not valid json")
  end
end
