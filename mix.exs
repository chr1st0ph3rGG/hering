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

  defp deps do
    []
  end
end
