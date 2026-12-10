# acorn pin

What Coral's reader of a herdr mod's code (`coral-parts/Reader/herdr-reader.js`, P8.9 S5, docs/36 §17.8) parses
JavaScript with. It runs **inside the sandboxed `coral-parts` service only**, on QuickJS, in a runtime of its own
(`HerdrReader`). The app never runs it. MIT; the license is `acorn/LICENSE`.

- acorn `8.19.0` from npm: `https://registry.npmjs.org/acorn/-/acorn-8.19.0.tgz`, integrity
  `sha512-oJlA3XiRm7Cyk6qFD2Jn8ak9B7jSy0qy00ADO3+8dpT0LSjFihQYv4C02LFCSYJV3Q37xYwwRy5m+IpIiUzqWw==` (the registry's,
  checked against the download).
- `acorn/acorn.js` is the package's `dist/acorn.mjs`, byte for byte. It has no dependencies, imports nothing and uses no
  `eval` and no `Function`. Nothing from the package is installed or run on the Mac that updates it.

To check or update: download the tarball, compare the integrity, unpack `package/dist/acorn.mjs` and
`package/LICENSE` only, compare with `cmp`, then run `CoralTerminalTests/HerdrPowersTests`.
