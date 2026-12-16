defmodule Reacher.Filter.Ecto do
  @moduledoc """
  Drops functions that Ecto (and PolymorphicEmbed) call implicitly.

    * `changeset/2` of a schema used in `cast_assoc/3` or `cast_embed/3` without
      a `:with` option. Call sites are found in the compiled function bodies, so
      a `changeset/2` whose association is never cast is still reported.
    * `changeset/2` of every `PolymorphicEmbed.cast_polymorphic_embed/3` type
      that has no per-type `:with` entry.
    * Literal `with: {Module, :function, args}` callbacks, which Ecto and
      PolymorphicEmbed invoke with `apply/3`.
    * `Ecto.Type` and `Ecto.ParameterizedType` callbacks.
    * `{module, function, args}` autogenerate callbacks declared on schemas.

  A `with:` value that is not a literal is treated as if it were absent, so the
  default `changeset/2` stays marked as used.

  When a schema can't be reflected on, a warning naming it goes to stderr and
  the schema is skipped, so its related functions may be reported.
  """

  alias Reacher.DebugInfo

  @behaviour Reacher.Filterer

  @cast_functions [:cast_assoc, :cast_embed]
  @type_behaviours [Ecto.Type, Ecto.ParameterizedType]

  @impl Reacher.Filterer
  def filter(candidates, context, _opts) do
    # Ecto is not a dependency of Reacher: this runs only when the analyzed
    # project has it. The test suite loads Ecto, so the `else` branch can't be
    # exercised there.
    if Code.ensure_loaded?(Ecto.Schema) do
      filter_entry_points(candidates, context.modules, context.compile_path)
    else
      candidates
    end
  end

  def filter_entry_points(candidates, analyzed_modules, ebin) do
    schemas = schema_index(analyzed_modules)

    entry_points =
      schemas
      |> autogenerate_entry_points()
      |> MapSet.union(type_entry_points(analyzed_modules))
      |> MapSet.union(call_site_entry_points(analyzed_modules, ebin, schemas))

    Enum.reject(candidates, &MapSet.member?(entry_points, &1))
  end

  # Schema reflection ---------------------------------------------------------

  # %{schema => %{targets: %{field => target}, callbacks: [mfa]}}, where target
  # is `{:related, module}` or `{:polymorphic, [{type_name, module}]}`.
  defp schema_index(modules) do
    for module <- modules, schema?(module), into: %{} do
      {module, reflect(module)}
    end
  end

  # A schema that can't be reflected on contributes no entry points, so its
  # related functions may be reported. Say so instead of failing silently.
  defp reflect(module) do
    %{targets: targets(module), callbacks: autogenerate_callbacks(module)}
  rescue
    error ->
      Mix.shell().error(
        "reacher: could not reflect on Ecto schema #{inspect(module)}, " <>
          "so its related functions may be reported as unused: #{Exception.message(error)}"
      )

      %{targets: %{}, callbacks: []}
  end

  defp schema?(module) do
    Code.ensure_loaded?(module) and function_exported?(module, :__schema__, 1)
  end

  defp targets(module) do
    relations =
      for {kind, list} <- [association: :associations, embed: :embeds],
          name <- module.__schema__(list),
          %{related: related} when is_atom(related) <- [module.__schema__(kind, name)],
          into: %{} do
        {name, {:related, related}}
      end

    polymorphic =
      for field <- module.__schema__(:fields),
          types = polymorphic_types(module.__schema__(:type, field)),
          into: %{} do
        {field, {:polymorphic, types}}
      end

    Map.merge(relations, polymorphic)
  end

  defp polymorphic_types({:array, type}), do: polymorphic_types(type)

  defp polymorphic_types({:parameterized, {PolymorphicEmbed, %{types_metadata: metadata}}}),
    do: type_modules(metadata)

  defp polymorphic_types(_type), do: nil

  defp type_modules(metadata) do
    for %{type: type, module: module} <- metadata, do: {type, module}
  end

  defp autogenerate_callbacks(module) do
    for key <- [:autogenerate, :autoupdate],
        {_fields, {m, f, args}} <- module.__schema__(key),
        is_atom(m) and is_atom(f) and is_list(args) do
      {m, f, length(args)}
    end
  end

  defp autogenerate_entry_points(schemas) do
    for {_schema, %{callbacks: callbacks}} <- schemas, mfa <- callbacks, into: MapSet.new() do
      mfa
    end
  end

  # Ecto.Type callbacks -------------------------------------------------------

  defp type_entry_points(modules) do
    for module <- modules,
        Code.ensure_loaded?(module),
        behaviour <- DebugInfo.behaviours(module),
        behaviour in @type_behaviours,
        {name, arity} <- callbacks(behaviour),
        function_exported?(module, name, arity),
        into: MapSet.new() do
      {module, name, arity}
    end
  end

  defp callbacks(behaviour) do
    if Code.ensure_loaded?(behaviour) and function_exported?(behaviour, :behaviour_info, 1) do
      behaviour.behaviour_info(:callbacks)
    else
      []
    end
  end

  # Cast call sites -----------------------------------------------------------

  defp call_site_entry_points(modules, ebin, schemas) do
    for module <- modules,
        definition <- DebugInfo.definitions(module, ebin),
        call <- collect_calls(definition),
        entry_point <- call_entry_points(call, module, schemas),
        into: MapSet.new() do
      entry_point
    end
  end

  defp collect_calls({{_name, _arity}, _kind, _meta, clauses}) do
    Enum.flat_map(clauses, fn {_meta, _args, _guards, body} ->
      {_body, calls} =
        Macro.prewalk(body, [], fn
          {{:., _, [Ecto.Changeset, function]}, _, [changeset, field | rest]} = node, calls
          when function in @cast_functions and length(rest) <= 1 ->
            {node, [{:relation, changeset, field, rest} | calls]}

          {{:., _, [PolymorphicEmbed, :cast_polymorphic_embed]}, _, [changeset, field | rest]} =
              node,
          calls
          when length(rest) <= 1 ->
            {node, [{:polymorphic, changeset, field, rest} | calls]}

          node, calls ->
            {node, calls}
        end)

      calls
    end)
  end

  defp call_entry_points({kind, changeset, field, rest}, caller, schemas) do
    {covered, mfas} = parse_with(kind, List.first(rest, []))

    defaults =
      for target <- resolve_targets(kind, changeset, field, caller, schemas),
          module <- default_modules(target, covered) do
        {module, :changeset, 2}
      end

    mfas ++ defaults
  end

  # Returns `{covered, mfas}`. `covered` is `:all` when no default `changeset/2`
  # is called at all, otherwise the polymorphic types that have their own entry.
  defp parse_with(:relation, opts) do
    with {:ok, value} <- with_option(opts) do
      case callback(value) do
        {:mfa, mfa} -> {:all, [mfa]}
        :custom -> {:all, []}
        :unknown -> {[], []}
      end
    else
      :none -> {[], []}
    end
  end

  defp parse_with(:polymorphic, opts) do
    with {:ok, per_type} when is_list(per_type) <- with_option(opts) do
      Enum.reduce(per_type, {[], []}, fn
        {type, value}, {covered, mfas} when is_atom(type) ->
          case callback(value) do
            {:mfa, mfa} -> {[type | covered], [mfa | mfas]}
            :custom -> {[type | covered], mfas}
            :unknown -> {covered, mfas}
          end

        _other, acc ->
          acc
      end)
    else
      _other -> {[], []}
    end
  end

  defp with_option(opts) when is_list(opts) do
    case List.keyfind(opts, :with, 0) do
      {:with, value} -> {:ok, value}
      nil -> :none
    end
  end

  defp with_option(_opts), do: :none

  defp callback({:&, _, _}), do: :custom
  defp callback({:fn, _, _}), do: :custom

  defp callback({:{}, _, [module, function, args]})
       when is_atom(module) and is_atom(function) and is_list(args) do
    {:mfa, {module, function, length(args) + 2}}
  end

  defp callback(_value), do: :unknown

  defp default_modules(_target, :all), do: []
  defp default_modules({:related, related}, _covered), do: [related]

  defp default_modules({:polymorphic, types}, covered) do
    for {type, module} <- types, type not in covered, do: module
  end

  # The schema owning the cast is the struct literal the changeset was built
  # from, else the calling module. When neither has the field, every schema
  # with a field of that name counts.
  defp resolve_targets(kind, changeset, field, caller, schemas) do
    wanted = if kind == :relation, do: :related, else: :polymorphic
    preferred = Enum.reject([struct_module(changeset), caller], &is_nil/1)

    Enum.find_value(preferred, fn module ->
      case targets_of(schemas, module, field, wanted) do
        [] -> nil
        targets -> targets
      end
    end) || all_targets(schemas, field, wanted)
  end

  defp targets_of(schemas, module, field, wanted) do
    case schemas do
      %{^module => %{targets: %{^field => {^wanted, _} = target}}} -> [target]
      _other -> []
    end
  end

  defp all_targets(schemas, field, wanted) do
    for {_schema, %{targets: targets}} <- schemas,
        {name, {^wanted, _} = target} <- targets,
        not is_atom(field) or name == field do
      target
    end
  end

  defp struct_module({:%, _, [module, _fields]}) when is_atom(module), do: module

  defp struct_module({{:., _, [Ecto.Changeset, _function]}, _, [first | _rest]}),
    do: struct_module(first)

  defp struct_module(_changeset), do: nil
end
