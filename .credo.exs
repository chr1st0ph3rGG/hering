%{
  configs: [
    %{
      name: "default",
      files: %{
        included: ["lib/", "mix.exs"],
        excluded: []
      },
      strict: true
    }
  ]
}
