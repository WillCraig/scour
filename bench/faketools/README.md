# bench/faketools — Blood fixture doubles (issue #58)

Small Blood programs that stand in for `xcrun simctl` and `ps` on the
engine's `SCOUR_SIMCTL` / `SCOUR_PS` seams during contract suites:

- `fake-simctl/` — `list devices --json` (grouped by runtime from
  `SCOUR_FAKE_SIMCTL_STATE`), `list runtimes`, and `delete <UDID>`
  (logs `delete <UDID>` to `SCOUR_FAKE_SIMCTL_LOG` before the
  Shutdown/unknown refusal check, then removes the device dir under
  the three `$HOME` simulator bases, unlinking symlinks).
  `SCOUR_FAKE_SIMCTL_MODE=malformed|fail` reproduce the former Python
  double's failure modes exactly.
- `fake-ps/` — prints `/Applications/<name>.app/Contents/MacOS/<name>`
  per non-empty line of `SCOUR_FAKE_PS_STATE`; always exits 0.

## How they reach fixtures

`bench/benchtools` (the fixture generator) builds both binaries with
`blood build --release` into each generated fixture root at generation
time (`install_fake_tools` in `bench/benchtools/main.blood`), then
chmods them executable. Location of this tree is resolved via
`$SCOUR_FAKETOOLS_DIR`, else by walking ancestors of the generator
binary (the `bench/generate-fixtures` launcher builds the generator to
`bench/.benchtools-cache/`, whose parent `bench/` contains this
directory), else cwd-relative `bench/faketools`. The compiler is
resolved via `$BLOOD`, else `~/.blood/bin/blood`, else `blood` on PATH
— mirroring `bench/generate-fixtures`.

Build-at-generation was chosen over embedding the sources as strings
in the generator (keeps one source of truth here, checkable/testable
in place) and over committed prebuilt binaries (platform-locked). The
toolchain is already required to build the generator/engine/runner,
and two tiny builds cost seconds next to the fixture generation work.

## Remaining Python double

Suite 10's queue-protocol `fake-ps` (`FAKE_PS10` in
`bench/runner/suite10.blood`) is still an embedded Python script: its
`__SELF_PID__` substitution needs `getppid()`, which Blood 0.0.19 std
does not expose (scour's own package binds it via FFI — see
`implementations/blood/package.blood` — so a future migration could
do the same). It is suite-local test scaffolding, not emitted by the
fixture generator.
