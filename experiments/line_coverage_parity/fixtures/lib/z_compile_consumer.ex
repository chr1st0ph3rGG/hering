defmodule LineFixture.CompileTime.Consumer do
  @compile :line_coverage
  @before_compile LineFixture.CompileTime.Hook

  File.write!(Path.join(File.cwd!(), "compile_effect.log"), "compiled\n", [:append])

  @compile_time_value LineFixture.CompileTime.Target.build_value()

  def compiled_value, do: @compile_time_value
end
