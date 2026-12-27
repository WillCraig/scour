# frozen_string_literal: true

# Homebrew formula for scour, intended for a Homebrew tap once scour has a
# first public release.
#
# NAME COLLISION: homebrew-core already contains an unrelated formula
# named `scour` (an SVG file scrubber, scour-project/scour). This file
# therefore only ever installs via its fully-qualified tap name, e.g.
# `brew install <tap-user>/<tap>/scour`; plain `brew install scour`
# installs the SVG scrubber, not this tool. If the tap ever wants the
# short name, this formula would need renaming — a decision for the
# first public release, not made here.
#
# STATUS: PLACEHOLDER — read before publishing.
# - The scour repository is currently private and has no tagged release
#   tarball, so the `url` below is a placeholder for the intended
#   first-release location and `sha256` is intentionally empty. Fill both
#   in from the real release artifact at the first tagged release
#   (compute the checksum from the actual tarball, e.g. `shasum -a 256`);
#   never invent a checksum. Homebrew requires a real `sha256` and will
#   refuse to fetch/audit-fail this formula until then.
# - No `license` is declared yet: the project license is still TBD
#   (see README.md). Add the SPDX license identifier when that is decided.
# - No `bottle` block: bottles need a public tap and a build/signing setup
#   that does not exist yet. Until then this formula builds from source.
#
# Build toolchain: scour is implemented in pure Blood
# (`implementations/blood/` in the source tree) and is built here with the
# Blood 0.0.24 compiler. Blood itself has no Homebrew formula, so this
# formula cannot declare a `depends_on "blood"`. Instead, `install`
# locates the compiler itself — `$BLOOD`, then `blood` on PATH, then
# `~/.blood/bin/blood` — and fails with install instructions if none is
# found. It likewise checks for clang 16+ on PATH (current Xcode 16+ /
# Command Line Tools satisfy this), because Homebrew offers no versioned
# Apple-clang dependency to declare. If Blood is present but is not
# 0.0.24, the build warns and continues.
class Scour < Formula
  desc "Fast, safe cleanup of macOS developer disk junk"
  homepage "https://github.com/WillCraig/scour"

  # TODO: at the first tagged public release, replace this placeholder url
  # (the v0.1.0 tag does not exist yet) and fill in the real sha256 of the
  # release tarball. See the STATUS note at the top of this file.
  url "https://github.com/WillCraig/scour/archive/refs/tags/v0.1.0.tar.gz"
  version "0.1.0"
  sha256 ""
  # TODO: add `license` (SPDX identifier) once the project license is chosen.

  def install
    blood = find_blood_compiler
    check_clang

    cd "implementations/blood" do
      system blood, "build", "--release", "-o", buildpath/"scour", "."
    end
    bin.install buildpath/"scour"

    bash_completion.install "packaging/completions/scour.bash" => "scour"
    zsh_completion.install "packaging/completions/scour.zsh" => "_scour"
    fish_completion.install "packaging/completions/scour.fish"
    man1.install "packaging/man/scour.1"
  end

  def caveats
    <<~EOS
      scour is dry-run by default: `scour clean` removes nothing unless
      passed --apply (and then moves items to Trash unless --permanent
      is given). Run `scour doctor` first to check config and git.
      For a report-only weekly summary, see the launchd example in
      packaging/scheduled/ in the scour source tree; it never deletes.
      Config: ~/.config/scour/config.toml (see `scour doctor`).
    EOS
  end

  test do
    assert_match "scour #{version}", shell_output("#{bin}/scour --version")
    assert_match "USAGE:", shell_output("#{bin}/scour --help")
  end

  def find_blood_compiler
    candidates = []
    candidates << ENV["BLOOD"] if ENV["BLOOD"].present?
    on_path = which("blood")
    candidates << on_path.to_s if on_path
    candidates << File.expand_path("~/.blood/bin/blood")

    blood = candidates.find { |path| File.executable?(path) }
    if blood
      blood_version = Utils.popen_read_text(blood, "--version").strip
      unless blood_version.include?("0.0.24")
        ohai "Building with #{blood_version}; scour #{version} is developed " \
             "against Blood 0.0.24"
      end
      return blood
    end

    odie <<~EOS
      scour is built with the Blood compiler (0.0.24), which is not
      available as a Homebrew formula, and no `blood` executable was found.

      Install Blood 0.0.24 so that `blood` is on your PATH or at
      ~/.blood/bin/blood (or set BLOOD=/path/to/blood), ensure clang 16+
      is available (Xcode 16+ or current Command Line Tools), then
      re-run the install. Nothing was installed.
    EOS
  end

  def check_clang
    clang = which("clang")
    if clang.nil?
      odie <<~EOS
        scour's build requires clang 16+ on PATH (used by the Blood
        compiler), and no `clang` executable was found. Install Xcode 16+
        or the Command Line Tools (`xcode-select --install`), then re-run
        the install. Nothing was installed.
      EOS
    end

    major = Utils.popen_read_text(clang.to_s, "--version")[/clang version (\d+)/i, 1].to_i
    return if major >= 16

    odie <<~EOS
      scour's build requires clang 16+ on PATH (used by the Blood
      compiler), but `#{clang} --version` reported major version #{major}.
      Upgrade to Xcode 16+ or current Command Line Tools, then re-run the
      install. Nothing was installed.
    EOS
  end
end
