# Changelog

## Unreleased
* Fixed false positives for functions called only from `config/runtime.exs`.
* Added an Ecto filter. A `changeset/2` is no longer reported when a `cast_assoc`, `cast_embed` or `cast_polymorphic_embed` call without a `:with` option uses it by default. Changesets of associations that are never cast are still reported. Also recognizes literal `with: {M, f, args}` callbacks, `Ecto.Type` callbacks and autogenerate MFAs. A schema that can't be reflected on is reported on stderr and skipped.

## 0.2.0
* [BREAKING] Changed the shape of JSON output from plain array to object with two keys: `unused` and `unnecessary_skips`.

## 0.1.0
* Initial release
