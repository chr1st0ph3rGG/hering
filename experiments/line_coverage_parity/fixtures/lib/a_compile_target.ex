defmodule LineFixture.CompileTime.Target do
  @compile :line_coverage

  def build_value do
    File.write!(Path.join(File.cwd!(), "compile_time_call.log"), "called\n", [:append])
    :compiled_value
  end

  def unused_at_compile_time do
    :never
  end
end

defmodule LineFixture.CompileTime.Hook do
  defmacro __before_compile__(_env) do
    File.write!(Path.join(File.cwd!(), "hook_effect.log"), "hooked\n", [:append])

    quote do
      def hook_value, do: :from_hook
    end
  end
end
