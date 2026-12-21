# Reacher

Reacher finds public Elixir functions with no known callers, helping you identify dead code in Mix projects. It combines Erlang's `:xref` call graph with compiler traces, source analysis, and filters for common frameworks.

Treat findings as candidates for review: dynamically dispatched functions and public APIs called by other projects may still be in use. Reacher does not delete or modify your code.

## Installation

Requires Elixir 1.18 or later. See [version support](#elixir-version-support) for differences in detection.

Add [Reacher](https://hex.pm/packages/reacher) to your dependencies in `mix.exs`:

```elixir
defp deps do
  [
    {:reacher, "~> 0.2.0", only: :dev, runtime: false}
  ]
end
```

For the most accurate results, enable the compiler tracer before the standard compilers. Keep any existing project options and compilers:

```elixir
def project do
  [
    # ...
    compilers: if(Mix.env() == :dev, do: [:reacher] ++ Mix.compilers(), else: Mix.compilers())
  ]
end
```

The environment check matches the development-only dependency. If you also enable Reacher in `:test`, update both the dependency's `:only` option and this check.

Fetch the dependency and recompile existing modules once to collect traces:

```sh
mix deps.get
mix compile --force
mix reacher
```

Without the compiler tracer, analysis still runs and falls back to scanning source files for literal calls. Functions called only at compile time may then be reported as unused.

## Usage

Run from the Mix project root:

```sh
mix reacher
mix reacher MyApp.SomeModule
mix reacher --format json
```

Reacher compiles the project before analyzing it. Passing a module limits the reported findings, but still analyzes the full project.

Example text output:

```text
MyApp.Legacy
  old_export/1


Found 1 unused function across 1 module.
```

The task exits with a non-zero status when it reports unused functions. Review each finding, then remove unused code or [exclude known entry points](#project-configuration).

### JSON output

`mix reacher --format json` prints an object with two sorted arrays:

```json
{
  "unused": [
    {"module": "MyApp.Legacy", "function": "old_export", "arity": 1}
  ],
  "unnecessary_skips": []
}
```

`unnecessary_skips` contains configured exclusions that no longer match any candidate. Both arrays use `module`, `function`, and `arity` fields; fields an exclusion does not specify are `null`. Sorted entries make reports suitable for comparison between revisions. JSON output uses the same exit status as text output; unnecessary skips alone do not fail the task.

## Elixir version support

Reacher targets Elixir 1.20 and supports Elixir 1.18 or later.

Some detection relies on compiler metadata that only exists in newer versions:

- **Elixir 1.20+**: a `defdelegate` with default arguments injected by a macro (e.g. inside `__using__/1`) is fully ignored. On earlier versions the compiler does not mark its lower-arity clauses as macro-generated, so those arities (e.g. `foo/1` for `defdelegate foo(a, b \\ 0)`) may be reported as unused.

Future development targets the latest stable Elixir release; support for older versions may be dropped if maintaining it becomes impractical.

## How it works

Reacher uses `:xref` on compiled BEAM files to build a call graph. Source analysis recognizes additional references, including some `Module.concat` calls, and a compiler tracer records references that static call analysis can miss.

Filters then remove known entry points and callbacks from the unused candidates.

The built-in filters include:

- OTP (`handle_call`, `handle_info`, `handle_cast`, `init`, and others)
- Phoenix (controller actions, routing helpers, LiveView callbacks)
- Absinthe resolvers
- Ecto (default `changeset/2` used by `cast_assoc`/`cast_embed`/`cast_polymorphic_embed`, literal `with: {M, f, args}` callbacks, `Ecto.Type` callbacks, autogenerate MFAs)
- Credo checks
- Direct and piped calls in `config/runtime.exs`, including calls in environment-specific branches. Reacher parses the file without evaluating it.
- Oban Pro callbacks
- Protocol callbacks
- Usages found via compiler traces

Filters for third-party libraries (Phoenix, Absinthe, Ecto, Oban Pro) only run when the library is available in the analyzed project, so projects without them skip those checks.

You can also write your own project-specific filters (see below).

## Project configuration

Create an optional `.reacher.exs` file in the Mix project root:

```elixir
[
  filterers: [
    {MyApp.Reacher.RegistryFilterer, functions: [execute: 1]}
  ],
  exclude: [
    MyApp.GeneratedModule,
    {:example_data, 0},
    {MyApp.Legacy, :entry, 2}
  ]
]
```

- `:filterers` — custom filterer modules or `{module, options}` tuples, run after the built-in filters.
- `:exclude` — whole modules, `{function, arity}` tuples matching any module, or `{module, function, arity}` tuples (MFAs).

Unneeded exclusions appear as `Unnecessary skips` in the report, so you can remove stale entries as the code changes.

## Writing a custom filterer

Custom filterers need to implement the `Reacher.Filterer` behaviour, which requires defining the `filter/3` function. For example:

```elixir
defmodule MyApp.Reacher.RegistryFilterer do
  @behaviour Reacher.Filterer

  @impl Reacher.Filterer
  def filter(candidates, _context, opts) do
    registered_modules = MyApp.Registry.implementations()
    functions = Keyword.fetch!(opts, :functions)

    Enum.reject(candidates, fn {module, name, arity} ->
      module in registered_modules and {name, arity} in functions
    end)
  end
end
```

`filter/3` receives the remaining `{module, function, arity}` candidates, a `Reacher.Context` struct, and its configured options. It must return an order-preserving subset of those candidates. The project is compiled before filtering, but its application is not started by Reacher, so filterers should not depend on running application processes.

The context exposes:

- `modules`: all modules included in the analysis, even if earlier filters
  removed their candidates
- `compile_path`: absolute path to the project's compiled BEAM files
- `project_root`: absolute path to the current Mix project
- `compiler_traced_sources`: a `MapSet` of absolute source paths covered by
  compiler traces
- `compiler_references`: a `MapSet` of `{module_string, function_string, arity}`
  references from the compiler trace manifest
- `default_families`: unused functions with default arguments, as a map from
  the full-arity MFA to every arity it compiles to. Candidates include all of
  these arities; removing any one of them keeps the whole function out of the
  report

## Using in CI

After setting up Elixir and Erlang and checking out your project, install dependencies and run Reacher. With the development-only dependency above, use `MIX_ENV=dev`:

```yaml
- run: mix deps.get
  env:
    MIX_ENV: dev
- run: mix reacher
  env:
    MIX_ENV: dev
```

Any reported unused function fails the step. If CI restores build artifacts created without the compiler tracer, run `mix compile --force` once in the same environment to populate the trace manifest.

## Contributing

Bug reports and pull requests are welcome on [GitHub](https://github.com/Jump-App/reacher). For a false positive, include a minimal example, your Elixir and Erlang/OTP versions, and whether the compiler tracer is enabled.

To work on Reacher locally:

```sh
git clone https://github.com/Jump-App/reacher.git
cd reacher
mix deps.get
mix test --warnings-as-errors
mix format --check-formatted
```

For changes to detection, add a regression test covering the affected call pattern. Tests live in both `test/` and `lib/`; `mix test` runs both. See the [changelog](CHANGELOG.md) for release history and unreleased changes.

## License

Reacher is released under the [MIT License](LICENSE).
