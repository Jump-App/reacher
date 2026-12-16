defmodule Reacher.DebugInfo do
  @moduledoc false

  @doc """
  Expanded function definitions of a compiled module, read from its BEAM file.

  Returns `[]` when the module has no debug info.
  """
  def definitions(module, ebin) do
    beam = Path.join(ebin, Atom.to_string(module) <> ".beam")

    with {:ok, {^module, [debug_info: debug_info]}} <-
           :beam_lib.chunks(String.to_charlist(beam), [:debug_info]),
         {:debug_info_v1, :elixir_erl, data} <- debug_info,
         {:ok, %{definitions: definitions}} <-
           :elixir_erl.debug_info(:elixir_v1, module, data, []) do
      definitions
    else
      _error -> []
    end
  end

  @doc "Public `{name, arity}` functions of a module, or `[]` if it can't be loaded."
  def functions(module) do
    if Code.ensure_loaded?(module), do: module.__info__(:functions), else: []
  rescue
    _error -> []
  end

  @doc "Modules named in the `@behaviour` attributes of a module."
  def behaviours(module) do
    module.__info__(:attributes)
    |> Keyword.get_values(:behaviour)
    |> List.flatten()
  rescue
    _error -> []
  end
end
