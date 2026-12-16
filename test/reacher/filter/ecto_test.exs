defmodule Reacher.Filter.EctoTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO
  import Reacher.TestProject, only: [in_project: 3]

  # Ecto and PolymorphicEmbed are test dependencies, so fixtures use real
  # schemas and the real `__schema__/1` reflection the filter relies on.
  test "drops default changesets that are cast, callbacks, types and autogenerators" do
    in_project(
      fn module ->
        parent = Module.concat(module, Parent)
        child = Module.concat(module, Child)
        orphan = Module.concat(module, Orphan)
        custom = Module.concat(module, Custom)
        mfa = Module.concat(module, Mfa)
        embedded = Module.concat(module, Embedded)
        fallback = Module.concat(module, Fallback)
        covered = Module.concat(module, Covered)
        uncovered = Module.concat(module, Uncovered)
        many = Module.concat(module, Many)
        stray = Module.concat(module, Stray)
        type = Module.concat(module, Type)
        parameterized = Module.concat(module, Parameterized)
        generator = Module.concat(module, Generator)
        context = Module.concat(module, Context)

        """
        for name <- [#{inspect(child)}, #{inspect(orphan)}, #{inspect(custom)},
                     #{inspect(mfa)}, #{inspect(fallback)}] do
          defmodule name do
            use Ecto.Schema

            schema "records" do
              field :parent_id, :integer
            end

            def changeset(struct, _attrs), do: struct
            def unused, do: :unused
          end
        end

        for name <- [#{inspect(embedded)}, #{inspect(covered)}, #{inspect(uncovered)},
                     #{inspect(many)}, #{inspect(stray)}] do
          defmodule name do
            use Ecto.Schema

            embedded_schema do
              field :name, :string
            end

            def changeset(struct, _attrs), do: struct
            def other(struct, _attrs), do: struct
            def unused, do: :unused
          end
        end

        defmodule #{inspect(mfa)}.Builder do
          def build(struct, _attrs, _arg), do: struct
          def unused, do: :unused
        end

        defmodule #{inspect(custom)}.Builder do
          def build(struct, _attrs), do: struct
        end

        defmodule #{inspect(generator)} do
          def generate(_arg), do: 1
          def unused, do: :unused
        end

        defmodule #{inspect(type)} do
          use Ecto.Type

          def type, do: :string
          def cast(value), do: {:ok, value}
          def load(value), do: {:ok, value}
          def dump(value), do: {:ok, value}
          def helper, do: :helper
        end

        defmodule #{inspect(parameterized)} do
          use Ecto.ParameterizedType

          def init(opts), do: opts
          def type(_params), do: :string
          def cast(value, _params), do: {:ok, value}
          def load(value, _loader, _params), do: {:ok, value}
          def dump(value, _dumper, _params), do: {:ok, value}
          def helper, do: :helper
        end

        defmodule #{inspect(parent)} do
          use Ecto.Schema
          import PolymorphicEmbed

          schema "parents" do
            has_many :children, #{inspect(child)}
            has_many :orphans, #{inspect(orphan)}
            has_many :custom, #{inspect(custom)}
            has_many :mfa, #{inspect(mfa)}
            has_many :fallbacks, #{inspect(fallback)}
            embeds_one :embedded, #{inspect(embedded)}
            field :token, :string, autogenerate: {#{inspect(generator)}, :generate, [1]}
            field :param, #{inspect(parameterized)}

            polymorphic_embeds_one :payload,
              types: [covered: #{inspect(covered)}, uncovered: #{inspect(uncovered)}],
              on_replace: :update

            polymorphic_embeds_many :items,
              types: [many: #{inspect(many)}],
              on_replace: :delete
          end

          def changeset(parent, attrs) do
            parent
            |> Ecto.Changeset.cast(attrs, [])
            |> Ecto.Changeset.cast_assoc(:children, required: true)
            |> Ecto.Changeset.cast_assoc(:custom, with: &#{inspect(custom)}.Builder.build/2)
            |> Ecto.Changeset.cast_assoc(:mfa, with: {#{inspect(mfa)}.Builder, :build, [1]})
            |> Ecto.Changeset.cast_embed(:embedded)
            |> PolymorphicEmbed.cast_polymorphic_embed(:items)
            |> PolymorphicEmbed.cast_polymorphic_embed(:payload,
              with: [covered: &#{inspect(covered)}.other/2]
            )
          end
        end

        defmodule #{inspect(context)} do
          def build(attrs) do
            %#{inspect(parent)}{}
            |> Ecto.Changeset.cast(attrs, [])
            |> Ecto.Changeset.cast_assoc(:children)
          end

          def fallback(changeset), do: Ecto.Changeset.cast_assoc(changeset, :fallbacks)
        end
        """
      end,
      [test_deps: true],
      fn module ->
        unreachable = Reacher.analyze() |> MapSet.new()
        mod = &Module.concat(module, &1)

        for used <- [:Child, :Embedded, :Fallback, :Uncovered, :Many] do
          refute MapSet.member?(unreachable, {mod.(used), :changeset, 2}), "#{used}.changeset/2"
        end

        # Never cast, replaced by `with:` (capture, MFA), or covered per type.
        for reported <- [:Orphan, :Custom, :Mfa, :Covered, :Stray] do
          assert MapSet.member?(unreachable, {mod.(reported), :changeset, 2}),
                 "#{reported}.changeset/2"
        end

        refute MapSet.member?(unreachable, {Module.concat(mod.(:Mfa), Builder), :build, 3})
        refute MapSet.member?(unreachable, {mod.(:Generator), :generate, 1})

        for {name, arity} <- [type: 0, cast: 1, load: 1, dump: 1, embed_as: 1, equal?: 2] do
          refute MapSet.member?(unreachable, {mod.(:Type), name, arity}), "Type.#{name}/#{arity}"
        end

        for {name, arity} <- [init: 1, type: 1, cast: 2, load: 3, dump: 3] do
          refute MapSet.member?(unreachable, {mod.(:Parameterized), name, arity}),
                 "Parameterized.#{name}/#{arity}"
        end

        assert MapSet.member?(unreachable, {mod.(:Type), :helper, 0})
        assert MapSet.member?(unreachable, {mod.(:Parameterized), :helper, 0})
        assert MapSet.member?(unreachable, {Module.concat(mod.(:Mfa), Builder), :unused, 0})
        assert MapSet.member?(unreachable, {mod.(:Generator), :unused, 0})
        assert MapSet.member?(unreachable, {mod.(:Child), :unused, 0})
      end
    )
  end

  test "warns about a schema it can't reflect on and keeps going" do
    in_project(
      fn module ->
        broken = Module.concat(module, Broken)

        """
        defmodule #{inspect(broken)} do
          def __schema__(_key), do: raise("boom")
        end
        """
      end,
      [test_deps: true],
      fn module ->
        stderr = capture_io(:stderr, fn -> Reacher.analyze() end)

        assert stderr =~ inspect(Module.concat(module, Broken))
        assert stderr =~ "boom"
      end
    )
  end
end
