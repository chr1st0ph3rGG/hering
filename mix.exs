defmodule Hering.MixProject do
  use Mix.Project

  def project do
    [
      app: :hering,
      version: "0.1.0",
      elixir: "~> 1.18",
      start_permanent: Mix.env() == :prod,
      description: "Coverage with less red herrings. Best-effort coverage for Elixir",
      package: package(),
      aliases: [docs: ["compile", &build_docs/1]],
      deps: deps()
    ]
  end

  def application do
    [
      extra_applications: [:logger, :tools]
    ]
  end

  defp package do
    [
      licenses: ["MIT"],
      links: %{"GitHub" => "https://github.com/chr1st0ph3rGG/hering"}
    ]
  end

  defp build_docs(_args) do
    executable =
      System.find_executable("ex_doc") ||
        Mix.raise("Install ExDoc with mix escript.install hex ex_doc 0.40.5")

    args = [
      "Hering",
      Mix.Project.config()[:version],
      Mix.Project.compile_path(),
      "--config",
      "docs/ex_doc.exs"
    ]

    {_, status} =
      System.cmd(executable, args, into: IO.stream(:stdio, :line), stderr_to_stdout: true)

    if status != 0, do: Mix.raise("ExDoc failed with exit status #{status}")
  end

  defp deps do
    []
  end
end
