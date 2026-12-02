# SPDX-FileCopyrightText: 2026 Lars Wikman
#
# SPDX-License-Identifier: Apache-2.0
#
defmodule Arrow.MixProject do
  use Mix.Project

  @version "0.2.0"
  @source_url "https://github.com/lawik/arrow"

  # The one definition of how lib/arrow/ipc/flatbuf.ex is generated from
  # the vendored schemas; `mix flatbuf.regen` writes it and
  # `mix flatbuf.check` (CI) fails when it has drifted. Both need the
  # dev-only :flatbuf dependency.
  #
  # One module instead of sixty, public entry points for the two tables
  # the IPC formats have as buffer roots (everything they cannot reach is
  # left out), and no JSON, verifier or docs: decoding is bounded by the
  # decode budget whether or not the verifier exists.
  @flatbuf_args ~w(
    priv/fbs/Message.fbs priv/fbs/File.fbs priv/fbs/Schema.fbs
    priv/fbs/Tensor.fbs priv/fbs/SparseTensor.fbs
    --out lib
    --single-module Arrow.Ipc.Flatbuf --root Message --root Footer
    --exclude Tensor --exclude SparseTensor
    --no-json --no-verify --no-moduledoc
  )

  def project do
    [
      app: :arrow,
      version: @version,
      elixir: "~> 1.18",
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      name: "Arrow",
      description: "Pure-Elixir implementation of the Apache Arrow columnar format.",
      source_url: @source_url,
      docs: docs(),
      package: package(),
      aliases: aliases(),
      dialyzer: dialyzer()
    ]
  end

  # Run "mix help compile.app" to learn about applications.
  def application do
    []
  end

  def docs do
    [
      main: "readme",
      extras: ["README.md", "CHANGELOG.md"],
      source_url: @source_url,
      source_ref: "v#{@version}"
    ]
  end

  def package do
    [
      name: :arrow,
      maintainers: ["Lars Wikman"],
      licenses: ["Apache-2.0"],
      links: %{
        "GitHub" => @source_url,
        "Changelog" => "#{@source_url}/blob/v#{@version}/CHANGELOG.md"
      },
      files: ~w(lib priv/fbs .formatter.exs mix.exs README.md
           LICENSES NOTICE REUSE.toml CHANGELOG.md)
    ]
  end

  def aliases do
    [
      "flatbuf.regen": [Enum.join(["flatbuf.gen" | @flatbuf_args], " ")],
      "flatbuf.check": [Enum.join(["flatbuf.gen.check" | @flatbuf_args], " ")],
      # spellweaver.check halts the VM even on success, so it must run
      # last or every step after it is silently skipped.
      check: [
        "hex.audit",
        "compile --warnings-as-errors --force",
        "format --check-formatted",
        "credo",
        "deps.unlock --check-unused",
        "dialyzer",
        "flatbuf.check",
        "spellweaver.check"
      ],
      precommit: [
        "hex.audit",
        "compile --warnings-as-errors --force",
        "format",
        "credo",
        "deps.unlock --unused",
        "dialyzer",
        "test",
        "spellweaver.check"
      ]
    ]
  end

  def cli do
    [
      preferred_envs: [precommit: :test]
    ]
  end

  def dialyzer do
    [
      plt_add_apps: [:mix],
      ignore_warnings: ".dialyzer_ignore.exs"
    ]
  end

  # Run "mix help deps" to learn about dependencies.
  defp deps do
    [
      {:nstandard, "~> 0.5", only: [:dev, :test], runtime: false},
      {:ex_doc, "~> 0.40", only: [:dev, :test], runtime: false},
      {:dialyxir, "~> 1.4", only: [:dev, :test], runtime: false},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:spellweaver, "~> 0.1", only: [:dev, :test], runtime: false},
      # Dev-only, used to regenerate the FlatBuffers metadata codec
      # (`mix flatbuf.regen` / `mix flatbuf.check`, see aliases/0).
      #
      # RELEASE SEQUENCING: the codec needs flatbuf 0.2.0 (single-module
      # output, budgeted decode), which is not on Hex yet, so this is a
      # git dependency pinned to the 0.2.0 commit. Replace it with
      #
      #     {:flatbuf, "~> 0.2.0", only: [:dev], runtime: false}
      #
      # as soon as flatbuf 0.2.0 is published.
      {:flatbuf,
       github: "lawik/flatbuf",
       ref: "b487d28d9bde10bede21afe9f9174fe095a11b09",
       only: [:dev],
       runtime: false}
    ]
  end
end
