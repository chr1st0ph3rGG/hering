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
      name: "Hering",
      source_url: "https://github.com/chr1st0ph3rGG/hering",
      docs: docs(),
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

  defp docs do
    [
      main: "readme",
      extras: ["README.md", "docs/SUPPORT.md", "docs/AGENT_INTEGRATION.md"]
    ]
  end

  defp deps do
    [{:ex_doc, "0.40.5", only: :dev, runtime: false}]
  end
end
