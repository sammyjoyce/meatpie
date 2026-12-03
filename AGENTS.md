# AGENTS.md

Working notes for AI coding agents in meatpie.

## Toolchain

`flake.nix` pins Zig 0.17. `direnv allow` or `nix develop` puts `zig`, `zls`, `ziglint`, and `zigdoc` on `PATH`.

The repo has no `build.zig` yet. Run `zig init` before the first `zig fetch --save`, which fails without a `build.zig`.

## Skills

`.agents/skills/` holds two skills from [baskingspot/skills](https://github.com/baskingspot/skills). `skills-lock.json` records the commit that they came from. To update them, run `npx skills update -p`.

Load `zig-017` and `tiger-style` before you write, port, or review Zig in this repo. This file names only the points where the two skills disagree. The rules are in the skills.

This project follows Tiger Style. `tiger-style` sets the style of all Zig in this repo. `zig-017` supplies the Zig 0.17 API, the build wiring, and the style rules that `tiger-style` does not cover. Where the two skills disagree, `tiger-style` wins. Four disagreements change the code that you write. `tiger-style/SKILL.md` names the first three:

- `init` writes through an out-pointer, `fn init(target: *T) !void`. Do not write an `init` that returns the value, such as `var server: Server = try .init(...)`.
- 70 lines per function is a hard limit.
- Branching is explicit and split into nested `if`/`else`. `zig-017`'s rule to write control flow as an expression (`return switch (...)`, `return if (...)`) does not apply.
- A struct lists its fields first, then its types, then its methods. In a file-as-struct, such as `Server.zig`, `const Server = @This();` is the last line of the types. Do not put it above the fields, where `zig-017` puts it. A named struct has no `@This()` line; see the exceptions below.

`tiger-style` also wins any difference that this list does not name. In a review, report a difference from `tiger-style` as a finding.

The skill's three reference files hold the full rules. Read the one that matches the work, and read all three for a full review. Where a reference and `SKILL.md` disagree, `SKILL.md` wins: rank return types `void` > `enum` > `u64`, and treat assertion count as a signal, not a quota.

This project keeps three exceptions to Tiger Style. Do not report them as findings in a review:

- Dependencies. `references/developer-experience.md` allows no dependency beyond the Zig toolchain. This project adds a library when a task needs one, and [baskingspot libraries](#baskingspot-libraries) says when.
- Tracy zones. `SKILL.md` (Performance) and `references/performance.md` ask for a Tracy zone in every extracted function. Skip those rules until the project depends on `tracy`.
- `@This()` in a named struct. `SKILL.md` and `references/developer-experience.md` end the types of every struct with `const T = @This();`. `ziglint` rejects that in a named struct (`Z019: @This() used in named struct`), so a named struct such as `const Window = struct { ... };` uses `Window` directly and has no `@This()` line. Only a file-as-struct, which has no other name, keeps `@This()`.

`.agents/skills/LICENSE` is the MIT license of baskingspot/skills at the pinned commit, and it covers both skills. Where `tiger-style` says "this repo", it means baskingspot/skills. `tiger-style` adapts TigerBeetle's `TIGER_STYLE.md` and quotes some of its sentences. TigerBeetle is under the Apache License 2.0, so `.agents/skills/LICENSE-tigerbeetle` carries that license, copied from tigerbeetle/tigerbeetle at commit 0aeb306.

`zig-017` says that stdx and testingx do not build on Zig 0.17. That part is out of date. Both stdx v0.7.0 and testingx v0.6.0 build on Zig 0.17.1. Where the skill tells you to write the std version or to keep the built-in test runner for that reason, use the table below instead.

`zig-017`'s "Before you call it done" list says that `grep -n 'a \*\* b'` returns nothing. That pattern matches only the literal text `a ** b`, so it misses real sites such as `[1]u8{0} ** 4096`. Run `grep -rn '\*\*' --include='*.zig' --exclude-dir=zig-pkg --exclude-dir=.zig-cache --exclude-dir=zig-out .` instead. It uses the pattern from `references/zig-0.17-changes.md` and skips fetched packages and build output, which are not this project's code and which you do not edit. Ignore matches in comments, in strings, and in pointer-to-pointer types such as `**u8`.

## Finish a Zig change

1. Write the smallest runnable change in the checkout and cover it with a test before optional exploration or polish. If blocked, leave useful changes in place and report what remains.
2. Review the edited code in context. Check for compound `if` conditions, `else if`, `return if`, and `return switch`. Check struct order and make sure `main` is the first function where present.
3. Before committing or reporting success, run `zig fmt --check` and `ziglint` on the project's Zig source and build files. Run the array multiplication check above. Run `zig build` and `zig build test --summary all`. Check each result and confirm that the intended tests ran. If none ran, check the test-root wiring. Fix failures and rerun the checks after the last edit.

## baskingspot libraries

baskingspot publishes the Zig libraries below. This project depends on none of them yet. Add a library only when the task needs what the library does and `std` does not already do it. [llms.txt](https://baskingspot.dev/llms.txt) has the current list.

| Library        | Add it when the task needs                                                                                                                                                                                 | On Zig 0.17.1                                                                      |
| -------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------- |
| `stdx`         | Fixed-capacity containers, strict integer parsing, IPv4 and CIDR types, Bloom filters, a B-tree, an LRU cache, UUIDs, dotenv, JSON with comments, or timers. The guide's Modules table lists every export. | v0.7.0 builds                                                                      |
| `testingx`     | A plain-text test runner, Go-style benchmarks that `benchstat` can compare, or fixtures decoded at compile time.                                                                                           | v0.6.0 builds                                                                      |
| `cli`          | Command-line flag parsing with `-xvf`, `--out=file`, `--`, and subcommands.                                                                                                                                | v0.4.0 builds                                                                      |
| `fastmem`      | Faster `memcpy`, `memmove`, and `memset` than compiler-rt.                                                                                                                                                 | v0.3.0 builds                                                                      |
| `uring`        | An io_uring completion loop. Linux only.                                                                                                                                                                   | v0.4.0 builds                                                                      |
| `metrics`      | Prometheus text exposition, with counters, gauges, and histograms. It has no HTTP endpoint.                                                                                                                | v0.6.0 builds                                                                      |
| `tracy`        | Tracy profiler zones, plots, messages, and allocation tracking.                                                                                                                                            | v0.1.0 builds                                                                      |
| `http`         | HTTP/1.1 or HTTP/2 parsers, sans-I/O connection machines, server engines, or a client.                                                                                                                     | v0.8.2 builds. For TLS, see [TLS](#tls).                                           |
| `tls`          | TLS 1.3.                                                                                                                                                                                                   | v0.4.6 builds with `.crypto` set. See [TLS](#tls).                                 |
| `grpc`         | A gRPC client or server, with no code generation.                                                                                                                                                          | v0.3.3 builds. For TLS, see [TLS](#tls).                                           |
| `websocket`    | WebSocket frames and the upgrade handshake. It does no I/O.                                                                                                                                                | v0.3.0 builds                                                                      |
| `pg`           | PostgreSQL wire-protocol message codecs. The caller owns the socket and the connection logic.                                                                                                              | v0.1.0 builds                                                                      |
| `sigv4`        | AWS Signature Version 4 request signing. It sends nothing.                                                                                                                                                 | v0.1.0 builds                                                                      |
| `compress`     | Snappy, LZ4, DEFLATE, gzip, zlib, Zstandard, or Brotli.                                                                                                                                                    | v0.4.0 builds                                                                      |
| `image`        | PNG, JPEG, GIF, WebP, TIFF, or JPEG XL decoding or encoding.                                                                                                                                               | v0.1.0 does not build. It supports Zig 0.16 only.                                  |
| `toml`         | TOML 1.1.0 parsing or writing.                                                                                                                                                                             | v0.3.0 builds                                                                      |
| `json5`        | JSON5 parsing into `std.json.Value`.                                                                                                                                                                       | v0.2.0 builds                                                                      |
| `html`         | HTML parsing by the WHATWG algorithm.                                                                                                                                                                      | Does not build. It supports Zig 0.16 only, and its guide says not to depend on it. |
| `protobuf`     | The Protocol Buffers wire format, or typed encode and decode over plain structs.                                                                                                                           | v0.2.0 builds                                                                      |
| `bencode`      | Bencode reading or writing.                                                                                                                                                                                | v0.2.0 builds                                                                      |
| `utf`          | SIMD Unicode validation and transcoding, or SIMD base64.                                                                                                                                                   | v0.2.4 builds                                                                      |
| `aho-corasick` | Multi-pattern string search.                                                                                                                                                                               | v0.1.0 builds                                                                      |

"Builds" means that on 2026-12-01 the release fetched, its build script configured, and a test that imports the module compiled and passed. The `stdx` row was checked again on 2026-12-02, with v0.7.0.

### Add a library

1. Read the guide at `https://baskingspot.dev/<name>/index.md`.
2. Run the `zig fetch --save` line from the Install section of the guide. That line names the current release.
3. Copy the `build.zig` lines from the same section.
4. Run `zig build`. If the build fails inside `zig-pkg/<name>-<version>-<hash>/build.zig`, the release does not support this Zig version. Remove the dependency and follow `zig-017`, which says what to write in its place.
5. Check each symbol against the source in `zig-pkg/<name>-<version>-<hash>/src/` before you use it. The guide and the release can disagree.

### Look up an API

- For `std`, run `zigdoc` with the symbol, such as `zigdoc std.mem.Allocator`.
- For a library, read `zig-pkg/<name>-<version>-<hash>/src/`. That directory is the release that the project builds against. `zigdoc` 0.6.0 cannot read a dependency on Zig 0.17. It stops with `error: UnsupportedZigVersion`.
- Most libraries publish an API reference at `https://baskingspot.dev/<name>/api/`. `sigv4` and `bencode` do not.

### TLS

The `tls` v0.4.6 release defaults to the `auto` crypto backend, which links libcrypto. The dev shell has no libcrypto, so the build fails with `unable to find dynamic system library "crypto"`.

- By default, add `openssl` and `pkg-config` to `packages` in `flake.nix`, and pass `.crypto = .openssl` to `b.dependency("tls", ...)`. The tls guide says that production builds must select `openssl` or `aws-lc`.
- For TLS through `http` or `grpc` (`.tls = true`), only the `flake.nix` change applies. Neither library passes `.crypto` to `tls`, so `tls` uses `auto` and finds openssl through `pkg-config`. The `native` option below is not available there.
- Use `.crypto = .native` only for a development build that will not ship. The `native` backend needs no system library, but the tls guide says that it is not for production. Put a comment above the `b.dependency("tls", ...)` call that says the backend is development-only, and say in your reply that you chose it.
