defmodule Choreo.JSON do
  @moduledoc false

  def encode!(term, opts \\ []) do
    if Code.ensure_loaded?(Jason) and function_exported?(Jason, :encode!, 2) do
      :erlang.apply(Jason, :encode!, [term, opts])
    else
      term |> normalize_for_json() |> JSON.encode!()
    end
  end

  def decode(data, opts \\ []) do
    if Code.ensure_loaded?(Jason) and function_exported?(Jason, :decode, 2) do
      :erlang.apply(Jason, :decode, [data, opts])
    else
      JSON.decode(data)
    end
  end

  defp normalize_for_json(values) when is_list(values) do
    if Keyword.keyword?(values) do
      Map.new(values, fn {k, v} -> {k, normalize_for_json(v)} end)
    else
      Enum.map(values, &normalize_for_json/1)
    end
  end

  defp normalize_for_json(%_{} = struct), do: struct

  defp normalize_for_json(%{} = map) do
    Map.new(map, fn {k, v} -> {k, normalize_for_json(v)} end)
  end

  defp normalize_for_json(value), do: value
end
